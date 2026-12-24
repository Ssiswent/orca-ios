import OrcaCore
import UIKit

/// A computer's Automations page (automations/AutomationManager.tsx): its automations, or every run of them.
final class HostAutomationsViewController: AutomationPageController, UISearchResultsUpdating {
  private enum Tab: Int { case automations, runs }

  private let segments = UISegmentedControl()
  private let search = UISearchController(searchResultsController: nil)
  private var list = Tab.automations
  /// The automation or the new one's editor to open once the list is in.
  private var focus: String?
  private var startsInEditor: Bool
  private var filter = AutomationRunFilter()
  private var history: AutomationRunHistory
  /// Each tab's words, kept while the other is up.
  private var queries: [Tab: String] = [:]
  /// What the bar shows, so typing in its field doesn't rebuild it.
  private var barShows: String?
  private var appeared = false

  /// `focus`: the automation it opens on.
  init(model: AutomationsModel, focus: String? = nil, startsInEditor: Bool = false) {
    self.focus = focus
    self.startsInEditor = startsInEditor
    history = AutomationRunHistory(model: model, automationId: nil)
    super.init(model: model)
  }

  convenience init(session: HostSession, focus: String? = nil) {
    self.init(model: AutomationsModel(session: session), focus: focus)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "automations.mobile.automations", defaultValue: "Automations")
    navigationItem.backButtonDisplayMode = .minimal
    let add = UIBarButtonItem(
      image: Lucide.plus.image(size: 20, strokeWidth: 2.2), primaryAction: UIAction(image: Lucide.plus.image(size: 20, strokeWidth: 2.2)) {
        [weak self] _ in self?.create()
      })
    add.accessibilityLabel = String(localized: "automations.mobile.newAutomation", defaultValue: "New automation")
    navigationItem.rightBarButtonItem = add

    segments.insertSegment(
      withTitle: String(localized: "automations.mobile.automations", defaultValue: "Automations"), at: 0, animated: false)
    segments.insertSegment(withTitle: String(localized: "automations.mobile.runs", defaultValue: "Runs"), at: 1, animated: false)
    segments.selectedSegmentIndex = 0
    segments.addAction(
      UIAction { [weak self] _ in
        guard let self else { return }
        Haptics.select()
        self.show(Tab(rawValue: self.segments.selectedSegmentIndex) ?? .automations)
      }, for: .valueChanged)
    let header = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: 48))
    segments.translatesAutoresizingMaskIntoConstraints = false
    header.addSubview(segments)
    NSLayoutConstraint.activate([
      segments.leadingAnchor.constraint(equalTo: header.layoutMarginsGuide.leadingAnchor),
      segments.trailingAnchor.constraint(equalTo: header.layoutMarginsGuide.trailingAnchor),
      segments.centerYAnchor.constraint(equalTo: header.centerYAnchor),
    ])
    tableView.tableHeaderView = header
    tableView.keyboardDismissMode = .onDrag
    refreshControl = UIRefreshControl(
      frame: .zero,
      primaryAction: UIAction { [weak self] _ in
        Task {
          await self?.model.read(explicit: true)
          self?.refreshControl?.endRefreshing()
        }
      })
    search.searchResultsUpdater = self
    search.obscuresBackgroundDuringPresentation = false
    navigationItem.preferredSearchBarPlacement = .integrated
  }

  override func updateProperties() {
    super.updateProperties()
    navigationItem.subtitle = model.session.name
    drawHosts()
    navigationItem.rightBarButtonItem?.isEnabled = !model.disabled && model.loaded
    segments.isEnabled = !model.busy
    if list == .runs { history.follow() }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    appeared = true
    land()
  }

  /// A link lands on the automation itself; one the list no longer has stays here.
  private func land() {
    guard model.loaded, !model.isSaved, appeared, view.window != nil, focus != nil || startsInEditor else { return }
    if let id = focus {
      focus = nil
      if model.row(id) != nil { return open(id, animated: false) }
    }
    if startsInEditor {
      startsInEditor = false
      create()
    }
  }

  /// The computer and the servers behind it, each with automations of its own; the title picks one.
  private func drawHosts() {
    let session = model.session
    let computer = session.computer ?? session
    var servers = HostServers.shown(computer)
    // One the phone also pairs with is left out, but stays while it is the one open.
    if let open = session.server, !servers.contains(where: { $0.id == open.id }) { servers.insert(open, at: 0) }
    guard !servers.isEmpty else {
      navigationItem.titleMenuProvider = nil
      return
    }
    let choices =
      [UIAction(title: computer.name, state: session.server == nil ? .on : .off) { [weak self] _ in self?.go(to: computer) }]
      + servers.map { server in
        let ready = server.relay == .ready
        return UIAction(
          title: server.label, subtitle: ready ? nil : String(localized: "automations.mobile.unavailable", defaultValue: "Unavailable"),
          attributes: ready ? [] : .disabled, state: session.server?.id == server.id ? .on : .off
        ) { [weak self] _ in
          if let next = computer.session(forServer: server.id) { self?.go(to: next) }
        }
      }
    navigationItem.titleMenuProvider = { _ in
      UIMenu(title: String(localized: "automations.mobile.host", defaultValue: "Host"), children: choices)
    }
  }

  private func go(to next: HostSession) {
    guard next !== model.session, let navigation = navigationController,
      let index = navigation.viewControllers.firstIndex(of: self)
    else { return }
    next.start()
    var pages = navigation.viewControllers
    pages[index] = HostAutomationsViewController(session: next)
    navigation.setViewControllers(pages, animated: false)
  }

  private func show(_ next: Tab) {
    queries[list] = search.searchBar.text
    list = next
    segments.selectedSegmentIndex = next.rawValue
    search.isActive = false
    search.searchBar.text = queries[next]
    setNeedsUpdateProperties()
  }

  private func open(_ id: String, animated: Bool = true) {
    let page = AutomationDetailViewController(model: model, id: id) { [weak self] in
      guard let self else { return }
      self.filter.automationId = id
      self.filtered()
      self.show(.runs)
      self.navigationController?.popToViewController(self, animated: true)
    }
    navigationController?.pushViewController(page, animated: animated)
  }

  private func create() {
    model.forgetFailure()
    present(AutomationEditorViewController.sheet(model: model) { [weak self] id in self.map { $0.open(id) } }, animated: true)
  }

  // MARK: Search and filter

  func updateSearchResults(for searchController: UISearchController) { draw() }

  private var query: String { search.searchBar.text ?? "" }

  /// The bar under the thumb: search, with the filter beside it on Runs.
  private func drawBar(searches: Bool) {
    guard searches else {
      if navigationItem.searchController != nil { navigationItem.searchController = nil }
      if !bar.isEmpty { bar = [] }
      barShows = nil
      return
    }
    if navigationItem.searchController == nil { navigationItem.searchController = search }
    let placeholder =
      list == .runs
      ? String(localized: "automations.mobile.searchRuns", defaultValue: "Search runs")
      : String(localized: "automations.mobile.searchAutomations", defaultValue: "Search automations")
    if search.searchBar.placeholder != placeholder { search.searchBar.placeholder = placeholder }
    let count = list == .runs ? filter.count : 0
    guard barShows != "\(list)\(count)" else { return }
    barShows = "\(list)\(count)"
    var items = [navigationItem.searchBarPlacementBarButtonItem]
    if list == .runs {
      let button = UIBarButtonItem(
        image: Lucide.slidersHorizontal.image(size: 20), primaryAction: UIAction(image: Lucide.slidersHorizontal.image(size: 20)) {
          [weak self] _ in self?.showFilter()
        })
      button.accessibilityLabel =
        count == 0
        ? String(localized: "automations.mobile.filter", defaultValue: "Filter")
        : String(localized: "automations.mobile.filterActive", defaultValue: "Filter, \(count) active")
      if count > 0 { button.badge = .count(count) }
      items.insert(button, at: 0)
    }
    bar = items
  }

  private func showFilter() {
    let sheet = AutomationRunFilterViewController(model: model, filter: filter) { [weak self] next in
      self?.filter = next
      self?.filtered()
    }
    let navigation = UINavigationController(rootViewController: sheet)
    navigation.sheetPresentationController?.detents = [.medium(), .large()]
    present(navigation, animated: true)
  }

  private func filtered() {
    if history.automationId != filter.automationId {
      history = AutomationRunHistory(model: model, automationId: filter.automationId)
    }
    setNeedsUpdateProperties()
  }

  // MARK: Rows

  override func build(_ sections: inout [Section]) {
    if model.loaded, focus != nil || startsInEditor { Task { [weak self] in self?.land() } }
    // A list that never loaded shows only why.
    guard model.loaded || model.failure == nil else { return drawBar(searches: false) }
    if list == .runs {
      drawBar(searches: true)
      return buildRuns(&sections)
    }
    drawBar(searches: model.loaded && !model.rows.isEmpty)
    guard model.loaded else {
      guard model.connected else { return }
      return sections.append(
        state(Self.loading(String(localized: "automations.mobile.loadingAutomations", defaultValue: "Loading automations…"))))
    }
    guard !model.rows.isEmpty else {
      var empty = Self.empty(
        .calendarClock, String(localized: "automations.mobile.noAutomations", defaultValue: "No automations yet"),
        String(localized: "automations.mobile.noAutomationsHint", defaultValue: "Schedule an agent to work on this computer."))
      if !model.disabled {
        empty.button = .prominentGlass()
        empty.button.title = String(localized: "automations.mobile.newAutomation", defaultValue: "New automation")
        empty.button.baseBackgroundColor = Palette.createActionFill
        empty.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.create() }
      }
      return sections.append(state(empty))
    }
    let asked = ListSearch(query)
    let rows = model.rows.compactMap { automation -> Styled? in
      var match: AutomationSearchMatch?
      if let asked {
        match = AutomationSearchMatch(
          asked, name: automation.name, line: AutomationPresentation.line(automation, project: model.project(automation)),
          agent: BotRowText.agentName(automation.agentId), prompt: automation.prompt)
        if match == nil { return nil }
      }
      return automationRow(automation, match: match, enabled: !model.disabled) { [weak self] on in
        self?.model.toggle(automation, enabled: on)
      } onOpen: { [weak self] in
        self?.open(automation.id)
      }
    }
    guard !rows.isEmpty else {
      var none = Self.empty(.search, String(localized: "common.noMatch.title", defaultValue: "No matches"))
      none.button = .plain()
      none.button.title = String(localized: "common.noMatch.clearSearch", defaultValue: "Clear search")
      none.buttonProperties.primaryAction = UIAction { [weak self] _ in
        self?.search.searchBar.text = ""
        self?.draw()
      }
      return sections.append(state(none))
    }
    add(rows, to: &sections)
  }

  private func buildRuns(_ sections: inout [Section]) {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let visible = history.runs.filter {
      AutomationPresentation.matches($0, outcome: filter.outcome) && (query.isEmpty || $0.title.lowercased().contains(query))
    }
    let history = history
    let more = String(localized: "automations.mobile.loadMoreRuns", defaultValue: "Load more runs")
    guard !visible.isEmpty else {
      var state: UIContentUnavailableConfiguration
      if let error = history.error {
        state = Self.empty(.circleAlert, error)
        if model.connected, !history.loading {
          state.button = .plain()
          state.button.title = String(localized: "common.retry", defaultValue: "Retry")
          state.buttonProperties.primaryAction = UIAction { _ in history.load() }
        }
      } else if history.loading || !history.loaded {
        guard model.connected else { return }
        state = Self.loading(String(localized: "automations.mobile.loadingRuns", defaultValue: "Loading runs…"))
      } else {
        state = Self.empty(
          .history,
          history.runs.isEmpty
            ? String(localized: "automations.mobile.noRunsYet", defaultValue: "No runs yet")
            : String(localized: "automations.mobile.noMatchingRuns", defaultValue: "No matching runs"),
          history.cursor == nil
            ? nil
            : String(
              localized: "automations.mobile.noMatchingRunsInTheLoadedHistoryLoadMoreToContinue",
              defaultValue: "No matching runs in the loaded history. Load more to continue."))
        if history.cursor != nil, model.connected {
          state.button = .plain()
          state.button.title = more
          state.buttonProperties.primaryAction = UIAction { _ in history.load(more: true) }
        }
      }
      return sections.append(self.state(state))
    }
    if let error = history.error { sections.append(note(error, error: true)) }
    var rows = visible.map { run in
      runRow(run) { [weak self] in self.map { $0.push(AutomationRunViewController(history: history, run: run)) } }
    }
    if history.cursor != nil {
      rows.append(
        history.loading
          ? (.spinner(String(localized: "automations.mobile.loading", defaultValue: "Loading…")), nil)
          : (.button(title: more, enabled: model.connected) { history.load(more: true) }, nil))
    }
    add(rows, to: &sections)
  }
}

/// The Runs tab's Outcome and Automation.
struct AutomationRunFilter {
  var outcome = "all"
  var automationId: String?
  var count: Int { (automationId == nil ? 0 : 1) + (outcome == "all" ? 0 : 1) }
}

/// The filter's sheet: rows apply as they're tapped, Done closes (AutomationRunsFilterSheet).
final class AutomationRunFilterViewController: SettingsPageViewController {
  private let model: AutomationsModel
  private var filter: AutomationRunFilter
  private let onChange: (AutomationRunFilter) -> Void

  init(model: AutomationsModel, filter: AutomationRunFilter, onChange: @escaping (AutomationRunFilter) -> Void) {
    self.model = model
    self.filter = filter
    self.onChange = onChange
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "automations.mobile.filter", defaultValue: "Filter")
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      title: String(localized: "automations.mobile.reset", defaultValue: "Reset"),
      primaryAction: UIAction { [weak self] _ in self?.set { $0 = AutomationRunFilter() } })
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    draw()
  }

  private func set(_ change: (inout AutomationRunFilter) -> Void) {
    change(&filter)
    onChange(filter)
    draw()
  }

  private func draw() {
    navigationItem.leftBarButtonItem?.isEnabled = filter.count > 0
    let outcomes = [
      ("all", String(localized: "automations.mobile.allOutcomes", defaultValue: "All outcomes")),
      ("active", String(localized: "automations.mobile.inProgress", defaultValue: "In progress")),
      ("completed", String(localized: "automations.mobile.completed", defaultValue: "Completed")),
      ("dispatch_failed", String(localized: "automations.mobile.couldNotStart", defaultValue: "Could not start")),
      ("skipped", String(localized: "automations.mobile.skipped", defaultValue: "Skipped")),
    ]
    let automations: [(String?, String)] =
      [(nil, String(localized: "automations.mobile.allAutomations", defaultValue: "All automations"))] + model.rows.map { ($0.id, $0.name) }
    sections = [
      Section(
        header: String(localized: "automations.mobile.outcome", defaultValue: "Outcome"),
        rows: outcomes.map { value, title in
          .check(title: title, checked: value == filter.outcome) { [weak self] in self?.set { $0.outcome = value } }
        }),
      Section(
        header: String(localized: "automations.mobile.automation", defaultValue: "Automation"),
        rows: automations.map { id, title in
          .check(title: title, checked: id == filter.automationId) { [weak self] in self?.set { $0.automationId = id } }
        }),
    ]
  }
}
