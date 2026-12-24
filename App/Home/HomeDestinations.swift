import OrcaCore
import UIKit

/// Home's destinations that open a computer's page rather than hold a tab of their own (tabs/HomeMoreSheet.tsx).
@MainActor
struct HomeDestinations {
  let screen: UIViewController

  /// One connected computer opens straight away; more ask which at `source`.
  func openTasks(from source: UIView) {
    let connected = HomeStart.connected
    guard !connected.isEmpty else {
      return tell(String(localized: "home.more.tasksNeedsComputer", defaultValue: "Connect a computer to see its tasks"))
    }
    choose(String(localized: "home.listFooter.openTasksOn", defaultValue: "Open Tasks on"), connected, from: source) { session in
      let tasks = TasksViewController(session: session)
      tasks.onOpenWorkspace = { [weak screen] session, worktreeId in
        screen?.navigationController?.pushViewController(SessionViewController(session: session, worktreeId: worktreeId), animated: true)
      }
      screen.navigationController?.pushViewController(tasks, animated: true)
    }
  }

  /// Asks the computers again, since one may have turned sharing off.
  func openArtifacts(from source: UIView) {
    Task {
      await ArtifactHosts.shared.check(force: true)
      let sessions = ArtifactHosts.shared.sessions
      guard !sessions.isEmpty else {
        return tell(String(localized: "home.more.artifactsNeedsComputer", defaultValue: "Connect a computer with Artifacts to see them"))
      }
      choose(String(localized: "home.more.artifactsOn", defaultValue: "Open Artifacts on"), sessions, from: source) { session in
        screen.topPresenter.present(ArtifactsViewController.modal(session: session), animated: true)
      }
    }
  }

  private func choose(_ title: String, _ sessions: [HostSession], from source: UIView, _ open: @escaping (HostSession) -> Void) {
    if sessions.count == 1 { return open(sessions[0]) }
    let picker = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
    let names = sessions.map(\.name)
    for session in sessions {
      // Two computers with one name are told apart by their address.
      let title = names.count { $0 == session.name } > 1 ? "\(session.name) · \(HostEndpoint.display(session.host.endpoint))" : session.name
      picker.addAction(UIAlertAction(title: title, style: .default) { _ in open(session) })
    }
    picker.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    picker.popoverPresentationController?.sourceView = source
    screen.topPresenter.present(picker, animated: true)
  }

  private func tell(_ words: String) {
    let alert = UIAlertController(title: words, message: nil, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default))
    screen.topPresenter.present(alert, animated: true)
  }
}
