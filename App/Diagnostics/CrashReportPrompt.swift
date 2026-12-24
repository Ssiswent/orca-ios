import OrcaCore
import UIKit

/// Asks once about each saved crash (diagnostics/crash/MobileCrashReportPrompt.tsx): Send or not, with the text that
/// would go under Details. Closing it is a no; one that couldn't be sent is asked about again at the next launch.
final class CrashReportPrompt: SettingsPageViewController, UIAdaptivePresentationControllerDelegate {
  private static var asked: Set<String> = []
  private static var offering: Task<Void, Never>?

  /// Offers the next report once nothing else is over the app; what the person is in the middle of comes first.
  static func offerNext(in window: UIWindow?) {
    guard offering == nil, CrashReports.shared.next(without: asked) != nil else { return }
    offering = Task { [weak window] in
      defer { offering = nil }
      for _ in 0..<5 {
        try? await Task.sleep(for: .seconds(1))
        guard let root = window?.rootViewController, window?.windowScene?.activationState == .foregroundActive else { return }
        guard root.presentedViewController == nil else { continue }
        guard let report = CrashReports.shared.next(without: asked) else { return }
        asked.insert(report.id)
        let page = CrashReportPrompt(report, window: window)
        let navigation = UINavigationController(rootViewController: page)
        navigation.sheetPresentationController?.detents = [.medium(), .large()]
        navigation.sheetPresentationController?.prefersGrabberVisible = true
        navigation.presentationController?.delegate = page
        root.present(navigation, animated: true)
        return
      }
    }
  }

  private let report: CrashReports.Report
  private weak var window: UIWindow?
  private var showsDetails = false
  private var sending = false
  private var failed = false
  private let notes = GrowingTextCell(
    placeholder: String(localized: "crashReport.closedNotesQuestion", defaultValue: "What were you doing? (optional)"),
    label: String(localized: "crashReport.closedNotesQuestion", defaultValue: "What were you doing? (optional)"), code: false, lines: 2)
  private let details = UITextView()
  private let detailsCell = UITableViewCell()

  private init(_ report: CrashReports.Report, window: UIWindow?) {
    self.report = report
    self.window = window
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = report.title
    navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.finish() })
    details.isEditable = false
    details.isScrollEnabled = false
    details.backgroundColor = .clear
    details.textColor = Palette.textPrimary
    details.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    details.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
    detailsCell.backgroundColor = Palette.bgRaised
    detailsCell.selectionStyle = .none
    detailsCell.contentView.addSubview(details)
    details.pin(to: detailsCell.contentView)
    notes.onResize = { [weak self] in self?.tableView.performBatchUpdates(nil) }
    notes.onChange = { [weak self] in self?.writeDetails() }
    writeDetails()
    rebuild()
  }

  private var text: String { CrashSubmission.text(report.text, notes: notes.text) }

  private func writeDetails() {
    details.text = text
    if showsDetails { tableView.performBatchUpdates(nil) }
  }

  private func rebuild() {
    navigationController?.isModalInPresentation = sending
    navigationItem.leftBarButtonItem?.isEnabled = !sending
    notes.field.isEditable = !sending
    var lines: [Row] = [
      .value(
        title: String(localized: "crashReport.details", defaultValue: "Details")
      ) { [weak self] in
        self?.showsDetails.toggle()
        self?.rebuild()
      }
    ]
    if showsDetails { lines.append(.custom(detailsCell)) }
    sections = [
      Section(
        header: String(localized: "crashReport.closedSummary", defaultValue: "Send a privacy-safe report so we can fix it."),
        footer: failed
          ? String(
            localized: "crashReport.notSent", defaultValue: "Crash report wasn’t sent. Check your connection and try again.")
          : nil,
        rows: [.custom(notes)]),
      Section(rows: lines),
      Section(footer: String(localized: "orcaios.crash.goesTo", defaultValue: "Sent to the makers of Orca at orca.dev."), rows: [
        sending
          ? .spinner(String(localized: "diagnostics.connectionDiagnosticsView.sending", defaultValue: "Sending…"))
          : .button(title: String(localized: "crashReport.sendReport", defaultValue: "Send report")) { [weak self] in self?.send() },
        .button(title: String(localized: "crashReport.dontSend", defaultValue: "Don’t send"), enabled: !sending) { [weak self] in
          self?.failed = false
          self?.finish()
        },
      ]),
    ]
  }

  private func send() {
    guard !sending else { return }
    view.endEditing(true)
    sending = true
    failed = false
    rebuild()
    Task {
      let error = await CrashSubmission.submit(
        text, appVersion: report.appVersion ?? "unknown", osRelease: report.osRelease ?? "unknown", device: report.device ?? "unknown")
      sending = false
      failed = error != nil
      guard !failed else { return rebuild() }
      CrashReports.shared.mark(report.id, .sent)
      finish()
      Toast.shared.show(String(localized: "crashReport.sent", defaultValue: "Crash report sent."))
    }
  }

  private func finish() {
    dismiss(animated: true) { [self] in settle() }
  }

  /// A report that couldn't be sent waits for the next launch, when the phone may be back online.
  private func settle() {
    if !failed { CrashReports.shared.mark(report.id, .answered) }
    Self.offerNext(in: window)
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { settle() }
}
