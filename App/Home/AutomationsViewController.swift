import OrcaCore
import UIKit

/// The Automations tab (home/tabs/MobileHomeAutomationsTab.tsx): one computer's scheduled agents, each with an on/off
/// switch, its latest runs, and + to schedule one. Rows open the computer's Automations page, which manages them.
final class AutomationsViewController: UIViewController {
  private enum Section { case scheduled, runs }

  private let model = AppModel.shared
  private let host = HomeTabHost(
    tab: .automations, menuTitle: String(localized: "home.automationsTab.showFor", defaultValue: "Show automations for"))
  private let table = UITableView(frame: .zero, style: .insetGrouped)
  private var add: UIBarButtonItem!
  private var session: HostSession?
  private var automations: [Automation] = []
  private var runs: [AutomationRun] = []
  /// What a switch was set to, until the computer answers.
  private var requested: [String: Bool] = [:]
  private var loaded = false
  private var failure: Error?
  private var wasConnected = false
  private static let recentRuns = 5

  override func viewDidLoad() {
    super.viewDidLoad()
    title = HomeTab.automations.title
    view.backgroundColor = Palette.bgBase
    navigationItem.largeTitleDisplayMode = .inline
    add = UIBarButtonItem(image: Lucide.plus.image(size: 20, strokeWidth: 2.2), style: .prominent, target: nil, action: nil)
    add.primaryAction = UIAction(image: Lucide.plus.image(size: 20, strokeWidth: 2.2)) { [weak self] _ in self?.create() }
    add.tintColor = Palette.createActionFill
    add.accessibilityLabel = String(localized: "home.automationsTab.newAutomation", defaultValue: "New automation")

    let header = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: 56))
    host.button.translatesAutoresizingMaskIntoConstraints = false
    header.addSubview(host.button)
    NSLayoutConstraint.activate([
      host.button.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: Spacing.lg),
      host.button.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -Spacing.lg),
      host.button.centerYAnchor.constraint(equalTo: header.centerYAnchor),
    ])
    host.onPick = { [weak self] in self?.setNeedsUpdateProperties() }
    table.tableHeaderView = header
    table.backgroundColor = Palette.bgBase
    table.dataSource = self
    table.delegate = self
    table.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    table.refreshControl = UIRefreshControl(frame: .zero, primaryAction: UIAction { [weak self] _ in self?.load() })
    view.addSubview(table)
    table.pin(to: view)
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    // Managed on the pushed page meanwhile.
    if loaded { load() }
  }

  override func updateProperties() {
    super.updateProperties()
    let next = host.session()
    if next !== session {
      session = next
      automations = []
      runs = []
      requested = [:]
      loaded = false
      failure = nil
      wasConnected = false
    }
    host.button.isHidden = session == nil
    // Names on the rows come from the computer's projects.
    _ = session?.repos
    if connected != wasConnected {
      wasConnected = connected
      if connected { load() }
    }
    render()
  }

  private var connected: Bool { session?.connectionState == .connected }

  private func load() {
    guard let session, connected else {
      table.refreshControl?.endRefreshing()
      return
    }
    let api = session.api
    Task {
      do {
        let read = try await api.automations()
        guard self.session === session else { return }
        automations = read
        loaded = true
        failure = nil
        // Without its history the page still lists the schedules.
        if let page = try? await api.automationRuns(of: nil, limit: Self.recentRuns), self.session === session { runs = page.runs }
      } catch {
        guard self.session === session else { return }
        if !loaded { failure = error }
      }
      table.refreshControl?.endRefreshing()
      render()
    }
  }

  // MARK: Drawing

  private var sections: [Section] { (automations.isEmpty ? [] : [.scheduled]) + (automations.isEmpty || runs.isEmpty ? [] : [.runs]) }

  private func render() {
    navigationItem.rightBarButtonItem = connected ? add : nil
    table.backgroundView = state
    table.reloadData()
  }

  private var state: UIView? {
    let title = String(localized: "home.automationsTab.emptyTitle", defaultValue: "Schedule agent work")
    guard let session else {
      guard model.loaded else { return nil }
      return HomeListState.view(
        title, String(localized: "home.automationsTab.pairComputer", defaultValue: "Pair a computer to view and run automations."))
    }
    if loaded {
      guard automations.isEmpty else { return nil }
      return HomeListState.view(
        String(localized: "automations.mobile.noAutomations", defaultValue: "No automations yet"),
        String(localized: "automations.mobile.noAutomationsHint", defaultValue: "Schedule an agent to work on this computer."))
    }
    if let failure {
      if (failure as? RPCError)?.isUnsupportedMethod == true {
        return UIContentUnavailableView(
          configuration: HostUpdateNotice.screen(
            session, feature: String(localized: "home.automationsTab.needsNewerOrca", defaultValue: "Automations need a newer version."),
            from: self, recheck: { [weak self] in self?.load() }))
      }
      return HomeListState.view(
        title, AutomationEditorViewController.message(failure),
        action: (String(localized: "common.retry", defaultValue: "Retry"), { [weak self] in self?.load() }))
    }
    guard connected || HomeListState.isReaching(session) else {
      return HomeListState.view(
        title,
        String(
          format: String(localized: "home.automationsTab.connectDesktop", defaultValue: "Connect %1$@ to view and run automations."),
          session.name))
    }
    return HomeListState.view(String(localized: "home.automationsTab.loading", defaultValue: "Loading automations…"), loading: true)
  }

  /// The schedule and the project, or in red why it can't run (automationRowSubtitle).
  private func subtitle(of automation: Automation) -> NSAttributedString {
    let font = UIFont.systemFont(ofSize: 14)
    if let issue = automation.orphanIssue {
      return NSAttributedString(
        string: AutomationPresentation.orphanIssue(issue), attributes: [.font: font, .foregroundColor: Palette.statusRed])
    }
    let repo = automation.runContext.flatMap { session?.repo(id: $0.repoId) } ?? session?.repo(id: automation.projectId)
    let project = repo?.displayName ?? automation.runContext.map { ($0.path as NSString).lastPathComponent }
    let words = [AutomationEditorViewController.scheduleLabel(automation.rrule), project].compactMap { $0 }.filter { !$0.isEmpty }
    let mark = NSTextAttachment(
      image: AgentMark.menuImage(for: automation.agentId, size: 12).withTintColor(Palette.textSecondary, renderingMode: .alwaysOriginal))
    mark.bounds = CGRect(x: 0, y: -1.5, width: 12, height: 12)
    let line = NSMutableAttributedString(attachment: mark)
    line.append(
      NSAttributedString(
        string: " " + words.joined(separator: " · "), attributes: [.font: font, .foregroundColor: Palette.textSecondary]))
    return line
  }

  // MARK: Actions

  private func openPage() {
    guard let session else { return }
    navigationController?.pushViewController(HostAutomationsViewController(session: session), animated: true)
  }

  private func create() {
    guard let session else { return }
    let editor = AutomationEditorViewController(session: session, automation: nil) { [weak self] _ in self?.load() }
    navigationController?.pushViewController(editor, animated: true)
  }

  /// The switch keeps what was asked until the computer answers; a refusal puts it back and says why.
  private func toggle(_ automation: Automation, enabled: Bool) {
    guard let session, requested[automation.id] == nil else { return render() }
    requested[automation.id] = enabled
    let api = session.api
    Task {
      var failed: Error?
      do {
        let updated = try await api.setAutomation(automation, enabled: enabled)
        if self.session === session, let index = automations.firstIndex(where: { $0.id == automation.id }) {
          if let updated { automations[index] = updated } else { automations[index].enabled = enabled }
        }
      } catch {
        failed = error
      }
      guard self.session === session else { return }
      requested[automation.id] = nil
      render()
      guard let failed, view.window != nil else { return }
      let alert = UIAlertController(
        title: String(localized: "home.automationsTab.toggleFailed", defaultValue: "Couldn’t update \(automation.name)"),
        message: AutomationEditorViewController.message(failed), preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default))
      topPresenter.present(alert, animated: true)
    }
  }
}

extension AutomationsViewController: UITableViewDataSource {
  func numberOfSections(in tableView: UITableView) -> Int { sections.count }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    sections[section] == .scheduled ? automations.count : runs.count
  }

  func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    sections[section] == .scheduled
      ? String(localized: "home.automationsTab.scheduled", defaultValue: "Scheduled") + "  \(automations.count)"
      : String(localized: "automations.mobile.recentRuns", defaultValue: "Recent runs")
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    cell.backgroundColor = Palette.bgPanel
    guard sections[indexPath.section] == .scheduled else {
      cell.accessoryView = nil
      cell.accessoryType = .disclosureIndicator
      cell.contentConfiguration = AutomationRunRowConfiguration(run: runs[indexPath.row])
      return cell
    }
    let automation = automations[indexPath.row]
    var content = UIListContentConfiguration.subtitleCell()
    content.text = automation.name
    content.textProperties.font = .systemFont(ofSize: 16)
    content.textProperties.numberOfLines = 1
    content.secondaryAttributedText = subtitle(of: automation)
    content.secondaryTextProperties.numberOfLines = 1
    cell.contentConfiguration = content
    let toggle = UISwitch()
    toggle.isOn = requested[automation.id] ?? automation.enabled
    toggle.isEnabled = connected
    toggle.accessibilityLabel = String(
      format: String(localized: "automations.mobile.runOnSchedule", defaultValue: "Run %1$@ on schedule"), automation.name)
    toggle.addAction(
      UIAction { [weak self, weak toggle] _ in
        guard let toggle else { return }
        self?.toggle(automation, enabled: toggle.isOn)
      }, for: .valueChanged)
    cell.accessoryView = toggle
    return cell
  }
}

extension AutomationsViewController: HostScoped {
  func show(hostId: PairedHost.ID) { host.pick(hostId) }
}

extension AutomationsViewController: UITableViewDelegate {
  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    Haptics.select()
    tableView.deselectRow(at: indexPath, animated: true)
    openPage()
  }
}

/// A recent run (MobileHomeAutomationRunRow): how it went, its title, the status with its reason, and its age.
private struct AutomationRunRowConfiguration: UIContentConfiguration {
  var run: AutomationRun

  func makeContentView() -> UIView & UIContentView { AutomationRunRowView(configuration: self) }
  func updated(for state: UIConfigurationState) -> AutomationRunRowConfiguration { self }
}

private final class AutomationRunRowView: UIView, UIContentView {
  private let dot = AgentStatusDot()
  private let title = TextLabel(size: 16, lineHeight: 21, lines: 1)
  private let detail = TextLabel(size: 14, color: Palette.textSecondary, lineHeight: 18, lines: 2)
  private let age = TextLabel(size: 13, color: Palette.textMuted, tabular: true)

  var configuration: UIContentConfiguration { didSet { apply() } }

  init(configuration: AutomationRunRowConfiguration) {
    self.configuration = configuration
    super.init(frame: .zero)
    for view in [dot, title, detail, age] as [UIView] { addSubview(view) }
    age.setContentCompressionResistancePriority(.required, for: .horizontal)
    age.setContentHuggingPriority(.required, for: .horizontal)
    NSLayoutConstraint.activate([
      dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      dot.centerYAnchor.constraint(equalTo: title.centerYAnchor),
      title.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: Spacing.md),
      title.topAnchor.constraint(equalTo: topAnchor, constant: 10),
      title.trailingAnchor.constraint(lessThanOrEqualTo: age.leadingAnchor, constant: -Spacing.sm),
      age.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.sm),
      age.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
      detail.leadingAnchor.constraint(equalTo: title.leadingAnchor),
      detail.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Spacing.sm),
      detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 1),
      detail.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
    ])
    isAccessibilityElement = true
    accessibilityTraits = .button
    apply()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func apply() {
    guard let run = (configuration as? AutomationRunRowConfiguration)?.run else { return }
    let status = AutomationPresentation.status(run.status)
    dot.set(
      status: AutomationPresentation.matches(run, outcome: "active")
        ? "working" : run.status == "completed" ? "done" : run.status == "dispatch_failed" ? "failed" : "inactive")
    title.text = run.title
    detail.text = [status, AutomationPresentation.runError(run)].compactMap { $0 }.joined(separator: " · ")
    age.text = RelativeTime.short(run.startedAt ?? run.scheduledFor)
    accessibilityLabel = String(
      format: String(localized: "automations.mobile.runSummary", defaultValue: "%1$@, %2$@, %3$@"), run.title, status,
      AutomationPresentation.date(run.scheduledFor))
  }
}
