import OrcaCore
import UIKit

/// An automation: its switch, when and where it runs, what it does and its last runs (automations/AutomationDetail.tsx).
final class AutomationDetailViewController: AutomationPageController {
  private let id: String
  private let history: AutomationRunHistory
  /// Shows the Runs tab with this automation's runs.
  private let onRuns: () -> Void

  init(model: AutomationsModel, id: String, onRuns: @escaping () -> Void) {
    self.id = id
    self.onRuns = onRuns
    history = AutomationRunHistory(model: model, automationId: id)
    super.init(model: model)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.backButtonDisplayMode = .minimal
    let more = UIBarButtonItem(image: Lucide.ellipsis.image(size: 20), menu: UIMenu(children: []))
    more.accessibilityLabel = String(localized: "automations.mobile.moreActions", defaultValue: "More actions")
    navigationItem.rightBarButtonItem = more
  }

  override func updateProperties() {
    super.updateProperties()
    history.follow()
    // Deleted on the computer or by another phone.
    if model.loaded, model.row(id) == nil, !model.busy, navigationController?.topViewController === self, presentedViewController == nil {
      navigationController?.popViewController(animated: true)
    }
  }

  override func build(_ sections: inout [Section]) {
    guard let automation = model.row(id) else { return }
    title = automation.name
    navigationItem.subtitle = AutomationPresentation.nextRun(automation)
    navigationItem.rightBarButtonItem?.menu = menu(automation)
    drawBar(automation)
    if let issue = automation.orphanIssue { sections.append(note(AutomationPresentation.orphanIssue(issue), error: true)) }
    sections.append(
      Section(rows: [
        .toggle(title: String(localized: "automations.mobile.on", defaultValue: "On"), isOn: automation.enabled, enabled: !model.disabled) {
          [weak self] on in self?.model.toggle(automation, enabled: on)
        }
      ]))
    let editable = !model.disabled && automation.orphanIssue == nil
    func drill(_ title: String, _ value: String, _ section: AutomationEditorViewController.Part) -> Row {
      .value(title: title, value: value, navigates: editable, action: editable ? { [weak self] in self?.edit(automation, section) } : nil)
    }
    let unavailable = String(localized: "automations.mobile.unavailable", defaultValue: "Unavailable")
    let agent = BotRowText.agentName(automation.agentId)
    let agentMark = Decor { cell in
      guard var content = cell.contentConfiguration as? UIListContentConfiguration else { return }
      let font = content.secondaryTextProperties.font
      let text = NSMutableAttributedString(attributedString: Self.mark(AgentMark.menuImage(for: automation.agentId, size: 13), font: font))
      text.append(NSAttributedString(string: agent, attributes: [.font: font]))
      content.secondaryAttributedText = text
      cell.contentConfiguration = content
    }
    var rows: [Styled] = [
      (
        drill(
          String(localized: "automations.mobile.repeats", defaultValue: "Repeats"), AutomationPresentation.schedule(automation), .when), nil
      ),
      (drill(String(localized: "automations.mobile.agent", defaultValue: "Agent"), agent, .where), agentMark),
    ]
    if !automation.isBot {
      rows += [
        (
          drill(
            String(localized: "automations.mobile.project", defaultValue: "Project"), model.project(automation) ?? unavailable, .where), nil
        ),
        (
          drill(
            String(localized: "automations.mobile.workspace", defaultValue: "Workspace"),
            automation.workspaceMode == "existing"
              ? workspace(automation) ?? unavailable
              : String(localized: "automations.mobile.newEachRun", defaultValue: "New each run"), .where), nil
        ),
      ]
    }
    add(rows, header: String(localized: "automations.mobile.schedule", defaultValue: "Schedule"), to: &sections)
    sections.append(
      Section(
        header: String(localized: "automations.mobile.instructions", defaultValue: "Instructions"),
        rows: [.value(title: automation.prompt, action: editable ? { [weak self] in self?.edit(automation, .prompt) } : nil)]))
    buildRuns(&sections)
  }

  private func workspace(_ automation: Automation) -> String? {
    model.session.worktrees.first { $0.id == automation.workspaceId && !$0.isArchived }.map { $0.displayName.isEmpty ? $0.path : $0.displayName }
  }

  /// The last three runs, each by its status.
  private func buildRuns(_ sections: inout [Section]) {
    var rows: [Styled] = []
    let history = history
    if let error = history.error {
      rows.append(
        (
          .value(
            title: String(localized: "automations.mobile.retryHistory", defaultValue: "Retry history"), subtitle: error,
            enabled: model.connected && !history.loading, action: { history.load() }), Decor(lineColor: Palette.statusRed, lines: 0)
        ))
    }
    rows += history.runs.prefix(3).map { run in
      runRow(run, ownPage: true) { [weak self] in self.map { $0.push(AutomationRunViewController(history: history, run: run)) } }
    }
    if rows.isEmpty {
      let empty = String(localized: "automations.mobile.noRunsYet", defaultValue: "No runs yet")
      rows.append(
        history.loaded || !model.connected
          ? (.value(title: empty, enabled: false), nil)
          : (.spinner(String(localized: "automations.mobile.loadingRuns", defaultValue: "Loading runs…")), nil))
    }
    add(rows, header: String(localized: "automations.mobile.recentRuns", defaultValue: "Recent runs"), to: &sections)
  }

  // MARK: Actions

  private func menu(_ automation: Automation) -> UIMenu {
    let edit = UIAction(title: String(localized: "automations.mobile.edit", defaultValue: "Edit"), image: Lucide.pencil.image(size: 18)) {
      [weak self] _ in self?.edit(automation, nil)
    }
    let runs = UIAction(title: String(localized: "automations.mobile.allRuns", defaultValue: "All runs"), image: Lucide.history.image(size: 18)) {
      [weak self] _ in self?.onRuns()
    }
    let delete = UIAction(
      title: String(localized: "common.delete", defaultValue: "Delete"), image: Lucide.trash2.image(size: 18), attributes: .destructive
    ) { [weak self] _ in self?.confirmDelete(automation) }
    if model.disabled {
      edit.attributes = .disabled
      delete.attributes = [.destructive, .disabled]
    }
    return UIMenu(children: [edit, runs, UIMenu(options: .displayInline, children: [delete])])
  }

  private func drawBar(_ automation: Automation) {
    let title = String(localized: "automations.mobile.runNow", defaultValue: "Run now")
    let run = UIBarButtonItem(
      title: title, image: nil, primaryAction: UIAction(title: title) { [weak self] _ in self?.runNow(automation) })
    run.style = .prominent
    run.isEnabled = !model.disabled && automation.orphanIssue == nil
    bar = [.flexibleSpace(), run, .flexibleSpace()]
  }

  private func edit(_ automation: Automation, _ part: AutomationEditorViewController.Part?) {
    if automation.isBot {
      return present(
        BotAutomationEditorViewController.sheet(session: model.session, automation: automation, from: self) { [weak self] in
          self?.model.load()
        }, animated: true)
    }
    model.forgetFailure()
    present(AutomationEditorViewController.sheet(model: model, automation: automation, part: part) { _ in }, animated: true)
  }

  private func runNow(_ automation: Automation) {
    let model = model
    model.perform { [weak self] in
      let run = try await model.session.api.runAutomationNow(automation)
      UINotificationFeedbackGenerator().notificationOccurred(.success)
      // A late answer doesn't open a page over somewhere else.
      guard let self, let run, self.navigationController?.topViewController === self, self.presentedViewController == nil else { return }
      self.push(AutomationRunViewController(history: self.history, run: run))
    }
  }

  private func confirmDelete(_ automation: Automation) {
    let sheet = UIAlertController(
      title: nil,
      message: String(localized: "automations.mobile.deleteRetained", defaultValue: "Delete “\(automation.name)” and its retained runs?"),
      preferredStyle: .actionSheet)
    sheet.addAction(
      UIAlertAction(title: String(localized: "common.delete", defaultValue: "Delete"), style: .destructive) { [weak self] _ in
        self?.model.delete(automation) { [weak self] in
          guard let self, self.navigationController?.topViewController === self else { return }
          self.navigationController?.popViewController(animated: true)
        }
      })
    sheet.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    sheet.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
    present(sheet, animated: true)
  }
}
