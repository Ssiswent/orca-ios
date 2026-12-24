import OrcaCore
import UIKit

/// The Automations tab (home/tabs/MobileHomeAutomationsTab.tsx): one computer's automations with their switches, and
/// its last runs. They open on its Automations page.
final class AutomationsViewController: SettingsActionPageController {
  private static let recentRuns = 5
  private let app = AppModel.shared
  private let host = HomeTabHost(
    tab: .automations, menuTitle: String(localized: "home.automationsTab.showFor", defaultValue: "Show automations for"))
  private var page: AutomationPageController?
  private var history: AutomationRunHistory?
  private var appeared = false

  override func viewDidLoad() {
    super.viewDidLoad()
    title = HomeTab.automations.title
    navigationItem.largeTitleDisplayMode = .inline
    let add = UIBarButtonItem(image: Lucide.plus.image(size: 20, strokeWidth: 2.2), style: .prominent, target: nil, action: nil)
    add.primaryAction = UIAction(image: Lucide.plus.image(size: 20, strokeWidth: 2.2)) { [weak self] _ in self?.open(startsInEditor: true) }
    add.tintColor = Palette.createActionFill
    add.accessibilityLabel = String(localized: "home.automationsTab.newAutomation", defaultValue: "New automation")
    navigationItem.rightBarButtonItem = add

    let header = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: 56))
    host.button.translatesAutoresizingMaskIntoConstraints = false
    header.addSubview(host.button)
    NSLayoutConstraint.activate([
      host.button.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: Spacing.lg),
      host.button.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -Spacing.lg),
      host.button.centerYAnchor.constraint(equalTo: header.centerYAnchor),
    ])
    host.onPick = { [weak self] in self?.setNeedsUpdateProperties() }
    tableView.tableHeaderView = header
    refreshControl = UIRefreshControl(
      frame: .zero,
      primaryAction: UIAction { [weak self] _ in
        Task {
          await self?.page?.model.read(explicit: true)
          self?.refreshControl?.endRefreshing()
        }
      })
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    // Coming back reads again; the first showing already does.
    if appeared { page?.model.load() }
    appeared = true
  }

  override func updateProperties() {
    super.updateProperties()
    let session = host.session()
    host.button.isHidden = session == nil
    navigationItem.rightBarButtonItem?.isEnabled = session != nil
    guard let session else {
      page = nil
      return show(
        String(localized: "home.automationsTab.emptyTitle", defaultValue: "Schedule agent work"),
        String(localized: "home.automationsTab.pairComputer", defaultValue: "Pair a computer to view and run automations."))
    }
    if page?.model.session !== session {
      let model = AutomationsModel(session: session)
      page = AutomationPageController(model: model)
      history = AutomationRunHistory(model: model, automationId: nil)
    }
    page?.model.follow()
    history?.follow()
    draw(session)
  }

  private func show(_ title: String, _ message: String) {
    decor = [:]
    sections = []
    contentUnavailableConfiguration = AutomationPageController.empty(.calendarClock, title, message)
  }

  private func draw(_ session: HostSession) {
    guard let page, let history else { return }
    let model = page.model
    guard model.loaded else {
      let emptyTitle = String(localized: "home.automationsTab.emptyTitle", defaultValue: "Schedule agent work")
      if let failure = model.failure {
        guard AutomationPresentation.isOutdated(failure) else { return show(emptyTitle, AutomationPresentation.failure(failure)) }
        decor = [:]
        sections = []
        contentUnavailableConfiguration = HostUpdateNotice.screen(
          session, feature: String(localized: "home.automationsTab.needsNewerOrca", defaultValue: "Automations need a newer version."),
          from: self, recheck: { [weak model] in model?.load() })
        return
      }
      guard model.connected || HomeListState.isReaching(session) else {
        return show(
          emptyTitle,
          String(localized: "home.automationsTab.connectDesktop", defaultValue: "Connect \(session.name) to view and run automations."))
      }
      decor = [:]
      sections = []
      contentUnavailableConfiguration = AutomationPageController.loading(
        String(localized: "home.automationsTab.loading", defaultValue: "Loading automations…"))
      return
    }
    guard !model.rows.isEmpty else {
      return show(
        String(localized: "automations.mobile.noAutomations", defaultValue: "No automations yet"),
        String(localized: "automations.mobile.noAutomationsHint", defaultValue: "Schedule an agent to work on this computer."))
    }
    contentUnavailableConfiguration = nil
    decor = [:]
    var next: [Section] = []
    if !model.connected {
      next.append(page.note(String(localized: "automations.mobile.offlineSaved", defaultValue: "Offline. Showing saved automations.")))
    }
    add(
      model.rows.map { automation in
        page.automationRow(automation, enabled: model.connected) { [weak self] on in
          self?.toggle(automation, on)
        } onOpen: { [weak self] in
          self?.open()
        }
      }, header: "\(String(localized: "home.automationsTab.scheduled", defaultValue: "Scheduled")) \(model.rows.count)", to: &next)
    let runs = history.runs.prefix(Self.recentRuns)
    if !runs.isEmpty {
      add(
        runs.map { run in page.runRow(run) { [weak self] in self?.open() } },
        header: String(localized: "automations.mobile.recentRuns", defaultValue: "Recent runs"), to: &next)
    }
    sections = next
  }

  private func toggle(_ automation: Automation, _ on: Bool) {
    guard let model = page?.model else { return }
    // One change at a time; the switch goes back to what the computer has.
    guard !model.busy else { return setNeedsUpdateProperties() }
    model.toggle(automation, enabled: on) { [weak self] error in
      self?.showAlert(
        title: String(localized: "home.automationsTab.toggleFailed", defaultValue: "Couldn’t update \(automation.name)"),
        message: AutomationPresentation.failure(error))
    }
  }

  private func open(startsInEditor: Bool = false) {
    guard let model = page?.model else { return }
    Haptics.select()
    push(HostAutomationsViewController(model: model, startsInEditor: startsInEditor))
  }
}

extension AutomationsViewController: HostScoped {
  func show(hostId: PairedHost.ID) { host.pick(hostId) }
}
