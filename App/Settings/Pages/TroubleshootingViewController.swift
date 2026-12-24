import OrcaCore
import UIKit
import UserNotifications

/// Settings › Troubleshooting (app/troubleshoot.tsx): run the official checks (paired desktops, internet, each
/// desktop, platform) plus this phone's push state, open the connection log and the common fixes, and reset pairing.
final class TroubleshootingViewController: SettingsPageViewController {
  private struct Check {
    enum Status { case pass, warn, fail }
    let label: String
    let status: Status
    let detail: String
  }

  private struct Issue {
    let title: String
    let steps: [String]
  }

  private enum RunState { case idle, running, done }

  private let model = AppModel.shared
  private var state = RunState.idle
  private var checks: [Check] = []
  private var run: Task<Void, Never>?

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "diagnostics.troubleshootView.title", defaultValue: "Troubleshooting")
    NotificationCenter.default.addObserver(self, selector: #selector(rebuild), name: CrashReports.didChange, object: nil)
    rebuild()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if isMovingFromParent { run?.cancel() }
  }

  @objc private func rebuild() {
    var rows: [Row] = checks.map { check in
      let (icon, color): (Lucide, UIColor) =
        switch check.status {
        case .pass: (.circleCheck, Palette.statusGreen)
        case .warn: (.triangleAlert, Palette.textMuted)
        case .fail: (.circleX, Palette.statusRed)
        }
      return .status(
        icon: icon, color: color, title: check.label, detail: check.detail,
        detailColor: check.status == .fail ? Palette.statusRed : nil)
    }
    let again = String(localized: "diagnostics.troubleshootView.checkAgain", defaultValue: "Check again")
    switch state {
    case .idle:
      rows.append(
        .button(title: String(localized: "diagnostics.troubleshootView.runCheck", defaultValue: "Run check")) { [weak self] in
          self?.runDiagnostics()
        })
    case .running: rows.append(.spinner(again))
    case .done: rows.append(.button(title: again) { [weak self] in self?.runDiagnostics() })
    }
    var log: [Row] = [
      .value(
        title: String(localized: "diagnostics.troubleshootView.connectionLog", defaultValue: "Connection log"), navigates: true
      ) { [weak self] in
        self?.navigationController?.pushViewController(NetworkDiagnosticsViewController(session: nil), animated: true)
      }
    ]
    let crashes = CrashReports.shared.reports.count
    if crashes > 0 {
      log.append(
        .value(
          title: String(localized: "orcaios.crash.title", defaultValue: "Crash reports"), value: String(crashes), navigates: true
        ) { [weak self] in
          self?.navigationController?.pushViewController(CrashReportsViewController(), animated: true)
        })
    }
    sections = [
      Section(header: summary, rows: rows),
      Section(rows: log),
      Section(
        header: String(localized: "diagnostics.troubleshootView.commonIssues", defaultValue: "Common issues"),
        rows: Self.commonIssues(ports: ports()).map { issue in
          .value(title: issue.title, navigates: true) { [weak self] in
            self?.navigationController?.pushViewController(
              TroubleshootIssueViewController(title: issue.title, steps: issue.steps), animated: true)
          }
        }),
      Section(rows: [
        .button(
          title: String(localized: "orcaios.troubleshoot.resetPairing", defaultValue: "Remove all paired desktops"),
          destructive: true, enabled: !model.hosts.isEmpty
        ) { [weak self] in self?.confirmReset() }
      ]),
    ]
  }

  private var summary: String? {
    guard state == .done else { return nil }
    let problems = checks.count { $0.status == .fail }
    return problems == 0
      ? String(localized: "diagnostics.troubleshootView.allGood", defaultValue: "All good")
      : String.localizedStringWithFormat(
        String(localized: "diagnostics.troubleshootView.problems", defaultValue: "%1$lld problems"), problems)
  }

  // MARK: Checks

  private func runDiagnostics() {
    guard state != .running else { return }
    state = .running
    checks = []
    rebuild()
    run = Task { [weak self] in
      guard let self else { return }
      let hosts = model.orderedHosts
      append(
        hosts.isEmpty && model.credentialsUnavailable
          ? Check(
            label: String(localized: "diagnostics.useTroubleshootDiagnostics.pairedHosts", defaultValue: "Paired hosts"),
            status: .warn,
            detail: String(localized: "diagnostics.useTroubleshootDiagnostics.hostDataFailed", defaultValue: "Could not read host data"))
          : hosts.isEmpty
          ? Check(
            label: String(localized: "diagnostics.useTroubleshootDiagnostics.pairedHosts", defaultValue: "Paired hosts"),
            status: .fail,
            detail: String(localized: "diagnostics.useTroubleshootDiagnostics.noPairedHosts", defaultValue: "None — scan a QR to pair"))
          : Check(
            label: String(localized: "diagnostics.useTroubleshootDiagnostics.pairedHosts", defaultValue: "Paired hosts"),
            status: .pass,
            detail: String(localized: "diagnostics.useTroubleshootDiagnostics.pairedCount", defaultValue: "\(hosts.count) paired")))
      append(await internetCheck())
      guard !Task.isCancelled else { return }
      for host in hosts {
        guard let session = model.session(for: host.id) else { continue }
        append(await hostCheck(session))
        guard !Task.isCancelled else { return }
      }
      append(await pushCheck())
      append(
        Check(
          label: String(localized: "diagnostics.useTroubleshootDiagnostics.platform", defaultValue: "Platform"),
          status: .pass, detail: "iOS \(UIDevice.current.systemVersion)"))
      state = .done
      rebuild()
    }
  }

  private func append(_ check: Check) {
    checks.append(check)
    rebuild()
  }

  private func internetCheck() async -> Check {
    let label = String(localized: "diagnostics.useTroubleshootDiagnostics.internet", defaultValue: "Internet")
    var request = URLRequest(url: URL(string: "https://dns.google/resolve?name=example.com&type=A")!)
    request.timeoutInterval = 5
    do {
      let (_, response) = try await URLSession.shared.data(for: request)
      let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
      return ok
        ? Check(label: label, status: .pass, detail: String(localized: "diagnostics.useTroubleshootDiagnostics.connected", defaultValue: "Connected"))
        : Check(
          label: label, status: .warn,
          detail: String(localized: "diagnostics.useTroubleshootDiagnostics.unexpectedResponse", defaultValue: "Unexpected response"))
    } catch {
      return Check(label: label, status: .fail, detail: String(localized: "diagnostics.useTroubleshootDiagnostics.noConnection", defaultValue: "No connection"))
    }
  }

  /// A connected desktop must answer `status.get`. One that isn't is dialed on its own, apart from the session,
  /// which tells an address that is dead from a session that is down for another reason.
  private func hostCheck(_ session: HostSession) async -> Check {
    let endpoint = HostEndpoint.display(session.host.endpoint)
    let reachable: Bool
    if session.connectionState == .connected {
      if session.path == .relay, (try? await session.api.status()) != nil {
        return Check(label: session.name, status: .pass, detail: HostConnectionPresentation(session).label)
      }
      let answered = (try? await session.api.status()) != nil
      reachable = answered ? true : await HostReachability.probe(session.host.endpoint)
    } else {
      reachable = await HostReachability.probe(session.host.endpoint)
    }
    let format =
      reachable
      ? String(localized: "diagnostics.useTroubleshootDiagnostics.reachable", defaultValue: "Reachable at %1$@")
      : HostEndpoint.isTailscale(session.host.endpoint)
        ? String(localized: "diagnostics.hostReachability.cannotReachTailscale", defaultValue: "Cannot reach %1$@ — check Tailscale")
        : String(localized: "diagnostics.hostReachability.cannotReach", defaultValue: "Cannot reach %1$@")
    return Check(label: session.name, status: reachable ? .pass : .fail, detail: String(format: format, endpoint))
  }

  private func pushCheck() async -> Check {
    let label = String(localized: "orcaios.troubleshoot.push", defaultValue: "Push notifications")
    guard PushCenter.Settings.current.enabled else {
      return Check(
        label: label, status: .warn,
        detail: String(
          localized: "settings.notificationDisplayTest.disabled",
          defaultValue: "Notifications are turned off in Orca. Enable notifications and try again."))
    }
    switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
    case .denied:
      return Check(
        label: label, status: .fail,
        detail: String(
          localized: "settings.notificationDisplayTest.osDisabled",
          defaultValue: "Notifications are turned off in system settings. Allow notifications and try again."))
    case .notDetermined:
      return Check(label: label, status: .warn, detail: String(localized: "orcaios.troubleshoot.pushNotAsked", defaultValue: "Not asked yet"))
    default:
      guard UIApplication.shared.isRegisteredForRemoteNotifications else {
        return Check(
          label: label, status: .warn,
          detail: String(localized: "orcaios.troubleshoot.pushNoToken", defaultValue: "Allowed, no push token yet"))
      }
      // The token alone isn't delivery: a desktop has to take the registration too.
      guard PushCenter.shared.registeredCount > 0 else {
        return Check(
          label: label, status: .warn,
          detail: String(
            localized: "settings.notificationDisplayTest.registrationPending",
            defaultValue: "Push registration for this desktop is not ready yet. Try again shortly."))
      }
      return Check(
        label: label, status: .pass,
        detail: String(localized: "orcaios.troubleshoot.pushReady", defaultValue: "Allowed, push token received"))
    }
  }

  // MARK: Reset

  private func confirmReset() {
    let alert = UIAlertController(
      title: String(localized: "orcaios.troubleshoot.resetPairing", defaultValue: "Remove all paired desktops"),
      message: String(
        localized: "orcaios.troubleshoot.resetPairingMessage",
        defaultValue: "Every paired desktop and its saved credentials are removed from this phone. You can pair again later."),
      preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    alert.addAction(
      UIAlertAction(
        title: String(localized: "orcaios.troubleshoot.resetPairingConfirm", defaultValue: "Remove all"), style: .destructive
      ) { [weak self] _ in self?.resetPairing() })
    present(alert, animated: true)
  }

  private func resetPairing() {
    Task {
      do {
        for host in model.hosts { try await model.remove(host.id) }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
      } catch {
        showAlert(
          title: String(localized: "home.screen.removeComputerFailed", defaultValue: "Couldn’t remove computer"),
          message: error.localizedDescription)
      }
      checks = []
      state = .idle
      rebuild()
    }
  }

  // MARK: Common issues

  /// The desktops' ports, for the firewall advice; 6768 when none can be read.
  private func ports() -> [String] {
    var ports: [String] = []
    for host in model.orderedHosts {
      let url = URL(string: host.endpoint)
      let port = url?.port.map(String.init) ?? (url?.scheme == "wss" ? "443" : url?.scheme == "ws" ? "80" : "6768")
      if !ports.contains(port) { ports.append(port) }
    }
    return ports.isEmpty ? ["6768"] : ports
  }

  private static func commonIssues(ports: [String]) -> [Issue] {
    var issues = [
      Issue(
        title: String(localized: "diagnostics.troubleshootCommonIssues.wifiIssue", defaultValue: "Not on the same Wi-Fi"),
        steps: [
          String(
            localized: "diagnostics.troubleshootCommonIssues.sameNetwork",
            defaultValue: "Both devices must be on the same LAN (unless connected through Tailscale)."),
          String(localized: "diagnostics.troubleshootCommonIssues.sameSubnet", defaultValue: "Ethernet and WiFi must share the same subnet."),
          String(localized: "diagnostics.troubleshootCommonIssues.reconnectWifi", defaultValue: "Try reconnecting WiFi on both devices."),
        ]),
    ]
    for port in ports {
      issues.append(
        Issue(
            title: String(
            format: String(localized: "diagnostics.troubleshootCommonIssues.firewallIssue", defaultValue: "Port %1$@ is blocked"),
            port),
          steps: [
            String(
              localized: "diagnostics.troubleshootCommonIssues.macosFirewall",
              defaultValue: "macOS: System Settings → Network → Firewall — allow Orca."),
            String(
              localized: "diagnostics.troubleshootCommonIssues.windowsFirewall",
              defaultValue: "Windows: Defender Firewall → Allow app — enable Orca for Private networks."),
            String(
              format: String(localized: "diagnostics.troubleshootCommonIssues.linuxFirewall", defaultValue: "Linux: sudo ufw allow %1$@"),
              port),
            String(
              localized: "diagnostics.troubleshootCommonIssues.restrictedNetwork",
              defaultValue: "Corporate/school networks may block P2P — try a personal hotspot."),
          ]))
    }
    issues += [
      Issue(
        title: String(localized: "diagnostics.troubleshootCommonIssues.desktopIssue", defaultValue: "Orca isn’t running on the computer"),
        steps: [
          String(
            localized: "diagnostics.troubleshootCommonIssues.openDesktop",
            defaultValue: "Orca must be open on your desktop to accept connections."),
          String(
            localized: "diagnostics.troubleshootCommonIssues.restartDesktop",
            defaultValue: "Try restarting Orca — the companion server starts on launch."),
          String(
            localized: "diagnostics.troubleshootCommonIssues.pairAfterUpdate",
            defaultValue: "After an update, you may need to re-pair via QR code."),
        ]),
      Issue(
        title: String(localized: "diagnostics.troubleshootCommonIssues.timeoutIssue", defaultValue: "The connection times out"),
        steps: [
          String(localized: "diagnostics.troubleshootCommonIssues.wifiSignal", defaultValue: "Check WiFi signal strength on your phone."),
          String(
            localized: "diagnostics.troubleshootCommonIssues.retryHost", defaultValue: "Go back to the host list and tap your host to retry."),
          String(localized: "diagnostics.troubleshootCommonIssues.restartBothApps", defaultValue: "Restart both apps if timeouts persist."),
        ]),
      Issue(
        title: String(localized: "diagnostics.troubleshootCommonIssues.tailscaleIssue", defaultValue: "Tailscale can’t reach it"),
        steps: [
          String(
            localized: "diagnostics.troubleshootCommonIssues.keepTailscaleOn",
            defaultValue: "Host addresses like 100.x.x.x or *.ts.net connect through Tailscale — keep it ON."),
          String(
            localized: "diagnostics.troubleshootCommonIssues.restartTailscale",
            defaultValue: "iOS/Android can silently wedge the tunnel: toggle Tailscale off and back on in the Tailscale app."),
          String(
            localized: "diagnostics.troubleshootCommonIssues.checkTailnet",
            defaultValue: "Check the desktop is awake and shows as connected in your tailnet."),
          String(
            localized: "diagnostics.troubleshootCommonIssues.updateTailscale",
            defaultValue: "Update the Tailscale app — recent releases fix reconnect bugs."),
        ]),
      Issue(
        title: String(localized: "diagnostics.troubleshootCommonIssues.vpnIssue", defaultValue: "Another VPN is on"),
        steps: [
          String(
            localized: "diagnostics.troubleshootCommonIssues.vpnRouting",
            defaultValue: "Non-Tailscale VPNs can route local traffic through a remote server."),
          String(
            localized: "diagnostics.troubleshootCommonIssues.disableVpn", defaultValue: "Disable that VPN or enable split tunneling / \"Allow LAN\"."),
        ]),
      Issue(
        title: String(localized: "diagnostics.troubleshootCommonIssues.notificationsIssue", defaultValue: "Notifications don’t arrive"),
        steps: [
          String(
            localized: "diagnostics.troubleshootCommonIssues.allowNotifications",
            defaultValue: "Check that system settings allow Orca notifications and that Focus or Do Not Disturb is off."),
          String(
            localized: "diagnostics.troubleshootCommonIssues.notificationNetwork",
            defaultValue:
              "Try cellular or another Wi-Fi network. If alerts arrive after switching, your network may be delaying delivery."),
        ]),
    ]
    return issues
  }
}

/// A common issue's own page: what to try, in order (app/troubleshoot-issue.tsx).
private final class TroubleshootIssueViewController: SettingsPageViewController {
  private let steps: [String]

  init(title: String, steps: [String]) {
    self.steps = steps
    super.init()
    self.title = title
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    sections = [Section(rows: steps.enumerated().map { .custom(StepCell(number: $0 + 1, text: $1)) })]
  }

  private final class StepCell: UITableViewCell {
    init(number: Int, text: String) {
      super.init(style: .default, reuseIdentifier: nil)
      backgroundColor = Palette.bgRaised
      selectionStyle = .none
      let digit = TextLabel("\(number)", size: 17, weight: .semibold, color: Palette.textSecondary, lineHeight: 22, tabular: true)
      digit.setContentHuggingPriority(.required, for: .horizontal)
      digit.setContentCompressionResistancePriority(.required, for: .horizontal)
      let label = TextLabel(text, size: 17, lineHeight: 22, lines: 0)
      let row = UIStackView(arrangedSubviews: [digit, label])
      row.spacing = Spacing.md
      row.alignment = .firstBaseline
      row.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(row)
      row.pin(to: contentView, insets: UIEdgeInsets(top: Spacing.md, left: Spacing.lg, bottom: Spacing.md, right: Spacing.lg))
      isAccessibilityElement = true
      accessibilityLabel = "\(number). \(text)"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  }
}
