import Foundation

/// A desktop's last answers, kept on disk so a page has something to show before the desktop speaks, or while it is
/// away (query/host-query-persistence.ts). Whoever reads one says it may be old.
public final class HostAnswers: Sendable {
  private let hostId: String
  private let caches = LockedValue<[String: FrameCache]>([:])
  private let tapes = LockedValue<[String: ReplyTape]>([:])

  public init(hostId: String) { self.hostId = hostId }

  /// A record of this desktop's; it goes when the pairing does.
  public func cache(_ name: String) -> FrameCache {
    caches.withLock { caches in
      if let cache = caches[name] { return cache }
      let cache = FrameCache(name: "\(name)-\(hostId)")
      caches[name] = cache
      return cache
    }
  }

  func tape(_ name: String) -> ReplyTape {
    let cache = cache(name)
    return tapes.withLock { tapes in
      if let tape = tapes[name] { return tape }
      let tape = ReplyTape(cache)
      tapes[name] = tape
      return tape
    }
  }

  func save(_ answer: JSONValue, as name: String) { cache(name).record(answer, isSnapshot: true) }
  func saved(_ name: String) -> JSONValue? { cache(name).load().last }

  /// Forgets everything of this desktop's, such as when it dropped this phone.
  func removeAll() {
    tapes.withLock { $0 = [:] }
    for cache in caches.withLock({ $0.values.map { $0 } }) { cache.remove() }
    FrameCache.removeAll(containing: hostId)
  }
}

/// What a page's requests were last answered with, so the same requests can be answered from it before the desktop
/// speaks, or while it is away.
final class ReplyTape: Sendable {
  /// What says how to read, not what: a refresh and a plain read are the same question.
  private static let manners: Set<String> = [
    "noCache", "force", "userRefresh", "wakeWslDistro", "reuseLineStats", "admissionTier",
  ]
  private static let kept = 80

  private struct Entry {
    var key: String
    var reply: JSONValue
  }

  private let cache: FrameCache
  private let entries: LockedValue<[Entry]>

  init(_ cache: FrameCache) {
    self.cache = cache
    entries = LockedValue(
      (cache.load().last?.arrayValue ?? []).compactMap { entry in
        guard let key = entry["key"]?.stringValue, let reply = entry["reply"] else { return nil }
        return Entry(key: key, reply: reply)
      })
  }

  var isEmpty: Bool { entries.withLock(\.isEmpty) }
  var savedAt: Date? { cache.savedAt }

  private static func key(_ method: String, _ params: JSONValue?) -> String {
    let asked = (params?.objectValue ?? [:]).filter { !manners.contains($0.key) }
    return method + CanonicalJSON.string(.object(asked))
  }

  func reply(to method: String, _ params: JSONValue?) -> JSONValue? {
    let key = Self.key(method, params)
    return entries.withLock { $0.last { $0.key == key }?.reply }
  }

  func keep(_ reply: JSONValue, to method: String, _ params: JSONValue?) {
    let key = Self.key(method, params)
    entries.withLock { entries in
      if let old = entries.first(where: { $0.key == key }), old.reply == reply, cache.savedAt.map({ $0.timeIntervalSinceNow > -60 }) == true {
        return
      }
      entries.removeAll { $0.key == key }
      entries.append(Entry(key: key, reply: reply))
      if entries.count > Self.kept { entries.removeFirst(entries.count - Self.kept) }
      cache.record(.array(entries.map { ["key": .string($0.key), "reply": $0.reply] }), isSnapshot: true)
    }
  }
}

extension HostAPI {
  /// The same calls, with their answers kept on the phone as `page`.
  public func keeping(_ page: String) -> HostAPI {
    guard let tape = answers?.tape(page) else { return self }
    return HostAPI(link: connection.taped(on: tape), clientId: clientId, answers: answers)
  }

  /// The same calls, answered from what `page` kept; nil when it kept nothing.
  public func kept(_ page: String) -> HostAPI? {
    guard let tape = answers?.tape(page), !tape.isEmpty else { return nil }
    return HostAPI(link: connection.taped(on: tape, replays: true), clientId: clientId, answers: answers)
  }

  public func keptAt(_ page: String) -> Date? { answers?.tape(page).savedAt }
}

final class LockedValue<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value

  init(_ value: Value) { self.value = value }

  func withLock<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
    lock.lock()
    defer { lock.unlock() }
    return try body(&value)
  }
}
