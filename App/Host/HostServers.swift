import OrcaCore
import UIKit

/// The servers behind a desktop (its WSL distros, VMs, other Orcas), opened from the desktop's own page.
@MainActor
enum HostServers {
  /// Those this phone doesn't also pair with: such a one is listed as a computer of its own.
  static func shown(_ session: HostSession) -> [RelayedServer] {
    let model = AppModel.shared
    let paired = Set(model.hosts.compactMap { (model.sessions[$0.id]?.host ?? $0).knownMachine?.installationId })
    return session.servers.filter { $0.installationId.map(paired.contains) != true }
  }

  /// Nil without servers. One that is down still opens, on what it last showed.
  static func menu(_ session: HostSession, open: @escaping (HostSession) -> Void) -> UIMenu? {
    let servers = shown(session)
    guard !servers.isEmpty else { return nil }
    return UIMenu(
      title: String(localized: "orcaios.host.servers", defaultValue: "Servers"), image: Lucide.server.image(size: 18),
      children: servers.map { server in
        UIAction(title: server.label, subtitle: state(server, on: session), image: Lucide.server.image(size: 18)) { _ in
          if let session = session.session(forServer: server.id) { open(session) }
        }
      })
  }

  private static func state(_ server: RelayedServer, on session: HostSession) -> String {
    guard session.connectionState == .connected else { return HostConnectionPresentation(session).label }
    switch (server.reach, server.relay) {
    case (.stopped, _): return String(localized: "worktree.serverHostHealth.startOnComputer", defaultValue: "Start on computer")
    case (.unavailable, _): return String(localized: "worktree.serverHostHealth.openOnComputer", defaultValue: "Open on computer")
    case (_, .updateNeeded): return String(localized: "settings.bots.slackStatus.updateNeeded", defaultValue: "Update needed")
    case (_, .ready): return String(localized: "connection.connectionHealth.connected", defaultValue: "Connected")
    case (_, .unavailable):
      return server.health == .connecting || server.health == .available
        ? String(localized: "connection.connectionHealth.connecting", defaultValue: "Connecting…")
        : String(localized: "connection.connectionHealth.disconnected", defaultValue: "Disconnected")
    }
  }

  /// Why a server lists no workspaces now; nil when it can, or for a paired desktop.
  static func notice(_ session: HostSession) -> UIContentUnavailableConfiguration? {
    guard let server = session.server, let computer = session.computer, session.worktrees.isEmpty,
      computer.connectionState == .connected
    else { return nil }
    let text: String
    if server.reach == .stopped {
      text = String(
        format: String(
          localized: "worktree.desktopWslHostNotice.stopped",
          defaultValue: "Projects on %1$@ aren’t available: the distro is stopped. Open Orca on %2$@ to start it."),
        server.label, computer.name)
    } else if server.reach == .unavailable {
      text = String(
        format: String(
          localized: "worktree.desktopWslHostNotice.notConnected",
          defaultValue: "Projects on %1$@ aren’t available: %2$@ isn’t connected to it. Open Orca on %2$@ to connect it."),
        server.label, computer.name)
    } else if server.relay == .updateNeeded {
      text = String(localized: "host.edit.updateStepsServer", defaultValue: "Update Orca on the server, then restart it.")
    } else if session.rowsFailure == .tooMany {
      text = String(
        format: String(localized: "components.hostCard.serverTooLarge", defaultValue: "%1$@: too many workspaces to list"), server.label)
    } else {
      return nil
    }
    var config = UIContentUnavailableConfiguration.empty()
    config.image = Lucide.server.image(size: 34, strokeWidth: 1.6)
    config.imageProperties.tintColor = Palette.textMuted
    config.text = server.label
    config.secondaryText = text
    return config
  }
}
