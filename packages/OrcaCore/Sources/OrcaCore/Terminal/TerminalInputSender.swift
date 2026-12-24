import Foundation

/// Puts typed input on the wire in order. A host that orders input itself gets several sends at once, so a
/// keystroke never waits a round trip for the one before it; any other host gets one at a time.
/// Mirrors `mobile-terminal-input-sender.ts` in stablyai/orca.
@MainActor
final class TerminalInputSender {
  static let mergeLimit = 256 * 1024
  static let window = 8
  static let maxWaiting = 128
  static let maxBytes = 17 * 1024 * 1024

  private final class Paste {
    var landed = false
    let bracketed: Bool
    init(bracketed: Bool) { self.bracketed = bracketed }
  }

  private struct Batch {
    var text: String
    var bytes: Int
    let merges: Bool
    let paste: Paste?
    var completions: [(Bool) -> Void]
  }

  private enum Owner {
    case none
    case opening
    /// `sessionId` is nil on a host that takes input one send at a time.
    case open(sessionId: String?)
  }

  private let api: HostAPI
  private let handle: String
  private let ordered: Bool
  private var owner = Owner.none
  /// Bumped to disown everything in flight.
  private var epoch = 0
  private var sequence = 0
  private var inFlight = 0
  private var waiting: [Batch] = []
  private var waitingBytes = 0

  init(api: HostAPI, handle: String, ordered: Bool) {
    self.api = api
    self.handle = handle
    self.ordered = ordered
  }

  /// `typed` text joins what is already waiting; a control sequence stays a send of its own.
  func send(_ text: String, typed: Bool, completion: ((Bool) -> Void)? = nil) {
    let bytes = text.utf8.count
    if typed, let last = waiting.last, last.merges, last.bytes + bytes <= Self.mergeLimit {
      waiting[waiting.count - 1].text += text
      waiting[waiting.count - 1].bytes += bytes
      if let completion { waiting[waiting.count - 1].completions.append(completion) }
      waitingBytes += bytes
      return
    }
    guard waiting.count < Self.maxWaiting, waitingBytes + bytes <= Self.maxBytes else {
      completion?(false)
      return
    }
    waiting.append(Batch(text: text, bytes: bytes, merges: typed, paste: nil, completions: completion.map { [$0] } ?? []))
    waitingBytes += bytes
    pump()
  }

  /// Every chunk, with nothing typed in between. `completion` hears of the paste as a whole.
  func paste(_ chunks: [String], bracketed: Bool, completion: @escaping (Bool) -> Void) {
    let bytes = chunks.reduce(0) { $0 + $1.utf8.count }
    guard !chunks.isEmpty, waitingBytes + bytes <= Self.maxBytes else {
      completion(false)
      return
    }
    let paste = Paste(bracketed: bracketed)
    var settled = false
    for (index, chunk) in chunks.enumerated() {
      let last = index == chunks.count - 1
      waiting.append(
        Batch(
          text: chunk, bytes: chunk.utf8.count, merges: false, paste: paste,
          completions: [{ accepted in
            if !settled, !accepted || last {
              settled = true
              completion(accepted)
            }
          }]))
    }
    waitingBytes += bytes
    pump()
  }

  /// The connection or the screen went away: nothing still waiting may land later.
  func reset() {
    fail(inFlight: [])
  }

  private func pump() {
    switch owner {
    case .none:
      guard !waiting.isEmpty else { return }
      guard ordered else {
        owner = .open(sessionId: nil)
        pump()
        return
      }
      owner = .opening
      let epoch = epoch
      Task {
        let result: Result<String?, Error>
        do {
          result = .success(try await api.openTerminalInputSession(handle: handle))
        } catch {
          result = .failure(error)
        }
        guard epoch == self.epoch else { return }
        switch result {
        case .success(let sessionId):
          sequence = 0
          owner = .open(sessionId: sessionId)
          pump()
        case .failure:
          fail(inFlight: [])
        }
      }
    case .opening:
      break
    case .open(let sessionId):
      while !waiting.isEmpty, inFlight < (sessionId == nil ? 1 : Self.window) {
        let batch = waiting.removeFirst()
        waitingBytes -= batch.bytes
        inFlight += 1
        sequence += 1
        deliver(batch, sequence: sessionId.map { ($0, sequence) })
      }
    }
  }

  private var delivering: [Int: Batch] = [:]
  private var nextDelivery = 0

  private func deliver(_ batch: Batch, sequence: (sessionId: String, seq: Int)?) {
    let epoch = epoch
    nextDelivery += 1
    let id = nextDelivery
    delivering[id] = batch
    Task {
      let accepted = (try? await api.sendTerminalInput(batch.text, handle: handle, sequence: sequence)) ?? false
      guard epoch == self.epoch, delivering.removeValue(forKey: id) != nil else { return }
      if accepted {
        inFlight -= 1
        batch.paste?.landed = true
        batch.completions.forEach { $0(true) }
        pump()
      } else {
        fail(inFlight: [batch])
      }
    }
  }

  /// A refused send breaks the sequence, so everything after it is refused with it and a new owner starts.
  private func fail(inFlight refused: [Batch]) {
    let lost = refused + delivering.sorted { $0.key < $1.key }.map(\.value) + waiting
    epoch += 1
    owner = .none
    inFlight = 0
    delivering = [:]
    waiting = []
    waitingBytes = 0
    let open = !refused.isEmpty && lost.contains { $0.paste?.landed == true && $0.paste?.bracketed == true }
    for batch in lost {
      batch.completions.forEach { $0(false) }
    }
    if open {
      // The program is still inside the paste; without its end every later key would be taken as pasted.
      send("\u{1b}[201~", typed: false)
    }
  }
}

/// Keeps a fast scroll from flooding the PTY: a budget per second, and what waits too long is dropped, since a
/// scroll that arrives late only fights the finger.
struct TerminalGestureLimiter {
  static let capacity = 64.0
  static let refillPerSecond = 120.0
  static let maxPending = 32
  static let maxAge = 0.25

  private var tokens = Self.capacity
  private var refilledAt: Double?
  private var pending: [(text: String, at: Double)] = []

  var isEmpty: Bool { pending.isEmpty }

  mutating func add(_ sequences: [String], now: Double) {
    pending += sequences.map { ($0, now) }
    if pending.count > Self.maxPending {
      pending.removeFirst(pending.count - Self.maxPending)
    }
  }

  /// What may go out now, joined into one send.
  mutating func take(now: Double) -> String? {
    if let refilledAt {
      tokens = min(Self.capacity, tokens + (now - refilledAt) * Self.refillPerSecond)
    }
    refilledAt = now
    pending.removeAll { now - $0.at > Self.maxAge }
    let count = min(Int(tokens), pending.count)
    guard count > 0 else { return nil }
    tokens -= Double(count)
    let text = pending.prefix(count).map(\.text).joined()
    pending.removeFirst(count)
    return text
  }

  mutating func clear() {
    pending = []
  }

  /// The wheel reports or arrow keys a scroll is made of, or nil when the text is anything else.
  static func scrollSequences(_ text: String, arrowsScroll: Bool) -> [String]? {
    var rest = Substring(text)
    var found: [String] = []
    while !rest.isEmpty {
      if let match = rest.prefixMatch(of: /\x1b\[<6[45];[0-9]+;[0-9]+M/) {
        found.append(String(match.output))
        rest = rest[match.range.upperBound...]
      } else if arrowsScroll, let match = rest.prefixMatch(of: /\x1b[\[O][AB]/) {
        found.append(String(match.output))
        rest = rest[match.range.upperBound...]
      } else {
        return nil
      }
    }
    return found.isEmpty ? nil : found
  }
}
