import OrcaCore
import UIKit

/// One sheet for a desktop's whole Orca update (HostOrcaUpdateSheet.tsx): download, what a restart stops, restart,
/// back online. Closing it leaves the update running.
final class OrcaUpdateViewController: SettingsPageViewController {
  private let session: HostSession
  private let progress = UIProgressView(progressViewStyle: .default)
  private let percent = TextLabel(size: 13, color: Palette.textSecondary)
  private lazy var progressCell = makeProgressCell()
  private var closing: Task<Void, Never>?

  private var update: HostOrcaUpdate { session.orcaUpdate }
  /// A server is updated over its desktop's connection.
  private var online: Bool { (session.computer ?? session).connectionState == .connected }

  init(session: HostSession) {
    self.session = session
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "host.updates.updateOrca", defaultValue: "Update Orca")
    navigationItem.subtitle = session.name
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if navigationController?.isBeingDismissed == true { update.settle() }
  }

  override func updateProperties() {
    super.updateProperties()
    let installed = update.snapshot?.appVersion ?? session.status?.appVersion ?? ""
    let target = update.targetVersion ?? update.snapshot?.offeredVersion
    let busy = update.isBusy
    let online = online
    var config: UIContentUnavailableConfiguration?
    var rows: [Section] = []
    let versions: [Section] =
      target != nil && target != installed
      ? [
        Section(rows: [
          .detail(
            .init(
              title: String(localized: "host.updates.version", defaultValue: "Version"),
              subtitle: String(format: String(localized: "host.updates.versions", defaultValue: "%1$@ → %2$@"), installed, target!),
              subtitleLines: 3))
        ])
      ] : []

    switch update.phase {
    case nil:
      rows = versions + [
        Section(rows: [
          .button(
            title: String(localized: "host.updates.download", defaultValue: "Download"), enabled: online && !busy,
            action: { [update] in Task { await update.download() } })
        ])
      ]
    case .checking:
      config = .loading()
      config?.text = String(localized: "settings.appUpdateSettingsRows.checking", defaultValue: "Checking…")
    case .downloading(let value):
      progress.progress = Float(value / 100)
      percent.text = String(format: String(localized: "host.updates.percent", defaultValue: "%1$@%%"), "\(Int(value.rounded()))")
      progress.accessibilityLabel = String(localized: "host.updates.downloading", defaultValue: "Downloading")
      rows = versions + [Section(rows: [.custom(progressCell)])]
    case .downloaded:
      rows = versions + impactSections()
      rows.append(
        Section(rows: [
          busy
            ? .spinner(String(localized: "host.updates.restartOrca", defaultValue: "Restart Orca"))
            : .button(
              title: String(localized: "host.updates.restartOrca", defaultValue: "Restart Orca"),
              enabled: online && update.impact != .loading && update.impact != nil,
              action: { [update] in Task { await update.restart() } })
        ]))
    case .restarting:
      config = .loading()
      config?.text = String(
        format: String(localized: "host.updates.restarting", defaultValue: "Restarting Orca on %1$@…"), session.name)
    case .updated(let version):
      config = state(
        .circleCheck, String(format: String(localized: "host.updates.updatedTo", defaultValue: "Updated to %1$@"), version))
      if closing == nil {
        closing = Task { [weak self] in
          try? await Task.sleep(for: .milliseconds(1500))
          self?.dismiss(animated: true)
        }
      }
    case .current(let version):
      // The newest release, yet behind the computer it is reached through: never called up to date.
      if let computer = session.computer, let its = computer.status?.appVersion, AppVersion.isNewer(its, than: version) {
        config = state(
          .info, String(format: String(localized: "host.updates.olderThanHost", defaultValue: "Older than %1$@"), computer.name),
          detail: version)
      } else {
        config = state(
          .circleCheck, String(localized: "host.updates.alreadyCurrent", defaultValue: "Orca is up to date"), detail: version)
      }
    case .failed(.notBack):
      config = state(
        .wifiOff, String(format: String(localized: "host.updates.notBack", defaultValue: "%1$@ hasn’t come back"), session.name),
        detail: String(localized: "host.updates.mayStillInstall", defaultValue: "It may still be installing."),
        button: (String(localized: "host.updates.checkAgain", defaultValue: "Check again"), { [update] in Task { await update.restart() } }))
      if online {
        // Back on its old version, only a fresh try moves it on.
        var again = UIButton.Configuration.plain()
        again.title = String(localized: "host.updates.tryAgain", defaultValue: "Try again")
        config?.secondaryButton = again
        config?.secondaryButtonProperties.primaryAction = UIAction { [update] _ in Task { await update.download() } }
      }
    case .failed(let failure):
      let recheck = failure == .runtimeChanged
      config = state(
        .circleAlert, String(localized: "host.updates.couldntUpdate", defaultValue: "Couldn’t update"), detail: Self.text(failure),
        button: online
          ? (
            recheck
              ? String(localized: "host.updates.checkAgain", defaultValue: "Check again")
              : String(localized: "host.updates.tryAgain", defaultValue: "Try again"),
            { [update] in Task { recheck ? await update.recheck() : await update.download() } }
          ) : nil)
    }
    showLeading()
    contentUnavailableConfiguration = config
    sections = config == nil ? rows : []
  }

  private func showLeading() {
    let title: String
    switch update.phase {
    case .restarting: title = String(localized: "host.updates.hide", defaultValue: "Hide")
    case .failed, .updated, .current: title = String(localized: "common.close", defaultValue: "Close")
    default: title = String(localized: "common.cancel", defaultValue: "Cancel")
    }
    guard navigationItem.leftBarButtonItem?.title != title else { return }
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      title: title, primaryAction: UIAction(title: title) { [weak self] _ in self?.dismiss(animated: true) })
  }

  private func state(
    _ icon: Lucide, _ text: String, detail: String? = nil, button: (title: String, run: () -> Void)? = nil
  ) -> UIContentUnavailableConfiguration {
    var config = UIContentUnavailableConfiguration.empty()
    config.image = icon.image(size: 34, strokeWidth: 1.6)
    config.text = text
    config.secondaryText = detail
    if let button {
      var style = UIButton.Configuration.glass()
      style.title = button.title
      config.button = style
      config.buttonProperties.primaryAction = UIAction { _ in button.run() }
    }
    return config
  }

  // MARK: What restarts

  /// Many running agents would push Restart off the sheet; the rest fold into one "N more" row.
  private static let shownRows = 4

  private func impactSections() -> [Section] {
    switch update.impact {
    case nil, .loading:
      return [Section(rows: [.spinner(String(localized: "common.loading", defaultValue: "Loading…"))])]
    case .unknown:
      return [
        Section(
          footer: String(
            localized: "host.updates.impactUnknown",
            defaultValue: "Couldn’t check what’s running there. Agents and terminals Orca runs itself will stop."), rows: [])
      ]
    case .ready(let impact):
      var rows: [Row] = impact.chats.map { chat in
        let agent = chat.agent.map { NewWorkspaceViewController.agentNames[$0] ?? $0 }
        return .detail(
          .init(
            image: AgentMark.menuImage(for: chat.agent ?? "", size: 20),
            title: chat.title ?? agent ?? String(localized: "host.updates.chat", defaultValue: "Chat"),
            subtitle: chat.title == nil ? nil : agent))
      }
      let terminal = Lucide.squareTerminal.image(size: 18, strokeWidth: 2)
      let ssh = String(localized: "host.updates.sshTerminal", defaultValue: "SSH terminal")
      rows += impact.sshTerminals.map { .detail(.init(image: terminal, title: $0.label ?? ssh, subtitle: $0.label == nil ? nil : ssh)) }
      if impact.terminalCount > 0 {
        rows.append(
          .detail(
            .init(
              image: terminal,
              title: String.localizedStringWithFormat(
                String(localized: "host.updates.terminals", defaultValue: "%1$lld terminals"), impact.terminalCount))))
      }
      guard !rows.isEmpty else { return [] }
      if rows.count > Self.shownRows {
        let more = rows.count - (Self.shownRows - 1)
        rows = Array(rows.prefix(Self.shownRows - 1))
        rows.append(
          .detail(
            .init(title: String(format: String(localized: "host.updates.moreRestart", defaultValue: "%1$@ more"), "\(more)"))))
      }
      return [Section(header: String(localized: "host.updates.willRestart", defaultValue: "Will restart"), rows: rows)]
    }
  }

  private func makeProgressCell() -> UITableViewCell {
    let cell = UITableViewCell()
    cell.backgroundColor = Palette.bgRaised
    cell.selectionStyle = .none
    progress.progressTintColor = Palette.accentBlue
    percent.textAlignment = .center
    let stack = UIStackView(arrangedSubviews: [progress, percent])
    stack.axis = .vertical
    stack.spacing = Spacing.sm
    cell.contentView.addSubview(stack)
    stack.pin(to: cell.contentView, insets: UIEdgeInsets(top: Spacing.xl, left: Spacing.lg, bottom: Spacing.lg, right: Spacing.lg))
    return cell
  }

  // MARK: Failures

  private static func text(_ failure: OrcaUpdateFailure) -> String {
    switch failure {
    case .manualRequired:
      String(localized: "host.updates.failedManual", defaultValue: "This computer has to be updated by hand.")
    case .policyBlocked:
      String(localized: "host.updates.failedPolicy", defaultValue: "This update is not allowed by your update policy.")
    case .serverPolicyBlocked:
      String(
        localized: "host.updates.failedServerPolicy", defaultValue: "This server’s administrator policy does not allow this update.")
    case .versionMismatch:
      String(
        localized: "host.updates.failedVersionMismatch",
        defaultValue: "The downloaded update changed before installation. Check again before retrying.")
    case .runtimeChanged:
      String(
        localized: "host.updates.failedRuntimeChanged",
        defaultValue: "Orca restarted since it was checked. Check again before retrying.")
    case .gone, .statusUnavailable:
      String(localized: "host.updates.failedGone", defaultValue: "The computer no longer offers this update.")
    case .downloadInterrupted:
      String(localized: "host.updates.failedDownload", defaultValue: "The download was interrupted.")
    case .updaterTimeout:
      String(localized: "host.updates.failedTimeout", defaultValue: "The computer stopped answering about the update.")
    case .offline, .notBack:
      String(localized: "host.updates.failedOffline", defaultValue: "Lost the connection to the computer.")
    case .host(let message, let code, let reason):
      hostText(message, code: code, reason: reason)
    }
  }

  /// The desktop's own failure in the phone's language; codes it doesn't know keep the desktop's words.
  private static func hostText(_ message: String, code: String?, reason: String?) -> String {
    switch code {
    case "restartToInstallFailedMac":
      return String(
        localized: "host.updates.failure.restartToInstallFailedMac",
        defaultValue: "Could not restart to install the update. Quit and reopen Orca, then try again.")
    case "installerStartFailed":
      return String(
        localized: "host.updates.failure.installerStartFailed",
        defaultValue: "Could not start the update installer. Orca remains open.")
    case "runningInstancesCheckFailed":
      return String(
        localized: "host.updates.failure.runningInstancesCheckFailed",
        defaultValue:
          "Could not check for other running Orca instances. Orca remains open. Try again. If the check keeps failing, close the other Orca instances and background orca serve servers, then quit Orca to let the update install on exit. Reopen Orca afterwards."
      )
    case "serveRestartPrepareFailed":
      return String(
        localized: "host.updates.failure.serveRestartPrepareFailed",
        defaultValue: "Could not prepare the supervised server restart. Orca remains running.")
    case "serveNotSupervised":
      return String(
        localized: "host.updates.failure.serveNotSupervised",
        defaultValue:
          "This orca serve process was not started by an update-capable supervisor. Keep it running and update Orca through its service manager."
      )
    case "serveUpdateIncomplete":
      guard let reason else { break }
      return String(
        format: String(
          localized: "host.updates.failure.serveUpdateIncomplete", defaultValue: "The server update did not complete: %1$@"), reason)
    default:
      break
    }
    return message.isEmpty
      ? String(localized: "host.updates.failedGeneric", defaultValue: "The update stopped before it finished.") : message
  }
}
