import OrcaCore
import UIKit

/// How a desktop's connection reads on Home and in headers (transport/connection/connection-health.ts and
/// components/feedback/StatusDot.tsx): a label, its colour, and the dot's colour.
struct HostConnectionPresentation {
  let label: String
  /// What to do about it, for a place with room for a second line.
  var detail: String?
  let dot: UIColor
  /// The words take the dot's colour only for problems, so a healthy desktop's line stays muted.
  let labelColor: UIColor
  let connected: Bool

  @MainActor
  init(_ session: HostSession?) {
    self.init(session?.verdict ?? .disconnected, hostName: session?.name ?? "")
  }

  init(_ verdict: ConnectionVerdict, hostName host: String) {
    connected = verdict == .connected
    switch verdict {
    case .connected:
      label = String(localized: "connection.connectionHealth.connected", defaultValue: "Connected")
      dot = Palette.statusGreen
      labelColor = Palette.textMuted
    case .disconnected:
      label = String(localized: "connection.connectionHealth.disconnected", defaultValue: "Disconnected")
      dot = Palette.textMuted
      labelColor = Palette.textMuted
    case .dialing(let dialing):
      label =
        switch dialing {
        case .connecting: String(localized: "connection.connectionHealth.connecting", defaultValue: "Connecting…")
        case .reconnecting: String(localized: "connection.connectionHealth.reconnecting", defaultValue: "Reconnecting…")
        case .viaRelay: String(localized: "connection.connectionHealth.connectingViaRelay", defaultValue: "Connecting via Relay…")
        }
      dot = Palette.statusAmber
      labelColor = dialing == .connecting ? Palette.textMuted : Palette.statusAmber
    case .relayUnavailable:
      label = String(localized: "host.edit.relayUnavailable", defaultValue: "Relay unavailable")
      dot = Palette.statusRed
      labelColor = Palette.statusRed
    case .pairingInvalid:
      label = String(localized: "components.hostCard.pairingInvalid", defaultValue: "Pairing invalid")
      detail = String(localized: "connection.connectionHealth.rePairDetail", defaultValue: "Re-pair with your desktop")
      dot = Palette.statusRed
      labelColor = Palette.statusRed
    case .outage(let outage):
      var color = Palette.statusRed
      switch outage {
      case .connectFailed(let tailscale):
        label = Self.hinted(String(localized: "connection.connectionHealth.connectFailed", defaultValue: "Can't connect"), tailscale)
        color = Palette.statusAmber
      case .desktopUnreachable(let tailscale):
        label = Self.hinted(
          String(localized: "connection.connectionHealth.desktopUnreachable", defaultValue: "Can't reach desktop"), tailscale)
      case .relayConnectFailed:
        label = String(localized: "connection.connectionHealth.relayConnectFailed", defaultValue: "Can't connect via Relay")
      case .signInRequired:
        label = String(
          format: String(localized: "connection.connectionHealth.signInRequired", defaultValue: "Sign-in required on %1$@"), host)
        detail = String(
          localized: "connection.connectionHealth.signInDetail", defaultValue: "Sign in to Orca on your desktop to reconnect")
      case .hostOffline:
        label = String(format: String(localized: "connection.connectionHealth.hostOffline", defaultValue: "%1$@ is offline"), host)
        detail = String(
          localized: "connection.connectionHealth.hostOfflineDetail",
          defaultValue: "Check it's awake, Orca is running, and you're signed in")
      case .relayRefused(let rePair):
        label = String(
          format: String(localized: "connection.connectionHealth.relayAccessRefused", defaultValue: "Relay refused access for %1$@"),
          host)
        detail =
          rePair
          ? String(localized: "connection.connectionHealth.rePairDetail", defaultValue: "Re-pair with your desktop")
          : String(
            format: String(
              localized: "connection.connectionHealth.relayAccessRefreshDetail",
              defaultValue: "Connect once on %1$@’s network to refresh Relay access, or re-pair"), host)
      case .relayUnreachable:
        label = String(localized: "connection.connectionHealth.relayUnreachable", defaultValue: "Can't reach Relay")
        detail = String(localized: "connection.connectionHealth.checkConnection", defaultValue: "Check your connection")
        color = Palette.statusAmber
      }
      dot = color
      labelColor = color
    }
  }

  private static func hinted(_ label: String, _ tailscale: Bool) -> String {
    guard tailscale else { return label }
    return String(
      format: String(localized: "connection.connectionHealth.labelWithHint", defaultValue: "%1$@ — %2$@"), label,
      String(localized: "connection.connectionHealth.tailscaleHint", defaultValue: "check Tailscale"))
  }
}

extension HostSession {
  /// "Mac mini · macOS", from the desktop or, while it is offline, from what it last said.
  var machineLine: String? { status?.machineLine ?? host.knownMachine?.machineLine }
  var machineKind: String? { status?.hostKind ?? host.knownMachine?.kind }

  /// The path in use (connection/mobile-connection-path-label.ts).
  var pathLabel: String? {
    guard connectionState == .connected, let path else { return nil }
    if path == .relay { return "Orca Relay" }
    return HostEndpoint.isTailscale(host.endpoint)
      ? String(localized: "connection.connectionPathLabel.directTailscale", defaultValue: "Direct · Tailscale")
      : String(localized: "connection.connectionPathLabel.directLan", defaultValue: "Direct · LAN")
  }
}

extension KnownMachine {
  var machineLine: String? { HostStatus.machineLine(platform: platform, kind: kind, model: model) }
}

/// The official worktree count line: "3 worktrees · 1 active".
@MainActor
enum HostWorktreeSummary {
  static func text(for session: HostSession) -> String? {
    guard !session.isLoading else { return nil }
    // The projects in its own WSL distros are the computer's; those of a paired server are that one's.
    let distros = behind(session).filter { $0.server?.wslDistro != nil && $0.hasLiveWorktrees }
    let visible = ([session] + distros).flatMap { session in
      // A bot's home is listed with the bots, not counted as a worktree.
      let botHomes = Set(session.bots.bots.map(\.homeWorktreeId))
      return session.worktrees.filter { !$0.isArchived && !botHomes.contains($0.id) }
    }
    // Active: something is running in it, a terminal or an agent.
    let active = visible.filter { $0.liveTerminalCount > 0 || !$0.agents.isEmpty }.count
    let count = String.localizedStringWithFormat(
      String(localized: "orcaios.home.worktreeCount", defaultValue: "%lld worktrees"), visible.count)
    guard active > 0 else { return count }
    return count + " · " + String.localizedStringWithFormat(String(localized: "orcaios.home.activeCount", defaultValue: "%lld active"), active)
  }

  /// Agents on this desktop and the servers behind it waiting on the user.
  static func needsYou(in session: HostSession) -> Int {
    AgentList.needingYou(hosts: AgentHome.shared.hosts(only: session.host.id), now: AgentHome.now)
  }

  /// The servers behind it whose agents aren't listed for being too many, a line each.
  static func tooLarge(behind session: HostSession) -> [String] {
    behind(session).filter { $0.rowsFailure == .tooMany }.map(HostServers.tooLarge)
  }

  private static func behind(_ session: HostSession) -> [HostSession] {
    HostServers.reached().filter { $0.computer === session }.map(\.server)
  }
}

extension HostStatus {
  /// The machine line under a desktop's name: "Mac mini · macOS".
  var machineLine: String? { Self.machineLine(platform: hostPlatform, kind: hostKind, model: hostModel) }

  static func machineLine(platform hostPlatform: String?, kind hostKind: String?, model hostModel: String?) -> String? {
    let platform: String? =
      switch hostPlatform {
      case "darwin": "macOS"
      case "win32": "Windows"
      case "linux": "Linux"
      default: hostPlatform
      }
    // shared/execution-host/host-machine-line.ts: the model, else the kind's label, then the OS.
    let kindLabel: String? =
      switch hostKind {
      case "laptop": "Laptop"
      case "desktop": "Desktop"
      case "server": "Server"
      default: nil
      }
    let machine = hostModel.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? kindLabel
    let parts = [machine, platform].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
}
