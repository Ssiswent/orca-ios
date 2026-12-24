import OrcaCore
import UIKit

/// Tasks (tasks/MobileTasksScreen.tsx) for one desktop: For you, Issues and Pull requests, each mixing every source
/// newest first. The bottom bar has Filter (sources, state, scope, sort, boards), search and New issue. A GitHub
/// Project or Linear's board opens from Filter in place of the tabs' list.
final class TasksViewController: UIViewController {
  /// Called after "Create Workspace" made one, with its host and id, so the caller can open it.
  var onOpenWorkspace: ((HostSession, String) -> Void)?

  private enum Sort: String { case updated, repository }
  private enum Board { case github, linear }

  private enum Row: Equatable {
    case task(TaskRowContent)
    case project(GitHubProjectRow)
  }

  private struct ListSection {
    var key: String
    var title: String?
    var color: UIColor?
    var count: Int?
    /// After the count: an iteration's dates.
    var note: String?
    var collapsible = false
    var rows: [(id: String, row: Row)]
  }

  /// What this phone keeps per desktop that the desktop doesn't.
  private struct ViewPrefs: Codable {
    var sort = "updated"
    var linearGroup = "none"
    var linearOrder = "priority"
    var linearDisplay = ["state", "priority", "assignee", "team", "labels", "updated"]
    var linearTeamTouched = false
    var jiraSite: String?
    var inboxRepoId: String?
    var projectSortField: String?
    var projectSortDescending = false
  }

  private static let jiraConnectCapability = "jira.mobile-connect.v1"
  /// On this phone for every desktop, as the official app keeps it.
  private static let hiddenSourcesKey = "orca.tasks.hiddenSources"
  /// Each desktop's lists as last read, so coming back to Tasks shows them at once.
  private static let feeds = NSMapTable<HostSession, TaskFeed>.weakToStrongObjects()

  /// tasks/task-list/mobile-tasks-options.tsx LINEAR_FILTER_OPTIONS.
  private static let linearFilters: [(value: String, title: String, subtitle: String)] = [
    (
      "all", String(localized: "tasks.options.all", defaultValue: "All"),
      String(localized: "tasks.options.linearAllDescription", defaultValue: "Open issues across connected workspaces")
    ),
    (
      "assigned", String(localized: "tasks.options.myIssues", defaultValue: "My Issues"),
      String(localized: "tasks.options.linearAssignedDescription", defaultValue: "Issues assigned to you")
    ),
    (
      "created", String(localized: "tasks.options.createdState", defaultValue: "Created"),
      String(localized: "tasks.options.linearCreatedDescription", defaultValue: "Issues created by you")
    ),
    (
      "completed", String(localized: "tasks.options.completedState", defaultValue: "Completed"),
      String(localized: "tasks.options.linearCompletedDescription", defaultValue: "Recently completed issues")
    ),
  ]

  /// LINEAR_DISPLAY_OPTIONS, in their order.
  private static let linearProperties: [(String, String)] = [
    ("state", String(localized: "tasks.options.status", defaultValue: "Status")),
    ("priority", String(localized: "tasks.options.priority", defaultValue: "Priority")),
    ("assignee", String(localized: "tasks.options.assignee", defaultValue: "Assignee")),
    ("team", String(localized: "tasks.options.team", defaultValue: "Team")),
    ("labels", String(localized: "tasks.options.labels", defaultValue: "Labels")),
    ("updated", String(localized: "tasks.options.updated", defaultValue: "Updated")),
  ]

  private let session: HostSession
  private let feed: TaskFeed
  private let tabControl = UISegmentedControl()
  private let table = UITableView(frame: .zero, style: .insetGrouped)
  private var dataSource: UITableViewDiffableDataSource<String, String>!
  private let board = TaskBoardView()
  private let search = UISearchController(searchResultsController: nil)
  private var refreshItem: UIBarButtonItem!
  private var createItem: UIBarButtonItem!
  private var filterItem: UIBarButtonItem!

  // The desktop's settings and resume state; nil until read (or on a desktop without them).
  private var hydration: TaskHydration?
  private var hydrating = false
  /// Set once the read was tried: a desktop without these settings keeps the screen's defaults.
  private var hydrationTried = false
  private var resume: [String: JSONValue] = [:]
  private var prefs = ViewPrefs()

  // The lists
  private var list: TasksTab = .forYou
  private var openBoard: Board?
  private var state: TaskState = .open
  /// The search as typed: For you filters by it, the other tabs send it.
  private var typed = ""
  private var hiddenSources = Set((UserDefaults.standard.stringArray(forKey: hiddenSourcesKey) ?? []).compactMap(TaskProvider.init))
  private var desktopRepos: [TaskRepo] = []
  /// Those of the servers behind the desktop.
  private var serverRepos: [TaskRepo] = []
  private var repos: [TaskRepo] { TaskRepo.onePerProject(desktopRepos + serverRepos) }
  /// Empty: every repository.
  private var selectedRepoIds: Set<String> = []

  // GitHub Projects
  private var projectSettings = GitHubProjectSettings()
  private var projects: [GitHubProjectSummary] = []
  private var projectFailures: [(owner: String, message: String)] = []
  private var projectsLoading = false
  private var projectError: String?
  private var projectViews: [GitHubProjectView] = []
  private var projectTable: GitHubProjectTable?
  /// A search in place of the view's own filter.
  private var projectQuery: String?
  private var hiddenProjectFields: [String: [String]] = [:]
  private var collapsedGroups: Set<String> = []
  /// `owner/repo` (lowercased) to the project here that points at it, for opening a project row's issue.
  private var repoSlugs: [String: TaskRepo]?
  private weak var projectSheet: TaskSheetViewController?

  // Linear
  private var linearAccount: LinearAccount?
  private var linearTeams: [LinearTeam] = []
  private var teamsWorkspace: String??
  /// Empty or every team: no filter.
  private var selectedTeamIds: Set<String> = []
  private var linearFilter = "all"
  private var linearQuery = ""
  /// Linear's board as read.
  private var issues: [TrackerIssue] = []

  private var jiraAccount: JiraAccount?

  private var sections: [String: ListSection] = [:]
  private var rows: [String: Row] = [:]
  private var headerKey = ""
  private var footerKey = ""
  private var loading = false
  private lazy var refreshLine = RefreshLine(over: view)
  private var loadError: String?
  private var loadedKey: AnyHashable?
  /// The connection went away after the rows were read: they are read again once it is back.
  private var droppedSinceRead = false
  private var loadTask: Task<Void, Never>?

  init(session: HostSession) {
    self.session = session
    if let feed = Self.feeds.object(forKey: session) {
      self.feed = feed
    } else {
      feed = TaskFeed(api: session.api)
      Self.feeds.setObject(feed, forKey: session)
    }
    super.init(nibName: nil, bundle: nil)
    // The host's own page stack: no tab bar under it.
    hidesBottomBarWhenPushed = true
    if let data = UserDefaults.standard.data(forKey: prefsKey),
      let saved = try? JSONDecoder().decode(ViewPrefs.self, from: data)
    {
      prefs = saved
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var prefsKey: String { "orca.tasks.lists.\(session.host.id.uuidString)" }

  private func savePrefs() {
    if let data = try? JSONEncoder().encode(prefs) { UserDefaults.standard.set(data, forKey: prefsKey) }
  }

  private var sort: Sort { Sort(rawValue: prefs.sort) ?? .updated }
  private var isProjectMode: Bool { openBoard == .github }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "tasks.screenChrome.title", defaultValue: "Tasks")
    view.backgroundColor = Palette.bgBase
    navigationItem.largeTitleDisplayMode = .never

    refreshItem = UIBarButtonItem(
      image: Lucide.refreshCw.image(size: 20), primaryAction: UIAction { [weak self] _ in self?.refresh() })
    refreshItem.accessibilityLabel = String(localized: "common.refresh", defaultValue: "Refresh")
    navigationItem.rightBarButtonItem = refreshItem

    search.obscuresBackgroundDuringPresentation = false
    search.searchBar.autocapitalizationType = .none
    search.searchBar.autocorrectionType = .no
    search.searchBar.delegate = self
    navigationItem.searchController = search
    navigationItem.preferredSearchBarPlacement = .integrated
    navigationItem.searchBarPlacementAllowsToolbarIntegration = true
    navigationItem.hidesSearchBarWhenScrolling = false
    filterItem = UIBarButtonItem(
      image: Lucide.slidersHorizontal.image(size: 20), primaryAction: UIAction { [weak self] _ in self?.showFilterSheet() })
    filterItem.accessibilityLabel = String(localized: "tasks.searchControl.filter", defaultValue: "Filter")
    createItem = UIBarButtonItem(image: Lucide.plus.image(size: 20, strokeWidth: 2.2), style: .prominent, target: nil, action: nil)
    createItem.primaryAction = UIAction(image: Lucide.plus.image(size: 20, strokeWidth: 2.2)) { [weak self] _ in
      self?.newIssue()
    }
    createItem.accessibilityLabel = String(localized: "tasks.tasksCreateDrawers.newIssue", defaultValue: "New issue")
    createItem.tintColor = Palette.createActionFill

    for (index, title) in [
      String(localized: "tasks.tabs.forYou", defaultValue: "For you"),
      String(localized: "tasks.options.issues", defaultValue: "Issues"),
      String(localized: "tasks.options.pullRequests", defaultValue: "Pull requests"),
    ].enumerated() {
      tabControl.insertSegment(withTitle: title, at: index, animated: false)
    }
    tabControl.selectedSegmentIndex = 0
    tabControl.addAction(
      UIAction { [weak self] _ in
        guard let self, TasksTab.allCases.indices.contains(tabControl.selectedSegmentIndex) else { return }
        select(TasksTab.allCases[tabControl.selectedSegmentIndex])
      }, for: .valueChanged)
    tabControl.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(tabControl)

    table.backgroundColor = Palette.bgBase
    table.delegate = self
    table.separatorInset = UIEdgeInsets(top: 0, left: Spacing.lg + 20 + Spacing.md, bottom: 0, right: 0)
    table.register(UITableViewCell.self, forCellReuseIdentifier: "item")
    table.register(UITableViewHeaderFooterView.self, forHeaderFooterViewReuseIdentifier: "group")
    table.translatesAutoresizingMaskIntoConstraints = false
    table.refreshControl = UIRefreshControl(frame: .zero, primaryAction: UIAction { [weak self] _ in self?.refresh() })
    dataSource = UITableViewDiffableDataSource(tableView: table) { [weak self] table, indexPath, id in
      let cell = table.dequeueReusableCell(withIdentifier: "item", for: indexPath)
      cell.backgroundColor = Palette.bgPanel
      if let self, let row = rows[id] { configure(cell, row) }
      return cell
    }
    view.insertSubview(table, belowSubview: tabControl)

    board.isHidden = true
    board.translatesAutoresizingMaskIntoConstraints = false
    board.onSelect = { [weak self] issue in self?.openDetail(.linear(issue)) }
    board.onStatus = { [weak self] in self?.changeStatus($0) }
    view.insertSubview(board, belowSubview: tabControl)

    NSLayoutConstraint.activate([
      tabControl.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Spacing.sm),
      tabControl.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: Spacing.lg),
      tabControl.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -Spacing.lg),
      tabControl.heightAnchor.constraint(equalToConstant: 36),
      table.topAnchor.constraint(equalTo: tabControl.bottomAnchor, constant: Spacing.sm),
      table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      board.topAnchor.constraint(equalTo: table.topAnchor),
      board.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      board.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      board.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
    ])
    let divider = Hairline()
    divider.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(divider)
    NSLayoutConstraint.activate([
      divider.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      divider.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      divider.topAnchor.constraint(equalTo: table.topAnchor),
    ])
    updateChrome()
    restore()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    navigationController?.setToolbarHidden(toolbarItems?.isEmpty ?? true, animated: animated)
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    navigationController?.setToolbarHidden(true, animated: animated)
  }

  override func updateProperties() {
    super.updateProperties()
    let status = HostConnectionPresentation(session)
    let subtitle = NSMutableAttributedString(
      string: "● ", attributes: [.foregroundColor: status.dot, .font: UIFont.systemFont(ofSize: 11)])
    subtitle.append(NSAttributedString(string: session.name, attributes: [.foregroundColor: Palette.textSecondary]))
    navigationItem.attributedSubtitle = AttributedString(subtitle)
    readServerRepos()
    if isConnected, isSupported {
      if !hydrationTried {
        hydrate()
      } else if loadedKey == nil || droppedSinceRead, !hydrating {
        reload()
      }
      droppedSinceRead = false
    } else {
      droppedSinceRead = hydrationTried
    }
    if !feed.isReading { table.refreshControl?.endRefreshing() }
    rebuildSections()
  }

  private var isConnected: Bool { session.connectionState == .connected }

  /// An older desktop answers without what these lists need.
  private var isSupported: Bool { session.status?.supports(HostCapability.tasks) ?? true }

  // MARK: Hydration

  /// Reads the desktop's task settings and which sources are connected
  /// (screen-state/use-mobile-tasks-runtime-hydration.tsx). Tasks always opens on For you.
  private func hydrate() {
    hydrationTried = true
    hydrating = true
    let api = feed.api.keeping(TaskFeed.view)
    Task {
      async let settings = try? api.taskHydration()
      async let linear = try? api.linearAccount()
      async let jira = try? api.jiraAccount()
      let (hydration, linearAccount, jiraAccount) = await (settings, linear, jira)
      if let hydration { apply(hydration) }
      self.linearAccount = linearAccount
      setJira(jiraAccount)
      hydrating = false
      updateChrome()
      reload()
      await loadLinearTeams()
    }
  }

  /// Shows the lists as they were last read, until the computer answers or while it is away.
  private func restore() {
    guard hydration == nil, let kept = feed.api.kept(TaskFeed.view) else { return }
    Task {
      guard let saved = try? await kept.taskHydration(), hydration == nil else { return }
      apply(saved)
      linearAccount = try? await kept.linearAccount()
      setJira(try? await kept.jiraAccount())
      if desktopRepos.isEmpty { desktopRepos = (try? await kept.taskRepos()) ?? [] }
      if feed.query != taskQuery { feed.show(taskQuery) }
      updateChrome()
      rebuildSections()
    }
  }

  private func apply(_ hydration: TaskHydration) {
    self.hydration = hydration
    resume = hydration.resume
    selectedRepoIds = Set(hydration.defaultRepoSelection ?? [])
    selectedTeamIds = Set(hydration.defaultLinearTeamSelection ?? [])
    projectSettings = hydration.githubProjects
    for (key, value) in resume["githubProjectHiddenFieldIdsByView"]?.objectValue ?? [:] {
      hiddenProjectFields[key] = value.arrayValue?.compactMap(\.stringValue)
    }
    if let saved = resume["linearPreset"]?.stringValue, Self.linearFilters.contains(where: { $0.value == saved }) {
      linearFilter = saved
    }
    linearQuery = resume["linearQuery"]?.stringValue ?? ""
  }

  private func setJira(_ account: JiraAccount?) {
    guard var account else { return }
    if let saved = prefs.jiraSite, saved == "all" || account.sites.contains(where: { $0.id == saved }) {
      account.selection = saved
    }
    jiraAccount = account
  }

  /// The teams of the Linear workspace being read; saved ones that are gone widen back to all.
  private func loadLinearTeams(force: Bool = false) async {
    guard let account = linearAccount, account.connected, force || teamsWorkspace != .some(account.selectedWorkspaceId) else { return }
    let workspace = account.selectedWorkspaceId
    let teams = (try? await feed.api.linearTeams(workspaceId: workspace)) ?? []
    guard workspace == linearAccount?.selectedWorkspaceId else { return }
    linearTeams = teams
    teamsWorkspace = .some(workspace)
    let kept = selectedTeamIds.intersection(teams.map(\.id))
    selectedTeamIds = kept.count == teams.count ? [] : kept
    updateChrome()
    rebuildSections()
  }

  /// Keeps the boards' views the desktop reopens on (`ui.taskResumeState`), only when they changed.
  private func persistResume() {
    guard hydration != nil else { return }
    var next = resume
    if openBoard == .linear {
      next["linearPreset"] = .string(linearFilter)
      next["linearQuery"] = .string(linearQuery)
    }
    if !hiddenProjectFields.isEmpty || next["githubProjectHiddenFieldIdsByView"] != nil {
      next["githubProjectHiddenFieldIdsByView"] = .object(hiddenProjectFields.mapValues { .array($0.map(JSONValue.string)) })
    }
    guard next != resume else { return }
    resume = next
    let api = feed.api
    Task { try? await api.setTaskResumeState(next) }
  }

  /// Saves a task preference on the desktop (`settings.update`); the local view has already changed.
  private func persistSetting(_ key: String, _ value: JSONValue) {
    guard hydration != nil else { return }
    let api = feed.api
    Task { try? await api.updateTaskSettings([key: value]) }
  }

  // MARK: Sources

  /// The sources the computer's Tasks settings show, in their order.
  private var visibleSources: [TaskProvider] { hydration?.visibleTaskProviders ?? TaskProvider.allCases }

  private func isConnected(_ source: TaskProvider) -> Bool {
    switch source {
    case .github: true
    case .gitlab: hydration?.glabInstalled == true
    case .linear: linearAccount?.connected == true
    case .jira: jiraAccount?.connected == true
    }
  }

  private var connectedSources: [TaskProvider] {
    let connected = visibleSources.filter { isConnected($0) }
    return connected.isEmpty ? [.github] : connected
  }

  /// What the lists read. A hidden source that is the only one connected still shows.
  private var shownSources: [TaskProvider] {
    let connected = connectedSources
    let shown = connected.filter { !hiddenSources.contains($0) }
    return shown.isEmpty ? connected : shown
  }

  private var connectableSources: [TaskProvider] { visibleSources.filter { !isConnected($0) } }

  private func toggle(_ source: TaskProvider) {
    var shown = Set(shownSources)
    if shown.contains(source) { shown.remove(source) } else { shown.insert(source) }
    // The last one stays on.
    guard !shown.isEmpty else { return }
    setHidden(hiddenSources.subtracting(connectedSources).union(Set(connectedSources).subtracting(shown)))
  }

  private func setHidden(_ next: Set<TaskProvider>) {
    hiddenSources = next
    UserDefaults.standard.set(next.map(\.rawValue).sorted(), forKey: Self.hiddenSourcesKey)
    updateChrome()
    reload()
  }

  // MARK: Chrome

  private func select(_ next: TasksTab) {
    guard openBoard != nil || next != list else { return }
    // The kind and state words belong to the tab that was left.
    typed = openBoard == nil ? TaskSearch.withoutTabQualifiers(typed) : ""
    openBoard = nil
    list = next
    state = .open
    search.searchBar.text = typed
    updateChrome()
    reload()
  }

  private func open(_ board: Board) {
    openBoard = board
    dismiss(animated: true)
    search.searchBar.text = board == .linear ? linearQuery : projectQuery ?? projectTable?.filter ?? ""
    updateChrome()
    reload()
  }

  /// The segment, the placeholder and the bottom bar for what is open.
  private func updateChrome() {
    tabControl.selectedSegmentIndex =
      openBoard == nil ? TasksTab.allCases.firstIndex(of: list) ?? 0 : UISegmentedControl.noSegment
    title =
      switch openBoard {
      case .github: String(localized: "tasks.boards.githubProjects", defaultValue: "GitHub Projects")
      case .linear: "Linear"
      case nil: String(localized: "tasks.screenChrome.title", defaultValue: "Tasks")
      }
    search.searchBar.placeholder =
      switch (openBoard, list) {
      case (.github, _): String(localized: "tasks.searchControl.viewPlaceholder", defaultValue: "Search this view")
      case (.linear, _):
        String(format: String(localized: "tasks.searchControl.sourcePlaceholder", defaultValue: "Search %1$@"), "Linear")
      case (nil, .forYou): String(localized: "tasks.searchControl.yourTasksPlaceholder", defaultValue: "Search your tasks")
      case (nil, .issues): String(localized: "tasks.searchControl.issuesPlaceholder", defaultValue: "Search issues")
      case (nil, .pullRequests):
        String(localized: "tasks.searchControl.pullRequestsPlaceholder", defaultValue: "Search pull requests")
      }
    let count = filterCount
    filterItem.badge = count > 0 ? .count(count) : nil
    var items: [UIBarButtonItem] = [filterItem, navigationItem.searchBarPlacementBarButtonItem]
    if !createSources.isEmpty { items.append(createItem) }
    if toolbarItems?.count != items.count { toolbarItems = items }
    if isViewLoaded, view.window != nil { navigationController?.setToolbarHidden(false, animated: true) }
  }

  private var createSources: [TaskProvider] {
    switch openBoard {
    case .github: []
    case .linear: [.linear]
    case nil: shownSources.filter { $0 != .jira }
    }
  }

  private var teamsNarrowed: Bool { !selectedTeamIds.isEmpty && selectedTeamIds.count < linearTeams.count }
  private var reposNarrowed: Bool { !selectedRepoIds.isEmpty && selectedRepoIds.count < repos.count }
  private var jiraSiteNarrowed: Bool {
    guard let account = jiraAccount, account.sites.count > 1, let selection = account.selection else { return false }
    return selection != "all"
  }

  /// How many filters differ from their defaults (screen/mobile-tasks-filter-selection.ts).
  private var filterCount: Int {
    let flags: [Bool] =
      switch openBoard {
      case .github: [prefs.projectSortField != nil]
      case .linear: [teamsNarrowed, linearFilter != "all", prefs.linearGroup != "none", prefs.linearOrder != "priority"]
      case nil:
        [
          shownSources.count < connectedSources.count, reposNarrowed, list != .forYou && state != .open,
          list != .forYou && sort != .updated, list == .issues && shownSources.contains(.linear) && teamsNarrowed,
          list != .pullRequests && shownSources.contains(.jira) && jiraSiteNarrowed,
          list == .forYou && shownSources.contains(.gitlab) && prefs.inboxRepoId != nil,
        ]
      }
    return flags.filter { $0 }.count
  }

  private func resetFilters() {
    switch openBoard {
    case .github:
      cycleProjectSort(nil)
      return
    case .linear:
      if teamsNarrowed { setTeamSelection([]) }
      prefs.linearGroup = "none"
      prefs.linearOrder = "priority"
      savePrefs()
      if linearFilter != "all" { setLinearFilter("all") }
    case nil:
      hiddenSources = []
      UserDefaults.standard.removeObject(forKey: Self.hiddenSourcesKey)
      if reposNarrowed { setRepoSelection([]) }
      if state != .open { setState(.open) }
      if teamsNarrowed { setTeamSelection([]) }
      prefs.sort = Sort.updated.rawValue
      if jiraSiteNarrowed { setJiraSite("all") }
      prefs.inboxRepoId = nil
      savePrefs()
    }
    updateChrome()
    reload()
  }

  // MARK: Sheets

  /// The filter sheet's page stack while it is up.
  private var sheetPages: UINavigationController? {
    guard let navigation = topPresenter as? UINavigationController, navigation.viewControllers.first is TaskSheetViewController
    else { return nil }
    return navigation
  }

  /// A picker pushes inside the filter sheet, or opens a sheet of its own.
  private func openPage(_ page: TaskSheetViewController, large: Bool = false) {
    if let pages = sheetPages { pages.pushViewController(page, animated: true) } else { presentTaskSheet(page, large: large) }
  }

  private func reloadSheets() {
    sheetPages?.viewControllers.forEach { ($0 as? TaskSheetViewController)?.reload() }
  }

  private func choiceRows<T: Equatable>(_ options: [(T, String, String?)], selected: T, pick: @escaping (T) -> Void)
    -> [TaskSheetRow]
  {
    options.map { value, title, subtitle in
      TaskSheetRow(title: title, subtitle: subtitle, selected: value == selected) { pick(value) }
    }
  }

  private func showFilterSheet() {
    Haptics.select()
    let sheet = TaskSheetViewController(title: String(localized: "tasks.filterSheet.title", defaultValue: "Filter")) {
      [weak self] _ in self?.filterSections() ?? []
    }
    sheet.reset = ({ [weak self] in (self?.filterCount ?? 0) > 0 }, { [weak self] in self?.resetFilters() })
    presentTaskSheet(sheet)
  }

  private func filterSections() -> [TaskSheetSection] {
    switch openBoard {
    case .github: projectFilterSections()
    case .linear: linearFilterSections()
    case nil: tabFilterSections()
    }
  }

  private func drill(_ title: String, value: String? = nil, open: @escaping () -> Void) -> TaskSheetRow {
    TaskSheetRow(title: title, value: value, navigates: true, action: open)
  }

  private func tabFilterSections() -> [TaskSheetSection] {
    let shown = shownSources
    var sources = connectedSources.map { source in
      TaskSheetRow(title: source.label, selected: shown.contains(source)) { [weak self] in self?.toggle(source) }
    }
    let connectable = connectableSources
    if !connectable.isEmpty {
      let names = connectable.map(\.label).formatted(.list(type: .or))
      sources.append(
        drill(String(format: String(localized: "tasks.filterSheet.connectSources", defaultValue: "Connect %1$@"), names)) {
          [weak self] in self?.showConnectPage()
        })
    }
    var sections = [TaskSheetSection(header: String(localized: "tasks.filterSheet.sources", defaultValue: "Sources"), rows: sources)]
    if list != .forYou {
      var states: [(TaskState, String, String?)] = [
        (.open, String(localized: "tasks.options.openState", defaultValue: "Open"), nil)
      ]
      if list == .pullRequests { states.append((.merged, String(localized: "tasks.options.mergedState", defaultValue: "Merged"), nil)) }
      states.append((.closed, String(localized: "tasks.options.closedState", defaultValue: "Closed"), nil))
      sections.append(
        TaskSheetSection(
          header: String(localized: "tasks.filterSheet.show", defaultValue: "Show"),
          rows: choiceRows(states, selected: state) { [weak self] in self?.setState($0) }))
    }
    var rows: [TaskSheetRow] = []
    if shown.contains(.github) || shown.contains(.gitlab) {
      rows.append(
        drill(String(localized: "tasks.filterSheet.repositories", defaultValue: "Repositories"), value: repoLabel) {
          [weak self] in self?.showRepoPicker()
        })
    }
    if list == .issues, shown.contains(.linear) {
      if linearTeams.count > 1 {
        rows.append(
          drill(String(localized: "tasks.filterSheet.linearTeams", defaultValue: "Linear teams"), value: teamLabel) {
            [weak self] in self?.showTeamPicker()
          })
      }
      if let account = linearAccount, account.workspaces.count > 1 {
        rows.append(
          drill(String(localized: "tasks.filterSheet.linearWorkspace", defaultValue: "Linear workspace"), value: workspaceLabel(account)) {
            [weak self] in self?.showLinearWorkspacePicker()
          })
      }
    }
    if list != .pullRequests, shown.contains(.jira), let account = jiraAccount, account.sites.count > 1 {
      rows.append(
        drill(String(localized: "tasks.filterSheet.jiraSite", defaultValue: "Jira site"), value: siteLabel(account)) {
          [weak self] in self?.showJiraSitePicker()
        })
    }
    if list == .forYou, shown.contains(.gitlab), repos.count > 1 || prefs.inboxRepoId != nil {
      let repo = prefs.inboxRepoId.map { id in repos.first { $0.id == id } } ?? repos.first
      rows.append(
        drill(
          String(localized: "tasks.filterSheet.gitlabInbox", defaultValue: "Inbox source"),
          value: repo?.displayName ?? String(localized: "tasks.filterSheet.gitlabInboxUnavailable", defaultValue: "Unavailable")
        ) { [weak self] in self?.showInboxPicker() })
    }
    let choices = issueSourceRows
    if list == .issues, shown.contains(.github), !choices.isEmpty {
      let label =
        choices.count == 1
        ? (choices[0].repo.issueSourcePreference == "origin"
          ? choices[0].sources.prs?.slug : choices[0].sources.upstreamCandidate?.slug) ?? ""
        : String.localizedStringWithFormat(
          String(localized: "tasks.pickerProjection.sources", defaultValue: "%lld sources"), choices.count)
      rows.append(
        drill(String(localized: "tasks.filterSheet.issueSource", defaultValue: "Issue source"), value: label) {
          [weak self] in self?.showIssueSourcePicker()
        })
    }
    if list != .forYou {
      rows.append(
        drill(
          String(localized: "tasks.filterSheet.sort", defaultValue: "Sort"),
          value: Self.sortOptions.first { $0.0 == sort }?.1
        ) { [weak self] in self?.showSortPicker() })
    }
    var boards: [(Board, String)] = []
    if connectedSources.contains(.github) {
      boards.append((.github, String(localized: "tasks.boards.githubProjects", defaultValue: "GitHub Projects")))
    }
    if connectedSources.contains(.linear) { boards.append((.linear, "Linear")) }
    if !boards.isEmpty {
      rows.append(
        drill(
          String(localized: "tasks.filterSheet.boards", defaultValue: "Boards"), value: boards.map(\.1).joined(separator: ", ")
        ) { [weak self] in
          self?.openPage(
            TaskSheetViewController(title: String(localized: "tasks.filterSheet.boards", defaultValue: "Boards")) { _ in
              [TaskSheetSection(rows: boards.map { board, name in self?.drill(name) { self?.open(board) } }.compactMap { $0 })]
            })
        })
    }
    if !rows.isEmpty { sections.append(TaskSheetSection(rows: rows)) }
    return sections
  }

  private func projectFilterSections() -> [TaskSheetSection] {
    let titles = Dictionary(projects.map { ($0.ref.key, $0.title) }) { a, _ in a }
    var rows = [
      drill(
        String(localized: "tasks.filterSheet.project", defaultValue: "Project"),
        value: projectTable?.projectTitle ?? projectSettings.activeProject.map { titles[$0.key] ?? "\($0.owner) #\($0.number)" }
      ) { [weak self] in self?.showProjectPicker() }
    ]
    if let table = projectTable {
      rows.append(
        drill(String(localized: "tasks.filterSheet.view", defaultValue: "View"), value: table.view.name) { [weak self] in
          self?.showProjectViewPicker(pending: nil)
        })
      if !table.summaryFields.isEmpty {
        let hidden = Set(hiddenProjectFields[table.visibilityKey] ?? [])
        rows.append(
          drill(
            String(localized: "tasks.filterSheet.fields", defaultValue: "Fields"),
            value: "\(table.summaryFields.filter { !hidden.contains($0.id) }.count)/\(table.summaryFields.count)"
          ) { [weak self] in self?.showProjectFieldsPicker() })
      }
    }
    var sections = [TaskSheetSection(rows: rows)]
    guard let table = projectTable else { return sections }
    var sorts = [
      TaskSheetRow(
        title: String(localized: "tasks.pickerProjection.viewOrder", defaultValue: "View order"),
        subtitle: table.sortBy.map { sort in
          sort.descending
            ? String(
              format: String(localized: "tasks.pickerProjection.usesFieldDescending", defaultValue: "Uses %@ desc"), sort.field.name)
            : String(
              format: String(localized: "tasks.pickerProjection.usesFieldAscending", defaultValue: "Uses %@ asc"), sort.field.name)
        } ?? String(localized: "tasks.pickerProjection.usesGitHubRankOrder", defaultValue: "Uses GitHub rank order"),
        selected: prefs.projectSortField == nil
      ) { [weak self] in self?.cycleProjectSort(nil) }
    ]
    for field in table.fields {
      let active = prefs.projectSortField == field.id
      sorts.append(
        TaskSheetRow(
          title: field.name,
          subtitle: active
            ? (prefs.projectSortDescending
              ? String(localized: "tasks.pickerProjection.currentlyDescending", defaultValue: "Currently desc · tap for ascending")
              : String(localized: "tasks.pickerProjection.currentlyAscending", defaultValue: "Currently asc · tap for descending"))
            : String(localized: "tasks.pickerProjection.sortAscending", defaultValue: "Sort ascending"),
          selected: active
        ) { [weak self] in self?.cycleProjectSort(field.id) })
    }
    sections.append(TaskSheetSection(header: String(localized: "tasks.filterSheet.sort", defaultValue: "Sort"), rows: sorts))
    if let url = projectViewURL {
      sections.append(
        TaskSheetSection(rows: [
          TaskSheetRow(title: String(localized: "tasks.githubViewControls.openView", defaultValue: "Open view in GitHub")) {
            UIApplication.shared.open(url)
          }
        ]))
    }
    return sections
  }

  private static let linearGroups: [(String, String, String?)] = [
    ("none", String(localized: "tasks.options.noGrouping", defaultValue: "No grouping"), nil),
    ("status", String(localized: "tasks.options.status", defaultValue: "Status"), nil),
    ("assignee", String(localized: "tasks.options.assignee", defaultValue: "Assignee"), nil),
    ("priority", String(localized: "tasks.options.priority", defaultValue: "Priority"), nil),
    ("team", String(localized: "tasks.options.team", defaultValue: "Team"), nil),
  ]

  private static let linearOrders: [(String, String, String?)] = [
    ("priority", String(localized: "tasks.options.priority", defaultValue: "Priority"), nil),
    ("updated", String(localized: "tasks.options.updated", defaultValue: "Updated"), nil),
    ("identifier", String(localized: "tasks.options.identifier", defaultValue: "Identifier"), nil),
  ]

  private func linearFilterSections() -> [TaskSheetSection] {
    var scope = [
      drill(String(localized: "tasks.filterSheet.teams", defaultValue: "Teams"), value: teamLabel) { [weak self] in
        self?.showTeamPicker()
      }
    ]
    if let account = linearAccount, account.workspaces.count > 1 {
      scope.append(
        drill(String(localized: "tasks.filterSheet.workspace", defaultValue: "Workspace"), value: workspaceLabel(account)) {
          [weak self] in self?.showLinearWorkspacePicker()
        })
    }
    func choice(_ title: String, _ options: [(String, String, String?)], _ key: WritableKeyPath<ViewPrefs, String>) -> TaskSheetRow {
      drill(title, value: options.first { $0.0 == prefs[keyPath: key] }?.1) { [weak self] in
        self?.openPage(
          TaskSheetViewController(title: title) { _ in
            guard let self else { return [] }
            return [TaskSheetSection(rows: self.choiceRows(options, selected: self.prefs[keyPath: key]) { self.setLinear(key, $0) })]
          })
      }
    }
    return [
      TaskSheetSection(
        header: String(localized: "tasks.filterSheet.which", defaultValue: "Which"),
        rows: choiceRows(Self.linearFilters.map { ($0.value, $0.title, nil) }, selected: linearFilter) { [weak self] in
          self?.setLinearFilter($0)
        }),
      TaskSheetSection(rows: scope),
      TaskSheetSection(rows: [
        choice(String(localized: "tasks.filterSheet.groupBy", defaultValue: "Group by"), Self.linearGroups, \.linearGroup),
        choice(String(localized: "tasks.filterSheet.orderBy", defaultValue: "Order by"), Self.linearOrders, \.linearOrder),
        drill(String(localized: "tasks.filterSheet.showOnRows", defaultValue: "Show on rows")) { [weak self] in
          self?.showLinearDisplayPicker()
        },
      ]),
    ]
  }

  private func setState(_ next: TaskState) {
    guard next != state else { return }
    state = next
    typed = TaskSearch.withoutTabQualifiers(typed)
    search.searchBar.text = typed
    updateChrome()
    reload()
  }

  private func setLinearFilter(_ value: String) {
    linearFilter = value
    linearQuery = ""
    search.searchBar.text = ""
    persistResume()
    updateChrome()
    reload()
  }

  private func setLinear(_ key: WritableKeyPath<ViewPrefs, String>, _ value: String) {
    prefs[keyPath: key] = value
    savePrefs()
    updateChrome()
    rebuildSections()
  }

  private static let sortOptions: [(Sort, String, String?)] = [
    (.updated, String(localized: "tasks.options.newest", defaultValue: "Newest"), nil),
    (.repository, String(localized: "tasks.options.repository", defaultValue: "Repository"), nil),
  ]

  private func showSortPicker() {
    openPage(
      TaskSheetViewController(title: String(localized: "tasks.filterSheet.sort", defaultValue: "Sort")) { [weak self] _ in
        guard let self else { return [] }
        return [
          TaskSheetSection(
            rows: choiceRows(Self.sortOptions, selected: sort) { value in
              self.prefs.sort = value.rawValue
              self.savePrefs()
              self.updateChrome()
              self.rebuildSections()
            })
        ]
      })
  }

  private var repoLabel: String {
    let picked = repos.filter { selectedRepoIds.contains($0.id) }
    if picked.count == 1 { return picked[0].displayName }
    if picked.isEmpty { return String(localized: "tasks.providerPickers.allRepositories", defaultValue: "All repositories") }
    return String.localizedStringWithFormat(
      String(localized: "orcaios.tasks.repositoryCount", defaultValue: "%lld repositories"), picked.count)
  }

  private var teamLabel: String {
    guard teamsNarrowed else { return String(localized: "tasks.filterPickers.allTeams", defaultValue: "All teams") }
    if selectedTeamIds.count == 1, let team = linearTeams.first(where: { selectedTeamIds.contains($0.id) }) { return team.name }
    return String.localizedStringWithFormat(String(localized: "tasks.filterPickers.teams", defaultValue: "%lld teams"), selectedTeamIds.count)
  }

  private func workspaceLabel(_ account: LinearAccount) -> String {
    account.selectedWorkspaceId == "all"
      ? String(localized: "tasks.providerViewProjection.allWorkspaces", defaultValue: "All workspaces")
      : account.workspaces.first { $0.id == account.selectedWorkspaceId }?.name
        ?? String(localized: "tasks.providerViewProjection.workspace", defaultValue: "Workspace")
  }

  private func siteLabel(_ account: JiraAccount) -> String {
    account.sites.first { $0.id == account.selection }?.label
      ?? String(localized: "tasks.pickerProjection.allSites", defaultValue: "All sites")
  }

  private func showJiraSitePicker() {
    openPage(
      TaskSheetViewController(title: String(localized: "tasks.filterSheet.jiraSite", defaultValue: "Jira site")) { [weak self] _ in
        guard let self, let account = jiraAccount else { return [] }
        let options =
          [("all", String(localized: "tasks.pickerProjection.allSites", defaultValue: "All sites"), nil)]
          + account.sites.map { ($0.id, $0.label, Optional<String>.none) }
        return [TaskSheetSection(rows: choiceRows(options, selected: account.selection ?? "all") { self.setJiraSite($0) })]
      })
  }

  private func setJiraSite(_ id: String) {
    prefs.jiraSite = id
    savePrefs()
    jiraAccount?.selection = id
    updateChrome()
    reload()
  }

  private func showInboxPicker() {
    openPage(
      TaskSheetViewController(title: String(localized: "tasks.filterSheet.gitlabInbox", defaultValue: "Inbox source")) {
        [weak self] _ in
        guard let self else { return [] }
        let options =
          [
            (
              "", String(localized: "tasks.filterSheet.gitlabInboxDefault", defaultValue: "Default checkout"),
              repos.first?.displayName
            )
          ] + repos.map { ($0.id, $0.displayName, self.place(of: $0)) }
        return [
          TaskSheetSection(
            header: String(localized: "tasks.filterSheet.gitlabInboxScope", defaultValue: "All todos for the selected account"),
            rows: choiceRows(options, selected: prefs.inboxRepoId ?? "") { id in
              self.prefs.inboxRepoId = id.isEmpty ? nil : id
              self.savePrefs()
              self.updateChrome()
              self.reload()
            })
        ]
      })
  }

  /// Each source still to connect: Linear and Jira here, where the desktop allows it, GitLab on the computer.
  private func showConnectPage() {
    openPage(
      TaskSheetViewController(title: String(localized: "tasks.filterSheet.connect", defaultValue: "Connect a source")) {
        [weak self] _ in
        guard let self else { return [] }
        let jiraHere = session.status?.supports(Self.jiraConnectCapability) == true
        var note: String?
        let rows = connectableSources.map { source in
          switch source {
          case .linear: return self.drill(source.label) { self.connect(.linear) }
          case .jira where jiraHere: return self.drill(source.label) { self.connect(.jira) }
          case .jira:
            note = String(
              localized: "components.jiraConnectPrompt.connectHint",
              defaultValue: "Add your Jira site in Orca desktop under Settings → Integrations, then check again.")
            return TaskSheetRow(
              title: source.label, value: String(localized: "components.jiraConnectPrompt.checkAgain", defaultValue: "Check again")
            ) { self.checkJira() }
          case .gitlab, .github:
            return TaskSheetRow(
              title: source.label,
              subtitle: String(
                localized: "tasks.connectSource.gitlabHint", defaultValue: "Install glab on your computer and sign in there."),
              disabled: true)
          }
        }
        return [TaskSheetSection(footer: note, rows: rows)]
      })
  }

  private func checkJira() {
    let api = feed.api
    Task {
      do {
        setJira(try await api.jiraAccount())
        sourcesChanged()
      } catch {
        topPresenter.alert(
          TaskActions.message(
            error, fallback: String(localized: "tasks.listSurface.jiraStatusFailed", defaultValue: "Failed to read Jira status")))
      }
    }
  }

  private func connect(_ source: TaskProvider) {
    let api = feed.api
    let sheet = TaskConnectViewController.sheet(provider: source) { values in
      if source == .jira {
        try await api.connectJira(siteUrl: values[0], email: values[1], apiToken: values[2])
      } else {
        try await api.connectLinear(apiKey: values[0])
      }
    } onConnected: { [weak self] in
      guard let self else { return }
      if hiddenSources.contains(source) { setHidden(hiddenSources.subtracting([source])) }
      Task {
        if source == .jira {
          self.setJira(try? await api.jiraAccount())
        } else {
          self.linearAccount = try? await api.linearAccount()
          await self.loadLinearTeams(force: true)
        }
        self.sourcesChanged()
      }
    }
    topPresenter.present(sheet, animated: true)
  }

  private func sourcesChanged() {
    reloadSheets()
    updateChrome()
    reload()
  }

  private func showRepoPicker() {
    let sheet = TaskSheetViewController(
      title: String(localized: "tasks.providerPickers.repos", defaultValue: "Repositories"),
      subtitle: String(localized: "tasks.providerPickers.repoDescription", defaultValue: "Choose which repositories to query.")
    ) { [weak self] _ in
      guard let self else { return [] }
      let all = TaskSheetRow(
        title: String(localized: "tasks.providerPickers.allRepositories", defaultValue: "All repositories"),
        subtitle: String.localizedStringWithFormat(
          String(localized: "orcaios.tasks.repositoryCount", defaultValue: "%lld repositories"), self.repos.count),
        selected: self.selectedRepoIds.isEmpty
      ) { [weak self] in self?.setRepoSelection([]) }
      let each = self.repos.map { repo in
        TaskSheetRow(
          title: repo.displayName, subtitle: self.place(of: repo),
          selected: self.selectedRepoIds.contains(repo.id), dot: Self.repoColor(repo)
        ) { [weak self] in
          guard let self else { return }
          var next = self.selectedRepoIds
          if next.contains(repo.id) { next.remove(repo.id) } else { next.insert(repo.id) }
          // Every repository picked is the same as none: the filter widens back to all.
          if next.count == self.repos.count { next = [] }
          self.setRepoSelection(next)
        }
      }
      return [TaskSheetSection(rows: [all]), TaskSheetSection(rows: each)]
    }
    openPage(sheet)
  }

  private func setRepoSelection(_ next: Set<String>) {
    selectedRepoIds = next
    persistSetting("defaultRepoSelection", next.isEmpty ? .null : .array(next.sorted().map(JSONValue.string)))
    updateChrome()
    reload()
  }

  /// A repository's badge colour, stable per name.
  static func repoColor(_ repo: TaskRepo) -> UIColor {
    let colors: [UIColor] = [
      Palette.accentBlue, Palette.statusGreen, Palette.statusPurple, Palette.statusAmber, Palette.agentQuestion,
      Palette.statusRed,
    ]
    let hash = repo.displayName.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff }
    return colors[hash % colors.count]
  }

  private func showTeamPicker() {
    let sheet = TaskSheetViewController(
      title: String(localized: "tasks.filterPickers.teamsTitle", defaultValue: "Linear Teams"),
      subtitle: String(localized: "tasks.filterPickers.teamsSubtitle", defaultValue: "Choose which teams appear in Tasks.")
    ) { [weak self] _ in
      guard let self else { return [] }
      let teams = self.linearTeams
      let allSelected = self.selectedTeamIds.isEmpty || self.selectedTeamIds.count == teams.count
      let all = TaskSheetRow(
        title: String(localized: "tasks.filterPickers.allTeams", defaultValue: "All teams"),
        subtitle: String.localizedStringWithFormat(
          String(localized: "tasks.filterPickers.teams", defaultValue: "%lld teams"), teams.count),
        selected: allSelected
      ) { [weak self] in self?.setTeamSelection([]) }
      let each = teams.map { team in
        TaskSheetRow(
          title: team.name, subtitle: team.workspaceName ?? team.key,
          selected: !allSelected && self.selectedTeamIds.contains(team.id)
        ) { [weak self] in
          guard let self else { return }
          var next = allSelected ? [] : self.selectedTeamIds
          if next.contains(team.id) { next.remove(team.id) } else { next.insert(team.id) }
          self.setTeamSelection(next.count == teams.count ? [] : next)
        }
      }
      return [TaskSheetSection(rows: [all]), TaskSheetSection(rows: each)]
    }
    openPage(sheet)
  }

  private func setTeamSelection(_ next: Set<String>) {
    selectedTeamIds = next
    persistSetting("defaultLinearTeamSelection", next.isEmpty ? .null : .array(next.sorted().map(JSONValue.string)))
    updateChrome()
    rebuildSections()
  }

  private func showLinearWorkspacePicker() {
    let sheet = TaskSheetViewController(
      title: String(localized: "tasks.filterPickers.linearWorkspace", defaultValue: "Linear Workspace")
    ) { [weak self] _ in
      guard let self, let account = self.linearAccount else { return [] }
      let options =
        [("all", String(localized: "tasks.providerViewProjection.allWorkspaces", defaultValue: "All workspaces"))]
        + account.workspaces.map { ($0.id, $0.name) }
      return [
        TaskSheetSection(
          rows: options.map { id, name in
            TaskSheetRow(title: name, selected: account.selectedWorkspaceId == id) { [weak self] in
              self?.selectLinearWorkspace(id)
            }
          })
      ]
    }
    openPage(sheet)
  }

  private func selectLinearWorkspace(_ id: String) {
    linearAccount?.selectedWorkspaceId = id
    selectedTeamIds = []
    let api = feed.api
    Task {
      do {
        try await api.selectLinearWorkspace(id)
      } catch {
        topPresenter.alert(
          TaskActions.message(
            error,
            fallback: String(localized: "tasks.filterPickers.switchWorkspaceFailed", defaultValue: "Failed to switch workspace")))
        // Show the workspace the desktop kept, not the one picked here.
        if let kept = try? await api.linearAccount() { linearAccount = kept }
      }
      await loadLinearTeams(force: true)
      reloadSheets()
      reload()
    }
  }

  private func showLinearDisplayPicker() {
    let sheet = TaskSheetViewController(
      title: String(localized: "tasks.filterSheet.displayProperties", defaultValue: "Display properties")
    ) { [weak self] _ in
      guard let self else { return [] }
      let shown = self.linearDisplay
      return [
        TaskSheetSection(
          rows: Self.linearProperties.map { value, title in
            TaskSheetRow(title: title, selected: shown.contains(value)) { [weak self] in
              guard let self else { return }
              var next = Set(self.linearDisplay)
              if next.contains(value) { next.remove(value) } else { next.insert(value) }
              self.prefs.linearDisplay = Self.linearProperties.map(\.0).filter(next.contains)
              if value == "team" { self.prefs.linearTeamTouched = true }
              self.savePrefs()
              self.rebuildSections()
            }
          })
      ]
    }
    openPage(sheet)
  }

  /// The properties shown on Linear rows: the grouped one drops out, and Team shows only across several teams until
  /// it is set by hand (use-mobile-tasks-provider-view-projection.tsx).
  private var linearDisplay: [String] {
    var shown = Set(prefs.linearDisplay)
    switch prefs.linearGroup {
    case "status": shown.remove("state")
    case "assignee": shown.remove("assignee")
    case "priority": shown.remove("priority")
    case "team": shown.remove("team")
    default: break
    }
    if !prefs.linearTeamTouched {
      let teams = selectedTeamIds.isEmpty ? linearTeams.count : selectedTeamIds.count
      if teams > 1 { shown.insert("team") } else { shown.remove("team") }
    }
    return Self.linearProperties.map(\.0).filter(shown.contains)
  }

  /// The repositories whose fork reads issues from a different repository than its own, for the issue-source rows.
  private var issueSourceRows: [(repo: TaskRepo, sources: GitHubIssueSources)] {
    queriedRepos.compactMap { repo in
      guard let sources = feed.snapshot?.issueSources[repo.id], sources.hasChoice else { return nil }
      return (repo, sources)
    }
  }

  private func showIssueSourcePicker() {
    let sheet = TaskSheetViewController(
      title: String(localized: "tasks.providerPickers.issueSources", defaultValue: "GitHub Issue Sources"),
      subtitle: String(
        localized: "tasks.providerPickers.issueSourcesDescription",
        defaultValue: "Choose whether each repository queries and creates work from upstream or origin.")
    ) { [weak self] _ in
      guard let self else { return [] }
      let rows = self.issueSourceRows
      guard !rows.isEmpty else {
        return [
          TaskSheetSection(rows: [
            TaskSheetRow(
              title: String(localized: "tasks.providerPickers.noIssueSources", defaultValue: "No alternate issue sources available."),
              disabled: true)
          ])
        ]
      }
      return [
        TaskSheetSection(
          rows: rows.map { repo, sources in
            let origin = repo.issueSourcePreference == "origin"
            var row = TaskSheetRow(
              title: repo.displayName,
              subtitle: String(
                format: String(localized: "tasks.providerPickers.queryingSource", defaultValue: "Querying %@"),
                (origin ? sources.prs : sources.upstreamCandidate)?.slug
                  ?? String(localized: "common.unknown", defaultValue: "Unknown")))
            row.segments = [
              String(localized: "tasks.providerPickers.upstream", defaultValue: "Upstream"),
              String(localized: "tasks.providerPickers.origin", defaultValue: "Origin"),
            ]
            row.selectedSegment = origin ? 1 : 0
            row.onSegment = { [weak self] index in self?.setIssueSource(repoId: repo.id, origin: index == 1) }
            return row
          })
      ]
    }
    openPage(sheet)
  }

  /// The host owns the preference: write it, reread the repositories, then the list.
  private func setIssueSource(repoId: String, origin: Bool) {
    let api = feed.api
    Task {
      do {
        try await api.setIssueSourcePreference(repoId: repoId, origin ? "origin" : "upstream")
        await rereadRepos(repoId)
        reloadSheets()
        reload(force: true)
      } catch {
        alert(Self.message(error))
      }
    }
  }

  // MARK: GitHub Projects sheets

  private func showProjectPicker() {
    let sheet = TaskSheetViewController(
      title: String(localized: "tasks.githubProjectPickers.title", defaultValue: "GitHub Projects"),
      subtitle: String(localized: "tasks.githubProjectPickers.subtitle", defaultValue: "Choose a project view for the Tasks page."),
      searchPlaceholder: String(localized: "tasks.githubProjectPickers.searchProjects", defaultValue: "Search projects")
    ) { [weak self] sheet in self?.projectPickerSections(search: sheet.searchText) ?? [] }
    projectSheet = sheet
    openPage(sheet, large: true)
    if projects.isEmpty { loadProjects() }
  }

  private func loadProjects() {
    guard !projectsLoading else { return }
    projectsLoading = true
    projectSheet?.reload()
    let api = feed.api
    Task {
      do {
        let (projects, failures) = try await api.githubProjects()
        self.projects = projects
        projectFailures = failures
        projectError = nil
      } catch {
        projectError = Self.message(error)
      }
      projectsLoading = false
      projectSheet?.reload()
      updateChrome()
    }
  }

  private func projectPickerSections(search: String) -> [TaskSheetSection] {
    let query = search.trimmingCharacters(in: .whitespaces).lowercased()
    let titles = Dictionary(projects.map { ($0.ref.key, $0.title) }) { a, _ in a }
    func matches(_ ref: GitHubProjectRef, _ title: String?) -> Bool {
      query.isEmpty || (title ?? "").localizedStandardContains(query) || ref.owner.lowercased().contains(query)
    }
    func row(_ ref: GitHubProjectRef, title: String, pins: Bool? = nil) -> TaskSheetRow {
      var row = TaskSheetRow(
        title: title, subtitle: "\(ref.owner) · #\(ref.number)", selected: projectSettings.activeProject?.key == ref.key
      ) { [weak self] in
        self?.dismiss(animated: true) { self?.selectProject(ref) }
      }
      if let pins {
        row.trailing = (
          pins
            ? String(localized: "tasks.githubProjectPickers.pin", defaultValue: "Pin")
            : String(localized: "common.remove", defaultValue: "Remove"),
          { [weak self] in
            guard let self else { return }
            projectSettings = projectSettings.pinning(ref, pins)
            persistSetting("githubProjects", projectSettings.json)
          }
        )
      }
      return row
    }
    var sections: [TaskSheetSection] = []
    var add = TaskSheetRow(
      title: String(localized: "tasks.githubProjectPickers.addPlaceholder", defaultValue: "Add by URL or owner/number"),
      dot: nil
    ) { [weak self] in self?.promptAddProject() }
    add.navigates = true
    var failure: String?
    if let projectError {
      failure = projectError
    } else if !projectFailures.isEmpty {
      let head =
        projectFailures.count == 1 && projectFailures[0].owner != "*"
        ? String(
          format: String(localized: "tasks.githubProjectPickers.ownerLoadFailed", defaultValue: "Couldn't load projects from %@."),
          projectFailures[0].owner)
        : String.localizedStringWithFormat(
          String(localized: "tasks.githubProjectPickers.organizationsLoadFailed", defaultValue: "Some organizations didn't load (%lld)."),
          projectFailures.count)
      failure =
        head + " "
        + String(localized: "tasks.githubProjectPickers.addByUrlHint", defaultValue: "Use Add by URL to reach missing projects.")
      for one in projectFailures {
        failure? += "\n"
          + (one.owner == "*"
            ? String(format: String(localized: "tasks.githubProjectPickers.organizationsError", defaultValue: "orgs: %1$@"), one.message)
            : "\(one.owner): \(one.message)")
      }
    }
    sections.append(TaskSheetSection(footer: failure, rows: [add]))
    let pinned = projectSettings.pinned.filter { matches($0, titles[$0.key]) }
    if !pinned.isEmpty {
      sections.append(
        TaskSheetSection(
          header: String(localized: "tasks.githubProjectPickers.pinned", defaultValue: "Pinned"),
          rows: pinned.map { row($0, title: titles[$0.key] ?? "#\($0.number)", pins: false) }))
    }
    let pinnedKeys = Set(projectSettings.pinned.map(\.key))
    let recent = projectSettings.recent.map(\.ref).filter { !pinnedKeys.contains($0.key) && matches($0, titles[$0.key]) }
    if !recent.isEmpty {
      sections.append(
        TaskSheetSection(
          header: String(localized: "tasks.githubProjectPickers.recent", defaultValue: "Recent"),
          rows: recent.map {
            row($0, title: titles[$0.key] ?? "#\($0.number)", pins: projectSettings.canPin($0) ? true : nil)
          }))
    }
    let shownKeys = pinnedKeys.union(recent.map(\.key))
    let browse = projects.filter { !shownKeys.contains($0.ref.key) && matches($0.ref, $0.title) }
    if projectsLoading && projects.isEmpty {
      sections.append(
        TaskSheetSection(
          header: String(localized: "tasks.githubProjectPickers.browseLoading", defaultValue: "Browse all (loading...)"),
          rows: []))
    } else if projects.isEmpty && pinned.isEmpty && recent.isEmpty {
      sections.append(
        TaskSheetSection(rows: [
          TaskSheetRow(
            title: String(localized: "tasks.githubProjectPickers.noProjects", defaultValue: "No projects loaded"),
            subtitle: String(localized: "tasks.githubProjectPickers.retryHint", defaultValue: "Tap to retry.")
          ) { [weak self] in self?.loadProjects() }
        ]))
    } else {
      sections.append(
        TaskSheetSection(
          header: projectsLoading
            ? String(localized: "tasks.githubProjectPickers.browseLoading", defaultValue: "Browse all (loading...)")
            : String(localized: "tasks.githubProjectPickers.browseAll", defaultValue: "Browse all"),
          footer: browse.isEmpty
            ? (query.isEmpty
              ? String(localized: "tasks.githubProjectPickers.noMoreProjects", defaultValue: "No more projects.")
              : String(localized: "tasks.githubProjectPickers.noMatches", defaultValue: "No matching projects."))
            : nil,
          rows: browse.map { row($0.ref, title: $0.title) }))
    }
    return sections
  }

  private func promptAddProject() {
    let prompt = UIAlertController(
      title: String(localized: "tasks.githubProjectPickers.addPlaceholder", defaultValue: "Add by URL or owner/number"),
      message: nil, preferredStyle: .alert)
    prompt.addTextField { field in
      field.placeholder = "owner/1"
      field.autocapitalizationType = .none
      field.autocorrectionType = .no
      field.keyboardType = .URL
    }
    prompt.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    prompt.addAction(
      UIAlertAction(title: String(localized: "tasks.githubProjectPickers.add", defaultValue: "Add"), style: .default) {
        [weak self, weak prompt] _ in
        self?.addProject(prompt?.textFields?.first?.text ?? "")
      })
    (projectSheet ?? self as UIViewController).topPresenter.present(prompt, animated: true)
  }

  private func addProject(_ input: String) {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let parsed = GitHubProjectRef.parseInput(trimmed) else {
      (projectSheet ?? self as UIViewController).alert("Expected a project URL or owner/number.")
      return
    }
    let api = feed.api
    Task {
      do {
        let resolved = try await api.resolveGitHubProject(trimmed, host: parsed.host)
        dismiss(animated: true) { self.selectProject(resolved.ref, viewNumber: resolved.viewNumber) }
      } catch {
        (projectSheet ?? self as UIViewController).alert(Self.message(error))
      }
    }
  }

  /// Opens a project on its remembered table view, or the view a URL named; else asks which view, as desktop does.
  private func selectProject(_ ref: GitHubProjectRef, viewNumber: Int? = nil) {
    let api = feed.api
    loading = true
    projectError = nil
    showState()
    Task {
      do {
        let views = try await api.githubProjectViews(ref)
        loading = false
        if let viewNumber, let view = views.first(where: { $0.number == viewNumber }) {
          guard view.isTable else {
            throw TaskMessage(
              String(
                localized: "tasks.githubProjectPickers.unsupportedLayout",
                defaultValue: "Orca doesn't support this GitHub Project layout yet."))
          }
          commitProjectView(ref, viewId: view.id, views: views)
          return
        }
        let remembered = projectSettings.lastViewByProject[ref.key]
        if viewNumber == nil, let view = views.first(where: { $0.id == remembered && $0.isTable }) {
          commitProjectView(ref, viewId: view.id, views: views)
          return
        }
        guard views.contains(where: \.isTable) else {
          throw TaskMessage("This project has no supported views.")
        }
        showProjectViewPicker(pending: (ref, views))
        showState()
      } catch {
        loading = false
        projectError = Self.message(error)
        showState()
      }
    }
  }

  private func commitProjectView(_ ref: GitHubProjectRef, viewId: String, views: [GitHubProjectView]) {
    projectViews = views
    projectSettings = projectSettings.opening(ref, viewId: viewId)
    persistSetting("githubProjects", projectSettings.json)
    projectQuery = nil
    projectTable = nil
    search.searchBar.text = ""
    updateChrome()
    reload()
  }

  private func showProjectViewPicker(pending: (ref: GitHubProjectRef, views: [GitHubProjectView])?) {
    let sheet = TaskSheetViewController(
      title: pending != nil
        ? String(localized: "tasks.githubProjectPickers.chooseView", defaultValue: "Choose Project View")
        : String(localized: "tasks.githubProjectPickers.view", defaultValue: "Project View")
    ) { [weak self] _ in
      guard let self else { return [] }
      let views = pending?.views ?? self.projectViews
      let current = pending == nil ? self.projectTable?.view.id : nil
      return [
        TaskSheetSection(
          rows: views.map { view in
            TaskSheetRow(
              title: view.name,
              subtitle: view.isTable
                ? String(format: String(localized: "tasks.pickerProjection.viewNumber", defaultValue: "View #%@"), String(view.number))
                : String(localized: "tasks.pickerProjection.unsupportedLayout", defaultValue: "Unsupported layout on mobile"),
              selected: view.id == current, disabled: !view.isTable
            ) { [weak self] in
              guard let self, let ref = pending?.ref ?? self.projectSettings.activeProject else { return }
              self.dismiss(animated: true)
              self.commitProjectView(ref, viewId: view.id, views: views)
            }
          })
      ]
    }
    openPage(sheet)
  }

  private func showProjectFieldsPicker() {
    let sheet = TaskSheetViewController(
      title: String(localized: "tasks.filterPickers.fieldsTitle", defaultValue: "Project Fields"),
      subtitle: String(localized: "tasks.filterPickers.fieldsSubtitle", defaultValue: "Choose which Project fields appear on item cards.")
    ) { [weak self] _ in
      guard let self, let table = self.projectTable else { return [] }
      let hidden = Set(self.hiddenProjectFields[table.visibilityKey] ?? [])
      guard !table.summaryFields.isEmpty else {
        return [
          TaskSheetSection(rows: [
            TaskSheetRow(
              title: String(localized: "tasks.filterPickers.noFields", defaultValue: "This view has no extra fields to show."),
              disabled: true)
          ])
        ]
      }
      return [
        TaskSheetSection(
          rows: table.summaryFields.map { field in
            let shown = !hidden.contains(field.id)
            return TaskSheetRow(
              title: field.name,
              subtitle: shown
                ? String(localized: "tasks.filterPickers.fieldShown", defaultValue: "Shown on cards")
                : String(localized: "tasks.filterPickers.fieldHidden", defaultValue: "Hidden from cards"),
              selected: shown
            ) { [weak self] in self?.toggleProjectField(field.id, in: table) }
          })
      ]
    }
    openPage(sheet)
  }

  private func toggleProjectField(_ fieldId: String, in table: GitHubProjectTable) {
    var hidden = Set(hiddenProjectFields[table.visibilityKey] ?? [])
    if hidden.contains(fieldId) { hidden.remove(fieldId) } else { hidden.insert(fieldId) }
    hiddenProjectFields[table.visibilityKey] = hidden.isEmpty ? nil : hidden.sorted()
    persistResume()
    updateChrome()
    rebuildSections()
  }

  /// Picking the active field again flips it to descending, then back to the view's own order.
  private func cycleProjectSort(_ fieldId: String?) {
    if let fieldId, prefs.projectSortField == fieldId {
      if prefs.projectSortDescending {
        prefs.projectSortField = nil
        prefs.projectSortDescending = false
      } else {
        prefs.projectSortDescending = true
      }
    } else {
      prefs.projectSortField = fieldId
      prefs.projectSortDescending = false
    }
    savePrefs()
    updateChrome()
    rebuildSections()
  }

  private var projectViewURL: URL? {
    guard let table = projectTable, let base = table.projectURL, table.view.number > 0 else { return nil }
    return URL(string: "\(base)/views/\(table.view.number)")
  }

  private func visibleProjectRows(_ table: GitHubProjectTable) -> [GitHubProjectRow] {
    table.sortedRows(by: prefs.projectSortField.map { ($0, prefs.projectSortDescending) })
  }

  // MARK: New issue

  private func newIssue() {
    let api = feed.api
    let sources = createSources
    // The list may not have read the projects yet (or the read failed); read them now rather than ignore the tap.
    if sources.contains(where: { $0 != .linear }), repos.isEmpty {
      Task { [weak self] in
        guard let self, let loaded = try? await self.loadRepos(force: false), !loaded.isEmpty else { return }
        self.newIssue()
      }
      return
    }
    let teams = linearTeams
    let choices = sources.compactMap { source -> NewTaskIssueViewController.Source? in
      if source == .linear {
        guard !teams.isEmpty else { return nil }
        return .init(
          provider: .linear, targets: teams.map { .init(id: $0.id, label: $0.name, detail: $0.workspaceName ?? $0.key) },
          selected: teams.first { selectedTeamIds.contains($0.id) }?.id)
      }
      return .init(
        provider: source, targets: repos.map { .init(id: $0.id, label: $0.displayName, detail: self.place(of: $0)) },
        selected: repos.first { selectedRepoIds.contains($0.id) }?.id)
    }
    guard !choices.isEmpty else { return }
    let compose = NewTaskIssueViewController(
      sources: choices, draftKey: "orca.tasks.newIssue.\(session.host.id.uuidString)",
      issueSource: { [weak self] repoId in
        guard let self, let sources = feed.snapshot?.issueSources[repoId], sources.hasChoice else { return nil }
        return .init(
          upstream: sources.upstreamCandidate?.slug ?? "", origin: sources.prs?.slug ?? "",
          usesOrigin: repos.first { $0.id == repoId }?.issueSourcePreference == "origin")
      },
      setIssueSource: { [weak self] repoId, origin in
        try await api.setIssueSourcePreference(repoId: repoId, origin ? "origin" : "upstream")
        await self?.rereadRepos(repoId)
      }
    ) { [weak self] provider, target, title, body in
      if provider == .linear {
        guard let team = teams.first(where: { $0.id == target }) else { return nil }
        return try await api.createLinearIssue(team: team, title: title, description: body)
      }
      guard let repo = self?.repos.first(where: { $0.id == target }) else { return nil }
      return try await api.createIssue(in: repo, gitLab: provider == .gitlab, title: title, body: body)
    } onCreated: { [weak self] item in
      self?.reload()
      if let item { self?.openDetail(item) }
    }
    let navigation = UINavigationController(rootViewController: compose)
    navigation.sheetPresentationController?.detents = [.large()]
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    topPresenter.present(navigation, animated: true)
  }

  // MARK: Loading

  private var taskQuery: TaskQuery {
    var query = TaskQuery(tab: list, sources: Set(shownSources))
    query.state = list == .forYou ? .open : state
    query.text = list == .forYou ? "" : typed
    query.repoIds = selectedRepoIds
    if query.reads.contains(.linear) { query.linearWorkspaceId = linearAccount?.selectedWorkspaceId }
    if query.reads.contains(.linear), list == .issues, query.state == .open, query.text.isEmpty, teamsNarrowed,
      selectedTeamIds.count <= TaskQuery.linearTeamLimit
    {
      query.linearTeamIds = selectedTeamIds
    }
    if query.reads.contains(.jira) { query.jiraSite = jiraAccount?.selection }
    if list == .forYou { query.inboxRepoId = prefs.inboxRepoId }
    return query
  }

  private var requestKey: AnyHashable {
    switch openBoard {
    case nil: taskQuery
    case .linear: ["linear", linearFilter, linearQuery, linearAccount?.selectedWorkspaceId ?? ""]
    case .github:
      [
        "project", projectQuery ?? "", projectSettings.activeProject?.key ?? "",
        projectSettings.activeProject.flatMap { projectSettings.lastViewByProject[$0.key] } ?? "",
      ]
    }
  }

  private func refresh() {
    let api = feed.api
    repoSlugs = nil
    reload(force: true)
    Task {
      async let linear = try? api.linearAccount()
      async let jira = try? api.jiraAccount()
      let (linearAccount, jiraAccount) = await (linear, jira)
      if let linearAccount { self.linearAccount = linearAccount }
      setJira(jiraAccount)
      await loadLinearTeams(force: true)
      if requestKey != loadedKey { sourcesChanged() }
    }
  }

  private func reload(force: Bool = false) {
    guard isConnected, isSupported, !hydrating else {
      if openBoard == nil { feed.show(taskQuery) }
      rebuildSections()
      return
    }
    let key = requestKey
    if key != loadedKey, table.window != nil { table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false) }
    loadTask?.cancel()
    loading = true
    loadError = nil
    switch openBoard {
    case nil: loadTab(refresh: force)
    case .github:
      if key != loadedKey { projectTable = nil }
      loadedKey = key
      loadProject(force: force)
    case .linear:
      if key != loadedKey { issues = [] }
      loadedKey = key
      loadLinear()
    }
    rebuildSections()
  }

  private func loadTab(refresh: Bool) {
    let query = taskQuery
    loadedKey = query
    feed.show(query)
    loadTask = Task {
      var queried: [TaskRepo] = []
      if !query.reads.isDisjoint(with: [.github, .gitlab]) {
        do {
          queried = try await loadRepos(force: refresh)
        } catch {
          guard !Task.isCancelled else { return }
          loading = false
          loadError = Self.message(error)
          rebuildSections()
          return
        }
      }
      guard !Task.isCancelled else { return }
      loading = false
      // Picked repositories that are gone have widened the query.
      let query = taskQuery
      loadedKey = query
      feed.read(query, repos: queried, refresh: refresh)
      updateChrome()
    }
  }

  /// The repositories the lists read: the picked ones, or all, each project once.
  private var queriedRepos: [TaskRepo] {
    let picked = repos.filter { selectedRepoIds.contains($0.id) }
    return picked.isEmpty ? repos : picked
  }

  private var servers: [HostSession] {
    guard session.server == nil, isConnected else { return [] }
    return HostServers.shown(session).compactMap { $0.relay == .ready ? session.session(forServer: $0.id) : nil }
  }

  private var serversAnswered: Bool { servers.allSatisfy { !$0.repos.isEmpty || $0.hasLiveWorktrees } }

  /// A server's projects join the lists once it has named them, which reads the lists again.
  private func readServerRepos() {
    // While the desktop is away the rows stay as they are.
    guard isConnected else { return }
    let servers = servers
    for server in servers { Task { server.start() } }
    let next = servers.flatMap(\.taskRepos)
    guard next != serverRepos else { return }
    let before = queriedRepos.map(\.id)
    serverRepos = next
    feed.routes.set(Dictionary(next.compactMap { repo in repo.server.map { (repo.id, $0) } }, uniquingKeysWith: { first, _ in first }))
    repoSlugs = nil
    guard loadedKey != nil, openBoard == nil, queriedRepos.map(\.id) != before else { return }
    Task { reload() }
  }

  /// The machine a project is on, named once the lists hold more than the desktop's.
  private func place(of repo: TaskRepo) -> String? {
    if repo.connectionId != nil { return "SSH" }
    guard !serverRepos.isEmpty else { return nil }
    return session.servers.first { $0.id == repo.server }?.label ?? HostServers.desktopLabel(session)
  }

  /// Whose project it is: its page, and a workspace started from it, belong there.
  private func owner(of item: TaskItem) -> HostSession {
    let repoId: String? =
      switch item {
      case .github(let work), .gitlab(let work): work.repoId
      default: nil
      }
    return serverRepos.first { $0.id == repoId }?.server.flatMap(session.session(forServer:)) ?? session
  }

  private func rereadRepos(_ repoId: String) async {
    if let server = serverRepos.first(where: { $0.id == repoId })?.server {
      await session.session(forServer: server)?.refresh()
    } else if let repos = try? await feed.api.taskRepos() {
      desktopRepos = repos
    }
  }

  private func loadRepos(force: Bool) async throws -> [TaskRepo] {
    let loaded = force || desktopRepos.isEmpty ? try await feed.api.keeping(TaskFeed.view).taskRepos() : desktopRepos
    if desktopRepos != loaded {
      desktopRepos = loaded
      // Picked repositories that are gone widen the filter rather than hide every row; a server's may still arrive.
      let ids = Set(repos.map(\.id))
      let kept = serversAnswered ? selectedRepoIds.filter(ids.contains) : selectedRepoIds
      if kept.count != selectedRepoIds.count { selectedRepoIds = kept }
      updateChrome()
    }
    return queriedRepos
  }

  private func loadLinear() {
    let key = loadedKey
    let api = feed.api
    let (filter, query, workspace) = (linearFilter, linearQuery, linearAccount?.selectedWorkspaceId)
    loadTask = Task {
      do {
        let read = try await api.linearIssues(filter: filter, query: query, workspaceId: workspace)
        guard !Task.isCancelled, key == loadedKey else { return }
        issues = read
        persistResume()
      } catch {
        guard !Task.isCancelled, key == loadedKey else { return }
        loadError = Self.message(error)
      }
      loading = false
      rebuildSections()
    }
  }

  /// The active project's remembered view, read with the search in place of its filter.
  private func loadProject(force: Bool) {
    let key = loadedKey
    let api = feed.api
    guard let project = projectSettings.activeProject else {
      loading = false
      persistResume()
      rebuildSections()
      return
    }
    guard let viewId = projectSettings.lastViewByProject[project.key] else {
      loading = false
      selectProject(project)
      return
    }
    let query = projectQuery
    loadTask = Task { [weak self] in
      guard let self else { return }
      do {
        if self.projectViews.isEmpty { self.projectViews = (try? await api.githubProjectViews(project)) ?? [] }
        let table = try await api.githubProjectTable(project, viewId: viewId, query: query)
        guard !Task.isCancelled, key == self.loadedKey else { return }
        self.loading = false
        self.projectError = nil
        self.projectTable = table
        if query == nil, !self.search.searchBar.isFirstResponder { self.search.searchBar.text = table?.filter ?? "" }
        self.persistResume()
        self.updateChrome()
        self.rebuildSections()
      } catch {
        guard !Task.isCancelled, key == self.loadedKey else { return }
        self.loading = false
        self.projectTable = nil
        self.projectError = Self.message(error)
        self.rebuildSections()
      }
    }
  }

  static func message(_ error: Error) -> String {
    if let words = HostText.start(ChatWriteRefusal(named: error), agent: nil) { return words }
    if let error = error as? RPCError, !error.message.isEmpty { return error.message }
    return error.localizedDescription
  }

  // MARK: Sections

  private func rebuildSections() {
    guard isViewLoaded else { return }
    var useBoard = false
    var shown: [ListSection] = []
    switch openBoard {
    case .github: shown = projectSections()
    case .linear:
      let sorted = TrackerIssue.sorted(filteredLinear, by: LinearOrder(rawValue: prefs.linearOrder) ?? .priority)
      let grouping = LinearGrouping(rawValue: prefs.linearGroup) ?? .none
      useBoard = !sorted.isEmpty
      // No grouping still needs columns: the board falls back to status.
      let columns = grouping == .none ? .status : grouping
      board.show(
        TrackerIssue.grouped(sorted, by: columns).map { group in
          .init(
            title: linearGroupLabel(group.issues[0], columns), color: linearGroupColor(group.issues[0], columns),
            issues: group.issues, lines: group.issues.map(linearSubtitle))
        }, showsStatus: prefs.linearDisplay.contains("state"))
    case nil: shown = taskSections()
    }
    board.isHidden = !useBoard
    table.isHidden = useBoard
    show(shown)
    updateHeader()
    updateFooter()
    showState(empty: !useBoard && shown.isEmpty)
  }

  private func taskSections() -> [ListSection] {
    let query = taskQuery
    guard feed.query == query, let snapshot = feed.snapshot else { return [] }
    let worktrees = ([session] + servers).flatMap(\.worktrees).filter { !$0.links.isEmpty }
    return snapshot.sections(query, search: typed, teams: teamsNarrowed ? selectedTeamIds : []).flatMap { section, items in
      let rows = items.map { item in
        (item: item, row: (id: item.id, row: Row.task(TaskRowContent(item, section: section, workspace: item.workspace(in: worktrees)))))
      }
      if let section {
        return [
          ListSection(
            key: section.rawValue, title: Self.heading(section), count: section == .review ? items.count : nil, rows: rows.map(\.row))
        ]
      }
      guard sort == .repository else { return [ListSection(key: "all", title: listHeading, rows: rows.map(\.row))] }
      return Dictionary(grouping: rows) { bucket($0.item) }.sorted {
        let order = $0.key.label.localizedStandardCompare($1.key.label)
        return order == .orderedSame ? $0.key.key < $1.key.key : order == .orderedAscending
      }.map { bucket, rows in
        ListSection(
          key: bucket.key, title: bucket.label, color: repos.first { $0.id == bucket.key }.map(Self.repoColor), rows: rows.map(\.row))
      }
    }
  }

  private struct Bucket: Hashable {
    var key: String
    var label: String
  }

  /// The project a row sorts under: its repository, Jira project or Linear team.
  private func bucket(_ item: TaskItem) -> Bucket {
    switch item {
    case .github(let work), .gitlab(let work): Bucket(key: work.repoId, label: work.repoName)
    case .todo(let todo): Bucket(key: todo.projectPath, label: todo.projectPath)
    case .linear(let issue), .jira(let issue):
      Bucket(key: "\(issue.workspaceId ?? ""):\(issue.teamId ?? "")", label: issue.teamName ?? issue.group ?? item.provider.label)
    }
  }

  private static func heading(_ section: TaskSection) -> String {
    switch section {
    case .review: String(localized: "tasks.providerItemList.needsYourReview", defaultValue: "Needs your review")
    case .mine: String(localized: "tasks.providerItemList.yourPullRequests", defaultValue: "Your pull requests")
    case .assigned: String(localized: "tasks.providerItemList.assignedToYou", defaultValue: "Assigned to you")
    }
  }

  private var listHeading: String {
    if !typed.isEmpty { return String(localized: "tasks.providerItemList.results", defaultValue: "Results") }
    return switch (list, state) {
    case (.pullRequests, .open): String(localized: "tasks.providerItemList.openPullRequests", defaultValue: "Open pull requests")
    case (.pullRequests, .merged): String(localized: "tasks.providerItemList.mergedPullRequests", defaultValue: "Merged pull requests")
    case (.pullRequests, .closed): String(localized: "tasks.providerItemList.closedPullRequests", defaultValue: "Closed pull requests")
    case (_, .open): String(localized: "tasks.providerItemList.openIssues", defaultValue: "Open issues")
    case (_, _): String(localized: "tasks.providerItemList.closedIssues", defaultValue: "Closed issues")
    }
  }

  /// Applies only what changed, so an agent starting or a refresh doesn't move the list.
  private func show(_ shown: [ListSection]) {
    var snapshot = NSDiffableDataSourceSnapshot<String, String>()
    var sections: [String: ListSection] = [:]
    var next: [String: Row] = [:]
    var changed: [String] = []
    for section in shown {
      // Its heading is part of its identity: a table asks for a header again only for a new section.
      let id = "\(section.key)|\(section.title ?? "")|\(section.count ?? -1)|\(section.note ?? "")|\(collapsedGroups.contains(section.key))"
      guard sections[id] == nil else { continue }
      sections[id] = section
      snapshot.appendSections([id])
      let fresh = section.rows.filter { next[$0.id] == nil }
      for (rowId, row) in fresh {
        next[rowId] = row
        if let old = rows[rowId], old != row { changed.append(rowId) }
      }
      snapshot.appendItems(fresh.map(\.id), toSection: id)
    }
    let current = dataSource.snapshot()
    self.sections = sections
    rows = next
    guard snapshot.sectionIdentifiers != current.sectionIdentifiers || snapshot.itemIdentifiers != current.itemIdentifiers || !changed.isEmpty
    else { return }
    snapshot.reconfigureItems(changed)
    dataSource.apply(snapshot, animatingDifferences: false)
  }

  private var filteredLinear: [TrackerIssue] {
    teamsNarrowed ? issues.filter { $0.teamId.map(selectedTeamIds.contains) ?? false } : issues
  }

  private func projectSections() -> [ListSection] {
    guard let table = projectTable else { return [] }
    let rows = visibleProjectRows(table)
    guard !rows.isEmpty else { return [] }
    return table.groups(rows).map { group in
      let collapsed = collapsedGroups.contains(group.key)
      return ListSection(
        key: group.key,
        title: table.groupBy == nil
          ? nil : (group.label.isEmpty ? String(localized: "tasks.githubProjectList.items", defaultValue: "Items") : group.label),
        count: table.groupBy == nil ? nil : group.rows.count, note: table.groupBy?.iterations[group.key].map(Self.dates),
        collapsible: table.groupBy != nil,
        rows: collapsed ? [] : group.rows.map { (id: "\(group.key)|\($0.id)", row: .project($0)) })
    }
  }

  private static func dates(_ iteration: GitHubProjectIteration) -> String {
    [
      iteration.endDate.map { "\(iteration.startDate) – \($0)" },
      iteration.isCurrent() ? String(localized: "orcaios.tasks.currentIteration", defaultValue: "Current") : nil,
    ].compactMap(\.self).joined(separator: " · ")
  }

  private static func status(of row: GitHubProjectRow) -> String {
    switch (row.itemType, row.state) {
    case ("REDACTED", _): String(localized: "tasks.itemMapping.status.restricted", defaultValue: "Restricted")
    case ("DRAFT_ISSUE", _): String(localized: "tasks.row.draft", defaultValue: "Draft")
    case _ where row.isDraft: String(localized: "tasks.row.draft", defaultValue: "Draft")
    case (_, "MERGED"): String(localized: "tasks.options.mergedState", defaultValue: "Merged")
    case (_, "CLOSED"): String(localized: "tasks.options.closedState", defaultValue: "Closed")
    default: String(localized: "tasks.options.openState", defaultValue: "Open")
    }
  }

  /// A field's value on a row, saying so when it is empty.
  private static func fieldText(_ row: GitHubProjectRow, _ field: GitHubProjectField) -> String {
    let more =
      field.dataType == "LINKED_PULL_REQUESTS" && row.moreLinkedPullRequests > 0
      ? String.localizedStringWithFormat(
        String(localized: "tasks.githubProjectList.linkedPullRequestsOverflow", defaultValue: "+%lld more"), row.moreLinkedPullRequests)
      : nil
    let parts = [row.value(for: field), more].compactMap(\.self)
    let value =
      parts.isEmpty ? String(localized: "tasks.githubProjectList.emptyField", defaultValue: "Empty") : parts.joined(separator: " ")
    return "\(field.name): \(value)"
  }

  private func linearGroupLabel(_ issue: TrackerIssue, _ grouping: LinearGrouping) -> String {
    switch grouping {
    case .none: String(localized: "tasks.reviewerLinear.issues", defaultValue: "Issues")
    case .status: issue.state ?? ""
    case .assignee: issue.assignee ?? String(localized: "tasks.reviewerLinear.unassigned", defaultValue: "Unassigned")
    case .priority: TrackerIssueGlyph.priorityLabel(issue.priority)
    case .team: issue.teamName ?? issue.group ?? ""
    }
  }

  private func linearGroupColor(_ issue: TrackerIssue, _ grouping: LinearGrouping) -> UIColor {
    switch grouping {
    case .status, .team: issue.stateColor.flatMap { UIColor(hex: $0) } ?? Palette.textMuted
    case .priority: issue.priority == 1 ? Palette.statusRed : Palette.accentBlue
    case .none, .assignee: Palette.accentBlue
    }
  }

  /// Linear's row text: identifier, then the chosen properties (reviewerLinear linearIssueSecondaryParts).
  private func linearSubtitle(_ issue: TrackerIssue) -> String {
    let shown = Set(linearDisplay)
    var parts = [issue.identifier]
    if shown.contains("state"), let state = issue.state { parts.append(state) }
    if shown.contains("priority") { parts.append(TrackerIssueGlyph.priorityLabel(issue.priority)) }
    if shown.contains("assignee"), let assignee = issue.assignee { parts.append(assignee) }
    if shown.contains("team"), let team = issue.teamName { parts.append(team) }
    if shown.contains("labels"), !issue.labels.isEmpty { parts.append(issue.labels.prefix(2).joined(separator: ", ")) }
    if shown.contains("updated"), let date = issue.updatedDate,
      let age = RelativeTime.short(date.timeIntervalSince1970 * 1000)
    {
      parts.append(age)
    }
    return parts.joined(separator: " · ")
  }

  // MARK: Header and footer

  private static func text(_ note: TaskNote) -> String {
    switch note {
    case .repositories(let failed, let total):
      String.localizedStringWithFormat(
        String(localized: "orcaios.tasks.partialFailure", defaultValue: "%1$@ of %2$lld repositories failed to load."), String(failed), total)
    case .issues(_, let source, let message):
      HostText.join([
        String(format: String(localized: "tasks.legacySurface.loadIssuesFailed", defaultValue: "Couldn't load issues from %1$@."), source), message,
      ])
    case .fellBack(let repo):
      String(
        format: String(
          localized: "tasks.legacySurface.sourceFallback",
          defaultValue: "Preferred issue source upstream is unavailable for %1$@. Using origin."), repo)
    case .source(let provider, let message): "\(provider.label): \(message)"
    case .jiraText(let reason):
      [
        String(
          localized: "auto.components.TaskPage.jiraTextMatchesNotice",
          defaultValue: "Showing text matches. Jira couldn't run this search as JQL."), reason,
      ].filter { !$0.isEmpty }.joined(separator: " ")
    }
  }

  /// Over the rows: that the desktop is away and how old they are, then what a read left out, with Retry.
  private func updateHeader() {
    var lines: [(text: String, color: UIColor)] = []
    var retries: (() -> Void)?
    if !rows.isEmpty, !isConnected {
      lines.append(
        (
          String(format: String(localized: "components.hostOfflineBanner.offline", defaultValue: "Can’t reach %1$@"), session.name),
          Palette.textPrimary
        ))
      if openBoard == nil, let read = feed.snapshot?.readAt {
        let time = read.formatted(date: Calendar.current.isDateInToday(read) ? .omitted : .abbreviated, time: .shortened)
        lines.append(
          (String(format: String(localized: "components.hostOfflineBanner.asOf", defaultValue: "As of %1$@"), time), Palette.textSecondary))
      }
      retries = { [weak self] in self?.session.nudge(retryRelay: true) }
    } else if !rows.isEmpty, openBoard == nil, feed.query == taskQuery {
      let notes = feed.snapshot?.notes ?? []
      lines = notes.map { (Self.text($0), Palette.statusAmber) }
      if notes.contains(where: { if case .fellBack = $0 { false } else if case .jiraText = $0 { false } else { true } }) {
        retries = { [weak self] in self?.reload(force: true) }
      }
    }
    if isProjectMode, projectTable?.hidesParents == true {
      lines.append(
        (
          String(localized: "tasks.legacySurface.subIssueDataUnavailable", defaultValue: "Sub-issue data is unavailable for your token."),
          Palette.statusAmber
        ))
    }
    let key = lines.map(\.text).joined(separator: "\n") + (retries == nil ? "" : "|retry") + "|\(table.bounds.width)"
    guard key != headerKey else { return }
    headerKey = key
    guard !lines.isEmpty else {
      table.tableHeaderView = nil
      return
    }
    let text = UIStackView(arrangedSubviews: lines.map { TextLabel($0.text, size: 13, color: $0.color, lines: 3) })
    text.axis = .vertical
    text.spacing = Spacing.xs
    let row = UIStackView(arrangedSubviews: [text])
    row.spacing = Spacing.md
    row.alignment = .center
    if let retries {
      var configuration = UIButton.Configuration.gray()
      configuration.title = String(localized: "common.retry", defaultValue: "Retry")
      configuration.buttonSize = .small
      let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in retries() })
      button.setContentCompressionResistancePriority(.required, for: .horizontal)
      button.setContentHuggingPriority(.required, for: .horizontal)
      row.addArrangedSubview(button)
    }
    table.tableHeaderView = sized(row, insets: UIEdgeInsets(top: Spacing.md, left: Spacing.xl, bottom: Spacing.xs, right: Spacing.xl))
  }

  /// Under the rows: the next page arriving, why it didn't, or For you's Show more.
  private func updateFooter() {
    let active = openBoard == nil && feed.query == taskQuery && !rows.isEmpty
    let more = active && feed.snapshot?.hasMore == true
    let key = "\(active)|\(more)|\(feed.isReadingMore)|\(String(describing: feed.moreFailure))|\(list)|\(table.bounds.width)"
    guard key != footerKey else { return }
    footerKey = key
    guard active else {
      table.tableFooterView = nil
      return
    }
    let stack = UIStackView()
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = Spacing.sm
    if feed.isReadingMore {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      stack.addArrangedSubview(spinner)
    } else {
      var retry = false
      switch feed.moreFailure {
      case .failed(let page):
        retry = true
        stack.addArrangedSubview(
          TextLabel(
            String(
              format: String(localized: "tasks.pagination.loadPageFailed", defaultValue: "Page %1$@ could not be loaded from GitHub."),
              String(page)), size: 13, color: Palette.textSecondary, alignment: .center, lines: 0))
      case .unreachable(let page):
        stack.addArrangedSubview(
          TextLabel(
            String(
              format: String(
                localized: "tasks.pagination.pageUnreachable", defaultValue: "Page %1$@ is beyond what GitHub search can return."),
              String(page)), size: 13, color: Palette.textSecondary, alignment: .center, lines: 0))
      case nil: break
      }
      if more, retry || list == .forYou {
        var configuration = UIButton.Configuration.gray()
        configuration.title =
          retry
          ? String(localized: "common.retry", defaultValue: "Retry")
          : String(localized: "tasks.providerItemList.showMore", defaultValue: "Show more")
        configuration.buttonSize = .small
        stack.addArrangedSubview(
          UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.feed.readMore() }))
      }
    }
    table.tableFooterView =
      stack.arrangedSubviews.isEmpty
      ? nil : sized(stack, insets: UIEdgeInsets(top: Spacing.md, left: Spacing.xl, bottom: Spacing.xl, right: Spacing.xl))
  }

  /// A table's header and footer take a frame, not constraints.
  private func sized(_ content: UIView, insets: UIEdgeInsets) -> UIView {
    let holder = UIView()
    holder.addSubview(content)
    content.pin(to: holder, insets: insets)
    let size = holder.systemLayoutSizeFitting(
      CGSize(width: max(table.bounds.width, 200), height: 0), withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel)
    holder.frame = CGRect(origin: .zero, size: CGSize(width: table.bounds.width, height: size.height))
    return holder
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    updateHeader()
    updateFooter()
  }

  // MARK: State

  private var hasSearch: Bool {
    switch openBoard {
    case .github: projectQuery != nil
    case .linear: !linearQuery.isEmpty
    case nil: !typed.isEmpty
    }
  }

  private var emptyLabel: String {
    if hasSearch {
      return isProjectMode
        ? String(localized: "tasks.githubProjectList.noMatches", defaultValue: "No project items match.")
        : String(localized: "tasks.connectionPresentation.noMatchingTasks", defaultValue: "No matching tasks")
    }
    switch openBoard {
    case .github: return String(localized: "tasks.githubProjectList.noItems", defaultValue: "No project items")
    case .linear: return String(localized: "tasks.taskViewOptions.noLinearTasks", defaultValue: "No Linear tasks")
    case nil: break
    }
    return switch (list, state) {
    case (.forYou, _): String(localized: "tasks.taskViewOptions.nothingForYou", defaultValue: "Nothing assigned to you")
    case (.issues, .open): String(localized: "tasks.taskViewOptions.noOpenIssues", defaultValue: "No open issues")
    case (.issues, _): String(localized: "tasks.taskViewOptions.noClosedIssues", defaultValue: "No closed issues")
    case (.pullRequests, .open): String(localized: "tasks.taskViewOptions.noOpenPullRequests", defaultValue: "No open pull requests")
    case (.pullRequests, .merged):
      String(localized: "tasks.taskViewOptions.noMergedPullRequests", defaultValue: "No merged pull requests")
    case (.pullRequests, .closed):
      String(localized: "tasks.taskViewOptions.noClosedPullRequests", defaultValue: "No closed pull requests")
    }
  }

  private func showState(empty: Bool) {
    refreshLine.set(!empty && isConnected && (loading || (openBoard == nil && feed.isReading)))
    let config = empty ? stateConfiguration() : nil
    // Behind the list, so the tabs above it stay live.
    table.backgroundView = config.map { UIContentUnavailableView(configuration: $0) }
  }

  private func showState() { showState(empty: rows.isEmpty && board.isHidden) }

  private func stateConfiguration() -> UIContentUnavailableConfiguration? {
    func state(_ icon: Lucide, _ text: String, _ detail: String? = nil, button: String? = nil, action: (() -> Void)? = nil)
      -> UIContentUnavailableConfiguration
    {
      var config = UIContentUnavailableConfiguration.empty()
      config.image = icon.image(size: 24, strokeWidth: 1.75)
      config.text = text
      config.secondaryText = detail
      if let button, let action {
        var configuration = UIButton.Configuration.glass()
        configuration.title = button
        config.button = configuration
        config.buttonProperties.primaryAction = UIAction { _ in action() }
      }
      return config
    }
    var config: UIContentUnavailableConfiguration
    let busy = loading || hydrating || (openBoard == nil && feed.isReading)
    if !isSupported {
      config = state(.listTodo, String(localized: "tasks.listSurface.needsNewerOrca", defaultValue: "Tasks needs a newer version."))
    } else if !isConnected {
      config = state(
        .wifiOff, String(format: String(localized: "common.offline.waitingFor", defaultValue: "Waiting for %@"), session.name),
        String(localized: "common.offline.message", defaultValue: "Check that the host is awake and Orca is running."),
        button: String(localized: "common.offline.reconnect", defaultValue: "Reconnect")
      ) { [weak self] in self?.session.nudge(retryRelay: true) }
    } else if busy {
      config = .loading()
      config.text =
        isProjectMode
        ? String(localized: "tasks.githubProjectList.loading", defaultValue: "Loading project…")
        : String(localized: "tasks.listState.loading", defaultValue: "Loading tasks…")
    } else if isProjectMode, projectSettings.activeProject == nil {
      config = state(
        .listTodo, String(localized: "tasks.githubProjectList.chooseProject", defaultValue: "Choose a GitHub project"),
        button: String(localized: "tasks.githubProjectList.browseProjects", defaultValue: "Browse projects")
      ) { [weak self] in self?.showProjectPicker() }
    } else if let error = isProjectMode ? projectError : loadError ?? (openBoard == nil ? feed.failure : nil) {
      config = state(
        .circleAlert, String(localized: "common.loadError.title", defaultValue: "Unable to Load"), error,
        button: String(localized: "common.retry", defaultValue: "Retry")
      ) { [weak self] in self?.reload(force: true) }
    } else if hasSearch {
      config = state(
        .inbox, emptyLabel, button: String(localized: "common.noMatch.clearSearch", defaultValue: "Clear search")
      ) { [weak self] in self?.clearSearch() }
      if openBoard == nil, feed.snapshot?.hasMore == true {
        var more = UIButton.Configuration.plain()
        more.title = String(localized: "tasks.providerItemList.showMore", defaultValue: "Show more")
        config.secondaryButton = more
        config.secondaryButtonProperties.primaryAction = UIAction { [weak self] _ in self?.feed.readMore() }
      }
    } else {
      config = state(.inbox, emptyLabel)
    }
    // components/feedback/MobileStateView.tsx: a 24 pt muted glyph over a 15 pt semibold title.
    config.imageProperties.tintColor = Palette.textMuted
    config.textProperties.font = .systemFont(ofSize: 15, weight: .semibold)
    config.textProperties.color = Palette.textPrimary
    config.secondaryTextProperties.font = .systemFont(ofSize: 13)
    config.secondaryTextProperties.color = Palette.textSecondary
    return config
  }

  // MARK: Opening rows

  private func openDetail(_ item: TaskItem) {
    // A GitLab todo opens on GitLab.
    if case .todo(let todo) = item {
      if let url = URL(string: todo.targetUrl) { UIApplication.shared.open(url) }
      return
    }
    let detail = TaskDetailViewController(session: owner(of: item), item: item)
    detail.onOpenWorkspace = onOpenWorkspace
    detail.onChanged = { [weak self] item, left in self?.taskChanged(item, left: left) }
    detail.onAddedRepository = { [weak self] in
      guard let self else { return }
      repoSlugs = nil
      Task { _ = try? await self.loadRepos(force: true) }
    }
    navigationController?.pushViewController(detail, animated: true)
  }

  /// A project row's issue or pull request opens on its own page when a project here points at its repository.
  private func open(_ row: GitHubProjectRow) {
    let fallback = { if let url = row.url.flatMap(URL.init(string:)) { UIApplication.shared.open(url) } }
    guard let slug = row.repository?.lowercased(), row.number != nil, row.itemType != "DRAFT_ISSUE" else {
      fallback()
      return
    }
    let api = feed.api
    Task {
      if repoSlugs == nil {
        let repos = (try? await loadRepos(force: false)) ?? []
        let all = self.repos.isEmpty ? repos : self.repos
        var slugs: [String: TaskRepo] = [:]
        await withTaskGroup(of: (TaskRepo, GitHubOwnerRepo?).self) { group in
          for repo in all { group.addTask { (repo, try? await api.githubRepoSlug(repoId: repo.id)) } }
          for await (repo, owner) in group {
            if let owner { slugs[owner.slug.lowercased()] = slugs[owner.slug.lowercased()] ?? repo }
          }
        }
        repoSlugs = slugs
      }
      guard let item = row.workItem(in: repoSlugs?[slug]) else {
        fallback()
        return
      }
      openDetail(.github(item))
    }
  }

  /// A closed or merged task leaves the lists at once; the read behind it settles the rest.
  private func taskChanged(_ item: TaskItem, left: Bool) {
    feed.change(item, to: left ? nil : item)
    if case .linear(let issue) = item, let index = issues.firstIndex(where: { $0.id == issue.id }) { issues[index] = issue }
    if left { reload() } else { rebuildSections() }
  }

  private func changeStatus(_ issue: TrackerIssue) {
    let api = feed.api
    TaskActions.pickLinearState(issue, api: api, from: self) { [weak self] state in
      guard state.name != issue.state || state.type != issue.stateType else { return }
      Task {
        do {
          try await api.setLinearState(issueId: issue.id, stateId: state.id, workspaceId: issue.workspaceId)
          var moved = issue
          (moved.state, moved.stateType, moved.stateColor) = (state.name, state.type, state.color)
          self?.taskChanged(.linear(moved), left: false)
        } catch {
          self?.topPresenter.alert(TaskActions.message(error, fallback: TaskActions.updateFailed(.linear(issue))))
        }
      }
    }
  }

  // MARK: Rows

  private func configure(_ cell: UITableViewCell, _ row: Row) {
    switch row {
    case .task(let content):
      cell.accessoryType = .none
      cell.contentConfiguration = content
    case .project(let item):
      cell.accessoryType = .disclosureIndicator
      var content = UIListContentConfiguration.subtitleCell()
      content.textProperties.font = .systemFont(ofSize: 16)
      content.textProperties.numberOfLines = 2
      content.secondaryTextProperties.color = Palette.textSecondary
      content.secondaryTextProperties.font = .systemFont(ofSize: 13)
      content.imageProperties.reservedLayoutSize = CGSize(width: 22, height: 22)
      content.text = item.title
      let repository = item.repository ?? projectTable?.projectTitle ?? ""
      let number = item.number.map { " #\($0)" } ?? ""
      let kind =
        switch item.itemType {
        case "PULL_REQUEST":
          String(
            format: String(localized: "tasks.githubProjectList.pullRequestSubtitle", defaultValue: "Pull request · %1$@%2$@"),
            repository, number)
        case "ISSUE":
          String(
            format: String(localized: "tasks.githubProjectList.issueSubtitle", defaultValue: "Issue · %1$@%2$@"), repository,
            number)
        default:
          String(
            format: String(localized: "tasks.githubProjectList.itemSubtitle", defaultValue: "Project item · %1$@%2$@"),
            repository, number)
        }
      let age = item.updatedDate.flatMap { RelativeTime.short($0.timeIntervalSince1970 * 1000) }
      var lines = [[kind, Self.status(of: item), age].compactMap(\.self).joined(separator: " · ")]
      if let table = projectTable {
        let hidden = Set(hiddenProjectFields[table.visibilityKey] ?? [])
        let fields = table.summaryFields.filter { !hidden.contains($0.id) && $0.id != table.groupBy?.id }
        let values = fields.prefix(4).map { Self.fieldText(item, $0) }
        var line = values.joined(separator: " · ")
        if fields.count > 4 {
          line += " "
            + String.localizedStringWithFormat(
              String(localized: "tasks.githubProjectList.moreFields", defaultValue: "+%lld fields"), fields.count - 4)
        }
        if !line.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(line) }
      }
      content.secondaryText = lines.joined(separator: "\n")
      content.secondaryTextProperties.numberOfLines = 4
      let state = (item.state ?? "OPEN").lowercased()
      let glyph: (Lucide, UIColor) =
        switch (item.itemType, state) {
        case ("PULL_REQUEST", "merged"): (.gitMerge, Palette.statusPurple)
        case ("PULL_REQUEST", "closed"): (.gitPullRequestClosed, Palette.statusRed)
        case ("PULL_REQUEST", _): (item.isDraft ? .gitPullRequestDraft : .gitPullRequest, item.isDraft ? Palette.textMuted : Palette.statusGreen)
        case ("ISSUE", "closed"): (.circleCheck, Palette.statusPurple)
        case ("ISSUE", _): (.circleDot, Palette.statusGreen)
        default: (.circleDashed, Palette.textMuted)
        }
      content.image = glyph.0.image(size: 18)
      content.imageProperties.tintColor = glyph.1
      cell.accessibilityLabel = item.title
      cell.contentConfiguration = content
    }
  }

  private func url(of row: Row) -> String? {
    switch row {
    case .task(let content): content.item.url
    case .project(let item): item.url
    }
  }
}

extension TasksViewController: UISearchBarDelegate {
  // For you narrows as you type; elsewhere typing is a draft and Search sends it, as the official bottom bar does.
  func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
    let text = (searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    searchBar.resignFirstResponder()
    switch openBoard {
    // A project search replaces the view's own filter; the view's filter itself clears the override.
    case .github: projectQuery = text == projectTable?.filter ? nil : text
    case .linear: linearQuery = text
    case nil:
      typed = text
      if list == .forYou {
        rebuildSections()
        return
      }
    }
    reload()
  }

  func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
    if openBoard == nil, list == .forYou {
      typed = searchText
      rebuildSections()
    } else if searchText.isEmpty, !searchBar.isFirstResponder {
      clearSearch()
    }
  }

  func searchBarCancelButtonClicked(_ searchBar: UISearchBar) { clearSearch() }

  private func clearSearch() {
    guard hasSearch else {
      search.searchBar.text = isProjectMode ? projectTable?.filter ?? "" : ""
      return
    }
    search.searchBar.text = ""
    switch openBoard {
    case .github: projectQuery = nil
    case .linear: linearQuery = ""
    case nil:
      typed = ""
      if list == .forYou {
        rebuildSections()
        return
      }
    }
    reload()
  }
}

extension TasksViewController: UITableViewDelegate {
  private func section(at index: Int) -> ListSection? {
    dataSource.sectionIdentifier(for: index).flatMap { sections[$0] }
  }

  func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    guard let group = self.section(at: section), let title = group.title else { return nil }
    let header = tableView.dequeueReusableHeaderFooterView(withIdentifier: "group") ?? UITableViewHeaderFooterView()
    var content = UIListContentConfiguration.prominentInsetGroupedHeader()
    content.text = title
    content.textProperties.font = .systemFont(ofSize: 15, weight: .semibold)
    content.secondaryText = [group.count.map(String.init), group.note].compactMap(\.self).joined(separator: " · ")
    content.secondaryTextProperties.color = Palette.textMuted
    content.prefersSideBySideTextAndSecondaryText = true
    if group.collapsible {
      let collapsed = collapsedGroups.contains(group.key)
      content.image = (collapsed ? Lucide.chevronRight : Lucide.chevronDown).image(size: 14)
      content.imageProperties.tintColor = Palette.textMuted
    } else if let color = group.color {
      content.image = UIImage(systemName: "circle.fill")?.withConfiguration(UIImage.SymbolConfiguration(pointSize: 8))
      content.imageProperties.tintColor = color
    }
    header.contentConfiguration = content
    header.gestureRecognizers?.forEach { header.removeGestureRecognizer($0) }
    header.accessibilityTraits = .header
    if group.collapsible {
      header.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggleGroup(_:))))
      header.accessibilityIdentifier = group.key
      header.accessibilityTraits = .button
    }
    return header
  }

  @objc private func toggleGroup(_ gesture: UITapGestureRecognizer) {
    guard let key = gesture.view?.accessibilityIdentifier else { return }
    Haptics.select()
    if collapsedGroups.contains(key) { collapsedGroups.remove(key) } else { collapsedGroups.insert(key) }
    rebuildSections()
  }

  func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
    self.section(at: section)?.title == nil ? (section == 0 ? Spacing.sm : Spacing.lg) : UITableView.automaticDimension
  }

  // Issues and Pull requests read on as their end nears.
  func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
    guard openBoard == nil, list != .forYou, feed.moreFailure == nil, feed.snapshot?.hasMore == true, !feed.isReadingMore,
      indexPath.section == tableView.numberOfSections - 1,
      indexPath.row >= tableView.numberOfRows(inSection: indexPath.section) - 5
    else { return }
    feed.readMore()
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    Haptics.select()
    tableView.deselectRow(at: indexPath, animated: true)
    switch dataSource.itemIdentifier(for: indexPath).flatMap({ rows[$0] }) {
    case .task(let content): openDetail(content.item)
    case .project(let row): open(row)
    case nil: break
    }
  }

  func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint)
    -> UIContextMenuConfiguration?
  {
    guard let row = dataSource.itemIdentifier(for: indexPath).flatMap({ rows[$0] }), let link = url(of: row),
      let url = URL(string: link), !link.isEmpty
    else { return nil }
    let provider: TaskProvider = if case .task(let content) = row { content.item.provider } else { .github }
    return UIContextMenuConfiguration(actionProvider: { _ in
      UIMenu(children: [
        UIAction(title: TaskActions.openTitle(provider), image: Lucide.externalLink.image(size: 18)) { _ in
          UIApplication.shared.open(url)
        },
        UIAction(
          title: String(localized: "tasks.itemActions.copyLink", defaultValue: "Copy link"), image: Lucide.copy.image(size: 18)
        ) { _ in UIPasteboard.general.string = link },
      ])
    })
  }
}

/// The glyph and colour for an issue's or pull request's state, as GitHub draws them.
struct TaskStateGlyph {
  let icon: Lucide
  let color: UIColor
  let label: String

  init(_ item: GitHubWorkItem) {
    let open = String(localized: "tasks.options.openState", defaultValue: "Open")
    let closed = String(localized: "tasks.options.closedState", defaultValue: "Closed")
    switch (item.kind, item.state) {
    case (.issue, "closed"): (icon, color, label) = (.circleCheck, Palette.statusPurple, closed)
    case (.issue, _): (icon, color, label) = (.circleDot, Palette.statusGreen, open)
    case (.pr, "merged"):
      (icon, color, label) = (
        .gitMerge, Palette.statusPurple, String(localized: "tasks.options.mergedState", defaultValue: "Merged")
      )
    case (.pr, "closed"): (icon, color, label) = (.gitPullRequestClosed, Palette.statusRed, closed)
    case (.pr, "draft"):
      (icon, color, label) = (
        .gitPullRequestDraft, Palette.textMuted,
        String(localized: "pullRequest.prChecksPresentation.stateDraft", defaultValue: "Draft")
      )
    case (.pr, _): (icon, color, label) = (.gitPullRequest, Palette.statusGreen, open)
    }
  }
}

extension UIViewController {
  fileprivate func alert(_ message: String) {
    let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default))
    topPresenter.present(alert, animated: true)
  }
}

/// A reason Tasks words itself, shown as the error's message.
struct TaskMessage: LocalizedError {
  let errorDescription: String?

  init(_ message: String) { errorDescription = message }
}
