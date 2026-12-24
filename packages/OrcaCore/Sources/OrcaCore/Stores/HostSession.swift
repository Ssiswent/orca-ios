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
  /// The rows as last read, with this phone's unconfirmed changes on top.
  public private(set) var worktrees: [Worktree] = []
  /// A catalog read succeeded on the current connection. Disk and previous connection data don't qualify.
  public private(set) var hasLiveWorktrees = false
  public private(set) var repos: [Repo] = []
  public private(set) var projectGroups: [ProjectGroup] = []
  /// The desktop's Workspace options, as last read or as changed here.
  public private(set) var workspaceView = WorkspaceView()
  /// When a connection that had come up was lost; nil while connected or never connected.
  public private(set) var offlineSince: Date?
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
  /// The path in use and, while nothing is connected, the one being tried, as the diagnosis names them.
  public var logPath: ConnectionLogEntry.Path? { connectionState == .connected ? path.map(logName) : nil }
  public var pendingLogPath: ConnectionLogEntry.Path? { connectionState == .connected ? nil : health.pendingPath.map(logName) }
  private func logName(_ path: ConnectionPath) -> ConnectionLogEntry.Path {
    path == .relay ? .relay : HostEndpoint.isTailscale(host.endpoint) ? .tailscale : .lan
  }

  /// When the connection last came up, for the diagnostics report.
  public private(set) var lastConnectedAt: Date?

  @ObservationIgnored private var catalog = WorktreeCatalog()
  /// Changes shown before the desktop confirms them; each stays on top of every read until its write ends.
  @ObservationIgnored private var pendingEdits: [(id: UUID, worktreeId: String, change: (inout Worktree) -> Void)] = []
  @ObservationIgnored private var hiddenWorktrees: Set<String> = []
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
  /// How the connection reads to the user: a drop that heals within seconds never shows.
  public private(set) var verdict = ConnectionVerdict.dialing(.connecting)
  /// The device id this connection signed in with, once the desktop has taken this phone's own key.
  public private(set) var signedInDeviceId: String?
  /// The user hung up on this desktop, or it waits its turn; it stays down until they connect again or open it.
  public private(set) var isHeldByUser = false
  /// Down only because others were used more recently (`AutoConnect`).
  public private(set) var isWaiting = false
  /// The state or the count of failed dials changed.
  @ObservationIgnored public var onConnectionChange: (() -> Void)?

  /// The desktop's own Orca update, and its agent CLIs', as this phone follows them.
  @ObservationIgnored public private(set) lazy var orcaUpdate = HostOrcaUpdate(connection: api.connection)
  @ObservationIgnored public private(set) lazy var agentCLIUpdates = HostAgentCLIUpdates(connection: api.connection.base)

  /// A server its desktop manages over SSH is updated by that desktop; nil for anything else.
  @ObservationIgnored public private(set) lazy var managedUpdate = server.flatMap { server in
    server.isManaged ? ManagedServerUpdate(connection: api.connection.base, serverId: server.id) : nil
  }

  /// The servers this desktop passes the phone on to, as it last listed them; the list stands while it is away.
  public private(set) var servers: [RelayedServer] = []
  /// Set on the session of such a server, which lives on `computer`'s connection.
  public private(set) var server: RelayedServer?
  @ObservationIgnored public private(set) weak var computer: HostSession?
  /// Why a server's workspaces can't be listed.
  public private(set) var rowsFailure: RelayedRowsFailure?
  @ObservationIgnored private var serverSessions: [String: HostSession] = [:]
  @ObservationIgnored private var serversTask: Task<Void, Never>?
  @ObservationIgnored private var serversQueued = false
  /// The desktop on this very connection said it passes requests on.
  @ObservationIgnored private var relays = false

  @ObservationIgnored private var health = ConnectionHealth()
  @ObservationIgnored private var calm = CalmConnection()
  @ObservationIgnored private var calmTimer: Task<Void, Never>?
  @ObservationIgnored private var keeper: HostPathKeeper?
  @ObservationIgnored private var keyTask: Task<Void, Never>?
  @ObservationIgnored private let persist: Persist?
  @ObservationIgnored private let deviceLabel: String

  /// Edits this host's saved record; false when it could not be saved or the pairing is gone.
  public typealias Persist = @Sendable (@escaping @Sendable (inout PairedHost) -> Void) async -> Bool

  /// `persist` keeps what the connection learns: relay credentials, this phone's key, the desktop's address.
  /// Without it none of them changes. `deviceLabel` names the phone in the desktop's device list.
  public init(
    host: PairedHost, clientId: String, dialer: any WebSocketDialer = URLSessionWebSocketDialer(),
    logStore: PersistedConnectionLog? = .shared, deviceLabel: String = "iPhone", persist: Persist? = nil
  ) {
    self.host = host
    isSharedAgent = false
    self.logStore = logStore
    self.persist = persist
    self.deviceLabel = deviceLabel
    connectionLog = PersistedConnectionLog.merge(stored: logStore?.load(hostId: host.id.uuidString) ?? [], live: [])
    var configuration = host.connectionConfiguration
    configuration.clientCapabilities = ClientCapability.all
    if let persist {
      let memory = HostPathMemory(hostId: host.id)
      let endpoint = host.endpoint
      configuration.rememberedPath = { memory.path(endpoint: endpoint) }
      configuration.onPathConnected = { memory.record($0) }
      configuration.onRelayUpdate = { endpoint, credentials in
        Task {
          await persist {
            $0.relay = endpoint
            $0.relayCredentials = credentials
            $0.relayInstall = nil
          }
        }
      }
      configuration.onRelayInstall = { pending in await persist { $0.relayInstall = pending } }
      configuration.onDeviceKeyRevoked = { key in Task { await persist { $0.deviceKey = key } } }
    }
    let key = host.deviceKey
    api = HostAPI(
      connection: OrcaConnection(configuration: configuration, dialer: dialer),
      clientId: key?.state == .active ? key?.deviceId ?? clientId : clientId, answers: HostAnswers(hostId: host.id.uuidString))
    if let persist {
      keeper = HostPathKeeper(
        connection: api.connection.base, dialer: dialer, host: { [weak self] in self?.host ?? host }, save: { _ = await persist($0) })
    }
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
    persist = nil
    deviceLabel = ""
    var configuration = sharedAgent.connectionConfiguration
    configuration.clientCapabilities = ClientCapability.all
    configuration.onRelayUpdate = onRelayUpdate
    api = HostAPI(
      connection: OrcaConnection(configuration: configuration, dialer: dialer), clientId: clientId,
      answers: HostAnswers(hostId: sharedAgent.sessionId.uuidString))
    botGroupListingState = .unavailable
    restoreFromCache()
  }

  /// A server behind `computer`: the same calls over the same connection, with lists and caches of its own.
  private init(server: RelayedServer, through computer: HostSession) {
    var host = computer.host
    host.id = RelayedServer.sessionId(server.id, on: computer.host.id)
    host.personalName = server.label
    host.knownMachine = nil
    self.host = host
    self.server = server
    self.computer = computer
    logStore = nil
    isSharedAgent = false
    persist = nil
    deviceLabel = computer.deviceLabel
    api = computer.api.reaching(server: server.id, answers: HostAnswers(hostId: host.id.uuidString))
    botGroupsForeground = computer.botGroupsForeground
    restoreFromCache()
  }

  // MARK: Servers behind the desktop

  /// Made when first asked for. It reads nothing until `connect()`: asking a server that sleeps wakes it.
  public func session(forServer id: String) -> HostSession? {
    if let made = serverSessions[id] { return made }
    guard let server = servers.first(where: { $0.id == id }) else { return nil }
    let made = HostSession(server: server, through: self)
    serverSessions[id] = made
    return made
  }

  /// The desktop's list as it stands now; none reads as reachable when it can't say.
  public func readServers() async -> [RelayedServer] {
    (try? await api.relayedServers()) ?? servers.map {
      var away = $0
      away.health = .disconnected
      return away
    }
  }

  /// The session of a server by its own id, as links and saved places name it.
  public func serverSession(id: UUID) -> HostSession? {
    servers.first { RelayedServer.sessionId($0.id, on: host.id) == id }.flatMap { session(forServer: $0.id) }
  }

  public var openServerSessions: [HostSession] { Array(serverSessions.values) }

  /// Under which ids this desktop and its servers keep things on the phone.
  public var savedIds: [UUID] { [host.id] + servers.map { RelayedServer.sessionId($0.id, on: host.id) } }

  private func scheduleServers() {
    guard server == nil, relays, connectionState == .connected else { return }
    serversQueued = true
    guard serversTask == nil else { return }
    serversTask = Task { [weak self] in
      defer { self?.serversTask = nil }
      while let self, serversQueued, !Task.isCancelled {
        serversQueued = false
        let connectedAt = lastConnectedAt
        let listed = try? await api.relayedServers()
        guard let listed, connectionState == .connected, lastConnectedAt == connectedAt, !Task.isCancelled else { continue }
        guard listed != servers else { continue }
        servers = listed
        for session in serverSessions.values { session.settle() }
        saveToCache()
      }
    }
  }

  /// A server's state is its desktop's while that is away, else what the desktop says of the server.
  private func settle() {
    guard let server, let computer, !tasks.isEmpty else { return }
    let listed = computer.servers.first { $0.id == server.id }
    if let listed, listed != server {
      self.server = listed
      host.personalName = listed.label
    }
    let next: ConnectionState =
      computer.connectionState != .connected
      ? computer.connectionState : !computer.relays ? .connecting : listed?.connection ?? .disconnected
    let wasConnected = connectionState == .connected
    if connectionState != next { connectionState = next }
    if path != computer.path { path = computer.path }
    if next != .connected, wasConnected {
      offlineSince = Date()
      hasLiveWorktrees = false
      statusTask?.cancel()
    } else if next == .connected, !wasConnected {
      offlineSince = nil
      lastConnectedAt = Date()
      connected()
    }
    let shown: ConnectionVerdict =
      switch next {
      case _ where computer.connectionState != .connected: computer.verdict
      case .connected: .connected
      case .connecting: .dialing(lastConnectedAt == nil ? .connecting : .reconnecting)
      default: .disconnected
      }
    if verdict != shown { verdict = shown }
  }

  /// The desktop's events reach its servers' pages too: it republishes what it sees of them.
  private func pass(_ event: JSONValue) {
    let type = event["type"]?.stringValue
    if type == "relayHostsChanged" || type == "ready" { scheduleServers() }
    let changed = type == "relayHostRowsChanged" ? event["hostId"]?.stringValue : nil
    for (id, session) in serverSessions where !session.tasks.isEmpty {
      if id == changed { session.scheduleRefresh() }
      // Workspace options are the desktop's, whichever server's list they arrange.
      if type == "workspaceViewChanged" || type == "settingsChanged" { session.readWorkspaceView() }
      for observer in session.eventObservers.values { observer.yield(event) }
    }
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
      projectGroups = (repos["groups"]?.arrayValue ?? []).compactMap(ProjectGroup.init)
    }
    if let view = saved["view"] {
      savedView = view
      workspaceView = WorkspaceView(view)
    }
    if let bots = saved["bots"] {
      savedBots = bots
      self.bots = BotsListing(bots)
    }
    if let servers = saved["servers"]?.arrayValue { self.servers = servers.compactMap(RelayedServer.init) }
  }

  @ObservationIgnored private var savedRepos: JSONValue?
  /// The projects issues and pull requests can be read for, as last listed.
  public var taskRepos: [TaskRepo] {
    guard !repos.isEmpty else { return [] }
    return (savedRepos?["repos"]?.arrayValue ?? []).compactMap(TaskRepo.init).map { repo in
      var repo = repo
      repo.server = server?.id
      return repo
    }
  }
  /// Projects' linked pictures by icon id, nil for one the desktop couldn't read; asked for once each.
  @ObservationIgnored private var repoPictures: [String: String?] = [:]
  @ObservationIgnored private var savedBots: JSONValue?
  @ObservationIgnored private var savedView: JSONValue?
  @ObservationIgnored private var viewTask: Task<Void, Never>?
  /// Changes still being written. A read that started before one ended would undo it.
  private var viewWrites = 0
  /// A change to the list's options is on its way to the computer.
  public var isSavingView: Bool { viewWrites > 0 }
  @ObservationIgnored private var collapseSequence = 0

  private func saveToCache() {
    var saved: [String: JSONValue] = ["worktrees": .array(catalog.rawRows.filter { $0 != .null })]
    if let savedRepos { saved["repos"] = savedRepos }
    if let savedBots { saved["bots"] = savedBots }
    if !servers.isEmpty { saved["servers"] = .array(servers.map(\.json)) }
    if let savedView { saved["view"] = savedView }
    cache.record(.object(saved), isSnapshot: true)
  }

  /// The desktop reads a linked picture for the phone, sixteen at a time.
  private func readRepoPictures(_ raw: JSONValue) {
    let missing = RepoPictures.linked(raw).filter { repoPictures[$0] == nil }
    guard !missing.isEmpty else { return }
    for id in missing { repoPictures.updateValue(nil, forKey: id) }
    Task { [weak self] in
      for start in stride(from: 0, to: missing.count, by: 16) {
        guard let self else { return }
        guard let found = try? await self.api.repoPictures(Array(missing[start..<min(start + 16, missing.count)])) else {
          // Asked for again with the next read of the projects, once this one's connection is over.
          if self.connectionState != .connected { for id in missing[start...] { self.repoPictures.removeValue(forKey: id) } }
          return
        }
        self.repoPictures.merge(found) { _, new in new }
        guard !found.isEmpty, let saved = self.savedRepos else { continue }
        let filled = RepoPictures.fill(saved, from: self.repoPictures)
        self.savedRepos = filled
        self.repos = (filled["repos"]?.arrayValue ?? []).compactMap(Repo.init)
        self.saveToCache()
      }
    }
  }

  /// Nothing of a computer this phone can no longer reach stays on it.
  func discardCache() { cache.remove() }

  public func start() {
    guard tasks.isEmpty else {
      return
    }
    guard server == nil else {
      tasks.append(poll())
      settle()
      return
    }
    let connection = api.connection.base
    tasks.append(Task { [weak self] in
      for await health in await connection.healthUpdates() {
        guard let self else { return }
        self.health = health
        self.updateVerdict()
      }
    })
    tasks.append(Task { [weak self] in
      for await entry in await connection.logEvents() {
        guard let self else {
          return
        }
        var log = self.connectionLog
        log.fold(entry.redacted())
        self.connectionLog = PersistedConnectionLog.trimmed(log)
        self.logStore?.save(hostId: self.host.id.uuidString, entries: self.connectionLog)
      }
    })
    tasks.append(Task { [weak self] in
      if self?.isHeldByUser != true { await connection.start() }
      for await state in await connection.states() {
        guard let self else {
          return
        }
        let wasConnected = self.connectionState == .connected
        self.connectionState = state
        if state != .connected {
          self.relays = false
          if wasConnected { self.offlineSince = Date() }
          self.hasLiveWorktrees = false
          self.statusTask?.cancel()
        }
        if state == .authFailed { self.pairingRefused() }
        self.path = await connection.path
        if state == .connected, !wasConnected {
          self.lastConnectedAt = Date()
          self.offlineSince = nil
          self.signedInDeviceId = await connection.authenticatedDeviceId
          self.connected()
        } else if state != .connected, wasConnected {
          self.keeper?.disconnected()
        }
        self.updateVerdict()
      }
    })
    tasks.append(poll())
  }

  private func poll() -> Task<Void, Never> {
    Task { [weak self] in
      while (try? await Task.sleep(for: Self.pollInterval)) != nil {
        self?.scheduleRefresh()
        self?.scheduleBotReads()
        self?.scheduleGroupRefresh()
        self?.invalidateGroups()
        self?.scheduleServers()
      }
    }
  }

  public func stop() {
    for task in tasks {
      task.cancel()
    }
    tasks = []
    statusTask?.cancel()
    keyTask?.cancel()
    calmTimer?.cancel()
    keeper?.stop()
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
    for session in serverSessions.values { session.stop() }
    serversTask?.cancel()
    let connection = api.connection
    Task { await connection.close() }
  }

  /// Asks the desktop about itself again, for a screen waiting on what it can do.
  public func readStatus() async {
    if let status = try? await api.status() { self.status = status }
  }

  /// A manual Reconnect can recheck relay credentials. Foreground refreshes just wake backoff.
  public func nudge(retryRelay: Bool = false) {
    computer?.nudge(retryRelay: retryRelay)
    let connection = api.connection.base
    if retryRelay, isHeldByUser {
      connect()
      return
    }
    if server == nil { Task { await connection.nudge(retryRelay: retryRelay) } }
    scheduleRefresh()
    scheduleBotReads()
    scheduleGroupRefresh()
    invalidateGroups()
  }

  /// The phone woke or moved to another network.
  public func revive(_ reason: RevivalReason) {
    guard !isHeldByUser else { return }
    if reason == .appResume { calm.resumed() }
    if reason == .networkChange { keeper?.networkMoved() }
    let connection = api.connection.base
    Task { await connection.revive(reason) }
    if reason != .networkChange {
      scheduleRefresh()
      scheduleGroupRefresh()
      invalidateGroups()
    }
  }

  /// Whether the app is on screen; path changes are only looked for while it is.
  public func setForeground(_ foreground: Bool) {
    keeper?.setForeground(foreground && !isHeldByUser)
    botGroupsForeground = foreground
    for session in serverSessions.values { session.setForeground(foreground) }
  }

  /// The app is about to be suspended (or has come back): see `OrcaConnection.setParked`.
  public func setParked(_ parked: Bool) async {
    await api.connection.base.setParked(parked)
  }

  /// Hangs up until `connect()`; coming back to the app does not redial.
  public func disconnect() {
    if let computer { return computer.disconnect() }
    guard !isHeldByUser else { return }
    isHeldByUser = true
    keeper?.setForeground(false)
    let connection = api.connection.base
    Task { await connection.disconnect() }
    updateVerdict()
  }

  public func connect() {
    if let computer {
      computer.connect()
      start()
    }
    guard isHeldByUser else { return }
    isHeldByUser = false
    isWaiting = false
    keeper?.setForeground(botGroupsForeground)
    let connection = api.connection.base
    Task {
      await connection.connect()
      // One that waited its turn was never started.
      await connection.start()
    }
    updateVerdict()
  }

  /// Leaves the desktop undialed until its turn comes or a page of it opens. Only before `start()`.
  public func waitForTurn() {
    guard tasks.isEmpty else { return }
    isHeldByUser = true
    isWaiting = true
    updateVerdict()
  }

  /// How the desktop stands for `AutoConnect`; nil once the user hung up on it.
  public var turn: AutoConnect.Host? {
    guard !isHeldByUser || isWaiting else { return nil }
    let refused = connectionState == .authFailed || [.hostOffline, .signedOut, .credentialRefused].contains(health.relay)
    return AutoConnect.Host(
      id: host.id, lastUsed: max(host.lastConnectedAt ?? host.pairedAt, host.pairedAt), connected: connectionState == .connected,
      dialing: connectionState == .connecting || connectionState == .handshaking, refused: refused,
      attempts: health.reconnectAttempts,
      patience: host.relay != nil
        ? ReconnectSchedule.attemptLimit : lastConnectedAt == nil ? AutoConnect.coldPatience : AutoConnect.knownPatience)
  }

  private func updateVerdict() {
    defer {
      onConnectionChange?()
      for session in serverSessions.values { session.settle() }
    }
    let actual = isHeldByUser
      ? ConnectionVerdict.disconnected
      : .classify(state: connectionState, health: health, endpoint: host.endpoint, lastConnectedAt: lastConnectedAt)
    let up = connectionState == .connected
    // A drop that has a named cause, or that the user made, will not heal by itself in a moment.
    let healing = lastConnectedAt != nil && !isHeldByUser && connectionState != .authFailed && health.relay == .connecting
    let step = calm.step(connected: up, healing: healing, now: .now)
    // Coming back shows at once; only the drop waits.
    let next = up || step.visible ? actual : .connected
    if verdict != next { verdict = next }
    calmTimer?.cancel()
    calmTimer = step.recheckIn.map { delay in
      Task { [weak self] in
        guard (try? await Task.sleep(for: delay)) != nil else { return }
        self?.updateVerdict()
      }
    }
  }

  /// The desktop dropped this phone, so what it showed of the desktop goes too.
  private func pairingRefused() {
    markBotGroupsUnavailable()
    catalog = WorktreeCatalog()
    worktrees = []
    repos = []
    projectGroups = []
    bots = BotsListing()
    savedRepos = nil
    savedBots = nil
    chatStatuses = [:]
    for id in savedIds.dropFirst() { FrameCache.removeAll(containing: id.uuidString) }
    for session in serverSessions.values { session.pairingRefused() }
    servers = []
    cache.remove()
    api.answers?.removeAll()
  }

  /// The desktop keeps its chats from this phone, which was paired with another Orca app's link.
  public var hidesChats: Bool { server == nil && status?.agentSessionsHidden == true }

  /// Whether this app and the desktop can work together; compatible until the desktop has said otherwise.
  public var compatibility: ProtocolCompatibility {
    status?.compatibility ?? .compatible
  }

  public func setBotGroupsForeground(_ foreground: Bool) {
    botGroupsForeground = foreground
  }

  // MARK: Workspace options

  /// Reads the desktop's Workspace options again, on reconnect and when it says they changed.
  public func readWorkspaceView() {
    viewTask?.cancel()
    viewTask = Task { [weak self, api] in
      guard let ui = try? await api.workspaceViewReply(), let self, !Task.isCancelled, viewWrites == 0 else { return }
      let view = WorkspaceView(ui)
      if view != workspaceView { workspaceView = view }
      let kept = (ui.objectValue ?? [:]).filter { WorkspaceView.cachedFields.contains($0.key) }
      if savedView != .object(kept) {
        savedView = .object(kept)
        saveToCache()
      }
    }
  }

  /// Shows `view` at once and sends what changed. A refusal reads back what the desktop keeps, then throws.
  public func setWorkspaceView(_ view: WorkspaceView) async throws {
    let old = workspaceView
    guard view != old else { return }
    workspaceView = view
    try await writeView { [api] in try await api.setWorkspaceView(from: old, to: view) }
  }

  public func setCollapsed(_ collapsed: Bool, group key: String) async throws {
    var groups = workspaceView.collapsedGroups
    if collapsed { groups.insert(key) } else { groups.remove(key) }
    guard groups != workspaceView.collapsedGroups else { return }
    workspaceView.collapsedGroups = groups
    collapseSequence += 1
    let sequence = collapseSequence
    try await writeView { [api, groups] in
      try await api.setCollapsed(collapsed, group: key, sequence: sequence, all: groups)
    }
  }

  private func writeView(_ write: () async throws -> Void) async throws {
    viewWrites += 1
    defer {
      viewWrites -= 1
      readWorkspaceView()
    }
    try await write()
  }

  /// A project just added from here shows at once; the read after it confirms it.
  public func adopt(_ repo: Repo) {
    if !repos.contains(where: { $0.id == repo.id }) { repos.append(repo) }
    Task { await refresh() }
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

  private func publishWorktrees() {
    var rows = catalog.worktrees
    if !hiddenWorktrees.isEmpty { rows.removeAll { hiddenWorktrees.contains($0.id) } }
    for edit in pendingEdits {
      if let index = rows.firstIndex(where: { $0.id == edit.worktreeId }) { edit.change(&rows[index]) }
    }
    if worktrees != rows { worktrees = rows }
  }

  /// Shows `change` on the row at once, sends `write`, then reads the list again. A refusal puts the row back.
  public func edit(
    worktree id: String, _ change: @escaping (inout Worktree) -> Void, write: () async throws -> Void
  ) async throws {
    let edit = UUID()
    pendingEdits.append((edit, id, change))
    publishWorktrees()
    defer {
      pendingEdits.removeAll { $0.id == edit }
      publishWorktrees()
    }
    try await write()
    await refresh()
  }

  /// Takes a row being deleted off the list; showing it again undoes that.
  public func setHidden(_ hidden: Bool, worktree id: String) {
    if hidden { hiddenWorktrees.insert(id) } else { hiddenWorktrees.remove(id) }
    publishWorktrees()
  }

  /// Opening an unread workspace reads it. Nobody waits for the answer, and its agents' alerts stay.
  public func markArrived(_ worktree: Worktree) {
    guard worktree.unread, !worktree.isFolderWorkspace, connectionState != .authFailed else { return }
    let api = api
    Task {
      try? await edit(worktree: worktree.id) { $0.unread = false } write: {
        try await api.setUnread(false, worktree: worktree.selector)
      }
    }
  }

  /// The name this phone gave the desktop, else the one it reports.
  public var name: String {
    host.personalName ?? status?.machineName ?? host.knownMachine?.name ?? host.name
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
      await api.connection.base.updateRouting(endpoint: self.host.endpoint, mode: self.host.connectionMode)
    }
  }

  private func connected() {
    groupStatusPending = true
    if botGroups.isEmpty { botGroupListingState = .loading }
    let connectedAt = lastConnectedAt
    let api = api
    statusTask?.cancel()
    keeper?.connected(over: path)
    statusTask = Task { [weak self] in
      // Every feature gate hangs on this answer, so one lost reply must not close them until the next connection.
      var status = try? await api.status()
      var retry: Duration = .seconds(1)
      while status == nil, !Task.isCancelled {
        if self?.groupStatusPending == true { self?.statusUnanswered() }
        guard (try? await Task.sleep(for: retry)) != nil else { return }
        retry = min(retry * 2, .seconds(15))
        status = try? await api.status()
      }
      guard let self, !Task.isCancelled, connectionState == .connected, lastConnectedAt == connectedAt else { return }
      if let status {
        self.status = status
        remember(status)
        settleDeviceKey(status)
        if server == nil {
          relays = status.supports(HostCapability.desktopRelay)
          if !relays, !servers.isEmpty { servers = [] }
          for session in serverSessions.values { session.settle() }
          scheduleServers()
          // Only reads what the desktop already found: a check there would show on its screen.
          if !isSharedAgent, status.takesOrcaUpdateFromPhone { Task { await self.orcaUpdate.read() } }
        }
      }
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
    readWorkspaceView()

    // OrcaConnection replays open streams. Start a new one only if the host ended the old one.
    guard server == nil, eventsTask == nil else {
      return
    }
    eventsTask = Task { [weak self] in
      defer { self?.eventsTask = nil }
      while !Task.isCancelled {
        let events = await api.clientEvents()
        var opened = false
        do {
          for try await event in events.events {
            guard let self else { return }
            opened = true
            for observer in self.eventObservers.values { observer.yield(event) }
            self.pass(event)
            switch event["type"]?.stringValue {
            case "ready", "worktreesChanged", "reposChanged", "worktreeRowsChanged", "agentListChanged", "workspaceMetadataSet",
              "botsChanged", "pullRequestChanged", "sshStateChanged":
              self.scheduleRefresh()
            case "workspaceViewChanged", "settingsChanged":
              self.readWorkspaceView()
            case "agentCliUpdateFinished":
              if let agent = event["agent"]?.stringValue { self.agentCLIUpdates.finished(agent) }
            default:
              break
            }
            if let change = BotChangeScope(event: event) { self.botsChanged(change) }
            if let change = BotGroupChange(event: event) {
              self.scheduleGroupRefresh()
              self.invalidateGroups(change.groupIds)
            }
          }
        } catch let error as RPCError where error.isMethodUnavailable {
          // Polling keeps the lists and any open room fresh on hosts without this stream.
          return
        } catch ConnectionError.authenticationRejected, ConnectionError.closed {
          return
        } catch {}
        // The host ended it on a live socket: open another, without hammering one that keeps refusing.
        guard (try? await Task.sleep(for: opened ? .milliseconds(200) : .seconds(5))) != nil else { return }
      }
    }
  }

  /// Rooms can be read before the capability answer; they are refused one by one if the host has none.
  private func statusUnanswered() {
    groupStatusPending = false
    scheduleGroupRefresh()
    invalidateGroups()
  }

  /// Keeps what the desktop said of itself, so its row still names it while it is offline.
  private func remember(_ status: HostStatus) {
    guard let persist else { return }
    let machine = KnownMachine(status)
    let connectedAt = lastConnectedAt
    Task {
      _ = await persist {
        $0.knownMachine = machine
        $0.lastConnectedAt = connectedAt
      }
    }
  }

  /// Moves this pairing from the shared token to a key only this phone holds, or refreshes the phone's name on it.
  /// Mirrors `mobile-host-device-key-migration.ts`; the token stays saved for a desktop that is later downgraded.
  private func settleDeviceKey(_ status: HostStatus) {
    guard let persist, status.supports(HostCapability.deviceKey), keyTask == nil else { return }
    let connection = api.connection.base
    let label = deviceLabel
    let api = api
    keyTask = Task { [weak self] in
      defer { self?.keyTask = nil }
      guard let saved = self?.host else { return }
      if await connection.authenticatedDeviceId != nil {
        guard status.supports(HostCapability.deviceLabelRefresh), var key = saved.deviceKey, key.reportedLabel != label,
          (try? await connection.registerDeviceKey(key, label: label)) != nil
        else { return }
        key.reportedLabel = label
        let refreshed = key
        _ = await persist { $0.deviceKey = refreshed }
        return
      }
      // An active key on a token socket means the host refused it; it is not offered again.
      guard saved.deviceKey == nil || saved.deviceKey?.state == .pending else { return }
      var key = saved.deviceKey ?? DeviceKey()
      let pending = key
      guard await persist({ $0.deviceKey = pending }), !Task.isCancelled,
        let deviceId = try? await connection.registerDeviceKey(key, label: label)
      else { return }
      key.state = .active
      key.deviceId = deviceId
      key.reportedLabel = label
      let active = key
      guard await persist({ $0.deviceKey = active }) else { return }
      // The host lists the key as a device of its own, so the token's push registration would alert twice.
      if status.supports(HostCapability.remotePush) { try? await api.unregisterPush() }
      await connection.adoptDeviceKey(active)
      await connection.reconnectWhenIdle()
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

  /// Which conversation each chat holds. A member not seen before means history rows read earlier are out of date.
  public var chatAssociations: Set<String> { Set(chatStatuses.values.map(\.association)) }
  /// The model and effort a new chat with the agent starts with, for a host that takes them with the launch.
  public func newChatOptions(_ agent: String?) -> [String: String] {
    guard let agent, status?.supports(HostCapability.launchChatOptions) == true else { return [:] }
    return NewChatModel.options(agent: agent, host: host.id)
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
    var awaited = false
    defer { isLoading = awaited }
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
      if let computer {
        try await api.refreshRelayed(&catalog, deltas: computer.status?.supports(HostCapability.relayedRowDeltas) == true)
      } else {
        try await api.refresh(&catalog)
      }
      guard connectionState == .connected, lastConnectedAt == connectedAt, !Task.isCancelled else { return }
      self.catalog = catalog
      if rowsFailure != nil { rowsFailure = nil }
      if !hasLiveWorktrees { hasLiveWorktrees = true }
      publishWorktrees()
      // An old host without `repo.list` still has a usable workspace list.
      let repoReply = try? await repos
      let botResult: Result<(bots: BotsListing, raw: JSONValue), Error>
      do { botResult = .success(try await bots) } catch { botResult = .failure(error) }
      // The two optional replies can finish after a reconnect. Do not mix them into the new cache.
      guard connectionState == .connected, lastConnectedAt == connectedAt, !Task.isCancelled else {
        return
      }
      if let reply = repoReply {
        let raw = RepoPictures.fill(reply.raw, from: repoPictures)
        let repos = (repos: raw == reply.raw ? reply.repos : (raw["repos"]?.arrayValue ?? []).compactMap(Repo.init), raw: raw)
        readRepoPictures(raw)
        savedRepos = repos.raw
        if repos.repos != self.repos { self.repos = repos.repos }
        // A failed read of the groups alone keeps the ones on show.
        let groups = repos.raw["groups"]?.arrayValue?.compactMap(ProjectGroup.init)
        if let groups, groups != projectGroups { projectGroups = groups }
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
      if let failure = error as? RelayedRowsFailure {
        rowsFailure = failure
        awaited = failure == .notReadYet && worktrees.isEmpty
        if failure == .tooMany {
          self.catalog = WorktreeCatalog()
          publishWorktrees()
        }
      }
      loadError = awaited ? nil : Self.describe(error)
    }
  }

  public nonisolated static func describe(_ error: Error) -> String {
    // The app gives connection failures their words in its own language.
    if let text = (error as? any LocalizedError)?.errorDescription { return text }
    switch error {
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
