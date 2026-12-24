import OrcaCore
import UIKit

/// Workspace options (workspace-options/workspace-options-sheet.tsx): grouping, order and filters, saved to the
/// desktop so every client shows the same list. A system sheet with a grouped list; pages push inside it.
final class WorkspaceOptionsViewController: UITableViewController {
  struct Project {
    let id: String
    let name: String
    var color: String? = nil
  }

  /// What a list spanning computers adds: which to show, and grouping by them.
  struct Computers {
    var choices: [OptionChoice]
    var shown: [String]
    var groups: Bool
    /// One desktop's own list takes only the groupings the desktop has.
    var offersGrouping = true
    /// The computers now shown, nil for all of them, and whether they group the list.
    var onChange: ([String]?, Bool) -> Void
  }

  private static let computerGroup = "computer"

  /// Every workspace in one list, the latest first, in place of the groups and the families. Kept on this phone.
  static var isFlat: Bool {
    get { UserDefaults.standard.bool(forKey: "orca.workspaces.flat") }
    set { UserDefaults.standard.set(newValue, forKey: "orca.workspaces.flat") }
  }

  private enum Row {
    case layout
    case computers
    case projects
    case groupBy
    case sortBy
    case projectOrder
    case clearProjects
    /// A kind of workspace, on unless the view hides it.
    case hidden(String, WritableKeyPath<WorkspaceView, Bool>)
    case exceptDefaultBranch
  }

  private var workspaceView: WorkspaceView
  private let projects: [Project]
  private let hasOtherDevices: Bool
  private let onChange: (WorkspaceView) -> Void
  /// nil on one computer's list, whose options are the desktop's.
  private var computers: Computers?
  /// Whether the last change is still on its way to the computer.
  var isSaving: (() -> Bool)?
  private var savingSince: ContinuousClock.Instant?
  private var sections: [(title: String?, rows: [Row])] = []

  /// `hasOtherDevices`: the list holds workspaces made by another device, so they can be hidden.
  init(
    view: WorkspaceView, projects: [Project], hasOtherDevices: Bool = false, computers: Computers? = nil,
    onChange: @escaping (WorkspaceView) -> Void
  ) {
    workspaceView = view
    self.hasOtherDevices = hasOtherDevices
    self.computers = computers
    self.projects = projects
    self.onChange = onChange
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// The sheet, in its own navigation stack so option pages push inside it.
  static func sheet(
    view: WorkspaceView, projects: [Project], hasOtherDevices: Bool = false, computers: Computers? = nil,
    isSaving: (() -> Bool)? = nil, onChange: @escaping (WorkspaceView) -> Void
  ) -> UIViewController {
    let page = WorkspaceOptionsViewController(
      view: view, projects: projects, hasOtherDevices: hasOtherDevices, computers: computers, onChange: onChange)
    page.isSaving = isSaving
    let navigation = UINavigationController(rootViewController: page)
    if let sheet = navigation.sheetPresentationController {
      sheet.detents = [.medium(), .large()]
      sheet.prefersGrabberVisible = true
    }
    return navigation
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "hostScreen.workspaceOptionsSheet.workspaceOptions", defaultValue: "Workspace options")
    navigationItem.largeTitleDisplayMode = .never
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      title: String(localized: "hostScreen.workspaceOptionsSheet.reset", defaultValue: "Reset"),
      primaryAction: UIAction { [weak self] _ in
        guard let self else { return }
        if let computers = self.computers { self.setComputers(Set(computers.choices.map(\.id))) }
        self.update(self.workspaceView.cleared)
      })
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      title: String(localized: "hostScreen.workspaceOptionsSheet.done", defaultValue: "Done"), style: .prominent,
      target: nil, action: nil)
    navigationItem.rightBarButtonItem?.primaryAction = UIAction(
      title: String(localized: "hostScreen.workspaceOptionsSheet.done", defaultValue: "Done")
    ) { [weak self] _ in self?.dismiss(animated: true) }
    // The half-height sheet keeps its Liquid Glass behind the rows.
    tableView.backgroundColor = .clear
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    rebuild()
  }

  override func updateProperties() {
    super.updateProperties()
    guard isSaving?() == true else {
      savingSince = nil
      navigationItem.subtitle = nil
      return
    }
    let since = savingSince ?? .now
    if savingSince == nil {
      savingSince = since
      Task { [weak self] in
        try? await Task.sleep(for: .seconds(5))
        self?.setNeedsUpdateProperties()
      }
    }
    navigationItem.subtitle =
      since.duration(to: .now) >= .seconds(5)
      ? String(localized: "hostScreen.workspaceOptionsSheet.stillSaving", defaultValue: "Still saving…")
      : String(localized: "hostScreen.workspaceOptionsSheet.saving", defaultValue: "Saving…")
  }

  private func update(_ view: WorkspaceView) {
    guard view != workspaceView else { return }
    workspaceView = view
    onChange(view)
    rebuild()
  }

  private func setComputers(_ shown: Set<String>) {
    guard var computers else { return }
    computers.shown = computers.choices.map(\.id).filter(shown.contains)
    self.computers = computers
    computers.onChange(computers.shown.count == computers.choices.count ? nil : computers.shown, computers.groups)
    rebuild()
  }

  private var hidesComputers: Bool { computers.map { $0.shown.count < $0.choices.count } ?? false }

  /// The saved filter names projects the Projects page can't change: it lists one or none, or none of those.
  private var clearsProjects: Bool {
    !workspaceView.filterRepoIds.isEmpty
      && (projects.count <= 1 || !projects.contains { workspaceView.filterRepoIds.contains($0.id) })
  }

  private var offersOtherDevices: Bool { workspaceView.sharesOtherDevices && (hasOtherDevices || workspaceView.hideOtherDevices) }

  private func rebuild() {
    navigationItem.leftBarButtonItem?.isEnabled = workspaceView.activeFilterCount > 0 || hidesComputers
    sections = []
    var pages: [Row] = projects.count > 1 ? [.projects] : []
    if let computers, computers.choices.count > 1 { pages.insert(.computers, at: 0) }
    if clearsProjects { pages.append(.clearProjects) }
    if !pages.isEmpty { sections.append((nil, pages)) }
    sections.append((String(localized: "orcaios.workspaces.layout", defaultValue: "Child workspaces"), [.layout]))
    if !Self.isFlat {
      sections.append((String(localized: "hostScreen.workspaceOptionsSheet.groupBy", defaultValue: "Group by"), [.groupBy]))
      // By time, projects follow their workspaces.
      let ordersProjects = workspaceView.groupBy == "repo" && workspaceView.sortBy != "recent" && computers?.groups != true
      sections.append((nil, ordersProjects ? [.sortBy, .projectOrder] : [.sortBy]))
    }
    var show: [Row] = [
      .hidden(String(localized: "hostScreen.workspaceOptionsSheet.showSleeping", defaultValue: "Sleeping"), \.hideSleeping)
    ]
    // The exemption only bites while sleeping workspaces are being swept.
    if workspaceView.hideSleeping { show.append(.exceptDefaultBranch) }
    show += [
      .hidden(
        String(localized: "hostScreen.workspaceOptionsSheet.showDefaultBranch", defaultValue: "Default branch"), \.hideDefaultBranch),
      .hidden(
        String(localized: "hostScreen.workspaceOptionsSheet.showAutomationWorkspaces", defaultValue: "Automations"),
        \.hideAutomationCreated),
      .hidden(String(localized: "hostScreen.workspaceOptionsSheet.showCliWorkspaces", defaultValue: "CLI"), \.hideCliCreated),
    ]
    if offersOtherDevices {
      show.append(
        .hidden(
          String(localized: "hostScreen.workspaceOptionsSheet.showOtherDevicesWorkspaces", defaultValue: "Other devices"),
          \.hideOtherDevices))
    }
    show.append(
      .hidden(String(localized: "hostScreen.workspaceOptionsSheet.showNoBranch", defaultValue: "No branch"), \.hideDetachedHead))
    sections.append((String(localized: "hostScreen.workspaceOptionsSheet.show", defaultValue: "Show"), show))
    tableView.reloadData()
  }

  // MARK: Choices

  static var groupByChoices: [OptionChoice] {
    [
      OptionChoice(id: "none", title: String(localized: "hostScreen.workspaceOptionControls.none", defaultValue: "None")),
      OptionChoice(
        id: "workspace-status", title: String(localized: "hostScreen.workspaceOptionControls.status", defaultValue: "Status")),
      OptionChoice(id: "pr-status", title: String(localized: "hostScreen.workspaceOptionControls.pr", defaultValue: "PR")),
      OptionChoice(id: "repo", title: String(localized: "hostScreen.workspaceOptionControls.project", defaultValue: "Project")),
    ]
  }

  static var sortByChoices: [OptionChoice] {
    [
      OptionChoice(id: "name", title: String(localized: "hostScreen.workspaceOptionControls.name", defaultValue: "Name")),
      OptionChoice(
        id: "smart",
        title: String(localized: "hostScreen.workspaceOptionControls.agentActivitySort", defaultValue: "Agent Activity"),
        detail: String(
          localized: "hostScreen.workspaceOptionControls.agentActivitySortDescription",
          defaultValue: "Agents that need attention, then most recent activity.")),
      OptionChoice(id: "recent", title: String(localized: "hostScreen.workspaceOptionControls.recent", defaultValue: "Recent")),
      OptionChoice(id: "repo", title: String(localized: "hostScreen.workspaceOptionControls.project", defaultValue: "Project")),
      OptionChoice(
        id: "manual", title: String(localized: "hostScreen.workspaceOptionControls.manual", defaultValue: "Manual"),
        detail: String(
          localized: "hostScreen.workspaceOptionControls.manualWorkspaceOrderDescription",
          defaultValue: "Drag workspaces to arrange them within each group.")),
    ]
  }

  static var projectOrderChoices: [OptionChoice] {
    [
      OptionChoice(
        id: "manual", title: String(localized: "hostScreen.workspaceOptionControls.manual", defaultValue: "Manual"),
        detail: String(
          localized: "hostScreen.workspaceOptionControls.manualProjectOrderDescription",
          defaultValue: "Drag projects to arrange them")),
      OptionChoice(
        id: "recent", title: String(localized: "hostScreen.workspaceOptionControls.recent", defaultValue: "Recent"),
        detail: String(
          localized: "hostScreen.workspaceOptionControls.recentProjectOrderDescription",
          defaultValue: "Most recent workspace activity")),
    ]
  }

  private var projectsValue: String {
    let listed = projects.filter { workspaceView.filterRepoIds.contains($0.id) }
    if listed.isEmpty || listed.count == projects.count {
      return String(localized: "hostScreen.workspaceOptionControls.allProjects", defaultValue: "All projects")
    }
    if listed.count == 1 { return listed[0].name }
    return String(
      format: String(localized: "hostScreen.workspaceOptionControls.selectedCount", defaultValue: "%1$lld of %2$@"),
      listed.count, "\(projects.count)")
  }

  // MARK: Table

  override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    sections[section].rows.count
  }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    sections[section].title
  }

  override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
    guard case .layout = sections[section].rows.first else { return nil }
    return Self.isFlat
      ? String(localized: "orcaios.workspaces.flatFooter", defaultValue: "Every workspace in one list, the latest first.")
      : String(localized: "orcaios.workspaces.nestedFooter", defaultValue: "Child workspaces sit under their parent. Sorted by time, a parent moves with the latest of them.")
  }

  /// A row that is one segmented control.
  private func segments(_ titles: [String], selected: Int?, in cell: UITableViewCell, pick: @escaping (Int) -> Void) {
    cell.contentConfiguration = nil
    cell.selectionStyle = .none
    let control = UISegmentedControl(items: titles)
    control.selectedSegmentIndex = selected ?? UISegmentedControl.noSegment
    control.addAction(
      UIAction { [weak control] _ in
        if let index = control?.selectedSegmentIndex, titles.indices.contains(index) { pick(index) }
      }, for: .valueChanged)
    control.translatesAutoresizingMaskIntoConstraints = false
    cell.contentView.addSubview(control)
    NSLayoutConstraint.activate([
      control.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
      control.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
      control.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: Spacing.sm),
      control.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -Spacing.sm),
    ])
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    cell.accessoryView = nil
    cell.accessoryType = .none
    cell.selectionStyle = .default
    cell.contentView.subviews.filter { $0 is UISegmentedControl }.forEach { $0.removeFromSuperview() }
    var content = UIListContentConfiguration.valueCell()
    switch sections[indexPath.section].rows[indexPath.row] {
    case .computers:
      content.text = String(localized: "hostScreen.workspaceOptionsSheet.computers", defaultValue: "Computers")
      let shown = computers?.choices.filter { computers?.shown.contains($0.id) == true } ?? []
      content.secondaryText =
        !hidesComputers
        ? String(localized: "agents.filterSheet.allComputers", defaultValue: "All computers")
        : shown.count == 1 ? shown[0].title : "\(shown.count)/\(computers?.choices.count ?? 0)"
      cell.accessoryType = .disclosureIndicator
    case .projects:
      content.text = String(localized: "hostScreen.workspaceOptionsSheet.projects", defaultValue: "Projects")
      content.secondaryText = projectsValue
      cell.accessoryType = .disclosureIndicator
    case .sortBy:
      content.text = String(localized: "hostScreen.workspaceOptionsSheet.sortBy", defaultValue: "Sort by")
      content.secondaryText = Self.sortByChoices.first { $0.id == workspaceView.sortBy }?.title
      cell.accessoryType = .disclosureIndicator
    case .projectOrder:
      content.text = String(localized: "hostScreen.workspaceOptionsSheet.projectOrder", defaultValue: "Project order")
      content.secondaryText = Self.projectOrderChoices.first { $0.id == workspaceView.projectOrderBy }?.title
      cell.accessoryType = .disclosureIndicator
    case .layout:
      segments(
        [
          String(localized: "orcaios.workspaces.nested", defaultValue: "Under parent"),
          String(localized: "orcaios.workspaces.flat", defaultValue: "One list"),
        ], selected: Self.isFlat ? 1 : 0, in: cell
      ) { [weak self] index in
        guard let self, Self.isFlat != (index == 1) else { return }
        Self.isFlat = index == 1
        onChange(workspaceView)
        rebuild()
      }
      return cell
    case .groupBy:
      var choices = Self.groupByChoices
      if computers?.offersGrouping != false, (computers?.choices.count ?? 0) > 1 || computers?.groups == true {
        choices.append(
          OptionChoice(id: Self.computerGroup, title: String(localized: "homeWorkspaces.groupByComputer", defaultValue: "Computer")))
      }
      let current = computers?.groups == true ? Self.computerGroup : workspaceView.groupBy
      segments(choices.map(\.title), selected: choices.firstIndex { $0.id == current }, in: cell) { [weak self] index in
        guard let self else { return }
        if let computers = self.computers {
          self.computers?.groups = choices[index].id == Self.computerGroup
          self.setComputers(Set(computers.shown))
          if choices[index].id == Self.computerGroup { return }
        }
        var view = self.workspaceView
        view.groupBy = choices[index].id
        self.update(view)
      }
      return cell
    case .clearProjects:
      content.text = String(localized: "hostScreen.workspaceOptionsSheet.clearProjectFilter", defaultValue: "Clear project filter")
      content.textProperties.color = .tintColor
    case .hidden(let title, let path):
      content.text = title
      cell.selectionStyle = .none
      cell.accessoryView = toggle(!workspaceView[keyPath: path]) { $0[keyPath: path] = !$1 }
    case .exceptDefaultBranch:
      content.text = String(localized: "hostScreen.workspaceOptionsSheet.exceptDefaultBranch", defaultValue: "Except default branch")
      content.directionalLayoutMargins.leading += Spacing.lg
      cell.selectionStyle = .none
      cell.accessoryView = toggle(workspaceView.alwaysShowDefaultBranch) { $0.alwaysShowDefaultBranch = $1 }
    }
    cell.contentConfiguration = content
    return cell
  }

  private func toggle(_ isOn: Bool, _ set: @escaping (inout WorkspaceView, Bool) -> Void) -> UISwitch {
    let toggle = UISwitch()
    toggle.isOn = isOn
    toggle.addAction(
      UIAction { [weak self, weak toggle] _ in
        guard let self, let toggle else { return }
        var view = workspaceView
        set(&view, toggle.isOn)
        update(view)
      }, for: .valueChanged)
    return toggle
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    Haptics.select()
    tableView.deselectRow(at: indexPath, animated: true)
    let page: UIViewController
    switch sections[indexPath.section].rows[indexPath.row] {
    case .sortBy:
      page = OptionChoiceViewController(
        title: String(localized: "hostScreen.workspaceOptionsSheet.sortBy", defaultValue: "Sort by"),
        choices: Self.sortByChoices, selected: [workspaceView.sortBy], multiple: false
      ) { [weak self] picked in
        guard let self, let id = picked.first else { return }
        var view = self.workspaceView
        view.sortBy = id
        self.update(view)
      }
    case .projectOrder:
      page = OptionChoiceViewController(
        title: String(localized: "hostScreen.workspaceOptionsSheet.projectOrder", defaultValue: "Project order"),
        choices: Self.projectOrderChoices, selected: [workspaceView.projectOrderBy], multiple: false
      ) { [weak self] picked in
        guard let self, let id = picked.first else { return }
        var view = self.workspaceView
        view.projectOrderBy = id
        self.update(view)
      }
    case .computers:
      guard let computers else { return }
      page = OptionChoiceViewController(
        title: String(localized: "hostScreen.workspaceOptionsSheet.computers", defaultValue: "Computers"),
        choices: computers.choices, selected: Set(computers.shown), multiple: true
      ) { [weak self] picked in self?.setComputers(picked) }
    case .projects:
      // No project listed means all of them; the page shows that as every row checked.
      let listed = workspaceView.filterRepoIds.filter { id in projects.contains { $0.id == id } }
      page = OptionChoiceViewController(
        title: String(localized: "hostScreen.workspaceOptionsSheet.projects", defaultValue: "Projects"),
        choices: projects.map { OptionChoice(id: $0.id, title: $0.name, dot: NewWorkspaceViewController.dot($0.color)) },
        selected: Set(listed.isEmpty ? projects.map(\.id) : listed), multiple: true,
        all: String(localized: "hostScreen.workspaceOptionControls.allProjects", defaultValue: "All projects"),
        searchPlaceholder: String(
          localized: "hostScreen.workspaceOptionControls.searchProjectsPlaceholder", defaultValue: "Search projects…")
      ) { [weak self] picked in
        guard let self else { return }
        var view = self.workspaceView
        view.filterRepoIds = picked.count == self.projects.count ? [] : self.projects.map(\.id).filter(picked.contains)
        self.update(view)
      }
    case .clearProjects:
      var view = workspaceView
      view.filterRepoIds = []
      return update(view)
    default:
      return
    }
    navigationController?.pushViewController(page, animated: true)
  }
}

struct OptionChoice {
  let id: String
  let title: String
  var detail: String? = nil
  /// A dot before the title, for a project's colour.
  var dot: UIImage? = nil
}

/// One option's page: its choices with a check, one or several.
final class OptionChoiceViewController: UITableViewController, UISearchResultsUpdating {
  private let choices: [OptionChoice]
  /// A first row checking every choice.
  private let all: String?
  private let searchPlaceholder: String?
  private var query = ""
  private var selected: Set<String>
  private let multiple: Bool
  private let onPick: (Set<String>) -> Void

  init(
    title: String, choices: [OptionChoice], selected: Set<String>, multiple: Bool, all: String? = nil, searchPlaceholder: String? = nil,
    onPick: @escaping (Set<String>) -> Void
  ) {
    self.choices = choices
    self.all = all
    self.searchPlaceholder = searchPlaceholder
    self.selected = selected
    self.multiple = multiple
    self.onPick = onPick
    super.init(style: .insetGrouped)
    self.title = title
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      title: String(localized: "hostScreen.workspaceOptionsSheet.done", defaultValue: "Done"), style: .prominent,
      target: nil, action: nil)
    navigationItem.rightBarButtonItem?.primaryAction = UIAction(
      title: String(localized: "hostScreen.workspaceOptionsSheet.done", defaultValue: "Done")
    ) { [weak self] _ in self?.dismiss(animated: true) }
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "choice")
    if let searchPlaceholder {
      let search = UISearchController(searchResultsController: nil)
      search.searchResultsUpdater = self
      search.obscuresBackgroundDuringPresentation = false
      search.searchBar.placeholder = searchPlaceholder
      navigationItem.searchController = search
      navigationItem.hidesSearchBarWhenScrolling = false
    }
  }

  func updateSearchResults(for searchController: UISearchController) {
    query = searchController.searchBar.text?.trimmingCharacters(in: .whitespaces) ?? ""
    tableView.reloadData()
  }

  /// The choices listed; nil stands for the row checking them all.
  private var rows: [OptionChoice?] {
    guard query.isEmpty else { return choices.filter { $0.title.localizedStandardContains(query) } }
    return (all == nil ? [] : [nil]) + choices
  }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let choice = rows[indexPath.row]
    let cell = tableView.dequeueReusableCell(withIdentifier: "choice", for: indexPath)
    var content = UIListContentConfiguration.subtitleCell()
    content.text = choice?.title ?? all
    content.secondaryText = choice?.detail
    content.image = choice?.dot
    content.secondaryTextProperties.color = Palette.textSecondary
    cell.contentConfiguration = content
    cell.accessoryType = (choice.map { selected.contains($0.id) } ?? (selected.count == choices.count)) ? .checkmark : .none
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
  Haptics.select()
    tableView.deselectRow(at: indexPath, animated: true)
    guard let id = rows[indexPath.row]?.id else {
      selected = Set(choices.map(\.id))
      tableView.reloadData()
      return onPick(selected)
    }
    if multiple {
      // At least one stays checked; none listed would mean all again.
      if selected.contains(id) {
        guard selected.count > 1 else { return }
        selected.remove(id)
      } else {
        selected.insert(id)
      }
    } else {
      selected = [id]
    }
    UISelectionFeedbackGenerator().selectionChanged()
    tableView.reloadData()
    onPick(selected)
    if !multiple { navigationController?.popViewController(animated: true) }
  }
}
