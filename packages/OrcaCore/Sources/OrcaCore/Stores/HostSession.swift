import Foundation
import Observation

/// One paired desktop while the app is using it: its connection, status and workspace list.
/// Screens observe it; nothing here touches UIKit.
@MainActor
@Observable
public final class HostSession {
  public private(set) var host: PairedHost
  public let api: HostAPI

  public private(set) var connectionState: ConnectionState = .disconnected
  public private(set) var status: HostStatus?
  public private(set) var worktrees: [Worktree] = []
  /// A catalog read succeeded on the current connection. Disk and previous connection data don't qualify.
  public private(set) var hasLiveWorktrees = false
  public private(set) var repos: [Repo] = []
  /// Chats by session id, once `watchChatStatuses` has been called.
  public private(set) var chatStatuses: [String: ChatStatus] = [:]
  @ObservationIgnored private var statusFeedTask: Task<Void, Never>?
  /// The host's bots; empty on a host without them.
  public private(set) var bots = BotsListing()
  public private(set) var botsAvailability = BotsAvailability.loading
  /// What the bot rows read beside the bots themselves.
  public private(set) var botReads = BotRowReads()
  public private(set) var botGroups: [BotGroup] = []
  public private(set) var botGroupListingState: BotGroupListingState = .loading
  public private(set) var botGroupsForeground = true
  private var groupStatusPending = true
  /// True until the first workspace list arrives.
  public private(set) var isLoading = true
  public private(set) var loadError: String?
  /// The newest steps of dialing this desktop, oldest first, for Network diagnostics: kept across launches.
  public private(set) var connectionLog: [ConnectionLogEntry] = []
  @ObservationIgnored private let logStore: PersistedConnectionLog?
  /// When the connection last came up, for the diagnostics report.
  public private(set) var lastConnectedAt: Date?

  @ObservationIgnored private var catalog = WorktreeCatalog()
  @ObservationIgnored private var tasks: [Task<Void, Never>] = []
  @ObservationIgnored private var statusTask: Task<Void, Never>?
  @ObservationIgnored private var eventsTask: Task<Void, Never>?
  @ObservationIgnored private var eventObservers: [UUID: AsyncStream<JSONValue>.Continuation] = [:]
  @ObservationIgnored private var refreshTask: Task<Void, Never>?
  @ObservationIgnored private var refreshQueued = false
  @ObservationIgnored private var botReadsTask: Task<Void, Never>?
  @ObservationIgnored private var botReadsQueued = false
  @ObservationIgnored private var needsYouTimer: Task<Void, Never>?
  @ObservationIgnored private var groupRefreshTask: Task<Void, Never>?
  @ObservationIgnored private var groupRefreshQueued = false
  @ObservationIgnored private var groupObservers: [UUID: (String, AsyncStream<Void>.Continuation)] = [:]
  @ObservationIgnored private var recentRooms: [(room: BotGroupRoom, history: BotGroupHistory)] = []

  /// How often the list is read again even when no event asked for it.
  static let pollInterval: Duration = .seconds(20)

  public private(set) var path: ConnectionPath?
  /// Another person's computer, which answers for the one agent shared from it: its bots list and that agent's chats.
  public let isSharedAgent: Bool

  /// `onRelayUpdate` receives relay assignments and credentials to save with the host.
  public init(
    host: PairedHost, clientId: String, dialer: any WebSocketDialer = URLSessionWebSocketDialer(),
    logStore: PersistedConnectionLog? = .shared,
    onRelayUpdate: (@Sendable (RelayEndpoint, RelayCredentialBundle) -> Void)? = nil
  ) {
    self.host = host
    isSharedAgent = false
    self.logStore = logStore
    connectionLog = PersistedConnectionLog.merge(stored: logStore?.load(hostId: host.id.uuidString) ?? [], live: [])
    var configuration = host.connectionConfiguration
    configuration.clientCapabilities = ClientCapability.all
    configuration.onRelayUpdate = onRelayUpdate
    api = HostAPI(connection: OrcaConnection(configuration: configuration, dialer: dialer), clientId: clientId)
    restoreFromCache()
  }

  /// The computer of an agent shared with this account, signed in to with the key its owner's Orca gave this phone.
  public init(
    sharedAgent: SharedAgent, clientId: String, dialer: any WebSocketDialer = URLSessionWebSocketDialer(),
    onRelayUpdate: (@Sendable (RelayEndpoint, RelayCredentialBundle) -> Void)? = nil
  ) {
    host = PairedHost(sharedAgent: sharedAgent)
    isSharedAgent = true
    logStore = nil
    var configuration = sharedAgent.connectionConfiguration
    configuration.clientCapabilities = ClientCapability.all
    configuration.onRelayUpdate = onRelayUpdate
    api = HostAPI(connection: OrcaConnection(configuration: configuration, dialer: dialer), clientId: clientId)
    botGroupListingState = .unavailable
    restoreFromCache()
  }

  // MARK: Cache

  /// The lists as last read, kept on disk: a desktop's workspaces and bots show at once, before it answers.
  @ObservationIgnored private lazy var cache = FrameCache(name: "host-" + host.id.uuidString, maxBytes: 8 * 1024 * 1024)

  private func restoreFromCache() {
    guard let saved = cache.load().last else { return }
    if let rows = saved["worktrees"]?.arrayValue, let restored = WorktreeCatalog.restored(rows: rows) {
      catalog = restored
      worktrees = restored.worktrees
      // A list is on screen; the desktop's answer refreshes it rather than replacing a spinner.
      isLoading = false
    }
    // Kept as read, so a save before the desktop answers again doesn't drop them.
    if let repos = saved["repos"] {
      savedRepos = repos
      self.repos = (repos["repos"]?.arrayValue ?? []).compactMap(Repo.init)
    }
    if let bots = saved["bots"] {
      savedBots = bots
      self.bots = BotsListing(bots)
    }
  }

  @ObservationIgnored private var savedRepos: JSONValue?
  @ObservationIgnored private var savedBots: JSONValue?

  private func saveToCache() {
    var saved: [String: JSONValue] = ["worktrees": .array(catalog.rawRows.filter { $0 != .null })]
    if let savedRepos { saved["repos"] = savedRepos }
    if let savedBots { saved["bots"] = savedBots }
    cache.record(.object(saved), isSnapshot: true)
  }

  /// Nothing of a computer this phone can no longer reach stays on it.
  func discardCache() { cache.discard() }

  public func start() {
    guard tasks.isEmpty else {
      return
    }
    let connection = api.connection
    let api = api
    tasks.append(Task { [weak self] in
      for await entry in await connection.logEvents() {
        guard let self else {
          return
        }
        self.connectionLog = PersistedConnectionLog.trimmed(self.connectionLog + [entry.redacted()])
        self.logStore?.save(hostId: self.host.id.uuidString, entries: self.connectionLog)
      }
    })
    tasks.append(Task { [weak self] in
      await connection.start()
      for await state in await connection.states() {
        guard let self else {
          return
        }
        let wasConnected = self.connectionState == .connected
        self.connectionState = state
        if state != .connected {
          self.hasLiveWorktrees = false
          self.statusTask?.cancel()
        }
        if state == .authFailed { self.markBotGroupsUnavailable() }
        self.path = await connection.path
        if state == .connected, !wasConnected {
          self.lastConnectedAt = Date()
          self.connected()
        }
      }
    })
    tasks.append(Task { [weak self] in
      while (try? await Task.sleep(for: Self.pollInterval)) != nil {
        self?.scheduleRefresh()
        self?.scheduleBotReads()
        self?.scheduleGroupRefresh()
        self?.invalidateGroups()
      }
    })
  }

  public func stop() {
    for task in tasks {
      task.cancel()
    }
    tasks = []
    statusTask?.cancel()
    eventsTask?.cancel()
    refreshTask?.cancel()
    botReadsTask?.cancel()
    needsYouTimer?.cancel()
    groupRefreshTask?.cancel()
    markBotGroupsUnavailable()
    for (_, continuation) in groupObservers.values { continuation.finish() }
    groupObservers.removeAll()
    for continuation in eventObservers.values { continuation.finish() }
    eventObservers.removeAll()
    let connection = api.connection
    Task { await connection.close() }
  }

  /// A manual Reconnect can recheck relay credentials. Foreground refreshes just wake backoff.
  public func nudge(retryRelay: Bool = false) {
    let connection = api.connection
    Task { await connection.nudge(retryRelay: retryRelay) }
    scheduleRefresh()
    scheduleBotReads()
    scheduleGroupRefresh()
    invalidateGroups()
  }

  public func setBotGroupsForeground(_ foreground: Bool) {
    botGroupsForeground = foreground
  }

  /// Reads the workspace list now. Calls made while one read is running fold into a single follow-up.
  public func refresh() async {
    scheduleRefresh()
    await refreshTask?.value
  }

  public func worktree(id: String) -> Worktree? {
    worktrees.first { $0.id == id }
  }

  public func repo(id: String) -> Repo? {
    repos.first { $0.id == id }
  }

  /// The name this phone gave the desktop, else the one it reports.
  public var name: String {
    host.personalName ?? status?.machineName ?? host.name
  }

  /// Apply the address and mode together. Credential renewals and name edits leave the socket alone.
  public func update(_ host: PairedHost) {
    let routingChanged = host.endpoint != self.host.endpoint || host.connectionMode != self.host.connectionMode
    self.host = host
    guard routingChanged else {
      return
    }
    Task {
      // Read the latest values in case two saves completed before this task ran.
      await api.connection.updateRouting(endpoint: self.host.endpoint, mode: self.host.connectionMode)
    }
  }

  private func connected() {
    groupStatusPending = true
    if botGroups.isEmpty { botGroupListingState = .loading }
    let connectedAt = lastConnectedAt
    let api = api
    statusTask?.cancel()
    statusTask = Task { [weak self] in
      let status = try? await api.status()
      guard let self, !Task.isCancelled, connectionState == .connected, lastConnectedAt == connectedAt else { return }
      if let status { self.status = status }
      groupStatusPending = false
      if isSharedAgent { return }
      if let status, !status.supports(HostCapability.botGroups) {
        markBotGroupsUnavailable()
      } else {
        if botGroupListingState == .unavailable { botGroupListingState = .loading }
        scheduleGroupRefresh()
        invalidateGroups()
      }
    }
    scheduleRefresh()
    // The rest is the owner's.
    if isSharedAgent { return }
    scheduleBotReads()

    // OrcaConnection replays open streams. Start a new one only if the host ended the old one.
    guard eventsTask == nil else {
      return
    }
    eventsTask = Task { [weak self] in
      defer { self?.eventsTask = nil }
      let events = await api.clientEvents()
      do {
        for try await event in events.events {
          guard let self else { return }
          for observer in self.eventObservers.values { observer.yield(event) }
          switch event["type"]?.stringValue {
          case "ready", "worktreesChanged", "reposChanged", "worktreeRowsChanged", "agentListChanged", "workspaceMetadataSet",
            "botsChanged":
            self.scheduleRefresh()
          default:
            break
          }
          if let change = BotChangeScope(event: event) { self.botsChanged(change) }
          if let change = BotGroupChange(event: event) {
            self.scheduleGroupRefresh()
            self.invalidateGroups(change.groupIds)
          }
        }
      } catch {
        // Polling keeps the lists and any open room fresh on hosts without this stream.
      }
    }
  }

  /// Follows every chat's status on this host. The stream stays open once asked for: the phone can't end one of its
  /// own on the host, and the connection replays it after a drop.
  public func watchChatStatuses() {
    guard statusFeedTask == nil else { return }
    let api = api
    statusFeedTask = Task { [weak self] in
      while !Task.isCancelled {
        let feed = await api.connection.subscribe("agentSession.subscribeStatus", [:])
        do {
          for try await frame in feed.events {
            guard let self else { return }
            ChatStatus.fold(&self.chatStatuses, frame)
          }
        } catch let error as RPCError where ["method_not_found", "forbidden"].contains(error.code) {
          return
        } catch {}
        guard (try? await Task.sleep(for: .seconds(5))) != nil else { return }
      }
    }
  }

  // MARK: Bots

  public func bot(id: String) -> Bot? { bots.bots.first { $0.id == id } }

  /// Shows a saved bot everywhere at once, before the list is read again.
  public func apply(_ bot: Bot) {
    guard let index = bots.bots.firstIndex(where: { $0.id == bot.id }) else {
      bots.bots.append(bot)
      return
    }
    if bots.bots[index] != bot { bots.bots[index] = bot }
  }

  /// Drops a deleted bot at once.
  public func removeBot(id: String) {
    bots.bots.removeAll { $0.id == id }
    scheduleRefresh()
  }

  /// Chats stopped on a usage limit that still holds, soonest first.
  public func usageLimitStops(now: Double) -> [UsageLimitStop] {
    chatStatuses.values.compactMap(\.usageLimit)
      // A chat Orca goes on with keeps its stop a little past its time, while the send waits.
      .filter { $0.at + ($0.continues ? 10 * 60_000 : 0) > now }
      .sorted { ($0.at, $0.sessionId) < ($1.at, $1.sessionId) }
  }

  /// A bot's row as its desktop would draw it.
  public func rowFacts(of bot: Bot, now: Double = Date().timeIntervalSince1970 * 1000) -> BotRowFacts {
    BotRowFacts(
      bot: bot, listing: bots, reads: botReads, worktrees: worktrees, online: connectionState == .connected,
      stops: usageLimitStops(now: now), now: now)
  }

  /// Ends when the screen stops listening; a value each time something the page shows may have changed.
  public func botUpdates(botId: String?, kinds: Set<String> = BotChangeScope.all) -> AsyncStream<Void> {
    let events = hostEvents()
    return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let task = Task {
        for await event in events {
          // A replayed stream may have missed changes, so it counts as one.
          if event["type"]?.stringValue == "ready" || BotChangeScope(event: event)?.concerns(botId: botId, kinds) == true {
            continuation.yield()
          }
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  private func botsChanged(_ change: BotChangeScope) {
    if let counts = change.needsYou {
      bots.needsYou.merge(counts) { $1 }
      rearmNeedsYou(after: change.needsYouStaleIn)
    }
    if change.concerns(botId: nil, ["bot", "chats", "threads", "lookAround", "access"]) { scheduleBotReads() }
  }

  /// A snoozed item comes back, and an old one goes stale, without an event.
  private func rearmNeedsYou(after milliseconds: Double?) {
    needsYouTimer?.cancel()
    guard let milliseconds, milliseconds > 0 else { return }
    needsYouTimer = Task { [weak self] in
      guard (try? await Task.sleep(for: .milliseconds(milliseconds + 500))) != nil else { return }
      self?.scheduleRefresh()
    }
  }

  private func scheduleBotReads() {
    guard connectionState == .connected, !isSharedAgent else { return }
    botReadsQueued = true
    guard botReadsTask == nil else { return }
    let api = api
    botReadsTask = Task { [weak self] in
      defer { self?.botReadsTask = nil }
      while let self, botReadsQueued, !Task.isCancelled {
        botReadsQueued = false
        guard !bots.bots.isEmpty || isLoading else { return }
        let connectedAt = lastConnectedAt
        let reads = await api.botRowReads()
        guard connectionState == .connected, lastConnectedAt == connectedAt, !Task.isCancelled else { return }
        if reads != botReads { botReads = reads }
      }
    }
  }

  /// The desktop's events (`runtime.clientEvents`) as they arrive, for a screen that keeps itself current while open.
  public func hostEvents() -> AsyncStream<JSONValue> {
    let id = UUID()
    let (stream, continuation) = AsyncStream<JSONValue>.makeStream(bufferingPolicy: .bufferingNewest(64))
    eventObservers[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { @MainActor in self?.eventObservers.removeValue(forKey: id) }
    }
    return stream
  }

  /// A room is visible while it holds this stream. Coalesce wake-ups while it reads.
  public func botGroupUpdates(groupId: String) -> AsyncStream<Void> {
    let id = UUID()
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    groupObservers[id] = (groupId, continuation)
    continuation.onTermination = { [weak self] _ in
      Task { @MainActor in self?.groupObservers.removeValue(forKey: id) }
    }
    if canReadBotGroups { continuation.yield() }
    return stream
  }

  private func invalidateGroups(_ groupIds: Set<String>? = nil) {
    guard canReadBotGroups else { return }
    for (groupId, continuation) in groupObservers.values where groupIds?.contains(groupId) ?? true {
      continuation.yield()
    }
  }

  public var canReadBotGroups: Bool {
    botGroupsForeground && connectionState == .connected && !groupStatusPending && botGroupListingState != .unavailable
  }

  /// A partial listing cannot establish that a room has been removed.
  public func isBotGroupRoomAvailable(_ room: BotGroupRoom) -> Bool {
    if botGroupListingState == .unavailable || connectionState == .authFailed { return false }
    guard botGroupListingState == .ready(incomplete: false) else { return true }
    guard let group = botGroups.first(where: { $0.id == room.groupId }) else { return false }
    return room.threadId.map { id in group.threads?.contains { $0.id == id } == true } ?? true
  }

  /// Each paired host keeps a small in-memory window of recently opened rooms.
  public func cachedBotGroupHistory(_ room: BotGroupRoom) -> BotGroupHistory? {
    guard isBotGroupRoomAvailable(room), let index = recentRooms.firstIndex(where: { $0.room == room }) else { return nil }
    let entry = recentRooms.remove(at: index)
    recentRooms.append(entry)
    return entry.history
  }

  public func rememberBotGroupHistory(_ history: BotGroupHistory, room: BotGroupRoom) {
    guard isBotGroupRoomAvailable(room), history.group.id == room.groupId,
      history.messages.allSatisfy({ room.contains($0) }) else { return }
    forgetBotGroupHistory(room)
    if recentRooms.count >= 8 { recentRooms.removeFirst() }
    recentRooms.append((room, history))
  }

  public func forgetBotGroupHistory(_ room: BotGroupRoom) {
    recentRooms.removeAll { $0.room == room }
  }

  private func markBotGroupsUnavailable() {
    recentRooms.removeAll()
    botGroups = []
    botGroupListingState = .unavailable
  }

  private func scheduleGroupRefresh() {
    guard canReadBotGroups else { return }
    groupRefreshQueued = true
    guard groupRefreshTask == nil else { return }
    groupRefreshTask = Task { [weak self] in
      guard let self else { return }
      defer { groupRefreshTask = nil }
      while groupRefreshQueued, !Task.isCancelled, canReadBotGroups, let connectedAt = lastConnectedAt {
        groupRefreshQueued = false
        do {
          let listing = try await api.botGroups()
          guard !Task.isCancelled, connectionState == .connected, lastConnectedAt == connectedAt else { continue }
          if listing.groups != botGroups { botGroups = listing.groups }
          botGroupListingState = .ready(incomplete: listing.incomplete)
          if !listing.incomplete {
            recentRooms = recentRooms.filter { isBotGroupRoomAvailable($0.room) }
          }
        } catch let error as RPCError where ["method_not_found", "forbidden"].contains(error.code) {
          guard !Task.isCancelled, connectionState == .connected, lastConnectedAt == connectedAt else { continue }
          markBotGroupsUnavailable()
          break
        } catch {
          guard !Task.isCancelled, connectionState == .connected, lastConnectedAt == connectedAt else { continue }
          botGroupListingState = .failed
        }
      }
    }
  }

  private func scheduleRefresh() {
    guard connectionState == .connected else {
      return
    }
    if refreshTask != nil {
      refreshQueued = true
      return
    }
    refreshTask = Task { [weak self] in
      repeat {
        self?.refreshQueued = false
        await self?.load()
      } while self?.refreshQueued == true && !Task.isCancelled
      self?.refreshTask = nil
    }
  }

  private func load() async {
    // Also when a reply from a dropped connection is thrown away below.
    defer { isLoading = false }
    var catalog = catalog
    let connectedAt = lastConnectedAt
    if isSharedAgent {
      do {
        let reply = try await api.botsReply()
        guard connectionState == .connected, lastConnectedAt == connectedAt, !Task.isCancelled else { return }
        savedBots = reply.raw
        if reply.bots != bots { bots = reply.bots }
        botsAvailability = .ready
        saveToCache()
      } catch {
        botsAvailability = .failed
      }
      return
    }
    do {
      async let repos = api.reposReply()
      async let bots = api.botsReply()
      try await api.refresh(&catalog)
      guard connectionState == .connected, lastConnectedAt == connectedAt, !Task.isCancelled else { return }
      self.catalog = catalog
      if !hasLiveWorktrees { hasLiveWorktrees = true }
      if worktrees != catalog.worktrees {
        worktrees = catalog.worktrees
      }
      // An old host without `repo.list` still has a usable workspace list.
      let repoReply = try? await repos
      let botResult: Result<(bots: BotsListing, raw: JSONValue), Error>
      do { botResult = .success(try await bots) } catch { botResult = .failure(error) }
      // The two optional replies can finish after a reconnect. Do not mix them into the new cache.
      guard connectionState == .connected, lastConnectedAt == connectedAt, !Task.isCancelled else {
        return
      }
      if let repos = repoReply {
        savedRepos = repos.raw
        if repos.repos != self.repos { self.repos = repos.repos }
      }
      switch botResult {
      case .success(let reply):
        savedBots = reply.raw
        let first = self.bots.bots.isEmpty
        if reply.bots != self.bots { self.bots = reply.bots }
        rearmNeedsYou(after: reply.bots.needsYouStaleIn)
        botsAvailability = reply.bots.enabled ? .ready : .off
        if first { scheduleBotReads() }
      case .failure(let error as RPCError) where ["method_not_found", "forbidden"].contains(error.code):
        // A host from before bots on phones.
        botsAvailability = .unsupported
      case .failure:
        botsAvailability = .failed
      }
      loadError = nil
      saveToCache()
    } catch {
      guard connectionState == .connected, lastConnectedAt == connectedAt, !Task.isCancelled else { return }
      hasLiveWorktrees = false
      loadError = Self.describe(error)
    }
  }

  nonisolated static func describe(_ error: Error) -> String {
    switch error {
    case let error as RPCError:
      return error.message.isEmpty ? error.code : error.message
    case ConnectionError.timedOut:
      return "The desktop did not answer in time."
    case ConnectionError.authenticationRejected:
      return "This phone is no longer paired with the desktop."
    case is ConnectionError:
      return "The connection to the desktop was interrupted."
    default:
      return error.localizedDescription
    }
  }
}
