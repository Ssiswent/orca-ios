import OrcaCore
import UIKit

/// New / edit automation (automations/AutomationEditor.tsx): one sheet with its name and prompt, where and when it
/// runs, and Advanced a page down. A detail row opens it on just its own part.
final class AutomationEditorViewController: SettingsActionPageController {
  /// The part of the editor a detail row opens.
  enum Part {
    case prompt, `where`, when

    /// The fields the part shows; edits kept outside it open the whole editor, so none hide.
    var fields: Set<String> {
      switch self {
      case .prompt: ["prompt"]
      case .where: ["setup", "workspaceMode", "workspaceId", "agentId", "reuseSession"]
      case .when: ["rrule", "timezone"]
      }
    }
  }

  private let form: AutomationEditorForm
  private let asked: Part?
  private let onSaved: (String) -> Void
  private let name = BotFieldCell(placeholder: String(localized: "automations.mobile.name", defaultValue: "Name"))
  private let prompt: GrowingTextCell = {
    let label = String(localized: "automations.botTarget.prompt", defaultValue: "What should it do?")
    return GrowingTextCell(placeholder: label, label: label, code: false, lines: 4)
  }()
  private var answer: CheckedContinuation<(run: Bool, alwaysTrust: Bool)?, Never>?
  private var filled = false
  private var drawn: Drawn?

  /// Everything the rows show but the text being typed, which must not redraw under the keyboard.
  private struct Drawn: Equatable {
    var draft: AutomationDraft
    var part: Part?
    var agents: [String]
    var workspaces: [String]
    var loading: Bool
    var enabled: Bool
    var ready: Bool
    var notes: [String?]
  }

  private init(form: AutomationEditorForm, part: Part?, onSaved: @escaping (String) -> Void) {
    self.form = form
    asked = part
    self.onSaved = onSaved
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// `onSaved` gets the automation's id once the sheet is gone.
  static func sheet(model: AutomationsModel, automation: Automation? = nil, part: Part? = nil, onSaved: @escaping (String) -> Void)
    -> UIViewController
  {
    UINavigationController(
      rootViewController: AutomationEditorViewController(
        form: AutomationEditorForm(model: model, automation: automation), part: part, onSaved: onSaved))
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    tableView.keyboardDismissMode = .interactive
    name.onChange = { [weak self] text in self?.form.change { $0.name = text } }
    prompt.onChange = { [weak self] in self.map { page in page.form.change { $0.prompt = page.prompt.text } } }
    prompt.onResize = { [weak self] in self?.tableView.performBatchUpdates(nil) }
    name.text = form.draft.name
    prompt.text = form.draft.prompt
    form.load()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    // Back from the setup script without an answer.
    settle(nil)
  }

  private func settle(_ given: (run: Bool, alwaysTrust: Bool)?) {
    answer?.resume(returning: given)
    answer = nil
  }

  override func updateProperties() {
    super.updateProperties()
    form.load()
    if form.targets != nil, !filled {
      filled = true
      name.text = form.draft.name
      prompt.text = form.draft.prompt
    }
    drawBar()
    var draft = form.draft
    draft.name = ""
    draft.prompt = ""
    let next = Drawn(
      draft: draft, part: part, agents: form.agents, workspaces: form.workspaces.map { $0.id + $0.displayName }, loading: form.agentsLoading,
      enabled: form.enabled, ready: form.targets != nil, notes: [form.error, form.agentFailure.map(AutomationPresentation.failure)])
    if next != drawn {
      drawn = next
      draw()
    }
    if let made = form.made {
      form.forget()
      finish(made.id)
    }
  }

  private var part: Part? {
    guard let asked, Set(form.draft.edits(from: form.original).keys).isSubset(of: asked.fields) else { return nil }
    return asked
  }

  private func drawBar() {
    title =
      switch part {
      case .prompt: String(localized: "automations.mobile.instructions", defaultValue: "Instructions")
      case .where: String(localized: "automations.mobile.where", defaultValue: "Where")
      case .when: String(localized: "automations.mobile.schedule", defaultValue: "Schedule")
      case nil:
        form.automation == nil
          ? String(localized: "automations.mobile.newAutomation", defaultValue: "New automation")
          : String(localized: "automations.mobile.editAutomation", defaultValue: "Edit automation")
      }
    navigationItem.subtitle = part == nil ? nil : form.automation?.name
    // With unsaved edits only Cancel closes it.
    navigationController?.isModalInPresentation = form.saving || form.changed
    let cancel = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.cancel() })
    cancel.isEnabled = !form.saving
    navigationItem.leftBarButtonItem = cancel
    guard !form.saving else {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      navigationItem.rightBarButtonItem = UIBarButtonItem(customView: spinner)
      return
    }
    let save = UIBarButtonItem(
      title: form.automation == nil
        ? String(localized: "automations.mobile.add", defaultValue: "Add") : String(localized: "common.save", defaultValue: "Save"),
      primaryAction: UIAction { [weak self] _ in self?.save() })
    save.style = .prominent
    save.isEnabled = form.ready
    navigationItem.rightBarButtonItem = save
  }

  // MARK: Rows

  private func draw() {
    let typing: UIView? = [name.field, prompt.field].first { $0.isFirstResponder }
    decor = [:]
    name.field.isEnabled = form.enabled
    prompt.field.isEditable = form.enabled
    var next: [Section] = []
    notes(&next)
    let part = part
    if part == nil || part == .prompt {
      // One group; the placeholders name the fields.
      next.append(Section(rows: part == nil ? [.custom(name), .custom(prompt)] : [.custom(prompt)]))
    }
    if part == nil || part == .where {
      let noAgents = form.draft.setup != nil && !form.agentsLoading && form.agentFailure == nil && form.agents.isEmpty && form.automation == nil
      add(
        whereRows(), header: part == nil ? String(localized: "automations.mobile.where", defaultValue: "Where") : nil,
        footer: noAgents
          ? String(
            localized: "automations.mobile.installAndEnableAnAgentOnThisHostThenRetry",
            defaultValue: "Install and enable an agent on this host, then retry.") : nil, to: &next)
    }
    if part == nil || part == .when {
      next.append(Section(header: part == nil ? String(localized: "automations.botTarget.when", defaultValue: "When") : nil, rows: whenRows()))
      if part == .when { next.append(Section(rows: [AutomationAdvancedViewController.timeZoneRow(form, from: self)])) }
    }
    if part == nil {
      next.append(
        Section(rows: [
          .value(
            title: String(localized: "automations.mobile.advanced", defaultValue: "Advanced"), navigates: true, enabled: form.enabled,
            action: { [weak self] in self.map { $0.push(AutomationAdvancedViewController(form: $0.form)) } })
        ]))
    }
    sections = next
    if let typing {
      tableView.layoutIfNeeded()
      if typing.window != nil { typing.becomeFirstResponder() }
    }
  }

  private func notes(_ sections: inout [Section]) {
    if form.error == nil, form.agentFailure as? AutomationEditError == .agentCheckUnavailable {
      return sections.append(
        Section(rows: [
          .status(
            icon: .circleArrowUp, color: Palette.textSecondary,
            title: String(localized: "host.updateNotice.title", defaultValue: "Update Orca on \(form.model.session.name)"),
            detail: String(
              localized: "automations.mobile.agentVerificationNeedsNewerOrca",
              defaultValue: "Checking this project’s agents needs a newer version."))
        ]))
    }
    guard let note = form.error ?? form.agentFailure.map(AutomationPresentation.failure) else { return }
    var rows: [Row] = [.status(icon: .circleAlert, color: Palette.statusRed, title: note, detail: nil)]
    let noTargets = form.targets == nil
    if noTargets || form.agentFailure != nil {
      rows.append(
        .button(
          title: String(localized: "automations.mobile.refresh", defaultValue: "Refresh"), enabled: !form.saving && form.model.connected
        ) { [weak self] in
          if noTargets { self?.form.load(again: true) } else { self?.form.loadAgents(again: true) }
        })
    }
    sections.append(Section(rows: rows))
  }

  private func whereRows() -> [Styled] {
    let form = form
    let draft = form.draft
    let loading = String(localized: "automations.mobile.loading", defaultValue: "Loading…")
    let notSet = String(localized: "automations.mobile.notSet", defaultValue: "Not set")
    let savedTarget = String(localized: "automations.mobile.savedTarget", defaultValue: "Saved target")

    var projects = (form.targets?.setups ?? []).filter { !$0.hostId.hasPrefix("runtime:") }.map { setup in
      Option(title: setup.label, subtitle: "\(setup.displayName) · \(setup.path)", selected: setup.key == draft.setup?.key) {
        form.select(.project(setup))
      }
    }
    if draft.setup == nil, let automation = form.automation {
      projects.append(
        Option(title: savedTarget, subtitle: automation.runContext?.path ?? automation.projectId, selected: true) {})
    }

    let existing = String(localized: "automations.mobile.existingWorkspaces", defaultValue: "Existing workspaces")
    let newEachRun = String(localized: "automations.mobile.newEachRun", defaultValue: "New each run")
    let savedWorkspace = String(localized: "automations.mobile.savedWorkspace", defaultValue: "Saved workspace")
    let perRun = draft.workspaceMode == "new_per_run"
    let workspace = form.workspaces.first { $0.id == draft.workspaceId }
    func name(_ worktree: Worktree) -> String { worktree.displayName.isEmpty ? worktree.path : worktree.displayName }
    var ours = form.workspaces.map { worktree in
      Option(title: name(worktree), selected: !perRun && worktree.id == draft.workspaceId) {
        form.select(.workspace(worktree.id, agentId: form.automation?.agentId))
      }
    }
    if form.automation != nil, let id = draft.workspaceId, workspace == nil {
      ours.append(Option(title: savedWorkspace, selected: true) { form.select(.workspace(id, agentId: form.automation?.agentId)) })
    }
    let fresh = draft.setup?.isFolder == true ? [] : [Option(title: newEachRun, selected: perRun) { form.select(.newEachRun) }]

    var agents = form.agents
    if !draft.agentId.isEmpty, !agents.contains(draft.agentId) { agents.insert(draft.agentId, at: 0) }
    let agentOptions = agents.map { agent in
      Option(title: BotRowText.agentName(agent), image: AgentMark.menuImage(for: agent, size: 18), selected: agent == draft.agentId) {
        form.change { $0.agentId = agent }
      }
    }
    return [
      pickRow(
        String(localized: "automations.mobile.project", defaultValue: "Project"),
        draft.setup?.label ?? (form.automation == nil ? (form.targets == nil ? loading : notSet) : savedTarget), [(nil, projects)]),
      pickRow(
        String(localized: "automations.mobile.workspace", defaultValue: "Workspace"),
        perRun ? newEachRun : draft.workspaceId == nil ? notSet : workspace.map(name) ?? savedWorkspace, [(nil, fresh), (existing, ours)]),
      pickRow(
        String(localized: "automations.mobile.agent", defaultValue: "Agent"),
        form.agentsLoading || (form.targets == nil && form.error == nil)
          ? loading : draft.agentId.isEmpty ? notSet : BotRowText.agentName(draft.agentId), [(nil, agentOptions)],
        enabled: !form.agentsLoading && !agentOptions.isEmpty),
    ]
  }

  /// A short list opens as a menu on the row, a long one as a page that searches.
  private func pickRow(_ title: String, _ value: String, _ groups: [(String?, [Option])], enabled: Bool = true) -> Styled {
    let enabled = enabled && form.enabled
    let options = groups.flatMap(\.1)
    guard options.count > 8 else { return (.menu(title: title, value: value, options: options, enabled: enabled), nil) }
    return (
      .value(title: title, value: value, navigates: true, enabled: enabled) { [weak self] in
        self?.push(AutomationPickerViewController(title: title, groups: groups))
      }, nil
    )
  }

  private func whenRows() -> [Row] {
    let form = form
    let schedule = AutomationSchedule(parsing: form.draft.rrule)
    var options = [AutomationSchedule.Cadence.hourly, .daily, .weekdays, .weekly].map { cadence in
      Option(title: AutomationWhenRows.name(cadence), selected: schedule.cadence == cadence) {
        var next = schedule
        next.cadence = cadence
        form.change { $0.rrule = next.cron ?? $0.rrule }
      }
    }
    // A rule the presets can't draw is kept as it is.
    if schedule.cadence == .custom {
      options.append(Option(title: AutomationWhenRows.name(.custom), subtitle: form.draft.rrule, selected: true) {})
    }
    return [
      .menu(
        title: String(localized: "automations.mobile.cadence", defaultValue: "Cadence"), value: options.first(where: \.selected)?.title ?? "",
        options: options, enabled: form.enabled)
    ] + AutomationWhenRows.details(schedule, enabled: form.enabled) { next in form.change { $0.rrule = next.cron ?? $0.rrule } }
  }

  // MARK: Leaving

  private func cancel() {
    guard form.changed else { return dismiss(animated: true) }
    let sheet = UIAlertController(
      title: String(localized: "automations.mobile.discardChangesTitle", defaultValue: "Discard changes?"),
      message: String(
        localized: "automations.mobile.discardChangesMessage", defaultValue: "Unsaved edits to this automation will be lost."),
      preferredStyle: .actionSheet)
    sheet.addAction(
      UIAlertAction(title: String(localized: "automations.mobile.discard", defaultValue: "Discard"), style: .destructive) { [weak self] _ in
        self?.form.forget()
        self?.dismiss(animated: true)
      })
    sheet.addAction(
      UIAlertAction(title: String(localized: "automations.mobile.keepEditing", defaultValue: "Keep editing"), style: .cancel))
    sheet.popoverPresentationController?.barButtonItem = navigationItem.leftBarButtonItem
    present(sheet, animated: true)
  }

  private func save() {
    view.endEditing(true)
    form.save { [weak self] prompt in
      await withCheckedContinuation { continuation in
        guard let self else { return continuation.resume(returning: nil) }
        self.answer = continuation
        self.push(
          SetupHookTrustViewController(prompt: prompt) { [weak self] run, alwaysTrust in
            self?.settle((run, alwaysTrust))
            self?.navigationController?.popViewController(animated: true)
          })
      }
    } onSaved: { [weak self] id in
      self?.finish(id)
    }
  }

  private func finish(_ id: String) {
    let onSaved = onSaved
    dismiss(animated: true) { onSaved(id) }
  }
}

/// Advanced: time zone, catch-up, the workspace's setup and the check before each run (AutomationAdvancedRows.tsx).
final class AutomationAdvancedViewController: SettingsActionPageController {
  private let form: AutomationEditorForm

  init(form: AutomationEditorForm) {
    self.form = form
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "automations.mobile.advanced", defaultValue: "Advanced")
  }

  override func updateProperties() {
    super.updateProperties()
    draw()
  }

  /// The zone, picked from every one by its city.
  static func timeZoneRow(_ form: AutomationEditorForm, from page: SettingsActionPageController) -> Row {
    let title = String(localized: "automations.mobile.timeZone", defaultValue: "Time zone")
    func city(_ zone: String) -> String { (zone.split(separator: "/").last.map(String.init) ?? zone).replacingOccurrences(of: "_", with: " ") }
    let current = form.draft.timezone
    return .value(title: title, value: city(current), navigates: true, enabled: form.enabled) { [weak page] in
      let known = TimeZone.knownTimeZoneIdentifiers
      let zones = known.contains(current) ? known : [current] + known
      var regions: [String] = []
      var groups: [String: [Option]] = [:]
      for zone in zones {
        let region = zone.contains("/") ? String(zone.prefix { $0 != "/" }) : ""
        if groups[region] == nil { regions.append(region) }
        groups[region, default: []].append(
          Option(title: city(zone), selected: zone == current) { form.change { $0.timezone = zone } })
      }
      page?.push(AutomationPickerViewController(title: title, groups: regions.map { ($0.isEmpty ? nil : $0, groups[$0] ?? []) }))
    }
  }

  private static func withSaved(_ presets: [Int], _ saved: String) -> [Int] {
    guard let value = Int(saved), !presets.contains(value) else { return presets }
    return (presets + [value]).sorted()
  }

  private static func graceLabel(_ minutes: Int) -> String {
    if minutes == 0 { return String(localized: "automations.mobile.catchUpNever", defaultValue: "Never") }
    return minutes % 60 == 0
      ? String(localized: "automations.mobile.catchUpHours", defaultValue: "Within \(minutes / 60) hours")
      : String(localized: "automations.mobile.catchUpMinutes", defaultValue: "Within \(minutes) minutes")
  }

  private static func timeoutLabel(_ seconds: Int) -> String {
    seconds % 60 == 0
      ? String(localized: "automations.mobile.timeoutMinutes", defaultValue: "\(seconds / 60) min")
      : String(localized: "automations.mobile.timeoutSeconds", defaultValue: "\(seconds) sec")
  }

  private func draw() {
    guard isViewLoaded else { return }
    let form = form
    let draft = form.draft
    let enabled = form.enabled
    let none = String(localized: "automations.mobile.none", defaultValue: "None")

    let grace: Row = .menu(
      title: String(localized: "automations.mobile.catchUp", defaultValue: "Catch up missed runs"),
      value: Int(draft.grace).map(Self.graceLabel) ?? draft.grace,
      options: Self.withSaved([0, 30, 60, 180, 720, 1440, 2880], draft.grace).map { minutes in
        Option(title: Self.graceLabel(minutes), selected: String(minutes) == draft.grace) { form.change { $0.grace = String(minutes) } }
      }, enabled: enabled)

    var workspace: [Row] = []
    if draft.workspaceMode == "new_per_run" {
      workspace.append(
        textRow(
          String(localized: "automations.mobile.baseBranch", defaultValue: "Base branch"), draft.baseBranch,
          String(localized: "automations.mobile.defaultBranch", defaultValue: "Default")) { $0.baseBranch = $1 })
    }
    let decisions = [
      ("inherit", String(localized: "automations.mobile.setupProject", defaultValue: "Project default")),
      ("run", String(localized: "automations.mobile.setupRun", defaultValue: "Run")),
      ("skip", String(localized: "automations.mobile.setupSkip", defaultValue: "Skip")),
    ]
    workspace.append(
      .menu(
        title: String(localized: "automations.mobile.setupScript", defaultValue: "Setup script"),
        value: decisions.first { $0.0 == draft.setupDecision }?.1 ?? draft.setupDecision,
        options: decisions.map { value, title in
          Option(title: title, selected: value == draft.setupDecision) {
            form.change {
              $0.setupDecision = value
              $0.setupDecisionEdited = true
            }
          }
        }, enabled: enabled))
    if draft.workspaceMode == "existing" {
      workspace.append(
        .toggle(
          title: String(localized: "automations.mobile.reuseAgentSession", defaultValue: "Reuse agent session"), isOn: draft.reuseSession,
          enabled: enabled
        ) { on in form.change { $0.reuseSession = on } })
    }
    if form.takesArguments {
      workspace.append(
        textRow(String(localized: "automations.mobile.agentArguments", defaultValue: "Agent arguments"), draft.extraAgentArgs, none) {
          $0.extraAgentArgs = $1
        })
    }

    var check = [
      textRow(String(localized: "automations.mobile.checkCommand", defaultValue: "Check command"), draft.precheckCommand, none) {
        $0.precheckCommand = $1
      }
    ]
    if !draft.precheckCommand.isEmpty {
      check.append(
        .menu(
          title: String(localized: "automations.mobile.timeLimit", defaultValue: "Time limit"),
          value: Int(draft.precheckTimeout).map(Self.timeoutLabel) ?? draft.precheckTimeout,
          options: Self.withSaved([30, 60, 120, 300, 600], draft.precheckTimeout).map { seconds in
            Option(title: Self.timeoutLabel(seconds), selected: String(seconds) == draft.precheckTimeout) {
              form.change { $0.precheckTimeout = String(seconds) }
            }
          }, enabled: enabled))
    }
    sections = [
      Section(
        header: String(localized: "automations.mobile.schedule", defaultValue: "Schedule"), rows: [Self.timeZoneRow(form, from: self), grace]),
      Section(header: String(localized: "automations.mobile.workspace", defaultValue: "Workspace"), rows: workspace),
      Section(header: String(localized: "automations.mobile.beforeEachRun", defaultValue: "Before each run"), rows: check),
    ]
  }

  /// A one-line value, typed in an alert.
  private func textRow(
    _ title: String, _ value: String, _ empty: String, _ apply: @escaping (inout AutomationDraft, String) -> Void
  ) -> Row {
    .value(title: title, value: value.isEmpty ? empty : value, enabled: form.enabled) { [weak self] in
      guard let self else { return }
      let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
      alert.addTextField { field in
        field.text = value
        field.placeholder = empty
        field.accessibilityLabel = title
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.smartDashesType = .no
        field.smartQuotesType = .no
        field.clearButtonMode = .whileEditing
      }
      alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
      alert.addAction(
        UIAlertAction(title: String(localized: "common.save", defaultValue: "Save"), style: .default) { [weak self, weak alert] _ in
          let text = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
          self?.form.change { apply(&$0, text) }
        })
      self.present(alert, animated: true)
    }
  }
}

/// A long list of choices, searched by name; picking one goes back.
final class AutomationPickerViewController: SettingsPageViewController, UISearchResultsUpdating {
  private let groups: [(String?, [Option])]
  private let search = UISearchController(searchResultsController: nil)
  private var landed = false

  init(title: String, groups: [(String?, [Option])]) {
    self.groups = groups
    super.init()
    self.title = title
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    search.searchResultsUpdater = self
    search.obscuresBackgroundDuringPresentation = false
    search.searchBar.placeholder = String(localized: "automations.mobile.searchOptions", defaultValue: "Search options")
    navigationItem.searchController = search
    navigationItem.hidesSearchBarWhenScrolling = false
    tableView.keyboardDismissMode = .onDrag
    draw()
  }

  override func viewIsAppearing(_ animated: Bool) {
    super.viewIsAppearing(animated)
    guard !landed else { return }
    landed = true
    let shown = groups.filter { !$0.1.isEmpty }
    guard let section = shown.firstIndex(where: { $0.1.contains(where: \.selected) }),
      let row = shown[section].1.firstIndex(where: \.selected), section + row > 0
    else { return }
    tableView.layoutIfNeeded()
    tableView.scrollToRow(at: IndexPath(row: row, section: section), at: .middle, animated: false)
  }

  func updateSearchResults(for searchController: UISearchController) { draw() }

  private func draw() {
    let asked = ListSearch(search.searchBar.text ?? "")
    sections = groups.compactMap { header, options in
      let found = options.filter { option in
        guard let asked else { return true }
        return asked.ranges(in: [option.title, option.subtitle, header].compactMap { $0 }.joined(separator: "\n")) != nil
      }
      guard !found.isEmpty else { return nil }
      return Section(
        header: header,
        rows: found.map { option in
          .check(title: option.title, subtitle: option.subtitle, checked: option.selected) { [weak self] in
            option.action()
            self?.navigationController?.popViewController(animated: true)
          }
        })
    }
    contentUnavailableConfiguration = sections.isEmpty ? UIContentUnavailableConfiguration.search() : nil
  }
}
