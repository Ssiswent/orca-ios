import Foundation

/// The audio a dictation sends: 16 kHz, 16-bit, mono.
public enum DictationAudio {
  public static let sampleRate = 16_000
  static let bytesPerSecond = sampleRate * 2
  /// The host refuses a chunk over five seconds.
  static let maxChunkBytes = bytesPerSecond * 5
  /// How long the host keeps a dictation it no longer hears from, and so how long the phone waits for a reconnect.
  static let reconnectGrace = Duration.seconds(30)
  static let maxPendingBytes = bytesPerSecond * 30

  /// Whether a chunk is loud enough to count as someone talking.
  public static func isSpeech(_ pcm: Data) -> Bool {
    let count = pcm.count / 2
    guard count > 0 else { return false }
    let sum = pcm.withUnsafeBytes { raw in
      (0..<count).reduce(0.0) { sum, index in
        let sample = Double(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))) / 32768
        return sum + sample * sample
      }
    }
    return (sum / Double(count)).squareRoot() > 0.012
  }

  /// Long enough for the host's own deadline: a cloud model gets time to upload the recording.
  static func finishTimeout(sentBytes: Int) -> Duration {
    let cloud = 30_000 + (44 + min(sentBytes, bytesPerSecond * 600)) / 125
    return .milliseconds(max(60_000, cloud) + 15_000)
  }
}

public enum HostDictationError: Error, Sendable, Equatable {
  /// The connection fell too far behind the microphone.
  case connectionTooSlow
  /// The computer went away for longer than it keeps a dictation.
  case connectionLost
}

/// One dictation transcribed by the computer: audio goes up in numbered chunks, the text so far comes back with the
/// replies, and `finish` returns the whole text. Audio heard before the host agreed to start is held and sent first.
public actor HostDictation {
  public enum Event: Sendable, Equatable {
    /// The whole transcript so far.
    case text(String)
    /// The host takes no more audio for this dictation; finish it.
    case audioLimit
    case failed(HostDictationError?, message: String?)
  }

  public nonisolated let events: AsyncStream<Event>

  private static let maxSendsInFlight = 4
  private let connection: OrcaConnection
  private let id = UUID().uuidString.lowercased()
  private let emit: AsyncStream<Event>.Continuation
  private let grace: Duration

  private var held = Data()
  private var started = false
  private var over = false
  private var dedupesResends = false
  private var nextSeq = 0
  private var sentBytes = 0
  private var inFlightBytes = 0
  /// Audio held before the host started; it may exceed the limit on what waits.
  private var backlogBytes = 0
  private var senders: [Int: Task<Void, Never>] = [:]
  private var nextSender = 0
  private var revision = -Double.infinity
  private var limitReported = false
  private var waitingForStart: [CheckedContinuation<Void, Never>] = []

  public init(connection: OrcaConnection) {
    self.init(connection: connection, grace: DictationAudio.reconnectGrace)
  }

  init(connection: OrcaConnection, grace: Duration) {
    self.connection = connection
    self.grace = grace
    (events, emit) = AsyncStream.makeStream()
  }

  /// Asks the host to listen, then sends whatever was heard meanwhile.
  public func start(worktreeId: String? = nil) async throws {
    var params: [String: JSONValue] = ["dictationId": .string(id)]
    if let worktreeId { params["worktreeId"] = .string(worktreeId) }
    let reply: JSONValue
    do {
      reply = try await connection.request("speech.dictation.start", .object(params), timeout: grace)
    } catch {
      cancel()
      throw error is ConnectionError ? HostDictationError.connectionLost : error
    }
    guard !over else {
      sendCancel()
      throw CancellationError()
    }
    dedupesResends = reply["dedupesResentChunks"]?.boolValue == true
    started = true
    backlogBytes = held.count
    fillSenders()
    releaseWaiters()
  }

  private func releaseWaiters() {
    waitingForStart.forEach { $0.resume() }
    waitingForStart.removeAll()
  }

  /// Takes the next stretch of audio, in the order it was heard.
  public func hear(_ pcm: Data) {
    guard !over else { return }
    if started, held.count + inFlightBytes + pcm.count > DictationAudio.maxPendingBytes + backlogBytes {
      fail(HostDictationError.connectionTooSlow)
      return
    }
    held.append(pcm)
    fillSenders()
  }

  /// Sends the tail and returns the final text; a start still on its way is waited for.
  public func finish() async throws -> String {
    while !started, !over {
      await withCheckedContinuation { waitingForStart.append($0) }
    }
    while let sender = senders.values.first {
      await sender.value
    }
    guard !over else { throw CancellationError() }
    let timeout = DictationAudio.finishTimeout(sentBytes: sentBytes)
    let params: JSONValue = ["dictationId": .string(id)]
    do {
      let reply: JSONValue
      do {
        reply = try await connection.request("speech.dictation.finish", params, timeout: timeout)
      } catch ConnectionError.notSent {
        guard await reconnected(by: .now + grace) else { throw HostDictationError.connectionLost }
        reply = try await connection.request("speech.dictation.finish", params, timeout: timeout)
      }
      over = true
      emit.finish()
      return (reply["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    } catch {
      cancel()
      throw error is ConnectionError ? HostDictationError.connectionLost : error
    }
  }

  /// Drops the dictation; what the host heard is discarded.
  public func cancel() {
    guard !over else { return }
    over = true
    held.removeAll()
    emit.finish()
    releaseWaiters()
    sendCancel()
  }

  private func sendCancel() {
    Task { [connection, id] in
      // Offline there is nothing to cancel: the host drops a dictation its phone stops reaching.
      guard await connection.state == .connected else { return }
      _ = try? await connection.request("speech.dictation.cancel", ["dictationId": .string(id)])
    }
  }

  private func fail(_ error: Error) {
    guard !over else { return }
    emit.yield(.failed(error as? HostDictationError, message: (error as? RPCError)?.message))
    cancel()
  }

  // MARK: Sending

  private func fillSenders() {
    while started, !over, senders.count < Self.maxSendsInFlight, !held.isEmpty {
      let key = nextSender
      nextSender += 1
      let chunk = takeChunk()
      senders[key] = Task {
        var next: Chunk? = chunk
        while let chunk = next {
          await self.send(chunk)
          next = self.takeNext()
        }
        self.senders[key] = nil
      }
    }
  }

  private struct Chunk {
    let pcm: Data
    let seq: Int
    let backlog: Int
  }

  private func takeNext() -> Chunk? {
    over || held.isEmpty ? nil : takeChunk()
  }

  private var untakenBacklog: Int { max(0, backlogBytes - takenBacklog) }
  private var takenBacklog = 0

  private func takeChunk() -> Chunk {
    let pcm = Data(held.prefix(DictationAudio.maxChunkBytes))
    held = Data(held.dropFirst(pcm.count))
    let backlog = min(untakenBacklog, pcm.count)
    takenBacklog += backlog
    defer { nextSeq += 1 }
    inFlightBytes += pcm.count
    sentBytes += pcm.count
    return Chunk(pcm: pcm, seq: nextSeq, backlog: backlog)
  }

  private func send(_ chunk: Chunk) async {
    defer {
      inFlightBytes -= chunk.pcm.count
      backlogBytes -= chunk.backlog
      takenBacklog -= chunk.backlog
    }
    let params: JSONValue = [
      "dictationId": .string(id), "audioBase64": .string(chunk.pcm.base64EncodedString()),
      "sampleRate": .number(Double(DictationAudio.sampleRate)), "seq": .number(Double(chunk.seq)),
    ]
    while !over {
      do {
        take(try await connection.request("speech.dictation.chunk", params, timeout: grace))
        return
      } catch let error as ConnectionError {
        switch error {
        case .notSent:
          break
        case .interrupted where dedupesResends:
          break
        case .interrupted, .timedOut:
          // The host may have fed this chunk already; without numbering, sending it again would repeat words.
          if await connection.state == .connected || !dedupesResends { return }
        default:
          fail(error)
          return
        }
        guard await reconnected(by: .now + grace) else {
          fail(HostDictationError.connectionLost)
          return
        }
      } catch {
        fail(error)
        return
      }
    }
  }

  private func take(_ reply: JSONValue) {
    guard !over else { return }
    if let text = reply["text"]?.stringValue {
      // Replies can arrive out of order; hosts that number their text let an older one lose.
      let number = reply["revision"]?.doubleValue ?? .infinity
      if number >= revision {
        revision = number
        emit.yield(.text(text))
      }
    }
    if reply["audioLimitReached"]?.boolValue == true, !limitReported {
      limitReported = true
      emit.yield(.audioLimit)
    }
  }

  private func reconnected(by deadline: ContinuousClock.Instant) async -> Bool {
    let connection = connection
    return await withTaskGroup(of: Bool.self) { group in
      group.addTask {
        for await state in await connection.states() where state == .connected { return true }
        return false
      }
      group.addTask {
        try? await Task.sleep(until: deadline, clock: .continuous)
        return false
      }
      defer { group.cancelAll() }
      return await group.next() ?? false
    }
  }
}
