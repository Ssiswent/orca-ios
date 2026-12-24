import OrcaCore
import UIKit

/// What can be done to a paired desktop from any list or menu that shows it (host-list-action-sheet-actions.ts).
@MainActor
enum HostActions {
  static func isLive(_ session: HostSession) -> Bool {
    switch session.connectionState {
    case .disconnected, .authFailed: false
    default: !session.isHeldByUser
    }
  }

  static func connectTitle(_ session: HostSession) -> String {
    session.lastConnectedAt != nil && isLive(session)
      ? String(localized: "hostScreen.hostListActionSheetActions.reconnect", defaultValue: "Reconnect")
      : String(localized: "hostScreen.hostListActionSheetActions.connect", defaultValue: "Connect")
  }

  static func connect(_ session: HostSession) {
    if session.isHeldByUser { session.connect() } else { session.nudge(retryRelay: true) }
  }

  /// The menu a desktop's row shows on a long press; each page opens in `controller`'s navigation.
  static func menu(for session: HostSession, from controller: UIViewController) -> UIMenu {
    var actions = [
      UIAction(title: connectTitle(session), image: Lucide.refreshCw.image(size: 18)) { _ in connect(session) }
    ]
    if isLive(session) {
      actions.append(
        UIAction(
          title: String(localized: "hostScreen.hostListActionSheetActions.disconnect", defaultValue: "Disconnect"),
          image: Lucide.powerOff.image(size: 18)
        ) { _ in session.disconnect() })
    }
    actions += [
      UIAction(
        title: String(localized: "hostScreen.hostListActionSheetActions.networkDiagnostics", defaultValue: "Network diagnostics"),
        image: Lucide.activity.image(size: 18)
      ) { [weak controller] _ in
        controller?.navigationController?.pushViewController(NetworkDiagnosticsViewController(session: session), animated: true)
      },
      UIAction(
        title: String(localized: "hostScreen.hostListActionSheetActions.editComputer", defaultValue: "Edit computer"),
        image: Lucide.edit3.image(size: 18)
      ) { [weak controller] _ in
        controller?.navigationController?.pushViewController(EditHostViewController(session: session), animated: true)
      },
    ]
    let remove = UIAction(
      title: String(localized: "common.remove", defaultValue: "Remove"), image: Lucide.trash2.image(size: 18), attributes: .destructive
    ) { [weak controller] _ in
      if let controller { confirmRemove(session, from: controller) }
    }
    // The why behind a row's "same Wi-Fi only".
    let reach =
      session.host.relay == nil
      ? String(
        localized: "home.screen.sameNetworkOnly",
        defaultValue:
          "Connects on the same Wi-Fi or Tailscale. To connect from anywhere, sign in to Orca on your computer and pair again.") : ""
    return UIMenu(title: reach, children: [UIMenu(options: .displayInline, children: actions), remove])
  }

  static func confirmRemove(_ session: HostSession, from controller: UIViewController, onRemoved: (() -> Void)? = nil) {
    let alert = UIAlertController(
      title: String(localized: "home.screen.removeComputerTitle", defaultValue: "Remove computer"),
      message: String(
        format: String(localized: "home.screen.removeComputerMessage", defaultValue: "Remove “%1$@”? You can pair it again later."),
        session.name),
      preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    alert.addAction(
      UIAlertAction(title: String(localized: "common.remove", defaultValue: "Remove"), style: .destructive) { [weak controller] _ in
        Task {
          do {
            try await AppModel.shared.remove(session.host.id)
            onRemoved?()
          } catch {
            let failed = UIAlertController(
              title: String(localized: "home.screen.removeComputerFailed", defaultValue: "Couldn’t remove computer"),
              message: String(localized: "home.screen.tryAgain", defaultValue: "Please try again."), preferredStyle: .alert)
            failed.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default))
            controller?.present(failed, animated: true)
          }
        }
      })
    controller.present(alert, animated: true)
  }
}
