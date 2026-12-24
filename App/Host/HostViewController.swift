import OrcaCore
import UIKit

/// One desktop's workspaces (host-screen/HostScreen.tsx): Bots, then each project's workspaces.
/// System chrome: large title with a connection subtitle, ⋯ menu, and a bottom toolbar with filter, search and +.
final class HostViewController: UIViewController {
  private enum Section: Hashable {
    case bots
    case project(String)
    /// A lane that isn't a project: `pinned`, `all`, `status:<id>` or `pr:<state>`.
    case lane(String)
  }

  private enum Item: Hashable {
    case bot(String)
    /// The bot's Home Chat, under its row while unfolded.
    case botHome(String)
    case botsEmpty
    case worktree(String)
    /// The quiet workspaces a section folds away.
    case more(Section)
  }

  private struct WorkspacePlacement {
    let depth: Int
    let childCount: Int
    let childrenNeedingYou: Int
  }

  private let session: HostSession
  private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
  private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
  /// Sections showing the quiet workspaces they fold away.
  private var unfoldedSections: Set<Section> = []
  private var foldedCounts: [Section: Int] = [:]
  private var foldedBots: Set<String> = []
  private var placements: [String: WorkspacePlacement] = [:]
  private var query = ""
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
    session.readWorkspaceView()
    // Times move on, and a workspace folds away once it has been quiet for two days.
    clock = Task { [weak self] in
      while (try? await Task.sleep(for: .seconds(60))) != nil { self?.applySnapshot() }
    }
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    navigationController?.setToolbarHidden(true, animated: animated)
    clock?.cancel()
  }

  override func updateProperties() {
    super.updateProperties()
    title = session.name
    let status = HostConnectionPresentation(session)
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
    let filters = workspaceView.activeFilterCount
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
    let botHomes = Set(session.bots.bots.map(\.homeWorktreeId))
    var projects: [WorkspaceOptionsViewController.Project] = []
    for worktree in session.worktrees where !worktree.isArchived && !botHomes.contains(worktree.id) {
      guard !worktree.isFolderWorkspace, !projects.contains(where: { $0.id == worktree.repoId }) else { continue }
      projects.append(.init(id: worktree.repoId, name: session.repo(id: worktree.repoId)?.displayName ?? worktree.repo))
    }
    present(
      WorkspaceOptionsViewController.sheet(view: workspaceView, projects: projects) { [weak self] view in
        self?.setWorkspaceView(view)
      }, animated: true)
  }

  private func setWorkspaceView(_ view: WorkspaceView) {
    // The sheet holds the folds it opened with; the ones on screen are newer.
    var view = view
    view.collapsedGroups = workspaceView.collapsedGroups
    Task { [session] in
      do {
        try await session.setWorkspaceView(view)
      } catch {
        Toast.shared.show(WorkspaceMenu.refused, kind: .error)
      }
    }
  }

  private var visibleWorktrees: [Worktree] {
    let botHomes = Set(session.bots.bots.map(\.homeWorktreeId))
    let repoIds = Set(session.worktrees.map(\.repoId))
    let all = session.worktrees.filter {
      !botHomes.contains($0.id) && workspaceView.keeps($0, knownRepoIds: repoIds)
    }
    guard !query.isEmpty else { return all }
    let needle = query
    return all.filter { row in
      [row.displayName, row.branch, row.repo].contains { $0.range(of: needle, options: Self.searchOptions) != nil }
    }
  }

  private static let searchOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

  /// The key the desktop folds a section under (group-keys.ts).
  private func groupKey(_ section: Section) -> String {
    switch section {
    case .bots: "bots"
    case .project(let id): "repo:\(id)"
    case .lane(let key): key.split(separator: ":", maxSplits: 1).last.map(String.init) ?? key
    }
  }

  private func applySnapshot() {
    var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
    // A search narrows the bots to the ones it names, and drops the section when none match.
    let needle = query
    let bots = session.bots.bots.filter { needle.isEmpty || $0.name.range(of: needle, options: Self.searchOptions) != nil }
    let sorted = workspaceView.sorted(visibleWorktrees)
    if needle.isEmpty || !bots.isEmpty {
      snapshot.appendSections([.bots])
      snapshot.appendItems(
        bots.isEmpty
          ? [.botsEmpty]
          : bots.flatMap { foldedBots.contains($0.id) ? [Item.bot($0.id)] : [.bot($0.id), .botHome($0.id)] },
        toSection: .bots)
    }
    let roots = Worktree.lineage(sorted)
    let pinned = roots.filter { $0.entry.isPinned }
    let worktrees = roots.filter { !$0.entry.isPinned }
    placements.removeAll(keepingCapacity: true)
    foldedCounts.removeAll(keepingCapacity: true)
    let collapsed = workspaceView.collapsedGroups
    func needing(_ branch: LineageBranch<Worktree>) -> Int {
      branch.children.reduce(0) { $0 + ($1.entry.needsAttention ? 1 : 0) + needing($1) }
    }
    func size(_ branches: [LineageBranch<Worktree>]) -> Int { branches.reduce(0) { $0 + 1 + size($1.children) } }
    func append(_ branches: [LineageBranch<Worktree>], to section: Section) {
      snapshot.appendSections([section])
      // A search looks inside folded sections and parents.
      guard !needle.isEmpty || !collapsed.contains(groupKey(section)) else { return }
      var items: [Item] = []
      func visit(_ branch: LineageBranch<Worktree>, depth: Int) {
        let id = branch.entry.id
        items.append(.worktree(id))
        placements[id] = WorkspacePlacement(
          depth: depth, childCount: branch.children.count, childrenNeedingYou: needing(branch))
        guard !needle.isEmpty || !collapsed.contains(branch.entry.lineageGroupKey) else { return }
        for child in branch.children { visit(child, depth: depth + 1) }
      }
      let (shown, folded) = needle.isEmpty ? WorkspaceFold.split(branches) : (branches, [])
      for root in shown { visit(root, depth: 0) }
      if !folded.isEmpty {
        foldedCounts[section] = size(folded)
        if unfoldedSections.contains(section) { for root in folded { visit(root, depth: 0) } }
        items.append(.more(section))
      }
      snapshot.appendItems(items, toSection: section)
    }
    func lane(_ key: String, _ branches: [LineageBranch<Worktree>]) {
      guard !branches.isEmpty else { return }
      // Folder workspaces sit after the git ones.
      let ordered = branches.filter { !$0.entry.isFolderWorkspace } + branches.filter { $0.entry.isFolderWorkspace }
      append(ordered, to: .lane(key))
    }
    lane("pinned", pinned)
    switch workspaceView.groupBy {
    case "repo":
      for repoId in projectOrder(worktrees) {
        var branches = worktrees.filter { $0.entry.repoId == repoId }
        // A project's own checkout leads its group unless the order is manual (section-order.ts).
        if workspaceView.sortBy != "manual" {
          branches = branches.filter { $0.entry.isMainWorktree } + branches.filter { !$0.entry.isMainWorktree }
        }
        append(branches, to: .project(repoId))
      }
    case "workspace-status":
      for status in workspaceView.statuses {
        lane("status:\(status.id)", worktrees.filter { workspaceView.status(of: $0.entry) == status.id })
      }
    case "pr-status":
      for state in ["done", "in-review", "in-progress", "closed"] {
        lane("pr:\(state)", worktrees.filter { WorkspaceView.prLane(of: $0.entry) == state })
      }
    default:
      lane("all", worktrees)
    }
    showState(rows: sorted.count + bots.count, sections: roots.count + bots.count)
    snapshot.reconfigureItems(snapshot.itemIdentifiers)
    dataSource.apply(snapshot, animatingDifferences: view.window != nil) { [weak self] in self?.refreshHeaders() }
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
      search.button.title = String(localized: "common.noMatch.clearSearch", defaultValue: "Clear search")
      search.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.search.searchBar.text = "" }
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

  /// Projects in the host's order, or by their latest workspace activity.
  private func projectOrder(_ branches: [LineageBranch<Worktree>]) -> [String] {
    var order: [String] = []
    for branch in branches where !order.contains(branch.entry.repoId) { order.append(branch.entry.repoId) }
    guard workspaceView.projectOrderBy == "recent" else {
      let hostOrder = session.worktrees.map(\.repoId)
      return order.sorted { (hostOrder.firstIndex(of: $0) ?? 0) < (hostOrder.firstIndex(of: $1) ?? 0) }
    }
    func newest(_ branch: LineageBranch<Worktree>) -> Double {
      max(branch.entry.lastActivityAt ?? 0, branch.children.map(newest).max() ?? 0)
    }
    let latest = Dictionary(grouping: branches, by: \.entry.repoId).mapValues { $0.map(newest).max() ?? 0 }
    return order.sorted { (latest[$0] ?? 0) > (latest[$1] ?? 0) }
  }

  // MARK: Layout

  private func makeLayout() -> UICollectionViewLayout {
    UICollectionViewCompositionalLayout { [weak self] index, environment in
      var list = UICollectionLayoutListConfiguration(appearance: .plain)
      list.backgroundColor = Palette.bgBase
      list.headerMode = .supplementary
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
        configuration.bottomSeparatorVisibility = section == .bots || last ? .hidden : .visible
        configuration.topSeparatorVisibility = .hidden
        return configuration
      }
      list.trailingSwipeActionsConfigurationProvider = { indexPath in
        guard let self, case .worktree(let id) = self.dataSource.itemIdentifier(for: indexPath),
          let worktree = self.session.worktree(id: id), !worktree.isBotHome
        else { return nil }
        return WorkspaceMenu(session: self.session, worktree: worktree, presenter: self).swipeActions()
      }
      return NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
    }
  }

  private func configureDataSource() {
    let worktreeCell = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, id in
      guard let self, let worktree = self.session.worktree(id: id) else { return }
      // Grouped by project, the heading already names the project.
      let projectName =
        self.workspaceView.groupBy == "repo" ? (self.session.repo(id: worktree.repoId)?.displayName ?? worktree.repo) : nil
      let placement = self.placements[id]
      var configuration = SimpleWorkspaceRowConfiguration(worktree: worktree, projectName: projectName)
      configuration.depth = placement?.depth ?? 0
      configuration.childCount = placement?.childCount ?? 0
      configuration.childrenNeedingYou = placement?.childrenNeedingYou ?? 0
      configuration.childrenCollapsed = self.workspaceView.collapsedGroups.contains(worktree.lineageGroupKey)
      configuration.dimmed = self.session.connectionState != .connected
      if configuration.childCount > 0, self.query.isEmpty {
        configuration.onToggleChildren = { [weak self] in self?.toggleGroup(worktree.lineageGroupKey) }
      }
      cell.contentConfiguration = configuration
      var background = UIBackgroundConfiguration.listCell()
      // The workspace open on the desktop.
      background.backgroundColor = worktree.isActive ? Palette.bgPanel : Palette.bgBase
      cell.backgroundConfiguration = background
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
    let botsEmptyCell = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { cell, _, _ in
      cell.contentConfiguration = NoteRowConfiguration(
        text: String(localized: "bots.list.noBotsYet", defaultValue: "No bots yet"),
        insets: NSDirectionalEdgeInsets(top: 2, leading: Spacing.lg, bottom: Spacing.sm, trailing: Spacing.lg))
      var background = UIBackgroundConfiguration.listCell()
      background.backgroundColor = Palette.bgBase
      cell.backgroundConfiguration = background
    }
    let configureHeader = { [weak self] (header: WorkspaceSectionHeader, indexPath: IndexPath) in
      guard let self, let section = self.dataSource.sectionIdentifier(for: indexPath.section) else { return }
      switch section {
      case .bots:
        header.configureBots(count: self.session.bots.bots.count) { [weak self] in self?.newBot() }
      case .project(let repoId):
        let name = self.session.repo(id: repoId)?.displayName ?? self.session.worktrees.first { $0.repoId == repoId }?.repo ?? repoId
        header.configure(title: name, collapsed: self.workspaceView.collapsedGroups.contains(self.groupKey(section))) {
          [weak self] in self?.toggle(section)
        }
      case .lane(let key):
        header.configure(
          title: self.laneTitle(key), collapsed: self.workspaceView.collapsedGroups.contains(self.groupKey(section))
        ) { [weak self] in self?.toggle(section) }
      }
    }
    self.configureHeader = configureHeader
    let header = UICollectionView.SupplementaryRegistration<WorkspaceSectionHeader>(
      elementKind: UICollectionView.elementKindSectionHeader
    ) { header, _, indexPath in configureHeader(header, indexPath) }
    let botCell = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, id in
      guard let self, let bot = self.session.bots.bots.first(where: { $0.id == id }) else { return }
      var configuration = BotRowConfiguration.make(bot: bot, session: self.session, showHost: false)
      configuration.unfolded = !self.foldedBots.contains(id)
      configuration.onToggle = { [weak self] in self?.toggleBot(id) }
      cell.contentConfiguration = configuration
      var background = UIBackgroundConfiguration.listCell()
      background.backgroundColor = Palette.bgBase
      cell.backgroundConfiguration = background
    }
    let homeCell = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, id in
      guard let self, let bot = self.session.bots.bots.first(where: { $0.id == id }) else { return }
      cell.contentConfiguration = BotHomeChatRowConfiguration(
        updatedAt: BotRowConfiguration.make(bot: bot, session: self.session, showHost: false).updatedAt)
      var background = UIBackgroundConfiguration.listCell()
      background.backgroundColor = Palette.bgBase
      cell.backgroundConfiguration = background
    }
    dataSource = UICollectionViewDiffableDataSource(collectionView: collection) { collection, indexPath, item in
      switch item {
      case .botHome(let id): collection.dequeueConfiguredReusableCell(using: homeCell, for: indexPath, item: id)
      case .bot(let id): collection.dequeueConfiguredReusableCell(using: botCell, for: indexPath, item: id)
      case .worktree(let id): collection.dequeueConfiguredReusableCell(using: worktreeCell, for: indexPath, item: id)
      case .more(let section): collection.dequeueConfiguredReusableCell(using: moreCell, for: indexPath, item: section)
      case .botsEmpty: collection.dequeueConfiguredReusableCell(using: botsEmptyCell, for: indexPath, item: item)
      }
    }
    dataSource.supplementaryViewProvider = { collection, _, indexPath in
      collection.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
    }
  }

  private func newWorkspace() {
    // Git projects only: a bot's home folder isn't somewhere to branch from.
    let botHomes = Set(session.bots.bots.map(\.homeWorktreeId))
    let repoIds = session.worktrees.filter { !$0.isFolderWorkspace && !botHomes.contains($0.id) }.map(\.repoId)
    let projects = session.repos.filter { repoIds.contains($0.id) }
    let session = session
    present(
      NewWorkspaceViewController.sheet(session: session, projects: projects.isEmpty ? session.repos : projects) {
        [weak self] id in
        self?.navigationController?.pushViewController(SessionViewController(session: session, worktreeId: id), animated: true)
      }, animated: true)
  }

  private func newBot() {
    let session = session
    present(
      NewBotViewController.sheet(session: session) { [weak self] bot in
        BotDirectory.open(bot, in: session, from: self?.navigationController)
      }, animated: true)
  }

  private func laneTitle(_ key: String) -> String {
    switch key {
    case "pinned": return String(localized: "worktree.workspaceListSections.pinned", defaultValue: "Pinned")
    case "all": return String(localized: "worktree.workspaceListSections.all", defaultValue: "All")
    case "pr:done": return String(localized: "worktree.workspaceListSections.done", defaultValue: "Done")
    case "pr:in-review": return String(localized: "worktree.workspaceListSections.inReview", defaultValue: "In review")
    case "pr:in-progress": return String(localized: "worktree.workspaceListSections.inProgress", defaultValue: "In progress")
    case "pr:closed": return String(localized: "worktree.workspaceListSections.closed", defaultValue: "Closed")
    default:
      let id = String(key.dropFirst("status:".count))
      return workspaceView.statuses.first { $0.id == id }.map(WorkspaceMenu.statusLabel) ?? id
    }
  }

  private func toggle(_ section: Section) { toggleGroup(groupKey(section)) }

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

  private func toggleBot(_ id: String) {
    if foldedBots.contains(id) { foldedBots.remove(id) } else { foldedBots.insert(id) }
    applySnapshot()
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
    let host = [
      item(String(localized: "hostScreen.hostListActionSheetActions.editComputer", defaultValue: "Edit computer"), .edit3, needsConnection: false) {
        $0.push(EditHostViewController(session: $0.session))
      },
      item(
        String(localized: "hostScreen.hostListActionSheetActions.networkDiagnostics", defaultValue: "Network diagnostics"), .activity,
        needsConnection: false
      ) { $0.push(NetworkDiagnosticsViewController(session: $0.session)) },
    ]
    var groups = [UIMenu(options: .displayInline, children: navigation), UIMenu(options: .displayInline, children: host)]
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

  private func open(_ worktree: Worktree) {
    session.markArrived(worktree)
    navigationController?.pushViewController(SessionViewController(session: session, worktreeId: worktree.id), animated: true)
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
      if let worktree = session.worktree(id: id) { open(worktree) }
    case .bot(let id), .botHome(let id):
      if let bot = session.bots.bots.first(where: { $0.id == id }) {
        BotDirectory.open(bot, in: session, from: navigationController)
      }
    case .more(let section):
      if unfoldedSections.remove(section) == nil { unfoldedSections.insert(section) }
      applySnapshot()
    default:
      break
    }
  }

  func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
    switch dataSource.itemIdentifier(for: indexPath) {
    case .worktree, .bot, .botHome, .more: return true
    default: return false
    }
  }

  func collectionView(
    _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard let indexPath = indexPaths.first, case .worktree(let id) = dataSource.itemIdentifier(for: indexPath),
      let worktree = session.worktree(id: id), !worktree.isBotHome
    else { return nil }
    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
      guard let self else { return nil }
      return WorkspaceMenu(session: session, worktree: worktree, presenter: self).menu()
    }
  }
}

extension HostViewController: LaunchPlaceProviding {
  var launchPlace: URL? { openLink(session) }
}
