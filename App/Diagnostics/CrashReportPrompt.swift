import OrcaCore
import UIKit

/// Shows each saved crash once (diagnostics/crash/MobileCrashReportPrompt.tsx), to copy or share with the person's own
/// words in it. The official one posts to Orca's makers, who don't make this app, so nothing here is sent.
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

  private var text: String { CrashReportText.text(report.text, notes: notes.text) }

  private func writeDetails() {
    details.text = text
    if showsDetails { tableView.performBatchUpdates(nil) }
  }

  private func rebuild() {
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
      Section(rows: [.custom(notes)]),
      Section(rows: lines),
      Section(
        footer: String(localized: "orcaios.crash.footer", defaultValue: "A report leaves this phone only when you copy or share it."),
        rows: [
          .button(title: String(localized: "orcaios.crash.share", defaultValue: "Share report")) { [weak self] in self?.share() },
          .button(title: String(localized: "diagnostics.connectionDiagnosticsView.copyReport", defaultValue: "Copy report")) {
            [weak self] in
            UIPasteboard.general.string = self?.text
            Haptics.select()
            Toast.shared.show(String(localized: "common.copied", defaultValue: "Copied"))
          },
        ]),
    ]
  }

  private func share() {
    view.endEditing(true)
    let sheet = UIActivityViewController(activityItems: [text], applicationActivities: nil)
    sheet.popoverPresentationController?.sourceView = tableView.cellForRow(at: IndexPath(row: 0, section: 2)) ?? view
    present(sheet, animated: true)
  }

  private func finish() {
    dismiss(animated: true) { [self] in settle() }
  }

  private func settle() {
    CrashReports.shared.mark(report.id, .answered)
    Self.offerNext(in: window)
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { settle() }
}
