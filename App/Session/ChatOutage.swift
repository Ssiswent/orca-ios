import Foundation
import OrcaCore

/// The line over the composer while the chat's computer is out of reach (mobile-native-chat-host-outage.ts):
/// what is down, and how old the chat on screen is.
@MainActor
struct ChatOutage: Equatable {
  var text: String
  var canReconnect: Bool

  /// `savedAt`: when the chat on screen was kept, while the computer hasn't confirmed it.
  init?(_ session: HostSession, savedAt: Date?) {
    var session = session
    if let server = session.server, let computer = session.computer {
      if computer.connectionState == .connected {
        guard let text = Self.outage(of: server, state: session.connectionState) else { return nil }
        self.text = text
        // The phone can't start or redial a server; its desktop does.
        canReconnect = false
        return
      }
      session = computer
    }
    let host = session.name
    switch session.verdict {
    case .connected: return nil
    case .dialing:
      // Before the first connection the header says it is connecting.
      guard session.lastConnectedAt != nil else { return nil }
      text = String(format: String(localized: "chat.hostOutage.reconnecting", defaultValue: "%1$@ is reconnecting…"), host)
      canReconnect = false
    case .pairingInvalid, .relayUnavailable, .outage(.signInRequired), .outage(.relayRefused), .outage(.relayUnreachable),
      .outage(.relayConnectFailed):
      // Something other than the computer being off is in the way: say that.
      text = HostConnectionPresentation(session.verdict, hostName: host).label
      canReconnect = session.verdict != .pairingInvalid
    case .disconnected, .outage:
      text =
        savedAt.map {
          String(
            format: String(localized: "chat.hostOutage.offlineAsOf", defaultValue: "%1$@ is offline · as of %2$@"), host, Self.time($0))
        } ?? String(format: String(localized: "connection.connectionHealth.hostOffline", defaultValue: "%1$@ is offline"), host)
      canReconnect = true
    }
  }

  private static func outage(of server: RelayedServer, state: ConnectionState) -> String? {
    guard state != .connected else { return nil }
    let name = server.label.isEmpty ? String(localized: "chat.hostOutage.server", defaultValue: "The server") : server.label
    let format =
      switch server.reach {
      case .stopped: String(localized: "chat.hostOutage.stopped", defaultValue: "%1$@ is stopped. Start it on your computer.")
      case .unavailable:
        String(
          localized: "chat.hostOutage.unavailable",
          defaultValue: "%1$@ isn't available from your phone. Open one of its projects on your computer.")
      case nil where state == .disconnected: String(localized: "connection.connectionHealth.hostOffline", defaultValue: "%1$@ is offline")
      case nil: String(localized: "chat.hostOutage.reconnecting", defaultValue: "%1$@ is reconnecting…")
      }
    return String(format: format, name)
  }

  /// The time today, "yesterday, 9:41", a weekday within the week, else the date (offline-as-of-time.ts).
  static func time(_ date: Date, now: Date = Date()) -> String {
    let calendar = Calendar.current
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
    let clock = date.formatted(.dateTime.hour().minute())
    if days <= 0 { return clock }
    if days == 1 {
      return String(format: String(localized: "components.offlineAsOfTime.yesterday", defaultValue: "yesterday, %1$@"), clock)
    }
    return days < 7 ? date.formatted(.dateTime.weekday(.wide)) : date.formatted(.dateTime.month(.abbreviated).day())
  }
}
