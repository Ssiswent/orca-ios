import OrcaCore
import UIKit

/// The Sessions tab's Workspaces (home/workspaces/MobileHomeWorkspaces.tsx): every connected computer's workspaces, in
/// the sections and rows of one computer's own list, with options that stay on this phone.
final class HomeWorkspacesViewController: UIViewController, OpenRowList {
  private enum Item: Hashable {
    case workspace(String)
    /// The quiet workspaces a section folds away.
    case more(section: String)
  }

  /// The tab this list is shown in; pages open on its stack.
  private unowned let page: UIViewController
  private let model = AppModel.shared
  private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: layout())
  private var dataSource: UICollectionViewDiffableDataSource<String, Item>!
  private var options = HomeWorkspaceView(stored: UserDefaults.standard.data(forKey: "orca.home.workspaces"))
  private var rows: [String: WorkspacePlan.Row] = [:]
  private var sections: [String: WorkspacePlan.Section] = [:]
  private var unfoldedSections: Set<String> = []
  private var namesComputer = false
  private var clock: Task<Void, Never>?
  private var configureHeader: ((WorkspaceSectionHeader, IndexPath) -> Void)?
  /// Bot homes are the bots' own, listed with them.
  private var sources: [WorkspacePlan.Source] = []
  private var query = ""
  /// Called when the count of filters in force changes.
  var onFiltersChange: (() -> Void)?

  init(page: UIViewController) {
    self.page = page
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func search(_ text: String) {
    guard text != query else { return }
    query = text
    setNeedsUpdateProperties()
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    collection.backgroundColor = Palette.bgBase
    collection.delegate = self
    collection.keyboardDismissMode = .onDrag
    collection.refreshControl = UIRefreshControl(
      frame: .zero,
      primaryAction: UIAction { [weak self] _ in
        Task {
          await AgentHome.refresh()
          self?.collection.refreshControl?.endRefreshing()
        }
      })
    view.addSubview(collection)
    collection.pin(to: view)
    configureDataSource()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    setNeedsUpdateProperties()
    // Times move on, and a workspace folds away once it has been quiet for two days.
    clock = Task { [weak self] in
      while (try? await Task.sleep(for: .seconds(60))) != nil { self?.setNeedsUpdateProperties() }
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    clock?.cancel()
  }

  // MARK: Data

  private var computers: [String] { model.orderedHosts.map(\.id.uuidString) }

  private func session(_ source: String) -> HostSession? { UUID(uuidString: source).flatMap { model.session(for: $0) } }

  var activeFilterCount: Int { options.activeFilterCount(of: computers) }

  override func updateProperties() {
    super.updateProperties()
    let reached = HostServers.reached()
    sources = options.shown(of: computers).flatMap { id -> [WorkspacePlan.Source] in
      guard let session = session(id), session.connectionState == .connected, session.hasLiveWorktrees else { return [] }
      // Its own WSL distros hold its projects; a paired server is a computer of its own.
      let distros = reached.filter { $0.computer === session && $0.server.server?.wslDistro != nil && $0.server.hasLiveWorktrees }
      return [source(session, groups: session.projectGroups)] + distros.map { source($0.server, groups: [], computer: id) }
    }
    var kept = options.kept(sources)
    if !query.isEmpty {
      for index in kept.indices { kept[index].rows = kept[index].matching(query) }
    }
    // One computer's name on every row tells nothing.
    let flat = WorkspaceOptionsViewController.isFlat
    namesComputer = Set(kept.filter { !$0.rows.isEmpty }.map { $0.computer ?? $0.id }).count > 1 && (flat || !options.groupByComputer)
    let plan = WorkspacePlan(kept, view: options.view, searching: !query.isEmpty, groupBySource: options.groupByComputer, flat: flat)
    sections = Dictionary(plan.sections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    rows = [:]
    var snapshot = NSDiffableDataSourceSnapshot<String, Item>()
    for section in plan.sections {
      let shown = section.rows + (unfoldedSections.contains(section.id) ? section.folded : [])
      for row in shown { rows[row.id] = row }
      snapshot.appendSections([section.id])
      snapshot.appendItems(shown.map { .workspace($0.id) }, toSection: section.id)
      if section.foldedCount > 0 { snapshot.appendItems([.more(section: section.id)], toSection: section.id) }
    }
    let moves = dataSource.snapshot().itemIdentifiers != snapshot.itemIdentifiers
    snapshot.reconfigureItems(snapshot.itemIdentifiers)
    dataSource.apply(snapshot, animatingDifferences: view.window != nil) { [weak self] in
      guard let self else { return }
      refreshHeaders()
      // A row that moved in the same update isn't drawn again by it.
      if moves { dataSource.redraw(collection) }
    }
    collection.backgroundView = plan.sections.isEmpty ? emptyState() : nil
  }

  private func source(_ session: HostSession, groups: [ProjectGroup], computer: String? = nil) -> WorkspacePlan.Source {
    let homes = Set(session.bots.bots.map(\.homeWorktreeId))
    return WorkspacePlan.Source(
      id: session.host.id.uuidString, rows: session.worktrees.filter { !$0.isArchived && !homes.contains($0.id) },
      repos: session.repos, groups: groups, computer: computer)
  }

  private func change(_ edit: (inout HomeWorkspaceView) -> Void) {
    edit(&options)
    UserDefaults.standard.set(options.stored, forKey: "orca.home.workspaces")
    setNeedsUpdateProperties()
    onFiltersChange?()
  }

  private func emptyState() -> UIView {
    let none = String(localized: "homeWorkspaces.emptyTitle", defaultValue: "No workspaces")
    if !model.loaded { return UIView() }
    if model.hosts.isEmpty {
      return HomeListState.view(
        none, String(localized: "homeWorkspaces.pairComputer", defaultValue: "Pair a computer to see its workspaces here."))
    }
    if sources.isEmpty {
      let shown = options.shown(of: computers).compactMap(session)
      if shown.contains(where: { $0.connectionState == .connected ? $0.loadError == nil : HomeListState.isReaching($0) }) {
        return HomeListState.view(String(localized: "homeWorkspaces.loading", defaultValue: "Loading workspaces…"), loading: true)
      }
      return HomeListState.view(
        String(localized: "agents.list.noComputerTitle", defaultValue: "No computer connected"),
        String(localized: "homeWorkspaces.noComputerBody", defaultValue: "Workspaces show up here once a computer connects."))
    }
    if !query.isEmpty {
      return HomeListState.view(String(localized: "homeWorkspaces.noMatches", defaultValue: "No workspaces match “\(query)”"))
    }
    if activeFilterCount > 0 {
      return HomeListState.view(
        String(localized: "homeWorkspaces.filteredTitle", defaultValue: "No workspaces match these filters"),
        action: (
          String(localized: "homeWorkspaces.clearFilters", defaultValue: "Clear filters"),
          { [weak self] in
            self?.change {
              $0.view = $0.view.cleared
              $0.visibleComputers = nil
            }
          }
        ))
    }
    return HomeListState.view(
      none, String(localized: "homeWorkspaces.emptyBody", defaultValue: "Create a workspace and it shows up here."))
  }

  func optionsSheet() -> UIViewController {
    var projects: [WorkspaceOptionsViewController.Project] = []
    for source in sources {
      let session = session(source.id)
      for row in source.rows where !row.isFolderWorkspace {
        let id = WorkspacePlan.key(row.repoId, in: source.id)
        guard !projects.contains(where: { $0.id == id }) else { continue }
        let name = session?.repo(id: row.repoId)?.displayName ?? row.repo
        projects.append(
          .init(id: id, name: sources.count > 1 ? "\(name) · \(session?.name ?? "")" : name, color: session?.repo(id: row.repoId)?.badgeColor))
      }
    }
    let choices = model.orderedHosts.map { OptionChoice(id: $0.id.uuidString, title: model.session(for: $0.id)?.name ?? $0.name) }
    return WorkspaceOptionsViewController.sheet(
      view: options.view, projects: projects, hasOtherDevices: sources.contains { $0.rows.contains(where: \.otherClient) },
      computers: .init(choices: choices, shown: options.shown(of: computers), groups: options.groupByComputer) { [weak self] shown, groups in
        self?.change {
          $0.visibleComputers = shown
          $0.groupByComputer = groups
        }
      }
    ) { [weak self] view in
      // The sheet holds the folds it opened with; the ones on screen are newer.
      self?.change {
        let folds = $0.view.collapsedGroups
        $0.view = view
        $0.view.collapsedGroups = folds
      }
    }
  }

  private func toggle(_ key: String) {
    Haptics.select()
    change { if $0.view.collapsedGroups.remove(key) == nil { $0.view.collapsedGroups.insert(key) } }
  }

  // MARK: List

  private func layout() -> UICollectionViewLayout {
    var list = UICollectionLayoutListConfiguration(appearance: .plain)
    list.backgroundColor = Palette.bgBase
    list.headerMode = .supplementary
    list.itemSeparatorHandler = { [weak self] path, configuration in
      var configuration = configuration
      configuration.color = Palette.borderSubtle
      configuration.bottomSeparatorInsets.leading = SimpleWorkspaceRowView.textInset
      if let row = self?.row(at: path) {
        configuration.bottomSeparatorInsets.leading += SimpleWorkspaceRowView.indent(depth: row.depth)
      }
      configuration.bottomSeparatorInsets.trailing = 0
      let last = path.item == (self?.collection.numberOfItems(inSection: path.section) ?? 0) - 1
      configuration.bottomSeparatorVisibility = last ? .hidden : .visible
      configuration.topSeparatorVisibility = .hidden
      return configuration
    }
    list.trailingSwipeActionsConfigurationProvider = { [weak self] path in self?.menu(at: path)?.swipeActions() }
    return UICollectionViewCompositionalLayout.list(using: list)
  }

  private func row(at path: IndexPath) -> WorkspacePlan.Row? {
    guard case .workspace(let id) = dataSource.itemIdentifier(for: path) else { return nil }
    return rows[id]
  }

  private func menu(at path: IndexPath) -> WorkspaceMenu? {
    guard let row = row(at: path), let session = session(row.source) else { return nil }
    return WorkspaceMenu(session: session, worktree: row.worktree, presenter: page)
  }

  private func refreshHeaders() {
    let kind = UICollectionView.elementKindSectionHeader
    for path in collection.indexPathsForVisibleSupplementaryElements(ofKind: kind) {
      if let header = collection.supplementaryView(forElementKind: kind, at: path) as? WorkspaceSectionHeader { configureHeader?(header, path) }
    }
  }

  private func title(of section: WorkspacePlan.Section) -> String {
    let first = section.rows.first ?? section.folded.first
    if section.id.hasPrefix("computer:") { return session(String(section.id.dropFirst(9)))?.name ?? "" }
    guard section.id.hasPrefix("repo:") else { return WorkspaceSectionHeader.laneTitle(section.id, statuses: options.view.statuses) }
    if let first { return session(first.source)?.repo(id: first.worktree.repoId)?.displayName ?? first.worktree.repo }
    // A folded section carries no rows to name it by.
    let parts = section.id.dropFirst(5).split(separator: "|", maxSplits: 1).map(String.init)
    guard parts.count == 2, let session = session(parts[0]) else { return "" }
    return session.repo(id: parts[1])?.displayName ?? session.worktrees.first { $0.repoId == parts[1] }?.repo ?? parts[1]
  }

  private func configureDataSource() {
    let cell = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, id in
      guard let self, let row = self.rows[id], let session = self.session(row.source) else { return }
      let worktree = row.worktree
      let byProject = !WorkspaceOptionsViewController.isFlat && self.options.view.groupBy == "repo" && !self.options.groupByComputer && !worktree.isPinned
      var configuration = SimpleWorkspaceRowConfiguration(
        worktree: worktree, projectName: byProject ? session.repo(id: worktree.repoId)?.displayName ?? worktree.repo : nil)
      configuration.computer = self.namesComputer ? (session.computer ?? session).name : nil
      configuration.depth = row.depth
      configuration.childCount = row.childCount
      configuration.childrenNeedingYou = row.childrenNeedingYou
      configuration.childrenCollapsed = row.childrenCollapsed
      if row.childCount > 0, self.query.isEmpty {
        configuration.onToggleChildren = { [weak self] in self?.toggle(row.foldKey) }
      }
      cell.contentConfiguration = configuration
      cell.backgroundConfiguration = self.rowBackground(isOpen: self.isOpen(workspace: worktree.id, on: session))
    }
    let moreCell = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, id in
      guard let self else { return }
      let open = self.unfoldedSections.contains(id)
      cell.contentConfiguration = MoreRowConfiguration(
        title: open
          ? String(localized: "homeWorkspaces.simple.showFewer", defaultValue: "Show fewer")
          : String.localizedStringWithFormat(
            String(localized: "homeWorkspaces.simple.more", defaultValue: "%1$lld more"), self.sections[id]?.foldedCount ?? 0),
        open: open)
      cell.backgroundConfiguration = self.rowBackground()
    }
    let configureHeader = { [weak self] (header: WorkspaceSectionHeader, path: IndexPath) in
      guard let self, let id = self.dataSource.sectionIdentifier(for: path.section), let section = self.sections[id] else { return }
      header.configure(title: self.title(of: section), collapsed: section.collapsed) { [weak self] in self?.toggle(section.foldKey) }
    }
    self.configureHeader = configureHeader
    let header = UICollectionView.SupplementaryRegistration<WorkspaceSectionHeader>(
      elementKind: UICollectionView.elementKindSectionHeader
    ) { header, _, path in configureHeader(header, path) }
    dataSource = UICollectionViewDiffableDataSource(collectionView: collection) { collection, path, item in
      switch item {
      case .workspace(let id): collection.dequeueConfiguredReusableCell(using: cell, for: path, item: id)
      case .more(let section): collection.dequeueConfiguredReusableCell(using: moreCell, for: path, item: section)
      }
    }
    dataSource.supplementaryViewProvider = { collection, _, path in
      collection.dequeueConfiguredReusableSupplementary(using: header, for: path)
    }
  }

  func showOpenRow() { if isViewLoaded { dataSource.redraw(collection) } }
}

extension HomeWorkspacesViewController: UICollectionViewDelegate {
  func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    collectionView.deselectItem(at: indexPath, animated: true)
    guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
    Haptics.select()
    switch item {
    case .workspace(let id):
      guard let row = rows[id], let session = session(row.source) else { return }
      session.markArrived(row.worktree)
      page.navigationController?.pushViewController(
        SessionViewController(session: session, worktreeId: row.worktree.id), animated: true)
    case .more(let section):
      if unfoldedSections.remove(section) == nil { unfoldedSections.insert(section) }
      setNeedsUpdateProperties()
    }
  }

  func collectionView(
    _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard let menu = indexPaths.first.flatMap(menu(at:)) else { return nil }
    return UIContextMenuConfiguration(actionProvider: { _ in menu.menu() })
  }
}
