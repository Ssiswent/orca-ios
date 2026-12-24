import OrcaCore
import UIKit

/// Sessions (home/tabs/MobileHomeAgentsTab.tsx): every desktop's agents, grouped and filtered as the user picks, each
/// section cut to its first rows until asked for more; or, on its other segment, every desktop's workspaces.
final class AgentsViewController: UIViewController, OpenRowList {
  private enum Item: Hashable {
    /// An agent, under its coordinator when it is one of its workers.
    case agent(String)
    case moreWorkers(String)
    case more(section: String)
    case clearAll
    case moreGroups
  }
  private static let groupsSection = "\u{0}groups"

  private let model = AppModel.shared
  private let home = AgentHome.shared
  private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: layout())
  private var dataSource: UICollectionViewDiffableDataSource<String, Item>!
  private let search = UISearchController(searchResultsController: nil)
  private lazy var segments = UISegmentedControl(items: [
    HomeTab.agents.title, String(localized: "homeSessions.segments.workspaces", defaultValue: "Workspaces"),
  ])
  private lazy var workspaces = HomeWorkspacesViewController(page: self)
  private var showsWorkspaces: Bool { segments.selectedSegmentIndex == 1 }
  private lazy var workspaceOptionsButton = UIBarButtonItem(
    image: Lucide.slidersHorizontal.image(size: 20, strokeWidth: 2),
    primaryAction: UIAction { [weak self] _ in
      guard let self else { return }
      topPresenter.present(workspaces.optionsSheet(), animated: true)
    })
  /// Below another page's crease: a row changes what is shown above instead of opening over it.
  var onOpen: ((HostSession, AgentListRow) -> Void)?
  private var query = ""
  private var options = AgentsViewController.savedOptions
  private var hostFilter: UUID?
  private var paging = AgentListPaging()
  private var disclosure = UserDefaults.standard.dictionary(forKey: "orca.agents.disclosure") as? [String: Bool] ?? [:]
  // Rebuilt with each snapshot, so cells read what they were given.
  private var list = AgentList(hosts: [], view: AgentListView(), query: "", now: 0) { _ in "" }
  private var window = AgentListWindow()
  private var rows: [String: (row: AgentListRow, workersOpen: Bool?, section: AgentListSection)] = [:]
  private var clock: Task<Void, Never>?
  private lazy var filterButton = UIBarButtonItem(
    image: Lucide.slidersHorizontal.image(size: 20, strokeWidth: 2),
    menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] in $0(self?.optionsMenu() ?? []) }]))
  private lazy var newButton = UIBarButtonItem(
    image: Lucide.plus.image(size: 20, strokeWidth: 2),
    menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] in $0(self.map { HomeStart(screen: $0).workspaceMenu(only: $0.showsWorkspaces ? nil : $0.hostFilter) } ?? []) }]))

  private static var savedOptions: AgentListView {
    get {
      UserDefaults.standard.data(forKey: "orca.agents.view").flatMap { try? JSONDecoder().decode(AgentListView.self, from: $0) }
        ?? AgentListView()
    }
    set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "orca.agents.view") }
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = HomeTab.agents.title
    view.backgroundColor = Palette.bgBase
    navigationItem.largeTitleDisplayMode = .inline
    segments.selectedSegmentIndex = 0
    segments.addAction(UIAction { [weak self] _ in self?.showSegment() }, for: .valueChanged)
    navigationItem.titleView = segments
    workspaces.onFiltersChange = { [weak self] in self?.setNeedsUpdateProperties() }
    search.searchResultsUpdater = self
    search.obscuresBackgroundDuringPresentation = false
    navigationItem.searchController = search
    navigationItem.preferredSearchBarPlacement = .integratedButton
    newButton.accessibilityLabel = String(localized: "home.bottomBar.newWorkspace", defaultValue: "New workspace")

    collection.backgroundColor = Palette.bgBase
    collection.delegate = self
    collection.refreshControl = UIRefreshControl(
      frame: .zero,
      primaryAction: UIAction { [weak self] _ in
        Task {
          await AgentHome.refresh()
          self?.collection.refreshControl?.endRefreshing()
          self?.restartPaging(keepsGroups: false)
        }
      })
    view.addSubview(collection)
    collection.pin(to: view)
    configureDataSource()
    showSegment()
  }

  /// Sessions, whichever segment was left open.
  func showSessions() {
    guard isViewLoaded, showsWorkspaces else { return }
    segments.selectedSegmentIndex = 0
    showSegment()
  }

  private func showSegment() {
    search.searchBar.text = nil
    search.searchBar.placeholder = showsWorkspaces
      ? String(localized: "homeWorkspaces.search", defaultValue: "Search workspaces")
      : String(localized: "homeSessions.search", defaultValue: "Search sessions")
    query = ""
    collection.isHidden = showsWorkspaces
    if showsWorkspaces, workspaces.parent == nil {
      addChild(workspaces)
      view.addSubview(workspaces.view)
      workspaces.view.pin(to: view)
      workspaces.didMove(toParent: self)
    } else if !showsWorkspaces, workspaces.parent != nil {
      workspaces.search("")
      workspaces.willMove(toParent: nil)
      workspaces.view.removeFromSuperview()
      workspaces.removeFromParent()
    }
    setNeedsUpdateProperties()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    setNeedsUpdateProperties()
    // Ages move, and a silent terminal's state goes stale, without anything arriving.
    clock = Task { [weak self] in
      while (try? await Task.sleep(for: .seconds(60))) != nil { self?.setNeedsUpdateProperties() }
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    clock?.cancel()
  }

  override func updateProperties() {
    super.updateProperties()
    if let hostFilter, model.session(for: hostFilter) == nil { self.hostFilter = nil }
    let hosts = home.hosts(only: hostFilter)
    let searching = !query.isEmpty
    list = AgentList(
      hosts: hosts, view: options, query: query, now: AgentHome.now, pending: home.writes.pending, typeLabel: AgentHome.typeLabel)
    window = paging.window(list.sections, groupBy: options.groupBy, searching: searching, disclosure: disclosure)

    rows = [:]
    var snapshot = NSDiffableDataSourceSnapshot<String, Item>()
    for section in window.sections {
      snapshot.appendSections([section.id])
      var items: [Item] = []
      for item in section.items {
        switch item {
        case .row(let row, let coordinator, let workersOpen):
          let key = coordinator.map { "\($0)>\(row.id)" } ?? row.id
          rows[key] = (row, workersOpen, section.section)
          items.append(.agent(key))
        case .moreWorkers(let coordinator, _): items.append(.moreWorkers(coordinator))
        }
      }
      if section.remaining > 0, !searching { items.append(.more(section: section.id)) }
      if section.section.kind == .status(.done), section.open, list.rows.contains(where: Self.isFinished) { items.append(.clearAll) }
      snapshot.appendItems(items, toSection: section.id)
    }
    if window.groupsRemaining > 0 {
      snapshot.appendSections([Self.groupsSection])
      snapshot.appendItems([.moreGroups])
    }
    snapshot.reconfigureItems(snapshot.itemIdentifiers)
    dataSource.apply(snapshot, animatingDifferences: view.window != nil)
    refreshHeaders()

    collection.backgroundView = window.sections.isEmpty ? emptyState() : nil
    let filterButton = showsWorkspaces ? workspaceOptionsButton : filterButton
    navigationItem.rightBarButtonItems = HomeStart.connected.isEmpty ? [filterButton] : [filterButton, newButton]
    let active = showsWorkspaces ? workspaces.activeFilterCount : activeFilters
    filterButton.badge = active > 0 ? .count(active) : nil
    filterButton.accessibilityLabel = active > 0
      ? String(localized: "agents.filterSheet.activeLabel", defaultValue: "Filter, \(active) active")
      : showsWorkspaces
        ? String(localized: "hostScreen.hostBottomBar.workspaceOptions", defaultValue: "Workspace options")
        : String(localized: "agents.filterSheet.title", defaultValue: "Filter")
  }

  private var activeFilters: Int {
    let plain = AgentListView()
    return [options.groupBy != plain.groupBy, options.showWorkers != plain.showWorkers, options.unreadOnly, hostFilter != nil].count { $0 }
  }

  private static func isFinished(_ row: AgentListRow) -> Bool {
    row.clearable && (row.state.group == .done || row.state.group == .idle)
  }

  private func emptyState() -> UIView {
    if !model.loaded || model.hosts.isEmpty {
      guard model.loaded else { return UIView() }
      return HomeListState.view(
        String(localized: "homeSessions.emptyTitle", defaultValue: "No sessions yet"),
        String(localized: "homeSessions.pairComputer", defaultValue: "Pair a computer to see its sessions here."))
    }
    if !query.isEmpty {
      return HomeListState.view(String(localized: "homeSessions.noMatches", defaultValue: "No sessions match “\(query)”"))
    }
    if !list.anyLive {
      let sessions = model.sessions.values.filter { hostFilter == nil || $0.host.id == hostFilter }
      if sessions.contains(where: { $0.connectionState == .connected || HomeListState.isReaching($0) }) {
        return HomeListState.view(String(localized: "homeSessions.loading", defaultValue: "Loading sessions…"), loading: true)
      }
      return HomeListState.view(
        String(localized: "agents.list.noComputerTitle", defaultValue: "No computer connected"),
        String(localized: "homeSessions.noComputerBody", defaultValue: "Sessions show up here once a computer connects."))
    }
    if options.unreadOnly {
      return HomeListState.view(String(localized: "activity.empty.noUnread", defaultValue: "No unread activity"))
    }
    return HomeListState.view(
      String(localized: "homeSessions.emptyTitle", defaultValue: "No sessions yet"),
      String(localized: "homeSessions.emptyBody", defaultValue: "Start an agent and its session shows up here."))
  }

  // MARK: List

  private func layout() -> UICollectionViewLayout {
    UICollectionViewCompositionalLayout { [weak self] index, environment in
      var list = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
      list.backgroundColor = Palette.bgBase
      let id = self?.dataSource?.sectionIdentifier(for: index)
      list.headerMode = id == Self.groupsSection ? .none : .supplementary
      list.separatorConfiguration.color = Palette.borderSubtle
      list.leadingSwipeActionsConfigurationProvider = { path in self?.row(at: path).flatMap(AgentRowActions.readSwipe) }
      list.trailingSwipeActionsConfigurationProvider = { path in self?.row(at: path).flatMap(AgentRowActions.clearSwipe(for:)) }
      let section = NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
      section.contentInsetsReference = .safeArea
      section.contentInsets.leading = Spacing.lg
      section.contentInsets.trailing = Spacing.lg
      return section
    }
  }

  private func row(at path: IndexPath) -> AgentListRow? {
    guard case .agent(let key) = dataSource.itemIdentifier(for: path) else { return nil }
    return rows[key]?.row
  }

  func showOpenRow() { if isViewLoaded { dataSource.redraw(collection) } }

  private func configureDataSource() {
    let cell = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, key in
      guard let self, let (row, workersOpen, section) = self.rows[key] else { return }
      let bot = section.footerNamesAgent ? nil : self.home.bot(of: row)
      let place = [
        section.footerNamesAgent ? row.typeLabel : bot?.name ?? row.workspaceName,
        section.hostName == nil && !section.footerNamesAgent ? row.host(namingComputer: section.namesDesktop) : nil,
      ]
      cell.contentConfiguration = AgentCardConfiguration(
        row: row, place: place.compactMap { $0 }.joined(separator: " · "), bot: bot, workersOpen: workersOpen
      ) { [weak self] in self?.toggle(AgentListPaging.workersKey(row.id), open: workersOpen == true) }
      cell.backgroundConfiguration = self.rowBackground(Palette.bgPanel, isOpen: self.isOpen(agent: row))
    }
    let actionCell = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { [weak self] cell, _, item in
      var content = UIListContentConfiguration.valueCell()
      let words = self?.words(for: item)
      content.text = words?.title
      content.secondaryText = words?.aside
      content.textProperties.font = .systemFont(ofSize: 14, weight: .medium)
      content.textProperties.color = Palette.accentBlue
      content.secondaryTextProperties.font = .systemFont(ofSize: 13)
      content.secondaryTextProperties.color = Palette.textMuted
      cell.contentConfiguration = content
      cell.backgroundConfiguration = self?.rowBackground(Palette.bgPanel)
      cell.accessibilityTraits = .button
    }
    let header = UICollectionView.SupplementaryRegistration<AgentSectionHeader>(
      elementKind: UICollectionView.elementKindSectionHeader
    ) { [weak self] header, _, path in self?.configure(header, at: path.section) }
    dataSource = UICollectionViewDiffableDataSource(collectionView: collection) { collection, path, item in
      if case .agent(let key) = item { return collection.dequeueConfiguredReusableCell(using: cell, for: path, item: key) }
      return collection.dequeueConfiguredReusableCell(using: actionCell, for: path, item: item)
    }
    dataSource.supplementaryViewProvider = { collection, _, path in
      collection.dequeueConfiguredReusableSupplementary(using: header, for: path)
    }
  }

  private func words(for item: Item) -> (title: String, aside: String?) {
    func more(_ remaining: Int) -> (String, String?) {
      let shown = "\(min(remaining, AgentListPaging.page))"
      let left = "\(remaining)"
      return (
        String(localized: "agents.list.showMore", defaultValue: "Show \(shown) more"),
        remaining > AgentListPaging.page ? String(localized: "agents.list.remaining", defaultValue: "\(left) remaining") : nil
      )
    }
    switch item {
    case .agent: return ("", nil)
    case .moreWorkers(let coordinator):
      for case .moreWorkers(coordinator, let remaining) in window.sections.flatMap(\.items) { return more(remaining) }
      return more(0)
    case .more(let id): return more(window.sections.first { $0.id == id }?.remaining ?? 0)
    case .clearAll: return (String(localized: "agents.sections.clearAll", defaultValue: "Clear all"), nil)
    case .moreGroups:
      let count = window.groupsRemaining
      return switch options.groupBy {
      case .project: (String(localized: "agents.list.showMoreProjects", defaultValue: "Show \(count) more projects"), nil)
      case .agent: (String(localized: "agents.list.showMoreAgents", defaultValue: "Show \(count) more agents"), nil)
      case .desktop: (String(localized: "agents.list.showMoreComputers", defaultValue: "Show \(count) more computers"), nil)
      case .workspace, .status: (String(localized: "agents.list.showMoreWorkspaces", defaultValue: "Show \(count) more workspaces"), nil)
      }
    }
  }

  private func refreshHeaders() {
    for path in collection.indexPathsForVisibleSupplementaryElements(ofKind: UICollectionView.elementKindSectionHeader) {
      if let header = collection.supplementaryView(forElementKind: UICollectionView.elementKindSectionHeader, at: path) as? AgentSectionHeader {
        configure(header, at: path.section)
      }
    }
  }

  private func configure(_ header: AgentSectionHeader, at index: Int) {
    guard let id = dataSource.sectionIdentifier(for: index), let entry = window.sections.first(where: { $0.id == id }) else { return }
    let section = entry.section
    header.show(
      title: Self.title(of: section), count: section.rows.count, needsYou: entry.needsYou,
      aside: section.lastSeen.flatMap(Self.lastSeen) ?? section.hostName, open: entry.disclosureKey == nil ? nil : entry.open
    ) { [weak self] in
      guard let key = entry.disclosureKey else { return }
      if !entry.open { self?.paging.opened(entry.id) }
      self?.toggle(key, open: entry.open)
    }
  }

  private static func title(of section: AgentListSection) -> String {
    switch section.kind {
    case .status(.needsYou): String(localized: "agents.sections.needsYou", defaultValue: "Needs you")
    case .status(.failed): String(localized: "agents.sections.failed", defaultValue: "Failed")
    case .status(.working): String(localized: "agents.sections.working", defaultValue: "Working")
    case .status(.done): String(localized: "agents.sections.done", defaultValue: "Done")
    case .status(.idle): String(localized: "agents.sections.idle", defaultValue: "Idle")
    case .search: String(localized: "agents.sections.results", defaultValue: "Results")
    case .workspace, .project, .agent, .desktop: section.title
    }
  }

  private static func lastSeen(_ seen: (offline: Bool, at: Date?)) -> String? {
    guard let at = seen.at else {
      return seen.offline ? String(localized: "agents.sections.offline", defaultValue: "Offline") : nil
    }
    guard at.timeIntervalSinceNow < -60, let ago = RelativeTime.short(at.timeIntervalSince1970 * 1000) else {
      return seen.offline
        ? String(localized: "agents.sections.offlineSeenJustNow", defaultValue: "Offline · seen just now")
        : String(localized: "agents.sections.seenJustNow", defaultValue: "Seen just now")
    }
    return seen.offline
      ? String(localized: "agents.sections.offlineSeenAgo", defaultValue: "Offline · seen \(ago) ago")
      : String(localized: "agents.sections.seenAgo", defaultValue: "Seen \(ago) ago")
  }

  private func toggle(_ key: String, open: Bool) {
    Haptics.select()
    disclosure[key] = !open
    // Which coordinators are unfolded is only for this visit.
    UserDefaults.standard.set(disclosure.filter { $0.key.hasPrefix("agents:section:") || $0.key.hasPrefix("agents:idle:") }, forKey: "orca.agents.disclosure")
    setNeedsUpdateProperties()
  }

  private func restartPaging(keepsGroups: Bool) {
    paging.reset(keepsGroups: keepsGroups)
    setNeedsUpdateProperties()
  }

  // MARK: Options

  private func change(_ edit: (inout AgentListView) -> Void) {
    edit(&options)
    Self.savedOptions = options
    restartPaging(keepsGroups: false)
  }

  private func optionsMenu() -> [UIMenuElement] {
    let hosts = model.orderedHosts
    let groupings: [(AgentListView.GroupBy, String)] = [
      (.status, String(localized: "agents.groupBy.status", defaultValue: "Status")),
      (.workspace, String(localized: "agents.groupBy.workspace", defaultValue: "Workspace")),
      (.project, String(localized: "agents.groupBy.project", defaultValue: "Project")),
      (.agent, String(localized: "agents.groupBy.agent", defaultValue: "Agent")),
      (.desktop, String(localized: "agents.groupBy.computer", defaultValue: "Computer")),
    ]
    let groupBy = UIMenu(
      title: String(localized: "agents.options.groupBy", defaultValue: "Group by"), subtitle: groupings.first { $0.0 == options.groupBy }?.1,
      image: Lucide.layers.image(size: 18), options: .singleSelection,
      children: groupings.filter { $0.0 != .desktop || hosts.count > 1 || options.groupBy == .desktop }.map { choice, title in
        UIAction(title: title, state: options.groupBy == choice ? .on : .off) { [weak self] _ in self?.change { $0.groupBy = choice } }
      })
    var filters: [UIMenuElement] = [groupBy]
    if hosts.count > 1 || hostFilter != nil {
      let all = UIAction(
        title: String(localized: "agents.filterSheet.allComputers", defaultValue: "All computers"), state: hostFilter == nil ? .on : .off
      ) { [weak self] _ in self?.show(only: nil) }
      let each = hosts.map { host in
        UIAction(title: model.session(for: host.id)?.name ?? host.name, state: hostFilter == host.id ? .on : .off) { [weak self] _ in
          self?.show(only: host.id)
        }
      }
      filters.append(
        UIMenu(
          title: String(localized: "agents.filterSheet.computer", defaultValue: "Computer"),
          subtitle: hostFilter.flatMap { model.session(for: $0)?.name }, image: Lucide.monitor.image(size: 18), options: .singleSelection,
          children: [all] + each))
    }
    let show = [
      UIAction(
        title: String(localized: "agents.options.showWorkers", defaultValue: "Show worker agents"), state: options.showWorkers ? .on : .off
      ) { [weak self] _ in self?.change { $0.showWorkers.toggle() } },
      UIAction(
        title: String(localized: "agents.options.unreadOnly", defaultValue: "Unread only"), state: options.unreadOnly ? .on : .off
      ) { [weak self] _ in self?.change { $0.unreadOnly.toggle() } },
    ]
    var elements: [UIMenuElement] = [
      UIMenu(options: .displayInline, children: filters), UIMenu(options: .displayInline, children: show),
    ]
    if activeFilters > 0 {
      elements.append(
        UIAction(title: String(localized: "agents.filterSheet.reset", defaultValue: "Reset"), image: Lucide.rotateCcw.image(size: 18)) {
          [weak self] _ in
          self?.hostFilter = nil
          self?.change { $0 = AgentListView() }
        })
    }
    let unread = list.rows.filter { $0.unread == true && !$0.offline }
    let finished = list.rows.filter { Self.isFinished($0) && !$0.offline }
    elements.append(
      UIMenu(
        options: .displayInline,
        children: [
          UIAction(
            title: String(localized: "agents.options.markAllRead", defaultValue: "Mark all read"),
            image: Lucide.checkCheck.image(size: 18), attributes: unread.isEmpty ? .disabled : []
          ) { _ in AgentRowActions.setRead(unread, true) },
          UIAction(
            title: String(localized: "agents.options.clearFinished", defaultValue: "Clear finished"),
            image: Lucide.x.image(size: 18), attributes: finished.isEmpty ? .disabled : []
          ) { _ in AgentRowActions.clear(finished) },
        ]))
    return elements
  }

  private func show(only hostId: UUID?) {
    hostFilter = hostId
    restartPaging(keepsGroups: false)
  }
}

extension AgentsViewController: UICollectionViewDelegate, UISearchResultsUpdating {
  func updateSearchResults(for searchController: UISearchController) {
    let text = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if showsWorkspaces { return workspaces.search(text) }
    guard text != query else { return }
    query = text
    restartPaging(keepsGroups: true)
  }

  func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    collectionView.deselectItem(at: indexPath, animated: true)
    guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
    Haptics.select()
    switch item {
    case .agent(let key):
      if let row = rows[key]?.row { AgentRowActions(screen: self, onOpen: onOpen).open(row) }
    case .moreWorkers(let coordinator): paging.showMoreWorkers(of: coordinator)
    case .more(let id): if let section = window.sections.first(where: { $0.id == id }) { paging.showMore(section) }
    case .clearAll: AgentRowActions.clear(list.rows.filter(Self.isFinished))
    case .moreGroups: paging.showMoreGroups()
    }
    if case .agent = item { return }
    setNeedsUpdateProperties()
  }

  /// A search has no "Show more": its next page comes as the last rows do.
  func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
    guard !query.isEmpty, let section = window.sections.first, section.remaining > 0, indexPath.item >= section.items.count - 5 else { return }
    paging.showMore(section)
    setNeedsUpdateProperties()
  }

  func collectionView(
    _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard let path = indexPaths.first, let row = row(at: path) else { return nil }
    return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
      self.map { AgentRowActions(screen: $0).menu(for: row) }
    })
  }
}

/// A section's name and count, what in it needs the user, and a chevron when it folds.
private final class AgentSectionHeader: UICollectionReusableView {
  private let label = TextLabel(size: 15, weight: .semibold)
  private let aside = TextLabel(size: 13, color: Palette.textMuted)
  private let chevron = LucideView(.chevronDown, size: 15, strokeWidth: 2, color: Palette.textMuted)
  private var onTap: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    let line = UIStackView(arrangedSubviews: [label, aside, chevron])
    line.spacing = Spacing.sm
    line.alignment = .center
    line.translatesAutoresizingMaskIntoConstraints = false
    addSubview(line)
    label.setContentHuggingPriority(.defaultLow, for: .horizontal)
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    NSLayoutConstraint.activate([
      line.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.xs),
      line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.xs),
      line.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -Spacing.xs),
      line.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
    ])
    addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap)))
    isAccessibilityElement = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(title: String, count: Int, needsYou: Int, aside words: String?, open: Bool?, onTap: @escaping () -> Void) {
    self.onTap = open == nil ? nil : onTap
    var runs = [(title, Palette.textPrimary)]
    if count > 0 { runs.append(("  \(count)", Palette.textMuted)) }
    if needsYou > 0 {
      runs.append(("  " + String(localized: "agents.sections.needYouCount", defaultValue: "\(needsYou) need you"), Palette.statusRed))
    }
    label.runs = runs
    aside.text = words
    aside.isHidden = words == nil
    chevron.isHidden = open == nil
    chevron.icon = open == true ? .chevronDown : .chevronRight
    accessibilityLabel = (runs.map { $0.0.trimmingCharacters(in: .whitespaces) } + [words].compactMap { $0 }).joined(separator: ", ")
    accessibilityTraits = open == nil ? .header : [.header, .button]
    accessibilityExpandedStatus = open.map { $0 ? .expanded : .collapsed } ?? .unsupported
  }

  @objc private func tap() { onTap?() }

  override func accessibilityActivate() -> Bool {
    onTap?()
    return onTap != nil
  }
}
