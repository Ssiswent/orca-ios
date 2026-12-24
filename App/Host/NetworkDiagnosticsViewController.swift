import OrcaCore
import UIKit

/// Connection log (app/connection-log.tsx, diagnostics/connection-diagnostics-view.tsx): the connection's state, what
/// the recorded events suggest, and every step of dialing a desktop, copyable as a report. With more than one desktop
/// paired, the title switches between them. With none, the app's own log can still be copied.
final class NetworkDiagnosticsViewController: UIViewController {
  private enum Submission { case sending, sent, failed }

  private var session: HostSession?
  private let scroll = UIScrollView()
  private let stack = UIStackView()
  /// Each reported incident's sending, by host and the failure's event id, so a new incident starts fresh.
  private var submissions: [String: Submission] = [:]
  private let nameLabel = TextLabel(size: 17, weight: .medium, lineHeight: 22, lines: 0)
  private let stateLabel = TextLabel(size: 15, color: Palette.textSecondary, lineHeight: 20, lines: 0)
  private let causeLabel = TextLabel(size: 15, lineHeight: 20, lines: 0)
  private let nextLabel = TextLabel(size: 15, color: Palette.textSecondary, lineHeight: 20, lines: 0)
  private var summaryCard: UIView!
  private var logCard: UIView!
  private let logRows = UIStackView()
  private let emptyLabel = TextLabel(size: 15, color: Palette.textMuted, lineHeight: 20, lines: 0)
  private var shownEntries: [ConnectionLogEntry] = []
  private var scrolledToEnd = false

  /// Without a session, the first desktop's log.
  init(session: HostSession?) {
    self.session = session ?? Self.sessions.first
    super.init(nibName: nil, bundle: nil)
    hidesBottomBarWhenPushed = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "diagnostics.connectionDiagnosticsView.connectionLog", defaultValue: "Connection log")
    let more = UIBarButtonItem(image: Lucide.ellipsis.image(size: 20, strokeWidth: 2), menu: menu())
    more.accessibilityLabel = String(localized: "diagnostics.connectionDiagnosticsView.more", defaultValue: "More actions")
    navigationItem.rightBarButtonItem = more
    navigationItem.largeTitleDisplayMode = .never
    view.backgroundColor = Palette.bgBase

    scroll.alwaysBounceVertical = true
    view.addSubview(scroll)
    scroll.pin(to: view)
    stack.axis = .vertical
    stack.spacing = Spacing.md
    stack.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: Spacing.sm),
      stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: Spacing.lg),
      stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -Spacing.lg),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Spacing.xl),
    ])

    let summary = UIStackView(arrangedSubviews: [nameLabel, stateLabel, causeLabel, nextLabel])
    summary.axis = .vertical
    summary.spacing = 2
    summary.setCustomSpacing(Spacing.md, after: stateLabel)
    summaryCard = card(summary, insets: UIEdgeInsets(top: Spacing.md, left: Spacing.lg, bottom: Spacing.md, right: Spacing.lg))
    stack.addArrangedSubview(summaryCard)

    logRows.axis = .vertical
    logRows.spacing = 6
    logCard = card(logRows, insets: UIEdgeInsets(top: Spacing.sm, left: Spacing.md, bottom: Spacing.sm, right: Spacing.md))
    stack.addArrangedSubview(logCard)

    stack.addArrangedSubview(emptyLabel)
  }

  private static var sessions: [HostSession] { AppModel.shared.orderedHosts.compactMap { AppModel.shared.session(for: $0.id) } }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // Open on the newest events, as the official log scrolls to its end.
    guard !scrolledToEnd, !shownEntries.isEmpty, scroll.contentSize.height > 0 else { return }
    scrolledToEnd = true
    scrollToEnd(animated: false)
  }

  override func updateProperties() {
    super.updateProperties()
    let sessions = Self.sessions
    navigationItem.titleMenuProvider = sessions.count < 2 ? nil : { [weak self] _ in self?.hostMenu() }
    navigationItem.subtitle = sessions.count < 2 ? nil : session?.name
    summaryCard.isHidden = session == nil
    emptyLabel.text =
      session == nil
      ? String(localized: "diagnostics.connectionDiagnosticsView.noHosts", defaultValue: "No paired hosts.")
      : String(
        localized: "diagnostics.connectionDiagnosticsView.noEvents",
        defaultValue: "No connection events yet. Events appear as the app dials this host.")
    if let session {
      let attempt = session.connectionState.reconnectAttempt
      let label = Self.stateLabel(session.connectionState)
      nameLabel.text = session.name
      stateLabel.text =
        attempt > 0
        ? String(
          format: String(localized: "diagnostics.connectionDiagnosticsView.stateWithAttempt", defaultValue: "%1$@ · attempt %2$@"),
          label, "\(attempt)")
        : label
      let diagnosis = Self.diagnose(session)
      causeLabel.text = diagnosis.likelyCause.localized
      nextLabel.text = diagnosis.nextStep.localized
    }
    let entries = session?.connectionLog ?? []
    guard entries != shownEntries else { return }
    let atEnd = scroll.contentOffset.y >= scroll.contentSize.height - scroll.bounds.height - 40
    shownEntries = entries
    renderLog()
    if atEnd, scrolledToEnd {
      view.layoutIfNeeded()
      scrollToEnd(animated: true)
    }
  }

  private static func diagnose(_ session: HostSession) -> ConnectionDiagnosis {
    ConnectionDiagnosis.diagnose(
      endpoint: session.host.endpoint, state: session.connectionState, path: session.logPath, pending: session.pendingLogPath,
      entries: session.connectionLog)
  }

  private func renderLog() {
    logRows.arrangedSubviews.forEach { $0.removeFromSuperview() }
    logCard.isHidden = shownEntries.isEmpty
    emptyLabel.isHidden = !shownEntries.isEmpty
    guard let base = shownEntries.first?.date else { return }
    for entry in shownEntries {
      logRows.addArrangedSubview(ConnectionLogRow(entry: entry, base: base))
    }
  }

  private func scrollToEnd(animated: Bool) {
    let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
    guard bottom > -scroll.adjustedContentInset.top else { return }
    scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: animated)
  }

  private var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }

  private func report() -> String {
    let platform = "ios \(UIDevice.current.systemVersion)"
    let appEntries = AppStallLog.shared.entries
    guard let session else {
      return ConnectionReport.buildWithoutHosts(appVersion: appVersion, platform: platform, appEntries: appEntries)
    }
    return ConnectionReport.build(
      hostName: session.name, endpoint: session.host.endpoint, state: session.connectionState, path: session.logPath,
      pending: session.pendingLogPath,
      relay: session.host.relay == nil ? .notSetUp : .credential(session.host.relayCredentials),
      lastConnectedAt: session.lastConnectedAt, appVersion: appVersion, platform: platform,
      desktopAppVersion: session.status?.appVersion, entries: session.connectionLog, appEntries: appEntries)
  }

  // MARK: Hosts

  private func hostMenu() -> UIMenu {
    UIMenu(
      options: .singleSelection,
      children: Self.sessions.map { candidate in
        UIAction(title: candidate.name, state: candidate === session ? .on : .off) { [weak self] _ in self?.show(candidate) }
      })
  }

  /// Reads another desktop's history in place.
  private func show(_ next: HostSession) {
    guard next !== session else { return }
    session = next
    shownEntries = []
    scrolledToEnd = false
    setNeedsUpdateProperties()
    scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: false)
  }

  // MARK: Actions

  private func menu() -> UIMenu {
    UIMenu(children: [
      UIDeferredMenuElement.uncached { [weak self] done in done(self?.actions() ?? []) }
    ])
  }

  private func actions() -> [UIMenuElement] {
    let copy = UIAction(
      title: String(localized: "diagnostics.connectionDiagnosticsView.copyReport", defaultValue: "Copy report"),
      image: Lucide.copy.image(size: 18, strokeWidth: 2)
    ) { [weak self] _ in
      UIPasteboard.general.string = self?.report()
      Haptics.select()
      Toast.shared.show(String(localized: "common.copied", defaultValue: "Copied"))
    }
    guard let session, let key = submissionKey(session) else { return [copy] }
    let sent = submissions[key]
    // Offered only while the failure is Orca Relay's to look into.
    let send = UIAction(
      title: sent == .sending
        ? String(localized: "diagnostics.connectionDiagnosticsView.sending", defaultValue: "Sending…")
        : sent == .sent
          ? String(localized: "diagnostics.connectionDiagnosticsView.sent", defaultValue: "Diagnostics sent")
          : sent == .failed
            ? String(localized: "diagnostics.connectionDiagnosticsView.retrySending", defaultValue: "Retry sending")
            : String(localized: "diagnostics.connectionDiagnosticsView.sendReport", defaultValue: "Send report to Orca"),
      subtitle: String(
        localized: "diagnostics.connectionDiagnosticsView.sendHint",
        defaultValue: "Redacted: never terminal contents or credentials."),
      image: (sent == .sent ? Lucide.check : Lucide.send).image(size: 18, strokeWidth: 2),
      attributes: sent == .sending || sent == .sent ? .disabled : []
    ) { [weak self] _ in self?.sendDiagnostics() }
    return [copy, send]
  }

  private func submissionKey(_ session: HostSession) -> String? {
    Self.diagnose(session).reportableIncidentId.map { "\(session.host.id.uuidString):\($0)" }
  }

  /// Sends the redacted report for this incident after the tap; a report whose incident changed meanwhile isn't sent.
  private func sendDiagnostics() {
    guard let session, let key = submissionKey(session), submissions[key] != .sending else { return }
    submissions[key] = .sending
    let report = report()
    let version = appVersion
    Task { [weak self] in
      let error = await ConnectionDiagnosticsSubmission.submit(report: report, appVersion: version, platform: "ios")
      self?.submissions[key] = error == nil ? .sent : .failed
      Toast.shared.show(
        error == nil
          ? String(localized: "diagnostics.connectionDiagnosticsView.sent", defaultValue: "Diagnostics sent")
          : String(localized: "common.loadError.generic", defaultValue: "Something went wrong. Try again."),
        kind: error == nil ? .info : .error)
    }
  }

  /// A panel card: the panel fill, a hairline border, the surface radius.
  private func card(_ content: UIView, insets: UIEdgeInsets) -> UIView {
    let card = UIView()
    card.backgroundColor = Palette.bgPanel
    card.layer.cornerRadius = Radius.surface
    card.layer.cornerCurve = .continuous
    card.layer.borderWidth = 1 / max(1, view.traitCollection.displayScale)
    card.layer.borderColor = Palette.borderSubtle.cgColor
    card.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (card: UIView, _: UITraitCollection) in
      card.layer.borderColor = Palette.borderSubtle.resolvedColor(with: card.traitCollection).cgColor
    }
    content.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(content)
    content.pin(to: card, insets: insets)
    return card
  }

  private static func stateLabel(_ state: ConnectionState) -> String {
    switch state {
    case .connecting: String(localized: "diagnostics.connectionDiagnosticsView.status.connecting", defaultValue: "Connecting")
    case .handshaking: String(localized: "diagnostics.connectionDiagnosticsView.status.handshaking", defaultValue: "Securing the connection")
    case .connected: String(localized: "diagnostics.connectionDiagnosticsView.status.connected", defaultValue: "Connected")
    case .disconnected: String(localized: "diagnostics.connectionDiagnosticsView.status.disconnected", defaultValue: "Not connected")
    case .reconnecting: String(localized: "diagnostics.connectionDiagnosticsView.status.reconnecting", defaultValue: "Reconnecting")
    case .relayUnavailable: String(localized: "host.edit.relayUnavailable", defaultValue: "Relay unavailable")
    case .authFailed: String(localized: "diagnostics.connectionDiagnosticsView.status.authFailed", defaultValue: "Needs pairing again")
    }
  }
}

/// One event (ConnectionLog row): seconds since the first, the level's glyph, the message in its colour, the detail under it.
final class ConnectionLogRow: UIStackView {
  init(entry: ConnectionLogEntry, base: Date) {
    super.init(frame: .zero)
    let color: UIColor =
      switch entry.level {
      case .info: Palette.textSecondary
      case .success: Palette.statusGreen
      case .warn: Palette.statusAmber
      case .error: Palette.statusRed
      }
    let mono = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    let time = TextLabel(entry.elapsedText(since: base), size: 12, color: Palette.textMuted)
    time.font = mono
    time.setContentHuggingPriority(.required, for: .horizontal)
    time.setContentCompressionResistancePriority(.required, for: .horizontal)
    time.widthAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
    let glyph = TextLabel(entry.glyph, size: 12, color: color, alignment: .center)
    glyph.font = mono
    glyph.widthAnchor.constraint(equalToConstant: 12).isActive = true
    let repeats = entry.repeatCount > 1 ? " ×\(entry.repeatCount)" : ""
    let message = TextLabel(entry.message + repeats, size: 12, color: color, lineHeight: 16, lines: 0)
    message.font = mono
    let text = UIStackView(arrangedSubviews: [message])
    text.axis = .vertical
    text.spacing = 1
    if let detail = entry.detail {
      let label = TextLabel(detail, size: 11, color: Palette.textMuted, lineHeight: 14, lines: 2)
      label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
      text.addArrangedSubview(label)
    }
    for view in [time, glyph, text] as [UIView] { addArrangedSubview(view) }
    spacing = Spacing.sm
    alignment = .top
    isAccessibilityElement = true
    accessibilityLabel = [entry.message, entry.detail].compactMap { $0 }.joined(separator: ", ")
  }

  required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
