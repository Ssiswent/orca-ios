import Foundation

/// Why a dictation stopped before its words arrived.
public enum DictationFailure: Error, Sendable, Equatable {
  /// Dictation is off on the computer, or has no model ready: its setup fixes it.
  case needsSetup
  case connectionLost
  case connectionSlow
  /// The computer's code or words.
  case refused(String)

  init(_ error: Error) {
    switch error {
    case let failure as DictationFailure: self = failure
    case let error as RPCError:
      let setup = ["voice_dictation_disabled", "voice_model_not_selected"]
      if setup.contains(error.message) || setup.contains(error.code) || error.message.hasPrefix("voice_model_not_ready:") {
        self = .needsSetup
      } else if ["dictation_owner_mismatch", "dictation_stream_not_started", "dictation_stream_closing"].contains(error.message) {
        self = .connectionLost
      } else {
        self = .refused(error.message)
      }
    default: self = .connectionLost
    }
  }
}

/// One dictation transcribed by the computer (`speech.dictation.*`): 16 kHz mono PCM16 goes over in numbered pieces,
/// and the words so far come back. Audio given before the computer is ready waits for it.
@MainActor
public final class HostDictation {
  public nonisolated static let sampleRate = 16_000
  nonisolated static let bytesPerSecond = sampleRate * 2
  /// The most one piece may hold, and how long the computer keeps a dictation it stopped hearing from.
  nonisolated static let chunkBytes = bytesPerSecond * 5
  nonisolated static let grace: Duration = .seconds(30)
  nonisolated static let maxPendingBytes = bytesPerSecond * 30

  public var onText: ((String) -> Void)?
  /// The computer takes no more audio; what it has can still be finished.
  public var onLimit: (() -> Void)?
  public var onFailure: ((DictationFailure) -> Void)?

  private let connection: OrcaConnection
  private let worktreeId: String?
  private let id = UUID().uuidString.lowercased()
  private var pending = Data()
  /// Audio from before the start (a replay), which never counts as falling behind.
  private var backlog = 0
  private var sequence = 0
  private var sentBytes = 0
  private var revision = -1.0
  private var resends = false
  private var limited = false
  private var closed = false
  private var isStarted = false
  private var starting: Task<Void, Error>?
  private var sending: Task<Void, Error>?
  /// The computer refuses a phone's next dictation until its last one has closed.
  private static var closing: Task<Void, Never>?

  public init(api: HostAPI, worktreeId: String?) {
    connection = api.connection
    self.worktreeId = worktreeId
  }

  /// `recorded` is audio already heard, sent first.
  public func start(recorded: Data = Data()) {
    guard starting == nil else { return }
    pending = recorded
    backlog = recorded.count
    let before = Self.closing
    starting = Task { [connection, id, worktreeId] in
      await before?.value
      var fields: [String: JSONValue] = ["dictationId": .string(id)]
      if let worktreeId { fields["worktreeId"] = .string(worktreeId) }
      do {
        let reply = try await connection.request("speech.dictation.start", .object(fields), timeout: Self.grace)
        self.resends = reply["dedupesResentChunks"]?.boolValue == true
      } catch {
        throw self.fail(error)
      }
      // Cancelled while it was starting: the computer has it open now.
      guard !self.closed else {
        self.release()
        throw CancellationError()
      }
      self.isStarted = true
      self.pump()
    }
  }

  public func append(_ audio: Data) {
    guard !closed, !limited, !audio.isEmpty else { return }
    pending.append(audio)
    if pending.count - backlog > Self.maxPendingBytes {
      _ = fail(DictationFailure.connectionSlow)
      return
    }
    pump()
  }

  /// The words, once everything heard is over there and transcribed.
  public func finish() async throws -> String {
    do {
      try await starting?.value
      while let sending { try await sending.value }
      guard !closed else { throw DictationFailure.connectionLost }
      let seconds = min(Double(sentBytes) / Double(Self.bytesPerSecond), 600)
      // As long as the computer gives a cloud upload of this much audio, and at least one local minute.
      let timeout = max(60, 30 + seconds * Double(Self.bytesPerSecond) / 125_000) + 15
      let reply = try await connection.request("speech.dictation.finish", ["dictationId": .string(id)], timeout: .seconds(timeout))
      closed = true
      return reply["text"]?.stringValue ?? ""
    } catch {
      throw fail(error)
    }
  }

  public func cancel() {
    guard !closed else { return }
    closed = true
    sending?.cancel()
    release()
  }

  private func release() {
    let before = Self.closing
    Self.closing = Task { [connection, id] in
      await before?.value
      _ = try? await connection.request("speech.dictation.cancel", ["dictationId": .string(id)], timeout: .seconds(5))
    }
  }

  private func fail(_ error: Error) -> DictationFailure {
    let failure = DictationFailure(error)
    guard !closed else { return failure }
    closed = true
    pending = Data()
    release()
    onFailure?(failure)
    return failure
  }

  /// Sends what is waiting, one piece at a time so they land in the order spoken.
  private func pump() {
    guard sending == nil, !closed, !limited, !pending.isEmpty, isStarted else { return }
    sending = Task {
      defer { self.sending = nil }
      while !self.pending.isEmpty, !self.closed, !self.limited {
        // Never half a sample.
        let count = min(self.pending.count, Self.chunkBytes) & ~1
        guard count > 0 else { return }
        let piece = Data(self.pending.prefix(count))
        self.pending = Data(self.pending.dropFirst(count))
        self.backlog = max(0, self.backlog - count)
        let fields: JSONValue = [
          "dictationId": .string(self.id), "audioBase64": .string(piece.base64EncodedString()),
          "sampleRate": .number(Double(Self.sampleRate)), "seq": .number(Double(self.sequence)),
        ]
        self.sequence += 1
        self.sentBytes += count
        do {
          let reply = try await self.acrossDrops(again: self.resends) { [connection = self.connection] in
            try await connection.request("speech.dictation.chunk", fields, timeout: Self.grace)
          }
          guard !self.closed else { return }
          self.note(reply)
        } catch {
          throw self.fail(error)
        }
      }
    }
  }

  private func note(_ reply: JSONValue) {
    let revision = reply["revision"]?.doubleValue ?? .infinity
    if let text = reply["text"]?.stringValue, revision >= self.revision {
      self.revision = revision.isFinite ? revision : self.revision
      onText?(text)
    }
    if reply["audioLimitReached"]?.boolValue == true, !limited {
      limited = true
      pending = Data()
      onLimit?()
    }
  }

  /// A request a drop left unanswered goes again only when the computer recognises a repeat.
  private func acrossDrops(again: Bool, _ send: @Sendable () async throws -> JSONValue) async throws -> JSONValue {
    let deadline = ContinuousClock.now + Self.grace
    while true {
      do { return try await send() } catch ConnectionError.interrupted where again && ContinuousClock.now < deadline && !closed {
        continue
      }
    }
  }
}
