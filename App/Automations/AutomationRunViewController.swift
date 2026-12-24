import OrcaCore
import UIKit

/// One run: how it went, what it left, and its agent (automations/AutomationRunDetails.tsx).
final class AutomationRunViewController: AutomationPageController, DetailPage {
  private let history: AutomationRunHistory
  private let opened: AutomationRun
  /// The full row, read when the list's preview was cut.
  private var full: AutomationRun?
  private var fullFailed = false
  private var fullReading = false
  private var opening = false
  private var openError: String?
  private let output = AutomationOutputCell()

  init(history: AutomationRunHistory, run: AutomationRun) {
    self.history = history
    opened = run
    super.init(model: history.model)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = opened.title
    let id = opened.id
    let more = UIBarButtonItem(
      image: Lucide.ellipsis.image(size: 20),
      menu: UIMenu(children: [
        UIAction(title: String(localized: "automations.mobile.copyRunId", defaultValue: "Copy run ID"), image: Lucide.copy.image(size: 18)) { _ in
          UIPasteboard.general.string = id
          Toast.shared.show(String(localized: "common.copied", defaultValue: "Copied"))
        }
      ]))
    more.accessibilityLabel = String(localized: "automations.mobile.moreActions", defaultValue: "More actions")
    navigationItem.rightBarButtonItem = more
  }

  override func updateProperties() {
    super.updateProperties()
    history.follow()
  }

  private var run: AutomationRun {
    let listed = history.runs.first { $0.id == opened.id } ?? opened
    // The full row stands in while it still is the listed one.
    if let full, full.status == listed.status { return full }
    return listed
  }

  private func readFull(_ run: AutomationRun) {
    guard run.output?.truncated == true, full?.status != run.status, !fullReading, !fullFailed, model.connected else { return }
    fullReading = true
    let model = model
    let automation = history.automationId.flatMap(model.row)
    Task {
      do {
        // An old host lists instead of answering: its preview is all there is.
        full = try await model.session.api.automationRun(run, of: automation) ?? run
      } catch {
        fullFailed = true
      }
      fullReading = false
      setNeedsUpdateProperties()
    }
  }

  override func build(_ sections: inout [Section]) {
    let run = run
    readFull(run)
    let status = AutomationPresentation.status(run.status)
    navigationItem.subtitle = status
    if let error = history.error { sections.append(note(error, error: true)) }
    if history.dropped(opened) {
      sections.append(
        note(String(localized: "automations.mobile.runNoLongerRetained", defaultValue: "This run is no longer in the host’s history.")))
    }
    var facts: [Row] = [
      .value(title: String(localized: "automations.mobile.status", defaultValue: "Status"), value: status),
      .value(
        title: run.startedAt != nil
          ? String(localized: "automations.mobile.started", defaultValue: "Started")
          : String(localized: "automations.mobile.scheduledFor", defaultValue: "Scheduled for"),
        value: BotRowText.clock(run.startedAt ?? run.scheduledFor)),
      .value(
        title: String(localized: "automations.mobile.trigger", defaultValue: "Trigger"),
        value: AutomationPresentation.trigger(run, scheduled: String(localized: "automations.mobile.schedule", defaultValue: "Schedule"))),
    ]
    if let workspace = run.workspaceDisplayName ?? run.runContextPath ?? run.workspaceId {
      facts.append(.value(title: String(localized: "automations.mobile.workspace", defaultValue: "Workspace"), value: workspace))
    }
    let error = AutomationPresentation.runError(run)
    sections.append(Section(footerView: error.map { AutomationNoteView($0, error: true) }, rows: facts))
    let text = run.content(
      error: error, noOutput: String(localized: "automations.mobile.noOutput", defaultValue: "No output content available."))
    // A run that failed before any output says why once, under its facts.
    if text != error {
      output.show(text)
      let truncated = run.output?.truncated == true && !fullReading && !fullFailed
      sections.append(
        Section(
          header: String(localized: "automations.mobile.output", defaultValue: "Output"),
          footer: truncated ? String(localized: "automations.mobile.outputTruncated", defaultValue: "Output truncated by host") : nil,
          rows: [.custom(output)]))
    }
    if fullFailed {
      sections.append(
        note(String(localized: "automations.mobile.fullOutputUnavailable", defaultValue: "Couldn't load the full output."), error: true))
      sections.append(
        Section(rows: [
          .button(title: String(localized: "automations.mobile.retryFullOutput", defaultValue: "Retry"), enabled: model.connected) {
            [weak self] in
            self?.fullFailed = false
            self?.draw()
          }
        ]))
    }
    if let openError { sections.append(note(openError, error: true)) }
    drawBar(run)
  }

  /// Open agent shows only when the run's pane can open; a gone pane says so on the tap.
  private func drawBar(_ run: AutomationRun) {
    guard model.connected, run.terminalPaneKey != nil, run.workspaceId != nil else {
      if !bar.isEmpty { bar = [] }
      return
    }
    if opening {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      bar = [.flexibleSpace(), UIBarButtonItem(customView: spinner), .flexibleSpace()]
      return
    }
    let title = String(localized: "automations.mobile.openAgent", defaultValue: "Open agent")
    let open = UIBarButtonItem(title: title, primaryAction: UIAction(title: title) { [weak self] _ in self?.open(run) })
    open.style = .prominent
    bar = [.flexibleSpace(), open, .flexibleSpace()]
  }

  private func open(_ run: AutomationRun) {
    guard !opening, let workspaceId = run.workspaceId else { return }
    opening = true
    openError = nil
    draw()
    let session = model.session
    Task {
      let pane = await session.api.automationRunPane(run)
      opening = false
      switch pane {
      case .available:
        if navigationController?.topViewController === self {
          push(SessionViewController(session: session, worktreeId: workspaceId, paneKey: run.terminalPaneKey))
        }
      case .gone:
        openError = String(
          localized: "automations.mobile.theOriginalAgentPaneIsNoLongerAvailableToOpenSavedOutputRemainsHere",
          defaultValue: "The original agent pane is no longer available to open. Saved output remains here.")
      case .unverifiable:
        openError = String(
          localized: "automations.mobile.couldNotVerifyTheOriginalAgentPaneReconnectAndTryAgain",
          defaultValue: "Could not verify the original agent pane. Reconnect and try again.")
      }
      draw()
    }
  }
}

/// A run's output, selectable.
private final class AutomationOutputCell: UITableViewCell {
  private let text = UITextView()

  init() {
    super.init(style: .default, reuseIdentifier: nil)
    backgroundColor = Palette.bgRaised
    selectionStyle = .none
    text.isEditable = false
    text.isScrollEnabled = false
    text.backgroundColor = .clear
    text.font = Typography.mono(13 * ChatTextSettings.current.factor)
    text.textColor = Palette.textPrimary
    text.textContainerInset = UIEdgeInsets(top: Spacing.md, left: Spacing.md, bottom: Spacing.md, right: Spacing.md)
    contentView.addSubview(text)
    text.pin(to: contentView)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ output: String) {
    // Setting the same words again would drop a selection.
    if text.text != output { text.text = output }
  }
}
