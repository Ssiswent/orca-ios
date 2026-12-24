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

  /// The servers whose agents Home lists with a computer's, each once, those a live pairing already lists left out
  /// (mobile/src/home/home-wsl-host-agents.ts).
  static func reached() -> [(computer: HostSession, server: HostSession)] {
    let model = AppModel.shared
    let live = model.sessions.values.filter { $0.connectionState == .connected }
    let paired = Set(live.compactMap(\.host.knownMachine?.installationId))
    let lists = model.orderedHosts.compactMap { model.session(for: $0.id) }.filter { $0.connectionState == .connected }.map { computer in
      (computer: computer, servers: computer.servers.filter { $0.relay == .ready && $0.installationId.map(paired.contains) != true })
    }
    return RelayedServer.once(lists).compactMap { computer, server in
      guard let session = computer.session(forServer: server.id) else { return nil }
      Task { session.start() }
      return (computer, session)
    }
  }

  /// Why projects of the computer's own WSL distros aren't on its list, a sentence each; nil when none is missing.
  static func missing(on session: HostSession) -> String? {
    guard session.connectionState == .connected else { return nil }
    let lines = session.servers.compactMap { server -> String? in
      guard session.session(forServer: server.id)?.worktrees.isEmpty != false else { return nil }
      let name = server.wslDistro.map {
        String(format: String(localized: "worktree.desktopWslHostNotice.distroHost", defaultValue: "WSL distro %1$@"), $0)
      }
      return absence(server, named: name ?? server.label, on: session.name)
    }
    return lines.isEmpty ? nil : lines.joined(separator: "\n")
  }

  private static func absence(_ server: RelayedServer, named name: String, on computer: String) -> String? {
    switch server.reach {
    case .stopped:
      return String(
        format: String(
          localized: "worktree.desktopWslHostNotice.stopped",
          defaultValue: "Projects on %1$@ aren’t available: the distro is stopped. Open Orca on %2$@ to start it."),
        name, computer)
    case .unavailable:
      return String(
        format: String(
          localized: "worktree.desktopWslHostNotice.notConnected",
          defaultValue: "Projects on %1$@ aren’t available: %2$@ isn’t connected to it. Open Orca on %2$@ to connect it."),
        name, computer)
    case nil:
      guard server.wslDistro != nil, server.relay == .updateNeeded else { return nil }
      return String(
        format: String(
          localized: "worktree.desktopWslHostNotice.updateNeeded",
          defaultValue: "Projects on %1$@ aren’t available: its Orca server needs an update. Open Orca on %2$@ to update it."),
        name, computer)
    }
  }

  static func tooLarge(_ session: HostSession) -> String {
    String(format: String(localized: "components.hostCard.serverTooLarge", defaultValue: "%1$@: too many workspaces to list"), session.name)
  }

  /// One that is down still opens, on what it last showed.
  static func row(_ server: RelayedServer, on session: HostSession) -> TileRowConfiguration {
    let ready = session.connectionState == .connected && server.relay == .ready
    return TileRowConfiguration(
      icon: .server, title: server.label, subtitle: [(state(server, on: session), Palette.textSecondary)],
      dot: ready ? Palette.statusGreen : Palette.textMuted)
  }

  /// What the person has to do before a server's workspaces open, on their rows; nil while it can be reached.
  static func problem(_ server: RelayedServer) -> String? {
    switch (server.reach, server.relay) {
    case (.stopped, _): String(localized: "worktree.serverHostHealth.startOnComputer", defaultValue: "Start on computer")
    case (.unavailable, _): String(localized: "worktree.serverHostHealth.openOnComputer", defaultValue: "Open on computer")
    case (_, .updateNeeded): String(localized: "settings.bots.slackStatus.updateNeeded", defaultValue: "Update needed")
    case (_, .ready): nil
    case (_, .unavailable):
      server.health == .connecting || server.health == .available
        ? nil : String(localized: "connection.connectionHealth.disconnected", defaultValue: "Disconnected")
    }
  }

  /// The desktop itself among the hosts it lists, by its platform.
  static func desktopLabel(_ session: HostSession) -> String {
    switch session.status?.hostPlatform {
    case "darwin": String(localized: "hostScreen.workspaceOptionsSheet.localMac", defaultValue: "Local Mac")
    case "win32": String(localized: "hostScreen.workspaceOptionsSheet.localWindows", defaultValue: "Local Windows")
    case "linux": String(localized: "hostScreen.workspaceOptionsSheet.localLinux", defaultValue: "Local Linux")
    default: String(localized: "hostScreen.workspaceOptionsSheet.thisComputer", defaultValue: "This computer")
    }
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

  /// Pairs this phone with the server itself, so it stays reachable while the desktop sleeps
  /// (workspace-actions/server-own-pairing.ts). Nil for a desktop, and for a server that can't.
  static func keepReachable(_ session: HostSession, presenter: @escaping () -> UIViewController?) -> UIAction? {
    guard let server = session.server, let computer = session.computer, session.connectionState == .connected,
      session.status?.supports(HostCapability.ownPairingForPhone) == true
    else { return nil }
    let (name, desktop) = (server.label, computer.name)
    return UIAction(
      title: String(format: String(localized: "hostScreen.serverOwnPairing.keepReachable", defaultValue: "Keep %1$@ reachable"), name),
      subtitle: String(
        format: String(localized: "hostScreen.serverOwnPairing.evenWhenAsleep", defaultValue: "Even when %1$@ sleeps"), desktop),
      image: Lucide.smartphone.image(size: 18)
    ) { _ in
      Task {
        let refusal: String
        do {
          switch try await session.api.ownPairing() {
          case .link(let link):
            let page = PairConfirmViewController(link: link, serverName: name)
            presenter()?.topPresenter.present(UINavigationController(rootViewController: page), animated: true)
            return
          case .refused(let guidance): refusal = guidance
          }
        } catch let error as RPCError where error.code == "forbidden" || error.message.hasPrefix("forbidden") {
          // An older desktop passes on only the calls it knows.
          refusal = String(
            format: String(
              localized: "hostScreen.serverOwnPairing.updateDesktop", defaultValue: "Update Orca on %1$@ to keep %2$@ reachable."),
            desktop, name)
        } catch {
          refusal = String(
            format: String(
              localized: "hostScreen.serverOwnPairing.failed", defaultValue: "Could not reach %1$@. Try again while %2$@ is awake."),
            name, desktop)
        }
        Toast.shared.show(refusal, kind: .error)
      }
    }
  }

  /// Why a server lists no workspaces now; nil when it can, or for a paired desktop.
  static func notice(_ session: HostSession) -> UIContentUnavailableConfiguration? {
    guard let server = session.server, let computer = session.computer, session.worktrees.isEmpty,
      computer.connectionState == .connected
    else { return nil }
    let text: String
    if let absence = absence(server, named: server.label, on: computer.name) {
      text = absence
    } else if server.relay == .updateNeeded {
      text = String(localized: "host.edit.updateStepsServer", defaultValue: "Update Orca on the server, then restart it.")
    } else if session.rowsFailure == .tooMany {
      text = tooLarge(session)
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
