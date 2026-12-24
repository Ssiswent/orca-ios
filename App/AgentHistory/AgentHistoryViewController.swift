import OrcaCore
import UIKit

/// Agent Session History (agent-history/MobileAgentSessionHistoryPanel.tsx): past agent conversations the
/// desktop found on disk, scoped to this workspace, its project or everything, grouped by folder, with search,
/// sort and an agent filter. A session opens its details: the recent messages, Resume and Hand off. Opened to
/// hand off, a tap picks the session instead.
final class AgentHistoryViewController: UITableViewController, UISearchResultsUpdating {
  enum Mode { case browse, pickHandoff }

  let actions: AgentHistoryActions
  private let mode: Mode

  enum Scope: Int { case workspace, project, all }
  enum Sort { case updated, created }

  private struct Read {
    var listing: AgentHistoryListing
    var date: Date
    /// Which conversations the host's chats held when the read began.
    var associations: Set<String>
  }

  /// A list older than this is read again when the page or the app comes back.
  private static let staleAfter: TimeInterval = 30

  private let session: HostSession
  private let worktreeId: String?
  private var scope: Scope
  private var sort: Sort = .updated
  /// Nil: every agent.
  private var agents: Set<String>?
  private var query = ""
  /// What each scope last listed: going back to one shows it at once.
  private var reads: [Scope: Read] = [:]
  private var loadError: String?
  private var loading = false
  private var loadTask: Task<Void, Never>?
  /// The rows may be out of date: the page came back, the app did, or the scope changed.
  private var wantsFresh = true
  private var setups: [AgentHistoryProjectSetup]?
  private var names: [String: AgentHistorySession.ChatName] = [:]
  private var paths: [String] = []
  private var foregroundObserver: (any NSObjectProtocol)?
  private var sections: [(title: String, sessions: [AgentHistorySession])] = []
  private let scopeControl = UISegmentedControl()
  /// Chats a desktop restart cut off. Closing the notice lasts until the page is opened again.
  private var restart: RestartOffer?
  private var restartRead = false
  private var restartRunning = false
  private var restartFailed = false
  private var restartClosed = false
  /// Scan notices closed since the app started, by host.
  private static var closedNotices: Set<String> = []
  private var showsSkipped = false
  private let noticeView = AgentHistoryNoticeView()
  private let headerStack = UIStackView()
  private var menuItem: UIBarButtonItem!

  init(session: HostSession, worktreeId: String?, mode: Mode = .browse) {
    self.session = session
    self.worktreeId = worktreeId
    self.mode = mode
    actions = AgentHistoryActions(session: session, worktreeId: worktreeId)
    scope = worktreeId == nil ? .all : .workspace
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var worktree: Worktree? { worktreeId.flatMap { session.worktree(id: $0) } }

  private var listing: AgentHistoryListing? { reads[scope]?.listing }

  private var unsupported: Bool {
    listing == nil && session.status.map { !$0.supports(HostAPI.agentHistoryCapability) } == true
  }

  /// Folders the scope covers.
  private var scopePaths: [String] {
    guard let worktree else { return [] }
    switch scope {
    case .workspace: return AgentHistoryScope.workspacePaths(worktree, worktrees: session.worktrees)
    case .project:
      return AgentHistoryScope.projectPaths(
        worktree, worktrees: session.worktrees, repos: session.repos, setups: setups ?? [])
    case .all: return []
    }
  }

  isolated deinit {
    loadTask?.cancel()
    foregroundObserver.map(NotificationCenter.default.removeObserver)
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title =
      mode == .pickHandoff
      ? String(localized: "agentHistory.handoff.title", defaultValue: "Hand off to agent")
      : String(localized: "agentHistory.panel.title", defaultValue: "Agent Session History")
    navigationItem.largeTitleDisplayMode = .never
    tableView.backgroundColor = Palette.bgBase
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    tableView.refreshControl = UIRefreshControl(
      frame: .zero, primaryAction: UIAction { [weak self] _ in self?.load(force: true) })
    tableView.refreshControl?.accessibilityLabel = String(
      localized: "agentHistory.panel.refreshSessions", defaultValue: "Refresh agent sessions")

    let search = UISearchController(searchResultsController: nil)
    search.searchResultsUpdater = self
    search.obscuresBackgroundDuringPresentation = false
    search.searchBar.placeholder = String(
      localized: "agentHistory.panel.placeholder", defaultValue: "Search sessions, repo:, path:")
    search.searchBar.autocapitalizationType = .none
    navigationItem.searchController = search
    navigationItem.hidesSearchBarWhenScrolling = false

    menuItem = UIBarButtonItem(image: Lucide.slidersHorizontal.image(size: 20), style: .plain, target: nil, action: nil)
    menuItem.accessibilityLabel = String(localized: "agentHistory.filterSheet.title", defaultValue: "Filter & sort")
    navigationItem.rightBarButtonItem = menuItem

    if worktreeId != nil {
      for (index, title) in [
        String(localized: "agentHistory.panel.workspace", defaultValue: "Workspace"),
        String(localized: "agentHistory.panel.project", defaultValue: "Project"),
        String(localized: "agentHistory.panel.all", defaultValue: "All"),
      ].enumerated() {
        scopeControl.insertSegment(withTitle: title, at: index, animated: false)
      }
      scopeControl.selectedSegmentIndex = scope.rawValue
      scopeControl.addAction(
        UIAction { [weak self] _ in
          guard let self else { return }
          self.pick(Scope(rawValue: self.scopeControl.selectedSegmentIndex) ?? .all)
        }, for: .valueChanged)
      headerStack.addArrangedSubview(scopeControl)
    }
    headerStack.axis = .vertical
    headerStack.spacing = Spacing.sm
    headerStack.isLayoutMarginsRelativeArrangement = true
    headerStack.directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: Spacing.sm, leading: Spacing.lg + 4, bottom: Spacing.sm, trailing: Spacing.lg + 4)
    headerStack.addArrangedSubview(noticeView)
    showNotice()
    rebuildMenu()
    session.watchChatStatuses()
    foregroundObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.wantsFresh = true
        self?.loadIfNeeded()
      }
    }
    showState()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    actions.onBusy = { [weak self] in self?.tableView.reloadData() }
    wantsFresh = true
    loadIfNeeded()
  }

  override func updateProperties() {
    super.updateProperties()
    navigationItem.subtitle = worktree?.displayName ?? session.name
    let names = AgentHistorySession.chatNames(in: session.worktrees)
    let paths = scopePaths
    if names != self.names || paths != self.paths {
      self.names = names
      self.paths = paths
      rebuild()
    }
    if session.connectionState != .connected { loadError = nil }
    loadIfNeeded()
    readRestartOffer()
    showState()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    sizeHeader()
  }

  private func sizeHeader() {
    let shown = headerStack.arrangedSubviews.contains { !$0.isHidden }
    let height =
      shown
      ? headerStack.systemLayoutSizeFitting(
        CGSize(width: tableView.bounds.width, height: 0), withHorizontalFittingPriority: .required,
        verticalFittingPriority: .fittingSizeLevel
      ).height : 0
    guard tableView.tableHeaderView == nil || abs(headerStack.frame.height - height) > 0.5 else { return }
    headerStack.frame.size.height = height
    tableView.tableHeaderView = headerStack
  }

  // MARK: Interrupted chats

  private func readRestartOffer() {
    guard mode == .browse, session.connectionState == .connected else {
      // A Resume all cut off with the connection may still have run, so the offer is read again after it.
      restartRead = false
      return
    }
    guard !restartRead, !restartRunning, session.status?.supports(HostCapability.restartResume) == true else { return }
    restartRead = true
    Task { [weak self, api = session.api] in
      guard let offer = await api.restartOffer(), let self else { return }
      self.restart = offer
      self.restartFailed = false
      self.showNotice()
    }
  }

  private func resumeInterrupted() {
    guard !restartRunning, session.connectionState == .connected else { return }
    restartRunning = true
    restartFailed = false
    showNotice()
    Task { [weak self, api = session.api] in
      let result = try? await api.resumeInterruptedChats()
      guard let self else { return }
      self.restartRunning = false
      self.restartFailed = result == nil
      if let result {
        self.restart = result
        self.load(force: true)
      }
      self.showNotice()
    }
  }

  // MARK: Notices

  private func close(_ key: String) {
    Self.closedNotices.insert("\(session.host.id):\(key)")
    showNotice()
  }

  private func isClosed(_ key: String) -> Bool { Self.closedNotices.contains("\(session.host.id):\(key)") }

  /// The one notice that matters most: why the list is empty, then interrupted chats, then what the scan missed.
  private func showNotice() {
    noticeView.isHidden = false
    let blocking = listing?.blockingIssue.flatMap { isClosed($0.noticeKey) ? nil : $0 }
    let notices = (listing?.notices ?? []).filter { !isClosed($0.noticeKey) }
    let skipped = listing?.skipped ?? []
    if let blocking {
      noticeView.show([issueLine(blocking)])
    } else if let line = interruptedLine {
      noticeView.show([line])
    } else if !notices.isEmpty {
      noticeView.show(notices.map(issueLine))
    } else if let key = listing?.skippedKey, !skipped.isEmpty, !isClosed(key) {
      let toggle =
        showsSkipped
        ? String(localized: "agentHistory.panel.hideDetails", defaultValue: "Hide details")
        : String(localized: "agentHistory.panel.showDetails", defaultValue: "Show details")
      noticeView.show(
        [
          .init(
            message: String(localized: "agentHistory.panel.skipped", defaultValue: "\(skipped.count) transcripts skipped"),
            leading: .warning,
            action: (
              toggle,
              { [weak self] in
                self?.showsSkipped.toggle()
                self?.showNotice()
              }
            ), close: { [weak self] in self?.close(key) })
        ], details: showsSkipped ? skipped : [])
    } else {
      noticeView.isHidden = true
    }
    view.setNeedsLayout()
  }

  private func issueLine(_ issue: AgentHistoryIssue) -> AgentHistoryNoticeView.Line {
    .init(message: issue.message, isError: issue.kind == .host, close: { [weak self] in self?.close(issue.noticeKey) })
  }

  private var interruptedLine: AgentHistoryNoticeView.Line? {
    let count = restart?.count ?? 0
    let failed = restart?.failedCount ?? 0
    guard !restartClosed, restartFailed || count > 0 || failed > 0 else { return nil }
    let message =
      if restartFailed {
        String(localized: "agentHistory.interrupted.failed", defaultValue: "Couldn't resume the interrupted chats.")
      } else if count > 0 {
        String(localized: "agentHistory.interrupted.count", defaultValue: "\(count) chats were interrupted")
      } else {
        String(localized: "agentHistory.interrupted.failedCount", defaultValue: "\(failed) chats couldn't resume")
      }
    var line = AgentHistoryNoticeView.Line(
      message: message, leading: restartRunning ? .spinner : .none,
      close: { [weak self] in
        self?.restartClosed = true
        self?.showNotice()
      })
    if !restartRunning, restartFailed || count > 0 {
      line.action = (
        restartFailed
          ? String(localized: "common.retry", defaultValue: "Retry")
          : String(localized: "agentHistory.interrupted.resumeAll", defaultValue: "Resume all"),
        { [weak self] in self?.resumeInterrupted() }
      )
    }
    return line
  }

  func updateSearchResults(for searchController: UISearchController) {
    query = searchController.searchBar.text ?? ""
    rebuild()
  }

  private func pick(_ scope: Scope) {
    self.scope = scope
    scopeControl.selectedSegmentIndex = scope.rawValue
    loadError = nil
    wantsFresh = true
    paths = scopePaths
    loadTask?.cancel()
    loading = false
    tableView.refreshControl?.endRefreshing()
    rebuildMenu()
    rebuild()
    loadIfNeeded()
  }

  /// The host can be asked. A scoped scan waits for the workspaces that say which folders it covers.
  private var canLoad: Bool {
    session.connectionState == .connected && session.status?.supports(HostAPI.agentHistoryCapability) == true
      && (worktreeId == nil || session.hasLiveWorktrees || session.loadError != nil)
  }

  /// Reads the list the first time, when it may have aged, and when a chat took or let go of a conversation.
  private func loadIfNeeded() {
    let associations = session.chatAssociations
    guard canLoad, !loading, loadError == nil else { return }
    let isDue =
      reads[scope].map {
        (wantsFresh && Date().timeIntervalSince($0.date) > Self.staleAfter) || !associations.isSubset(of: $0.associations)
      } ?? true
    wantsFresh = false
    if isDue { load() }
  }

  private func load(force: Bool = false) {
    guard canLoad else {
      tableView.refreshControl?.endRefreshing()
      showState()
      return
    }
    loadTask?.cancel()
    loading = true
    loadError = nil
    showState()
    let scope = scope
    let associations = session.chatAssociations
    loadTask = Task { [weak self, api = session.api] in
      if scope == .project, force || self?.setups == nil {
        let setups = await api.agentHistoryProjectSetups()
        self?.setups = setups
      }
      guard !Task.isCancelled, let paths = self?.scopePaths else { return }
      let result: Result<AgentHistoryListing, any Error>
      do {
        result = .success(try await api.agentHistory(scopePaths: paths, scopeOnly: scope != .all, force: force))
      } catch {
        result = .failure(error)
      }
      guard !Task.isCancelled, let self else { return }
      self.loading = false
      self.tableView.refreshControl?.endRefreshing()
      switch result {
      case .success(let listing): self.reads[scope] = Read(listing: listing, date: Date(), associations: associations)
      case .failure(let error):
        // The rows on screen stay; asking again waits for the next visit or a pull.
        if self.reads[scope] == nil {
          self.loadError = TasksViewController.message(error)
        } else {
          self.reads[scope]?.associations = associations
          self.reads[scope]?.date = Date()
        }
      }
      self.paths = self.scopePaths
      self.rebuildMenu()
      self.rebuild()
      self.loadIfNeeded()
    }
  }

  // MARK: Filtering

  /// The folder heading: the last two parts of the session's folder.
  static func folderLabel(_ path: String?) -> String {
    guard let path, !path.isEmpty else { return String(localized: "common.unknown", defaultValue: "Unknown") }
    let parts = AgentHistorySession.normalizedPath(path).split(separator: "/")
    return parts.count >= 2 ? parts.suffix(2).joined(separator: "/") : parts.first.map(String.init) ?? path
  }

  /// `repo:` matches the folder name, `path:` the folder; other words match the title, messages, branch or agent.
  private func matches(_ item: AgentHistorySession, tokens: [String]) -> Bool {
    tokens.allSatisfy { token in
      if token.hasPrefix("repo:") {
        let value = String(token.dropFirst(5))
        return value.isEmpty || Self.folderLabel(item.cwd).lowercased().contains(value)
      }
      if token.hasPrefix("path:") {
        let value = String(token.dropFirst(5))
        return value.isEmpty || (item.cwd ?? "").lowercased().contains(value)
      }
      let fields = [item.title, item.branch ?? "", item.agentLabel, item.cwd ?? ""] + item.previewMessages.map(\.text)
      return fields.contains { $0.lowercased().contains(token) }
    }
  }

  private func rebuild() {
    let paths = paths
    let tokens = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    let shown = (listing?.sessions ?? []).map { $0.named(names) }.filter {
      !$0.isEmpty && !$0.isSubagent && (agents?.contains($0.agent) ?? true) && AgentHistoryScope.contains($0, paths: paths)
        && matches($0, tokens: tokens)
    }.sorted {
      let a = sort == .updated ? $0.updatedDate : $0.createdDate
      let b = sort == .updated ? $1.updatedDate : $1.createdDate
      return (a ?? .distantPast) > (b ?? .distantPast)
    }
    var order: [String] = []
    var groups: [String: [AgentHistorySession]] = [:]
    for item in shown {
      let key = item.cwd.map(AgentHistorySession.normalizedPath) ?? ""
      if groups[key] == nil { order.append(key) }
      groups[key, default: []].append(item)
    }
    sections = order.map { (Self.folderLabel($0.isEmpty ? nil : $0), groups[$0] ?? []) }
    tableView.reloadData()
    showNotice()
    showState()
  }

  private func showState() {
    var config: UIContentUnavailableConfiguration?
    if unsupported {
      config = .empty()
      config?.image = Lucide.history.image(size: 34, strokeWidth: 1.6)
      config?.text = String(
        format: String(localized: "host.updateNotice.title", defaultValue: "Update Orca on %1$@"), session.name)
      config?.secondaryText = String(
        localized: "agentHistory.panel.needsNewerOrca", defaultValue: "Agent history needs a newer version.")
    } else if session.connectionState != .connected && listing == nil {
      config = .empty()
      config?.image = Lucide.wifiOff.image(size: 34, strokeWidth: 1.6)
      config?.text = String(localized: "agentHistory.useAgentHistoryState.waitingForHost", defaultValue: "Waiting for host…")
      var reconnect = UIButton.Configuration.glass()
      reconnect.title = String(localized: "common.offline.reconnect", defaultValue: "Reconnect")
      config?.button = reconnect
      config?.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.session.nudge(retryRelay: true) }
    } else if listing == nil, loadError == nil {
      config = .loading()
      config?.text = String(localized: "agentHistory.panel.loading", defaultValue: "Loading agent sessions…")
    } else if let loadError, listing == nil {
      config = .empty()
      config?.image = Lucide.circleAlert.image(size: 34, strokeWidth: 1.6)
      config?.text = String(localized: "agentHistory.useAgentHistoryState.loadFailed", defaultValue: "Unable to load agent sessions")
      config?.secondaryText = loadError
      var retry = UIButton.Configuration.glass()
      retry.title = String(localized: "common.retry", defaultValue: "Retry")
      config?.button = retry
      config?.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.load() }
    } else if listing != nil, sections.isEmpty {
      config = .empty()
      config?.image = Lucide.history.image(size: 34, strokeWidth: 1.6)
      config?.text = String(localized: "agentHistory.panel.noSessions", defaultValue: "No agent sessions")
      config?.secondaryText =
        !query.trimmingCharacters(in: .whitespaces).isEmpty
        ? String(localized: "agentHistory.panel.noSearchResults", defaultValue: "No sessions match your search.")
        : scope != .all
          ? String(localized: "agentHistory.panel.emptyScope", defaultValue: "No past agent sessions in this scope.") : nil
      if agents != nil {
        var all = UIButton.Configuration.glass()
        all.title = String(localized: "agentHistory.panel.showAllAgents", defaultValue: "Show all agents")
        config?.button = all
        config?.buttonProperties.primaryAction = UIAction { [weak self] _ in
          self?.agents = nil
          self?.rebuildMenu()
          self?.rebuild()
        }
      }
    }
    config?.imageProperties.tintColor = Palette.textMuted
    contentUnavailableConfiguration = config
  }

  private func rebuildMenu() {
    let sortMenu = UIMenu(
      title: String(localized: "agentHistory.filterSheet.sortBy", defaultValue: "Sort by"), options: .displayInline,
      children: [
        (Sort.updated, String(localized: "agentHistory.viewControls.lastUpdated", defaultValue: "Last updated")),
        (Sort.created, String(localized: "agentHistory.viewControls.created", defaultValue: "Created")),
      ].map { value, title in
        UIAction(title: title, state: sort == value ? .on : .off) { [weak self] _ in
          self?.sort = value
          self?.rebuildMenu()
          self?.rebuild()
        }
      })
    // While a scope loads, the agents of the last one stay to pick from.
    let known = listing ?? reads.values.max { $0.date < $1.date }?.listing
    let present = Array(Set((known?.sessions ?? []).map(\.agent)).union(agents ?? [])).sorted {
      (AgentHistorySession.agentLabels[$0] ?? $0) < (AgentHistorySession.agentLabels[$1] ?? $1)
    }
    var agentActions: [UIMenuElement] = [
      UIAction(
        title: String(localized: "agentHistory.viewControls.allAgents", defaultValue: "All agents"),
        state: agents == nil ? .on : .off
      ) { [weak self] _ in
        self?.agents = nil
        self?.rebuildMenu()
        self?.rebuild()
      }
    ]
    agentActions += present.map { agent in
      let action = UIAction(
        title: AgentHistorySession.agentLabels[agent] ?? agent,
        image: AgentMark.icon(for: agent)?.image(size: 18) ?? Lucide.squareTerminal.image(size: 18),
        state: agents?.contains(agent) == true ? .on : .off
      ) { [weak self] _ in
        guard let self else { return }
        var picked = self.agents ?? []
        if picked.contains(agent) { picked.remove(agent) } else { picked.insert(agent) }
        self.agents = picked.isEmpty || picked.count == present.count ? nil : picked
        self.rebuildMenu()
        self.rebuild()
      }
      return action
    }
    let agentMenu = UIMenu(
      title: String(localized: "agentHistory.viewControls.agents", defaultValue: "Agents"),
      subtitle: agents.map { $0.compactMap { AgentHistorySession.agentLabels[$0] ?? $0 }.sorted().joined(separator: ", ") }
        ?? String(localized: "agentHistory.viewControls.allAgents", defaultValue: "All agents"),
      image: Lucide.bot.image(size: 18), children: agentActions)
    let changed =
      (worktreeId != nil && scope != .workspace ? 1 : 0) + (agents == nil ? 0 : 1) + (sort == .updated ? 0 : 1)
    let reset = UIAction(
      title: String(localized: "agentHistory.filterSheet.reset", defaultValue: "Reset"), image: Lucide.rotateCcw.image(size: 18),
      attributes: changed == 0 ? .disabled : []
    ) { [weak self] _ in
      guard let self else { return }
      self.agents = nil
      self.sort = .updated
      self.pick(self.worktreeId == nil ? .all : .workspace)
    }
    let refresh = UIAction(
      title: String(localized: "agentHistory.panel.refreshSessions", defaultValue: "Refresh agent sessions"),
      image: Lucide.refreshCw.image(size: 18), attributes: canLoad ? [] : .disabled
    ) { [weak self] _ in self?.load(force: true) }
    menuItem.menu = UIMenu(children: [
      sortMenu, UIMenu(options: .displayInline, children: [agentMenu]),
      UIMenu(options: .displayInline, children: [refresh, reset]),
    ])
    menuItem.badge = changed > 0 ? .count(changed) : nil
    menuItem.accessibilityLabel =
      changed > 0
      ? String(localized: "agentHistory.filterSheet.activeLabel", defaultValue: "Filter & sort, \(changed) active")
      : String(localized: "agentHistory.filterSheet.title", defaultValue: "Filter & sort")
  }

  // MARK: Table

  override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    sections[section].sessions.count
  }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    sections[section].title
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let item = sections[indexPath.section].sessions[indexPath.row]
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    cell.backgroundColor = Palette.bgPanel
    cell.accessoryType = mode == .browse ? .disclosureIndicator : .none
    cell.accessoryView = nil
    if actions.busyId == item.id {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      cell.accessoryView = spinner
    }
    cell.accessibilityHint =
      mode == .pickHandoff ? String(localized: "agentHistory.handoff.title", defaultValue: "Hand off to agent") : nil
    cell.contentConfiguration = Self.rowContent(item, currentPath: worktree?.path, showsCurrent: scope != .workspace)
    return cell
  }

  /// A session's row: agent mark, title, then agent · messages · age and the newest message.
  static func rowContent(_ item: AgentHistorySession, currentPath: String?, showsCurrent: Bool)
    -> UIListContentConfiguration
  {
    var content = UIListContentConfiguration.subtitleCell()
    content.text =
      item.forked
      ? String(
        format: String(localized: "chat.fork.markedName", defaultValue: "%1$@ %2$@"),
        String(localized: "chat.fork.mark", defaultValue: "Fork ·"), item.displayTitle) : item.displayTitle
    content.textProperties.font = .systemFont(ofSize: 16, weight: .medium)
    content.textProperties.numberOfLines = 2
    var meta = [item.agentLabel]
    if let count = item.knownMessageCount, count > 0 {
      meta.append(
        String(localized: "agentHistory.sessionHistoryList.messages", defaultValue: "\(count) messages"))
    }
    if let date = item.updatedDate, let age = RelativeTime.short(date.timeIntervalSince1970 * 1000) { meta.append(age) }
    if showsCurrent, let currentPath, AgentHistoryScope.contains(item, paths: [currentPath]) {
      meta.insert(
        String(localized: "agentHistory.sessionHistoryList.thisWorkspace", defaultValue: "This workspace"), at: 0)
    }
    var secondary = meta.joined(separator: " · ")
    if let turn = item.latestTurn {
      let line = turn.text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
      secondary += "\n" + String(line.prefix(200))
    }
    content.secondaryText = secondary
    content.secondaryTextProperties.color = Palette.textSecondary
    content.secondaryTextProperties.font = .systemFont(ofSize: 13)
    content.secondaryTextProperties.numberOfLines = 3
    content.textToSecondaryTextVerticalPadding = Spacing.xxs
    if let mark = AgentMark.icon(for: item.agent) {
      content.image = mark.image(size: 18)
      content.imageProperties.tintColor = Palette.textPrimary
    } else {
      content.image = Lucide.squareTerminal.image(size: 18)
      content.imageProperties.tintColor = Palette.textSecondary
    }
    content.imageProperties.reservedLayoutSize = CGSize(width: 22, height: 22)
    return content
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    Haptics.select()
    tableView.deselectRow(at: indexPath, animated: true)
    let item = sections[indexPath.section].sessions[indexPath.row]
    if mode == .pickHandoff { return actions.handOff(item, from: self) }
    navigationController?.pushViewController(AgentHistoryDetailViewController(item: item, actions: actions), animated: true)
  }

  override func tableView(
    _ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard mode == .browse else { return nil }
    let item = sections[indexPath.section].sessions[indexPath.row]
    var elements: [UIMenuElement] = []
    if AgentHistoryActions.canResume(item) {
      elements.append(
        UIAction(
          title: item.continuesFromTranscript
            ? String(localized: "agentHistory.sessionHistoryList.continueInCli", defaultValue: "Continue in CLI")
            : String(localized: "agentHistory.actions.resume", defaultValue: "Resume"), image: Lucide.play.image(size: 18)
        ) { [weak self] _ in self.map { $0.actions.resume(item, from: $0) } })
    }
    if actions.canHandOff {
      elements.append(
        UIAction(
          title: String(localized: "agentHistory.handoff.title", defaultValue: "Hand off to agent"),
          image: Lucide.bot.image(size: 18)
        ) { [weak self] _ in self.map { $0.actions.handOff(item, from: $0) } })
    }
    if !item.resumeCommand.isEmpty {
      elements.append(
        UIAction(
          title: String(localized: "chat.toolSheet.copyCommand", defaultValue: "Copy command"),
          subtitle: item.resumeCommand, image: Lucide.copy.image(size: 18)
        ) { _ in UIPasteboard.general.string = item.resumeCommand })
    }
    guard !elements.isEmpty else { return nil }
    return UIContextMenuConfiguration(actionProvider: { _ in UIMenu(children: elements) })
  }
}

/// One past session: where and when it ran, its recent messages, and the ways to pick it up again.
final class AgentHistoryDetailViewController: UITableViewController {
  private enum Row {
    case header
    case detail(String, String)
    case message(AgentHistorySession.Message)
    case resume
    case handOff
    case copyCommand
  }

  private let item: AgentHistorySession
  private let actions: AgentHistoryActions
  private var sections: [(title: String?, footer: String?, rows: [Row])] = []

  init(item: AgentHistorySession, actions: AgentHistoryActions) {
    self.item = item
    self.actions = actions
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = item.agentLabel
    navigationItem.largeTitleDisplayMode = .never
    tableView.backgroundColor = Palette.bgBase
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")

    var details: [Row] = [
      .detail(String(localized: "session.agentChildRow.agent", defaultValue: "Agent"), item.agentLabel)
    ]
    if let cwd = item.cwd { details.append(.detail(String(localized: "components.worktreeListRow.folder", defaultValue: "Folder"), cwd)) }
    if let branch = item.branch, !branch.isEmpty {
      details.append(.detail(String(localized: "session.diffReviewScreenModel.branch", defaultValue: "Branch"), branch))
    }
    if let model = item.model, !model.isEmpty {
      details.append(.detail(String(localized: "chat.sessionOptionCopy.model", defaultValue: "Model"), model))
    }
    if let updated = item.updatedDate {
      details.append(
        .detail(
          String(localized: "tasks.options.updated", defaultValue: "Updated"),
          updated.formatted(date: .abbreviated, time: .shortened)))
    }
    if item.createdAt != nil, let created = item.createdDate {
      details.append(
        .detail(
          String(localized: "agentHistory.viewControls.created", defaultValue: "Created"),
          created.formatted(date: .abbreviated, time: .shortened)))
    }
    var rows: [Row] = []
    if AgentHistoryActions.canResume(item) { rows.append(.resume) }
    if actions.canHandOff { rows.append(.handOff) }
    if !item.resumeCommand.isEmpty { rows.append(.copyCommand) }
    let messages = item.previewMessages.filter {
      ($0.role == "user" || $0.role == "assistant") && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    sections = [(nil, nil, [.header])]
    if !rows.isEmpty {
      sections.append(
        (nil, item.sessionId.isEmpty
          ? String(localized: "agentHistory.panel.missingResumeId", defaultValue: "This session is missing a resume id.")
          : nil, rows))
    }
    sections.append((String(localized: "common.details", defaultValue: "Details"), nil, details))
    if !messages.isEmpty {
      sections.append(
        (
          String(localized: "orcaios.agentHistory.recentMessages", defaultValue: "Recent messages"), nil,
          messages.suffix(12).map(Row.message)
        ))
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    // The list hears of it again once this page is gone (its own viewWillAppear).
    actions.onBusy = { [weak self] in self?.tableView.reloadData() }
    tableView.reloadData()
  }

  override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    sections[section].rows.count
  }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    sections[section].title
  }

  override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
    sections[section].footer
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    cell.backgroundColor = Palette.bgPanel
    cell.selectionStyle = .none
    switch sections[indexPath.section].rows[indexPath.row] {
    case .header:
      var content = AgentHistoryViewController.rowContent(item, currentPath: nil, showsCurrent: false)
      content.textProperties.font = .systemFont(ofSize: Typography.titleSize, weight: .semibold)
      content.textProperties.numberOfLines = 0
      content.secondaryText = content.secondaryText?.components(separatedBy: "\n").first
      cell.contentConfiguration = content
    case .detail(let title, let value):
      var content = UIListContentConfiguration.valueCell()
      content.text = title
      content.secondaryText = value
      content.secondaryTextProperties.numberOfLines = 3
      content.prefersSideBySideTextAndSecondaryText = value.count < 40
      cell.contentConfiguration = content
    case .message(let message):
      var content = UIListContentConfiguration.subtitleCell()
      content.text =
        message.role == "user"
        ? String(localized: "agentHistory.sessionHistoryList.you", defaultValue: "You") : item.agentLabel
      content.textProperties.font = .systemFont(ofSize: 13, weight: .semibold)
      content.textProperties.color = Palette.textSecondary
      content.secondaryText = String(message.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))
      content.secondaryTextProperties.font = .systemFont(ofSize: 15)
      content.secondaryTextProperties.color = Palette.textPrimary
      content.secondaryTextProperties.numberOfLines = 0
      content.textToSecondaryTextVerticalPadding = Spacing.xs
      cell.contentConfiguration = content
    case .resume, .handOff:
      var content = UIListContentConfiguration.cell()
      if case .resume = sections[indexPath.section].rows[indexPath.row] {
        content.text =
          item.continuesFromTranscript
          ? String(localized: "agentHistory.sessionHistoryList.continueInCli", defaultValue: "Continue in CLI")
          : String(localized: "agentHistory.sessionHistoryList.resumeSession", defaultValue: "Resume agent session")
        content.image = Lucide.play.image(size: 18)
      } else {
        content.text = String(localized: "agentHistory.handoff.title", defaultValue: "Hand off to agent")
        content.image = Lucide.bot.image(size: 18)
      }
      content.textProperties.color = actions.busyId == nil ? Palette.accentBlue : Palette.textMuted
      content.imageProperties.tintColor = Palette.accentBlue
      cell.contentConfiguration = content
      cell.selectionStyle = .default
    case .copyCommand:
      var content = UIListContentConfiguration.subtitleCell()
      content.text = String(localized: "chat.toolSheet.copyCommand", defaultValue: "Copy command")
      content.textProperties.color = Palette.accentBlue
      content.secondaryText = item.resumeCommand
      content.secondaryTextProperties.font = Typography.mono(12)
      content.secondaryTextProperties.color = Palette.textSecondary
      content.secondaryTextProperties.numberOfLines = 3
      content.image = Lucide.squareTerminal.image(size: 18)
      content.imageProperties.tintColor = Palette.accentBlue
      cell.contentConfiguration = content
      cell.selectionStyle = .default
    }
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
  Haptics.select()
    tableView.deselectRow(at: indexPath, animated: true)
    switch sections[indexPath.section].rows[indexPath.row] {
    case .resume: actions.resume(item, from: self)
    case .handOff: actions.handOff(item, from: self)
    case .copyCommand:
      UIPasteboard.general.string = item.resumeCommand
      UINotificationFeedbackGenerator().notificationOccurred(.success)
      guard let cell = tableView.cellForRow(at: indexPath),
        var content = cell.contentConfiguration as? UIListContentConfiguration
      else { return }
      content.text = String(localized: "common.copied", defaultValue: "Copied")
      cell.contentConfiguration = content
    default: break
    }
  }

  override func tableView(
    _ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint
  ) -> UIContextMenuConfiguration? {
    let text: String
    switch sections[indexPath.section].rows[indexPath.row] {
    case .detail(_, let value): text = value
    case .message(let message): text = message.text
    case .header: text = item.title
    default: return nil
    }
    return UIContextMenuConfiguration(actionProvider: { _ in
      UIMenu(children: [
        UIAction(title: String(localized: "common.copy", defaultValue: "Copy"), image: Lucide.copy.image(size: 18)) { _ in
          UIPasteboard.general.string = text
        }
      ])
    })
  }
}
