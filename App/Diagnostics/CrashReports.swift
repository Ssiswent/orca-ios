import MetricKit
import OrcaCore
import UIKit

/// Why Orca last closed or hung, as the system reports it at a later launch. The newest few stay on this phone
/// until read or deleted; nothing sends them.
@MainActor
final class CrashReports: NSObject {
  static let shared = CrashReports()
  static let didChange = Notification.Name("orca.crashReportsChanged")

  struct Report: Codable, Equatable, Sendable {
    enum Reason: String, Codable { case crash = "native-crash", hang = "not-responding" }
    let id: String
    let date: Date
    let reason: Reason
    let text: String
  }

  private static let limit = 5
  private static let seenKey = "orca.crash.seen"
  private let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("crash-reports.json")
  private(set) var reports: [Report] = []

  func start() {
    if let data = try? Data(contentsOf: file) { reports = (try? JSONDecoder().decode([Report].self, from: data)) ?? [] }
    MXMetricManager.shared.add(self)
    take(MXMetricManager.shared.pastDiagnosticPayloads.flatMap(Self.read))
  }

  func remove(_ id: String) { save(reports.filter { $0.id != id }) }
  func removeAll() { save([]) }

  /// The system hands the same payload over more than once, and a deleted report must not come back.
  private func take(_ found: [Report]) {
    var seen = UserDefaults.standard.stringArray(forKey: Self.seenKey) ?? []
    let fresh = found.filter { !seen.contains($0.id) }
    guard !fresh.isEmpty else { return }
    seen += fresh.map(\.id)
    UserDefaults.standard.set(Array(seen.suffix(64)), forKey: Self.seenKey)
    save(Array((reports + fresh).sorted { $0.date > $1.date }.prefix(Self.limit)))
  }

  private func save(_ next: [Report]) {
    reports = next
    if let data = try? JSONEncoder().encode(next) {
      try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    NotificationCenter.default.post(name: Self.didChange, object: nil)
  }

  private nonisolated static func read(_ payload: MXDiagnosticPayload) -> [Report] {
    let crashes = (payload.crashDiagnostics ?? []).enumerated().map { index, crash in
      let facts: [(String, String?)] = [
        ("Exception type", crash.exceptionType?.stringValue), ("Exception code", crash.exceptionCode?.stringValue),
        ("Signal", crash.signal?.stringValue), ("Termination", crash.terminationReason),
        ("Memory", crash.virtualMemoryRegionInfo),
      ]
      return report(.crash, crash, facts, stack: crash.callStackTree, at: payload.timeStampEnd, index: index)
    }
    let hangs = (payload.hangDiagnostics ?? []).enumerated().map { index, hang in
      report(
        .hang, hang, [("Unresponsive for", MeasurementFormatter().string(from: hang.hangDuration))], stack: hang.callStackTree,
        at: payload.timeStampEnd, index: index)
    }
    return crashes + hangs
  }

  private nonisolated static func report(
    _ reason: Report.Reason, _ diagnostic: MXDiagnostic, _ facts: [(String, String?)], stack: MXCallStackTree, at date: Date, index: Int
  ) -> Report {
    let meta = diagnostic.metaData
    var lines = [
      "Orca iOS \(diagnostic.applicationVersion) (\(meta.applicationBuildVersion))", "Reason: \(reason.rawValue)",
      "Reported: \(date.ISO8601Format())", "System: \(meta.osVersion)", "Device: \(meta.deviceType)",
    ]
    lines += facts.compactMap { name, value in value.map { "\(name): \(ConnectionLogRedaction.redact($0))" } }
    lines += ["", CrashStack.text(stack.jsonRepresentation())]
    return Report(
      id: "\(reason.rawValue)-\(Int(date.timeIntervalSince1970))-\(index)", date: date, reason: reason, text: lines.joined(separator: "\n"))
  }
}

extension CrashReports: MXMetricManagerSubscriber {
  nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
    let found = payloads.flatMap(Self.read)
    Task { @MainActor in self.take(found) }
  }
}

extension CrashReports.Report {
  var title: String {
    switch reason {
    case .crash: String(localized: "crashReport.closedTitle", defaultValue: "Orca closed unexpectedly")
    case .hang: String(localized: "orcaios.crash.notResponding", defaultValue: "Orca stopped responding")
    }
  }
}

/// Troubleshooting › Crash reports: what the system kept, to read, copy or share.
final class CrashReportsViewController: SettingsPageViewController {
  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "orcaios.crash.title", defaultValue: "Crash reports")
    NotificationCenter.default.addObserver(self, selector: #selector(rebuild), name: CrashReports.didChange, object: nil)
    rebuild()
  }

  @objc private func rebuild() {
    let reports = CrashReports.shared.reports
    if reports.isEmpty, viewIfLoaded?.window != nil {
      navigationController?.popViewController(animated: true)
      return
    }
    sections = [
      Section(
        footer: String(
          localized: "orcaios.crash.footer", defaultValue: "Reports stay on this phone. Copy or share one to send it yourself."),
        rows: reports.map { report in
          .value(
            title: report.title, subtitle: report.date.formatted(date: .abbreviated, time: .shortened), navigates: true
          ) { [weak self] in
            self?.navigationController?.pushViewController(CrashReportViewController(report), animated: true)
          }
        }),
      Section(rows: [
        .button(title: String(localized: "orcaios.crash.deleteAll", defaultValue: "Delete all reports"), destructive: true) {
          CrashReports.shared.removeAll()
        }
      ]),
    ]
  }

  override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
    -> UISwipeActionsConfiguration?
  {
    guard indexPath.section == 0 else { return nil }
    let id = CrashReports.shared.reports[indexPath.row].id
    let delete = UIContextualAction(style: .destructive, title: String(localized: "common.delete", defaultValue: "Delete")) {
      _, _, done in
      CrashReports.shared.remove(id)
      done(true)
    }
    return UISwipeActionsConfiguration(actions: [delete])
  }
}

private final class CrashReportViewController: UIViewController {
  private let report: CrashReports.Report

  init(_ report: CrashReports.Report) {
    self.report = report
    super.init(nibName: nil, bundle: nil)
    title = report.title
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    navigationItem.largeTitleDisplayMode = .never
    let text = UITextView()
    text.text = report.text
    text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    text.textColor = Palette.textPrimary
    text.backgroundColor = .clear
    text.isEditable = false
    text.alwaysBounceVertical = true
    text.textContainerInset = UIEdgeInsets(top: Spacing.lg, left: Spacing.md, bottom: Spacing.lg, right: Spacing.md)
    text.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(text)
    text.pin(to: view)
    let share = UIBarButtonItem(
      image: Lucide.share.image(size: 20, strokeWidth: 2),
      primaryAction: UIAction { [weak self] action in
        guard let self else { return }
        let sheet = UIActivityViewController(activityItems: [self.report.text], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceItem = self.navigationItem.rightBarButtonItems?.first
        self.present(sheet, animated: true)
      })
    share.accessibilityLabel = String(localized: "files.fileExplorerRowActions.share", defaultValue: "Share")
    let copy = UIBarButtonItem(
      image: Lucide.copy.image(size: 20, strokeWidth: 2),
      primaryAction: UIAction { [report] _ in
        UIPasteboard.general.string = report.text
        Haptics.select()
        Toast.shared.show(String(localized: "common.copied", defaultValue: "Copied"))
      })
    copy.accessibilityLabel = String(localized: "common.copy", defaultValue: "Copy")
    navigationItem.rightBarButtonItems = [share, copy]
  }
}
