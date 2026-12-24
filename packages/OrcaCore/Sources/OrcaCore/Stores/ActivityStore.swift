import Foundation

/// Bots' items and access requests for Activity, and the items cleared from it.
@MainActor @Observable
public final class ActivityStore {
  private struct Reads {
    var items: [BotItem]
    /// The host's count when they were read; a moved count makes them old.
    var count: Int
  }

  private var reads: [String: Reads] = [:]
  private var access: [UUID: [ActivityAccessRequest]] = [:]
  private var marks: [String: ActivityItemMarks] = [:]
  /// Oldest first; this phone keeps its own, since an older host refuses them.
  private var clears: [(key: String, event: Int)]
  public private(set) var isLoading = false
  public private(set) var itemsFailed = false
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private var refreshes = 0
  private static let storageKey = "activityItemClears"

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    clears = (defaults.array(forKey: Self.storageKey) as? [[String: Any]] ?? []).compactMap { entry in
      guard let key = entry["key"] as? String, let event = entry["event"] as? Int else { return nil }
      return (key, event)
    }
  }

  private static func key(_ hostId: UUID, _ botId: String) -> String { "\(hostId.uuidString)/\(botId)" }

  /// Reads every connected host's waiting items and people again.
  public func refresh(_ sessions: [HostSession]) async {
    refreshes += 1
    isLoading = true
    defer {
      refreshes -= 1
      if refreshes == 0 { isLoading = false }
    }
    let reads = sessions.filter { $0.connectionState == .connected && !$0.bots.bots.isEmpty }
      .map { session in Task { await read(session) } }
    var results: [Bool] = []
    for read in reads { results.append(await read.value) }
    itemsFailed = results.contains(false)
  }

  private func read(_ session: HostSession) async -> Bool {
    let api = session.api
    let hostId = session.host.id
    if let marks = try? await api.activityItemMarks() {
      for (botId, mark) in marks { self.marks[Self.key(hostId, botId)] = mark }
    }
    // A host from before access requests simply has none.
    access[hostId] = (try? await api.activityAccessRequests()) ?? []
    var complete = true
    for bot in session.bots.bots {
      let key = Self.key(hostId, bot.id)
      let count = session.bots.needsYou[bot.id] ?? 0
      guard count > 0 else {
        reads[key] = nil
        continue
      }
      do { reads[key] = Reads(items: try await api.botItemsNeedingYou(botId: bot.id), count: count) } catch { complete = false }
    }
    return complete
  }

  /// A host's bots with what still waits on each; none while it is offline.
  public func bots(of session: HostSession) -> [ActivityBot] {
    guard session.connectionState == .connected else { return [] }
    let hostId = session.host.id
    return session.bots.bots.compactMap { bot in
      let key = Self.key(hostId, bot.id)
      let items = (session.bots.needsYou[bot.id] ?? 0) > 0
        ? (reads[key]?.items ?? []).filter { !isCleared($0, key: key) } : []
      let asking = (access[hostId] ?? []).filter { $0.botId == bot.id }
      guard !items.isEmpty || !asking.isEmpty else { return nil }
      return ActivityBot(
        hostId: hostId, hostName: session.name, computer: session.computer.map { .init(id: $0.host.id, name: $0.name) }, bot: bot, items: items, access: asking)
    }
  }

  /// How many bot asks wait: the host's own count until its items are read.
  public func waiting(on session: HostSession, now: Double) -> Int {
    guard session.connectionState == .connected else { return 0 }
    let people = (access[session.host.id] ?? []).count { $0.expiresAt > now }
    return session.bots.bots.reduce(people) { sum, bot in
      let count = session.bots.needsYou[bot.id] ?? 0
      let key = Self.key(session.host.id, bot.id)
      guard let read = reads[key], read.count == count else { return sum + count }
      return sum + (count == 0 ? 0 : read.items.count { !$0.isSnoozed(now: now) && !isCleared($0, key: key) })
    }
  }

  private func isCleared(_ item: BotItem, key: String) -> Bool {
    let local = clears.last { $0.key == "\(key)/\(item.uid)" }?.event
    return (marks[key] ?? ActivityItemMarks()).clears(item, local: local)
  }

  /// Hides an item until someone else moves it. False when its host didn't confirm it for other devices.
  public func clear(_ item: BotItem, of bot: Bot, in session: HostSession?, hostId: UUID) async -> Bool {
    let key = "\(Self.key(hostId, bot.id))/\(item.uid)"
    let event = ActivityItemMarks.event(item.othersLastEventId)
    let known = clears.last { $0.key == key }?.event ?? 0
    clears.removeAll { $0.key == key }
    clears.append((key, max(known, event)))
    clears = clears.suffix(500)
    defaults.set(clears.map { ["key": $0.key, "event": $0.event] as [String: Any] }, forKey: Self.storageKey)
    guard let session, session.connectionState == .connected, event > 0 else { return false }
    return await session.api.clearBotItem(botId: bot.id, uid: item.uid, event: event)
  }

  /// Takes an answered request off the list at once.
  public func removeAccess(_ requestId: String, hostId: UUID) {
    access[hostId]?.removeAll { $0.id == requestId }
  }
}
