import Foundation

/// A desktop's last answers, kept on disk so a page has something to show before the desktop speaks, or while it is
/// away (query/host-query-persistence.ts). Whoever reads one says it may be old.
public final class HostAnswers: Sendable {
  private let hostId: String
  private let caches = LockedValue<[String: FrameCache]>([:])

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

  func save(_ answer: JSONValue, as name: String) { cache(name).record(answer, isSnapshot: true) }
  func saved(_ name: String) -> JSONValue? { cache(name).load().last }

  /// Forgets everything of this desktop's, such as when it dropped this phone.
  func removeAll() {
    for cache in caches.withLock({ $0.values.map { $0 } }) { cache.remove() }
    FrameCache.removeAll(containing: hostId)
  }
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
