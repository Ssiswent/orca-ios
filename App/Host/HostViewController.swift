import OrcaCore
import UIKit

/// One desktop's workspaces (host-screen/HostScreen.tsx): Bots, then each project's workspaces.
/// System chrome: large title with a connection subtitle, ⋯ menu, and a bottom toolbar with filter, search and +.
final class HostViewController: UIViewController, OpenRowList {
  private enum Section: Hashable {
    case notice
    case bots
    case project(String)
    /// A lane that isn't a project: `pinned`, `all`, `status:<id>`, `pr:<state>` or `project-group:<id>`.
    case lane(String)
    case servers
  }

  private enum Item: Hashable {
    /// Why some of the computer's own projects aren't here.
    case notice(String)
    /// The phone holds another Orca app's link, so the desktop keeps its chats from it.
    case chatsHidden
    /// A newer Orca the phone can bring to this desktop.
    case orcaUpdate(String)
    case bots(BotHostRow)
    /// By `WorkspacePlan.key`: a server behind the desktop may use an id the desktop has too.
    case worktree(String)
    /// The quiet workspaces a section folds away.
    case more(Section)
    case server(String)
  }

  private let session: HostSession
  private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
  private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
  /// Sections showing the quiet workspaces they fold away.
  private var unfoldedSections: Set<Section> = []
  private var foldedCounts: [Section: Int] = [:]
  private lazy var bots = BotHostSection(session: session, host: self) { [weak self] in self?.applySnapshot() }
  private var revealed: String?
  private var placements: [String: WorkspacePlan.Row] = [:]
  private var planned: [Section: WorkspacePlan.Section] = [:]
  /// Each server's rows, by its id; the desktop's own are under "".
  private var listed: [WorkspacePlan.Source] = []
  /// The rows run on more than one host, so each names its own.
  private var namesHosts = false
  private var sshLabels: [String: String] = [:]
  private var query = ""
  private var serversFolded = false
  private lazy var refreshLine = RefreshLine(over: view)
  private var workspaceView: WorkspaceView { session.workspaceView }
  private var create: UIBarButtonItem!
  private var filter: UIBarButtonItem!
  private var clock: Task<Void, Never>?
  private let search = UISearchController(searchResultsController: nil)

  init(session: HostSession) {
    self.session = session
    super.init(nibName: nil, bundle: nil)
    hidesBottomBarWhenPushed = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    session.connect()
    view.backgroundColor = Palette.bgBase
    navigationItem.largeTitleDisplayMode = .always
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      image: Lucide.ellipsis.image(size: 20, strokeWidth: 2), menu: hostMenu())
    navigationItem.rightBarButtonItem?.accessibilityLabel = String(
      localized: "hostScreen.hostScreenHeader.moreActions", defaultValue: "More actions")

    search.searchBar.placeholder = String(
      localized: "hostScreen.hostBottomBar.searchWorkspaces", defaultValue: "Search workspaces")
    search.searchResultsUpdater = self
    search.obscuresBackgroundDuringPresentation = false
    navigationItem.searchController = search
    navigationItem.preferredSearchBarPlacement = .integrated
    navigationItem.searchBarPlacementAllowsToolbarIntegration = true
    filter = UIBarButtonItem(
      image: Lucide.slidersHorizontal.image(size: 20, strokeWidth: 2),
      primaryAction: UIAction { [weak self] _ in self?.showOptions() })
    filter.accessibilityLabel = String(localized: "hostScreen.hostBottomBar.workspaceOptions", defaultValue: "Workspace options")
    create = UIBarButtonItem(
      image: Lucide.plus.image(size: 20, strokeWidth: 2.2), style: .prominent, target: nil, action: nil)
    create.primaryAction = UIAction(image: Lucide.plus.image(size: 20, strokeWidth: 2.2)) { [weak self] _ in
      self?.newWorkspace()
    }
    create.tintColor = Palette.createActionFill
    create.accessibilityLabel = String(localized: "hostScreen.hostBottomBar.newWorkspace", defaultValue: "New workspace")
    toolbarItems = [filter, navigationItem.searchBarPlacementBarButtonItem, create]

    collection.backgroundColor = Palette.bgBase
    collection.delegate = self
    collection.refreshControl = UIRefreshControl(
      frame: .zero, primaryAction: UIAction { [weak self] _ in self?.reload() })
    view.addSubview(collection)
    collection.pin(to: view)
    configureDataSource()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    navigationController?.setToolbarHidden(false, animated: animated)
    setNeedsUpdateProperties()
    session.readWorkspaceView()
    readSSHLabels()
    // Times move on, and a workspace folds away once it has been quiet for two days.
    clock = Task { [weak self] in
      while (try? await Task.sleep(for: .seconds(60))) != nil { self?.applySnapshot() }
    }
  }

  override func viewIsAppearing(_ animated: Bool) {
    super.viewIsAppearing(animated)
    revealLastVisited()
  }

  /// Brings the workspace this phone last opened into view, once each time it changes.
  private func revealLastVisited() {
    guard let id = LastVisitedWorkspace.inList(of: session), id != revealed, query.isEmpty,
      let path = dataSource.indexPath(for: .worktree(id))
    else { return }
    revealed = id
    collection.layoutIfNeeded()
    guard !collection.indexPathsForVisibleItems.contains(path) else { return }
    collection.scrollToItem(at: path, at: .centeredVertically, animated: false)
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    navigationController?.setToolbarHidden(true, animated: animated)
    clock?.cancel()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    bots.stop()
  }

  override func updateProperties() {
    super.updateProperties()
    title = session.name
    _ = NameDrafts.shared.words
    let status = HostConnectionPresentation(session)
    // Rows from last time, while the desktop is being asked for its own.
    refreshLine.set(status.connected && !session.hasLiveWorktrees && !session.worktrees.isEmpty && session.loadError == nil)
    let subtitle = NSMutableAttributedString(
      string: "● ", attributes: [.foregroundColor: status.dot, .font: UIFont.systemFont(ofSize: 11)])
    let line: String
    if status.connected {
      line = session.status?.machineLine ?? status.label
    } else if session.connectionState == .authFailed {
      line = String(localized: "hostScreen.hostScreenHeader.notConnected", defaultValue: "Not connected")
    } else if let since = session.offlineSince, !session.worktrees.isEmpty, status.dot == Palette.statusRed || session.connectionState == .disconnected {
      let sameDay = Calendar.current.isDateInToday(since)
      line = String(
        format: String(localized: "hostScreen.hostScreenHeader.offlineSince", defaultValue: "Offline since %1$@"),
        since.formatted(date: sameDay ? .omitted : .abbreviated, time: .shortened))
    } else {
      line = status.label
    }
    subtitle.append(
      NSAttributedString(
        string: line, attributes: [.foregroundColor: status.connected ? Palette.textSecondary : status.labelColor]))
    navigationItem.attributedSubtitle = AttributedString(subtitle)
    // The menu follows the connection, the host's bots and its Floating Workspace setting.
    navigationItem.rightBarButtonItem?.menu = hostMenu()
    create.isHidden = !status.connected
    let filters = workspaceView.activeFilterCount - (workspaceView.visibleHostIds != nil && !filtersHosts ? 1 : 0)
    filter.badge = filters > 0 ? .count(filters) : nil
    filter.accessibilityLabel =
      filters > 0
      ? String.localizedStringWithFormat(String(localized: "hostScreen.hostBottomBar.activeFilters"), filters)
      : String(localized: "hostScreen.hostBottomBar.workspaceOptions", defaultValue: "Workspace options")
    applySnapshot()
  }

  private func reload() {
    Task {
      await session.refresh()
      collection.refreshControl?.endRefreshing()
    }
  }

  // MARK: Data

  private func showOptions() {
    var projects: [WorkspaceOptionsViewController.Project] = []
    for source in sources {
      let owner = owner(source.id)
      for worktree in source.rows where !worktree.isArchived && !worktree.isFolderWorkspace {
        guard !projects.contains(where: { $0.id == worktree.repoId }) else { continue }
        let repo = owner.repo(id: worktree.repoId)
        projects.append(.init(id: worktree.repoId, name: repo?.displayName ?? worktree.repo, color: repo?.badgeColor))
      }
    }
    let hosts = hosts
    // The sheet's Reset sets both in one go, before either is saved.
    var shownHosts = workspaceView.visibleHostIds
    let computers: WorkspaceOptionsViewController.Computers? = hosts.count < 2 ? nil : .init(
      choices: hosts.map { OptionChoice(id: $0, title: hostLabel($0)) }, shown: hosts.filter(workspaceView.shows(host:)), groups: false,
      offersGrouping: false
    ) { [weak self] shown, _ in
      shownHosts = shown
      guard let self else { return }
      var view = workspaceView
      view.visibleHostIds = shown
      setWorkspaceView(view)
    }
    present(
      WorkspaceOptionsViewController.sheet(
        view: workspaceView, projects: projects, hasOtherDevices: sources.contains { $0.rows.contains(where: \.otherClient) },
        computers: computers, isSaving: { [session] in session.isSavingView }
      ) { [weak self] view in
        guard let self else { return }
        var view = view
        if computers != nil { view.visibleHostIds = shownHosts }
        setWorkspaceView(view)
      }, animated: true)
  }

  private func setWorkspaceView(_ view: WorkspaceView) {
    // The sheet holds the folds it opened with; the ones on screen are newer.
    var view = view
    view.collapsedGroups = workspaceView.collapsedGroups
    // How the list is laid out is this phone's own, and leaves the desktop's view as it was.
    applySnapshot()
    Task { [session] in
      do {
        try await session.setWorkspaceView(view)
      } catch {
        Toast.shared.show(WorkspaceMenu.refused, kind: .error)
      }
    }
  }

  /// The desktop's rows, then those of the servers behind it that this phone doesn't pair with, before any filter.
  private var sources: [WorkspacePlan.Source] {
    let elsewhere = bots.listedElsewhere()
    var sources = [
      WorkspacePlan.Source(
        rows: session.worktrees.filter { !elsewhere.contains($0.id) }, repos: session.repos, groups: session.projectGroups)
    ]
    guard session.server == nil else { return sources }
    for server in HostServers.shown(session) {
      guard let behind = session.session(forServer: server.id) else { continue }
      // Reading one that sleeps would wake it; it keeps the rows it last had.
      if server.relay == .ready { Task { behind.start() } }
      guard !behind.worktrees.isEmpty else { continue }
      let homes = Set(behind.bots.bots.map(\.homeWorktreeId) + behind.botGroups.compactMap { $0.folderWorkspaceId.map { "folder:\($0)" } })
      sources.append(.init(id: server.id, rows: behind.worktrees.filter { !homes.contains($0.id) }, repos: behind.repos))
    }
    return sources
  }

  private func owner(_ source: String) -> HostSession { source.isEmpty ? session : session.session(forServer: source) ?? session }

  /// The session and workspace of a row by its key.
  private func workspace(_ key: String) -> (session: HostSession, worktree: Worktree)? {
    let source = listed.first { !$0.id.isEmpty && key.hasPrefix($0.id + "|") }?.id ?? ""
    let owner = owner(source)
    return owner.worktree(id: source.isEmpty ? key : String(key.dropFirst(source.count + 1))).map { (owner, $0) }
  }

  /// Where a workspace runs, as the desktop's settings name it.
  private func hostId(_ worktree: Worktree, in source: String) -> String {
    if !source.isEmpty { return source }
    return worktree.hostId ?? session.repo(id: worktree.repoId)?.hostId ?? "local"
  }

  /// The hosts workspaces run on, the desktop first.
  private var hosts: [String] {
    var ids: [String] = []
    for source in sources {
      for row in source.rows where !row.isArchived {
        let id = hostId(row, in: source.id)
        if !ids.contains(id) { ids.append(id) }
      }
    }
    return ids.filter { $0 == "local" } + ids.filter { $0 != "local" }
  }

  /// A saved choice of computers counts only where this list has more than one.
  private var filtersHosts: Bool { hosts.count > 1 }

  private func hostLabel(_ id: String) -> String {
    if let server = session.servers.first(where: { $0.id == id }) { return server.label }
    if id.hasPrefix("ssh:") {
      let target = String(id.dropFirst(4))
      return sshLabels[target] ?? target
    }
    return HostServers.desktopLabel(session)
  }

  private func readSSHLabels() {
    guard session.repos.contains(where: { $0.connectionId != nil }) else { return }
    Task { [weak self, session] in
      let labels = await session.api.sshTargetLabels()
      guard let self, !labels.isEmpty, labels != sshLabels else { return }
      sshLabels = labels
      applySnapshot()
    }
  }

  /// Rows the filters and the search keep.
  private func kept(_ sources: [WorkspacePlan.Source]) -> [WorkspacePlan.Source] {
    let view = workspaceView
    let repoIds = Set(sources.flatMap { $0.rows.map(\.repoId) })
    let several = filtersHosts
    return sources.map { source in
      var source = source
      source.rows = source.rows.filter {
        view.keeps($0, knownRepoIds: repoIds) && (!several || view.shows(host: hostId($0, in: source.id)))
      }
      if !query.isEmpty { source.rows = source.matching(query) }
      return source
    }
  }

  private static let searchOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

  private func applySnapshot() {
    var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
    var notices: [Item] = session.hidesChats ? [.chatsHidden] : []
    if session.server == nil, let missing = HostServers.missing(on: session) { notices.append(.notice(missing)) }
    if let version = HostUpdateNotice.dueVersion(session) { notices.append(.orcaUpdate(version)) }
    if !notices.isEmpty {
      snapshot.appendSections([.notice])
      snapshot.appendItems(notices, toSection: .notice)
    }
    // A search narrows the bots to the ones it names, and drops the section when none match.
    let botRows = bots.rows(search: query)
    let sources = sources
    listed = kept(sources)
    namesHosts = Set(listed.flatMap { source in source.rows.map { hostId($0, in: source.id) } }).count > 1
    let plan = WorkspacePlan(
      listed.filter { $0.id.isEmpty || !$0.rows.isEmpty },
      view: workspaceView.folding(in: listed.map(\.id).filter { !$0.isEmpty }), searching: !query.isEmpty,
      flat: WorkspaceOptionsViewController.isFlat)
    if let botRows {
      snapshot.appendSections([.bots])
      snapshot.appendItems(botRows.map(Item.bots), toSection: .bots)
    }
    placements.removeAll(keepingCapacity: true)
    planned = [:]
    foldedCounts.removeAll(keepingCapacity: true)
    for section in plan.sections {
      let id: Section = section.id.hasPrefix("repo:") ? .project(String(section.id.dropFirst(5))) : .lane(section.id)
      snapshot.appendSections([id])
      planned[id] = section
      let rows = section.rows + (unfoldedSections.contains(id) ? section.folded : [])
      for row in rows { placements[row.id] = row }
      snapshot.appendItems(rows.map { .worktree($0.id) }, toSection: id)
      if section.foldedCount > 0 {
        foldedCounts[id] = section.foldedCount
        snapshot.appendItems([.more(id)], toSection: id)
      }
    }
    let servers = HostServers.shown(session).filter { query.isEmpty || $0.label.range(of: query, options: Self.searchOptions) != nil }
    // Until the desktop's own list is there, a page stands in for it.
    let listsServers = !servers.isEmpty && (session.hasLiveWorktrees || !session.worktrees.isEmpty)
    if listsServers {
      snapshot.appendSections([.servers])
      if !serversFolded { snapshot.appendItems(servers.map { .server($0.id) }, toSection: .servers) }
    }
    let others = (botRows?.count ?? 0) + (listsServers ? servers.count : 0)
    showState(rows: listed.reduce(0) { $0 + $1.rows.count } + others, sections: plan.sections.count + others)
    let moves = dataSource.snapshot().itemIdentifiers != snapshot.itemIdentifiers
    snapshot.reconfigureItems(snapshot.itemIdentifiers)
    dataSource.apply(snapshot, animatingDifferences: view.window != nil) { [weak self] in
      guard let self else { return }
      refreshHeaders()
      // A row that moved in the same update isn't drawn again by it: a new parent would lack the line that folds its children.
      if moves { dataSource.redraw(collection) }
    }
  }

  /// What stands in for the list when there is nothing on it (host-workspace-list-states.tsx).
  private func showState(rows: Int, sections: Int) {
    let wall = protocolWall
    toolbarItems?.forEach { $0.isEnabled = wall == nil }
    if let wall {
      collection.isHidden = true
      contentUnavailableConfiguration = wall
      return
    }
    if let notice = HostServers.notice(session) {
      collection.isHidden = false
      contentUnavailableConfiguration = notice
      return
    }
    let state = WorkspaceListState.select(
      connection: session.connectionState, loaded: session.hasLiveWorktrees, rows: rows, sections: sections,
      error: session.loadError)
    collection.isHidden = state == .authFailed
    func page(
      _ icon: Lucide, _ title: String, _ message: String? = nil, button: String? = nil, action: (() -> Void)? = nil
    ) -> UIContentUnavailableConfiguration {
      var page = UIContentUnavailableConfiguration.empty()
      page.image = icon.image(size: 32)
      page.imageProperties.tintColor = Palette.textMuted
      page.text = title
      page.secondaryText = message
      if let button, let action {
        page.button = .gray()
        page.button.title = button
        page.buttonProperties.primaryAction = UIAction { _ in action() }
      }
      return page
    }
    let reconnect = { [session] in session.nudge(retryRelay: true) }
    switch state {
    case .authFailed:
      var refused = page(
        .keyRound, String(localized: "worktree.hostWorkspaceListStates.pairingRefused", defaultValue: "Pairing was refused"),
        String(localized: "worktree.hostWorkspaceListStates.pairAgain", defaultValue: "Pair again from Orca on your computer."),
        button: String(localized: "components.authFailedBannerActions.repair", defaultValue: "Re-pair")
      ) { [weak self] in
        self?.present(UINavigationController(rootViewController: PairingViewController()), animated: true)
      }
      // A refusal can be a passing one, so one more try comes before pairing again.
      refused.secondaryButton = .plain()
      refused.secondaryButton.title = String(localized: "common.retry", defaultValue: "Retry")
      refused.secondaryButtonProperties.primaryAction = UIAction { _ in reconnect() }
      contentUnavailableConfiguration = refused
    case .loading:
      var loading = UIContentUnavailableConfiguration.loading()
      loading.text = String(localized: "worktree.hostWorkspaceListStates.loading", defaultValue: "Loading workspaces…")
      contentUnavailableConfiguration = loading
    case .unreachable:
      contentUnavailableConfiguration = page(
        .wifiOff, HostConnectionPresentation(session).label,
        String(
          localized: "worktree.hostWorkspaceListStates.checkHost",
          defaultValue: "Check that your computer is awake and Orca is running"),
        button: String(localized: "common.offline.reconnect", defaultValue: "Reconnect"), action: reconnect)
    case .failed(let error):
      contentUnavailableConfiguration = page(
        .circleAlert, String(localized: "worktree.hostWorkspaceListStates.loadFailed", defaultValue: "Couldn’t load workspaces"),
        error, button: String(localized: "common.retry", defaultValue: "Retry")
      ) { [session] in Task { await session.refresh() } }
    case .empty where !query.isEmpty:
      var search = UIContentUnavailableConfiguration.search()
      search.button = .plain()
      if bots.pausedMatches > 0 {
        // Paused bots the desktop hides may still match.
        search.secondaryText = String(localized: "bots.search.pausedMatches", defaultValue: "\(bots.pausedMatches) paused matches")
        search.button.title = String(localized: "bots.search.showPausedAction", defaultValue: "Show paused")
        search.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.bots.showPausedMatches() }
      } else {
        search.button.title = String(localized: "common.noMatch.clearSearch", defaultValue: "Clear search")
        search.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.search.searchBar.text = "" }
      }
      contentUnavailableConfiguration = search
    case .empty where workspaceView.activeFilterCount > 0:
      contentUnavailableConfiguration = page(
        .folderTree,
        String(localized: "worktree.hostWorkspaceListStates.noFilterMatches", defaultValue: "No workspaces match filters"),
        button: String(localized: "worktree.hostWorkspaceListStates.clearFilters", defaultValue: "Clear filters")
      ) { [weak self] in
        guard let self else { return }
        setWorkspaceView(workspaceView.cleared)
      }
    case .empty:
      contentUnavailableConfiguration = page(
        .folderTree, String(localized: "worktree.hostWorkspaceListStates.empty", defaultValue: "No workspaces"),
        String(localized: "worktree.hostWorkspaceListStates.tapPlusToStart", defaultValue: "Tap + to start one"))
    case nil:
      if contentUnavailableConfiguration != nil { contentUnavailableConfiguration = nil }
    }
  }

  /// A section that stays while its rows change keeps its header, so those on screen are set again after each update.
  private var configureHeader: ((WorkspaceSectionHeader, IndexPath) -> Void)?

  private func refreshHeaders() {
    let kind = UICollectionView.elementKindSectionHeader
    for indexPath in collection.indexPathsForVisibleSupplementaryElements(ofKind: kind) {
      if let header = collection.supplementaryView(forElementKind: kind, at: indexPath) as? WorkspaceSectionHeader {
        configureHeader?(header, indexPath)
      }
    }
  }

  // MARK: Layout

  private func makeLayout() -> UICollectionViewLayout {
    UICollectionViewCompositionalLayout { [weak self] index, environment in
      var list = UICollectionLayoutListConfiguration(appearance: .plain)
      list.backgroundColor = Palette.bgBase
      list.headerMode = self?.dataSource.sectionIdentifier(for: index) == .notice ? .none : .supplementary
      list.itemSeparatorHandler = { indexPath, configuration in
        var configuration = configuration
        configuration.color = Palette.borderSubtle
        // Separators start at the row's text (worktree-list-row-layout textInset).
        configuration.bottomSeparatorInsets.leading = SimpleWorkspaceRowView.textInset
        if let self, case .worktree(let id) = self.dataSource.itemIdentifier(for: indexPath) {
          configuration.bottomSeparatorInsets.leading += SimpleWorkspaceRowView.indent(depth: self.placements[id]?.depth ?? 0)
        }
        configuration.bottomSeparatorInsets.trailing = 0
        let section = self?.dataSource.sectionIdentifier(for: indexPath.section)
        let rows = self?.collection.numberOfItems(inSection: indexPath.section) ?? 0
        // No line under a section's last row, as the official list.
        let last = indexPath.item == rows - 1
        configuration.bottomSeparatorVisibility = section == .bots || section == .servers || last ? .hidden : .visible
        configuration.topSeparatorVisibility = .hidden
        return configuration
      }
      list.trailingSwipeActionsConfigurationProvider = { indexPath in
        guard let self, case .worktree(let id) = self.dataSource.itemIdentifier(for: indexPath),
          let found = self.workspace(id), !found.worktree.isBotHome
        else { return nil }
        return WorkspaceMenu(session: found.session, worktree: found.worktree, presenter: self).swipeActions()
      }
      return NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
    }
  }

  func showOpenRow() { if isViewLoaded { dataSource.redraw(collection) } }

  private func configureDataSource() {
    let worktreeCell = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, id in
      guard let self, let (owner, worktree) = self.workspace(id) else { return }
      // Grouped by project, the heading already names the project.
      let projectName =
        self.workspaceView.groupBy == "repo" && !WorkspaceOptionsViewController.isFlat ? (owner.repo(id: worktree.repoId)?.displayName ?? worktree.repo) : nil
      let placement = self.placements[id]
      var configuration = SimpleWorkspaceRowConfiguration(worktree: worktree, projectName: projectName)
      configuration.depth = placement?.depth ?? 0
      configuration.childCount = placement?.childCount ?? 0
      configuration.childrenNeedingYou = placement?.childrenNeedingYou ?? 0
      configuration.childrenCollapsed = placement?.childrenCollapsed ?? false
      configuration.dimmed = owner.connectionState != .connected
      configuration.unsavedName = NameDrafts.shared.unsaved(worktree, on: owner)
      if self.namesHosts { configuration.computer = self.hostLabel(self.hostId(worktree, in: placement?.source ?? "")) }
      if let server = owner.server, let problem = HostServers.problem(server) {
        configuration.computer = server.label
        configuration.computerProblem = problem
      }
      if configuration.childCount > 0, self.query.isEmpty {
        configuration.onToggleChildren = { [weak self] in self?.toggleGroup(worktree.lineageGroupKey) }
      }
      cell.contentConfiguration = configuration
      // Tinted: the workspace open on the desktop.
      cell.backgroundConfiguration = self.rowBackground(
        worktree.isActive ? Palette.bgPanel : Palette.bgBase, isOpen: self.isOpen(workspace: worktree.id, on: owner))
    }
    let moreCell = UICollectionView.CellRegistration<UICollectionViewListCell, Section> { [weak self] cell, _, section in
      guard let self else { return }
      let open = self.unfoldedSections.contains(section)
      cell.contentConfiguration = MoreRowConfiguration(
        title: open
          ? String(localized: "homeWorkspaces.simple.showFewer", defaultValue: "Show fewer")
          : String.localizedStringWithFormat(
            String(localized: "homeWorkspaces.simple.more", defaultValue: "%1$lld more"), self.foldedCounts[section] ?? 0),
        open: open)
      var background = UIBackgroundConfiguration.listCell()
      background.backgroundColor = Palette.bgBase
      cell.backgroundConfiguration = background
    }
    let serverCell = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, id in
      guard let self, let server = self.session.servers.first(where: { $0.id == id }) else { return }
      cell.contentConfiguration = HostServers.row(server, on: self.session)
      var background = UIBackgroundConfiguration.listCell()
      background.backgroundColor = Palette.bgBase
      cell.backgroundConfiguration = background
    }
    let configureHeader = { [weak self] (header: WorkspaceSectionHeader, indexPath: IndexPath) in
      guard let self, let section = self.dataSource.sectionIdentifier(for: indexPath.section) else { return }
      switch section {
      case .notice: break
      case .bots:
        header.configureBots(self.bots.summary, add: self.bots.addMenu()) { [weak self] in self?.bots.toggleSection() }
      case .servers:
        header.configure(title: String(localized: "orcaios.host.servers", defaultValue: "Servers"), collapsed: self.serversFolded) {
          [weak self] in
          self?.serversFolded.toggle()
          self?.applySnapshot()
        }
      case .project(let repoId):
        let source = self.listed.first { !$0.id.isEmpty && repoId.hasPrefix($0.id + "|") }
        let plain = source.map { String(repoId.dropFirst($0.id.count + 1)) } ?? repoId
        let owner = self.owner(source?.id ?? "")
        let name = owner.repo(id: plain)?.displayName ?? owner.worktrees.first { $0.repoId == plain }?.repo ?? plain
        header.configure(
          title: name, collapsed: self.workspaceView.collapsedGroups.contains("repo:\(plain)"),
          depth: self.planned[section]?.depth ?? 0
        ) { [weak self] in self?.toggleGroup("repo:\(plain)") }
      case .lane(let key):
        if let planned = self.planned[section], let group = planned.group {
          header.configure(title: group.name, count: group.count, collapsed: planned.collapsed, depth: planned.depth) {
            [weak self] in self?.toggle(section)
          }
          return
        }
        header.configure(
          title: WorkspaceSectionHeader.laneTitle(key, statuses: self.workspaceView.statuses), collapsed: self.workspaceView.collapsedGroups.contains(Self.foldKey(section))
        ) { [weak self] in self?.toggle(section) }
      }
    }
    self.configureHeader = configureHeader
    let header = UICollectionView.SupplementaryRegistration<WorkspaceSectionHeader>(
      elementKind: UICollectionView.elementKindSectionHeader
    ) { header, _, indexPath in configureHeader(header, indexPath) }
    let botCell = UICollectionView.CellRegistration<UICollectionViewListCell, BotHostRow> { [weak self] cell, _, row in
      guard let self else { return }
      bots.configure(cell, row)
      let opened =
        switch row {
        case .bot(let id): session.bot(id: id).map { self.isOpen(workspace: $0.homeWorktreeId, on: self.session) } ?? false
        case .group(let id): isOpen(group: id, on: session)
        default: false
        }
      cell.backgroundConfiguration = rowBackground(isOpen: opened)
    }
    let noticeCell = UICollectionView.CellRegistration<UICollectionViewListCell, String> { cell, _, text in
      var content = UIListContentConfiguration.cell()
      content.text = text
      content.textProperties.font = .systemFont(ofSize: 13)
      content.textProperties.color = Palette.textSecondary
      cell.contentConfiguration = content
      cell.backgroundConfiguration = .clear()
    }
    let chatsHiddenCell = UICollectionView.CellRegistration<UICollectionViewListCell, Bool> { cell, _, _ in
      var content = UIListContentConfiguration.subtitleCell()
      content.text = String(
        localized: "components.desktopLinkPairing.message",
        defaultValue:
          "This phone was paired with a link for another Orca app, so its chats are hidden. Pair again with the code in Settings → Mobile on your computer, or run orca pair --mobile on your server."
      )
      content.textProperties.font = .systemFont(ofSize: 13)
      content.textProperties.color = Palette.statusRed
      content.secondaryText = String(localized: "components.desktopLinkPairing.repair", defaultValue: "Pair again")
      content.secondaryTextProperties.font = .systemFont(ofSize: 13, weight: .semibold)
      content.secondaryTextProperties.color = Palette.accentBlue
      content.textToSecondaryTextVerticalPadding = 8
      cell.contentConfiguration = content
      cell.accessibilityTraits = .button
    }
    let updateCell = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [session] cell, _, version in
      cell.contentConfiguration = HostUpdateNotice.content(version, on: session)
      cell.accessories = [.disclosureIndicator()]
      cell.accessibilityTraits = .button
    }
    dataSource = UICollectionViewDiffableDataSource(collectionView: collection) { collection, indexPath, item in
      switch item {
      case .orcaUpdate(let version): collection.dequeueConfiguredReusableCell(using: updateCell, for: indexPath, item: version)
      case .chatsHidden: collection.dequeueConfiguredReusableCell(using: chatsHiddenCell, for: indexPath, item: true)
      case .notice(let text): collection.dequeueConfiguredReusableCell(using: noticeCell, for: indexPath, item: text)
      case .bots(let row): collection.dequeueConfiguredReusableCell(using: botCell, for: indexPath, item: row)
      case .worktree(let id): collection.dequeueConfiguredReusableCell(using: worktreeCell, for: indexPath, item: id)
      case .more(let section): collection.dequeueConfiguredReusableCell(using: moreCell, for: indexPath, item: section)
      case .server(let id): collection.dequeueConfiguredReusableCell(using: serverCell, for: indexPath, item: id)
      }
    }
    dataSource.supplementaryViewProvider = { collection, _, indexPath in
      collection.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
    }
  }

  private func newWorkspace() {
    // Git projects only: a bot's home folder isn't somewhere to branch from.
    let botHomes = bots.listedElsewhere()
    let repoIds = session.worktrees.filter { !$0.isFolderWorkspace && !botHomes.contains($0.id) }.map(\.repoId)
    let projects = session.repos.filter { repoIds.contains($0.id) }
    let session = session
    present(
      NewWorkspaceViewController.sheet(session: session, projects: projects.isEmpty ? session.repos : projects) {
        [weak self] session, id in
        self?.navigationController?.pushViewController(SessionViewController(session: session, worktreeId: id), animated: true)
      }, animated: true)
  }

  private func toggle(_ section: Section) { toggleGroup(Self.foldKey(section)) }

  private static func foldKey(_ section: Section) -> String {
    switch section {
    case .notice: "notice"
    case .bots: "bots"
    case .servers: "servers"
    case .project(let id): "repo:\(id)"
    case .lane(let key): WorkspacePlan.foldKey(key)
    }
  }

  /// Folds are the desktop's own, so they show the same there and survive a relaunch.
  private func toggleGroup(_ key: String) {
    UISelectionFeedbackGenerator().selectionChanged()
    let collapsed = !workspaceView.collapsedGroups.contains(key)
    Task { [session] in
      do {
        try await session.setCollapsed(collapsed, group: key)
      } catch {
        Toast.shared.show(WorkspaceMenu.refused, kind: .error)
      }
    }
  }

  // MARK: Menus

  /// The ⋯ menu (host-screen-header.tsx): this desktop's pages, then the saved host's own settings.
  private func hostMenu() -> UIMenu {
    let connected = session.connectionState == .connected
    func item(_ title: String, _ icon: Lucide, needsConnection: Bool = true, _ action: @escaping (HostViewController) -> Void) -> UIAction {
      let item = UIAction(title: title, image: icon.image(size: 18)) { [weak self] _ in
        guard let self else { return }
        action(self)
      }
      if needsConnection, !connected { item.attributes = .disabled }
      return item
    }
    var navigation = [
      item(String(localized: "hostScreen.hostScreenHeader.tasks", defaultValue: "Tasks"), .list) { $0.openTasks() },
      item(String(localized: "hostScreen.hostScreenHeader.automations", defaultValue: "Automations"), .calendarClock) {
        $0.push(HostAutomationsViewController(session: $0.session))
      },
      item(String(localized: "hostScreen.hostScreenHeader.accounts", defaultValue: "Accounts"), .userCircle) {
        $0.push(HostAccountsViewController(session: $0.session))
      },
    ]
    if session.status?.supports(HostCapability.mcpServers) == true {
      navigation.append(
        item(String(localized: "hostScreen.hostScreenHeader.mcpServers", defaultValue: "MCP servers"), .server) {
          $0.push(McpServersViewController(session: $0.session))
        })
    }
    // The desktop's own bot links, once it lists bots.
    if session.bots.enabled {
      navigation.append(
        item(String(localized: "hostScreen.hostScreenHeader.sharedLinks", defaultValue: "Shared links"), .link) {
          $0.present(HostSharedLinksViewController.sheet(session: $0.session), animated: true)
        })
    }
    if session.status?.floatingWorkspaceEnabled == true {
      navigation.append(
        item(String(localized: "hostScreen.hostScreenHeader.floatingWorkspace", defaultValue: "Floating Workspace"), .squareTerminal) {
          $0.openFloatingWorkspace()
        })
    }
    // Unlike the pages above, these work on the saved host, so they stay offered while disconnected.
    var host = [
      item(String(localized: "hostScreen.hostListActionSheetActions.editComputer", defaultValue: "Edit computer"), .edit3, needsConnection: false) {
        $0.push(EditHostViewController(session: $0.session))
      },
      item(
        String(localized: "hostScreen.hostListActionSheetActions.networkDiagnostics", defaultValue: "Network diagnostics"), .activity,
        needsConnection: false
      ) { $0.push(NetworkDiagnosticsViewController(session: $0.session)) },
    ]
    var groups = [UIMenu(options: .displayInline, children: navigation)]
    // A server has no saved pairing to edit or hang up on; its desktop has.
    guard session.server == nil else {
      if let keep = HostServers.keepReachable(session, presenter: { [weak self] in self }) {
        groups.append(UIMenu(options: .displayInline, children: [keep]))
      }
      return UIMenu(children: groups)
    }
    if session.status?.takesOrcaUpdateFromPhone == true {
      let due = HostUpdateNotice.dueVersion(session)
      let update = item(
        due == nil
          ? String(localized: "orcaios.hostUpdate.check", defaultValue: "Check for Orca updates")
          : String(localized: "host.updates.updateOrca", defaultValue: "Update Orca"), .circleArrowUp
      ) { HostUpdateNotice.openSheet($0.session, from: $0, checks: due == nil) }
      update.subtitle = due ?? HostUpdateNotice.installed(session)
      host.append(update)
    }
    groups.append(UIMenu(options: .displayInline, children: host))
    // The official header offers Reconnect beside the status line during an outage; the bar's subtitle can't hold a button.
    var link: [UIMenuElement] = []
    if !connected, session.connectionState != .authFailed {
      link.append(item(HostActions.connectTitle(session), .refreshCw, needsConnection: false) { HostActions.connect($0.session) })
    }
    if HostActions.isLive(session) {
      link.append(
        item(
          String(localized: "hostScreen.hostListActionSheetActions.disconnect", defaultValue: "Disconnect"), .powerOff,
          needsConnection: false
        ) { $0.session.disconnect() })
    }
    if !link.isEmpty { groups.append(UIMenu(options: .displayInline, children: link)) }
    return UIMenu(children: groups)
  }

  /// This app and the desktop no longer understand each other (ProtocolBlockScreen.tsx): what to update, in place of the list.
  private var protocolWall: UIContentUnavailableConfiguration? {
    switch session.compatibility {
    case .compatible:
      return nil
    case .desktopTooOld:
      return HostUpdateNotice.screen(
        session,
        feature: String(
          localized: "components.protocolBlockScreen.desktopUpdateFeature",
          defaultValue: "This phone needs a newer Orca there. On the computer, open Orca and check for updates."),
        from: self, recheck: { [session] in Task { await session.readStatus() } })
    case .appTooOld:
      var config = UIContentUnavailableConfiguration.empty()
      config.image = Lucide.circleArrowUp.image(size: 34, strokeWidth: 1.6)
      config.text = String(localized: "components.protocolBlockScreen.updateMobileTitle", defaultValue: "Update Orca Mobile")
      config.secondaryText = String(
        localized: "components.protocolBlockScreen.mobileTooOldGitHubReleases",
        defaultValue: "This host needs a newer Orca Mobile app. Update Orca Mobile from GitHub Releases, then try this host again.")
      var open = UIButton.Configuration.glass()
      open.title = String(localized: "components.protocolBlockScreen.openGitHubReleases", defaultValue: "Open GitHub Releases")
      config.button = open
      config.buttonProperties.primaryAction = UIAction { _ in
        UIApplication.shared.open(AppUpdateChecker.shared.available?.url ?? AppUpdateChecker.releasesPage)
      }
      return config
    }
  }

  private func push(_ controller: UIViewController) {
    navigationController?.pushViewController(controller, animated: true)
  }

  /// This desktop's issues and reviews; making a workspace from one opens it.
  private func openTasks() {
    let tasks = TasksViewController(session: session)
    tasks.onOpenWorkspace = { [weak self] session, worktreeId in
      self?.navigationController?.pushViewController(SessionViewController(session: session, worktreeId: worktreeId), animated: true)
    }
    navigationController?.pushViewController(tasks, animated: true)
  }

  /// The desktop's Floating Workspace (session/floating-workspace.ts): a synthetic workspace with no repo behind it.
  private func openFloatingWorkspace() {
    let floating = SessionViewController(session: session, worktreeId: "global-floating-terminal")
    floating.fallbackTitle = String(localized: "session.floatingWorkspace.title", defaultValue: "Floating Workspace")
    push(floating)
  }

  private func open(_ worktree: Worktree, on owner: HostSession) {
    owner.markArrived(worktree)
    navigationController?.pushViewController(SessionViewController(session: owner, worktreeId: worktree.id), animated: true)
  }
}

extension HostViewController: UICollectionViewDelegate, UISearchResultsUpdating {
  func updateSearchResults(for searchController: UISearchController) {
    query = searchController.searchBar.text ?? ""
    applySnapshot()
  }

  func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    Haptics.select()
    collectionView.deselectItem(at: indexPath, animated: true)
    switch dataSource.itemIdentifier(for: indexPath) {
    case .worktree(let id):
      if let found = workspace(id) { open(found.worktree, on: found.session) }
    case .bots(let row): bots.tap(row)
    case .more(let section):
      if unfoldedSections.remove(section) == nil { unfoldedSections.insert(section) }
      applySnapshot()
    case .server(let id):
      if let server = session.session(forServer: id) { push(HostViewController(session: server)) }
    case .chatsHidden:
      present(UINavigationController(rootViewController: PairingViewController()), animated: true)
    case .orcaUpdate: HostUpdateNotice.openSheet(session, from: self)
    default:
      break
    }
  }

  func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
    switch dataSource.itemIdentifier(for: indexPath) {
    case .worktree, .more, .server, .chatsHidden, .orcaUpdate: return true
    case .bots(let row): return bots.takesTap(row)
    default: return false
    }
  }

  func collectionView(
    _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard let item = indexPaths.first.flatMap({ dataSource.itemIdentifier(for: $0) }) else { return nil }
    let id: String
    switch item {
    case .worktree(let worktree): id = worktree
    case .more, .server, .notice, .chatsHidden, .orcaUpdate: return nil
    case .bots(let row):
      if let menu = bots.menu(row) {
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
      }
      guard let worker = bots.worktreeId(row) else { return nil }
      id = worker
    }
    guard let (owner, worktree) = workspace(id), !worktree.isBotHome else { return nil }
    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
      guard let self else { return nil }
      return WorkspaceMenu(session: owner, worktree: worktree, presenter: self).menu()
    }
  }
}

extension HostViewController: LaunchPlaceProviding {
  var launchPlace: URL? { openLink(session) }
}
