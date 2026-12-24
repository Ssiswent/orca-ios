import Foundation

/// How a host's connection reads to the user (transport/connection/connection-health.ts). The words live in the app.
public enum ConnectionVerdict: Sendable, Equatable {
  public enum Dialing: Sendable, Equatable { case connecting, reconnecting, viaRelay }
  public enum Outage: Sendable, Equatable {
    /// Several rounds failed; it may still come back.
    case connectFailed(checkTailscale: Bool)
    case desktopUnreachable(checkTailscale: Bool)
    case relayConnectFailed
    case signInRequired
    case hostOffline
    /// `rePair` when no direct connection can refresh the relay credential.
    case relayRefused(rePair: Bool)
    case relayUnreachable
  }

  case connected
  case disconnected
  case dialing(Dialing)
  case outage(Outage)
  /// Relay only is chosen and there is no credential to dial with.
  case relayUnavailable
  case pairingInvalid

  static let warningAttempts = 3
  static let staleAfter: TimeInterval = 60

  public static func classify(
    state: ConnectionState, health: ConnectionHealth, endpoint: String, lastConnectedAt: Date?, now: Date = Date()
  ) -> ConnectionVerdict {
    switch state {
    case .connected: return .connected
    case .authFailed: return .pairingInvalid
    default: break
    }
    // Evidence the relay gave about the desktop outranks what the retry count suggests.
    switch health.relay {
    case .connecting: break
    case .signedOut: return .outage(.signInRequired)
    case .hostOffline: return .outage(.hostOffline)
    case .credentialRefused: return .outage(.relayRefused(rePair: HostEndpoint.isLinkLocal(endpoint)))
    case .unreachable: return .outage(.relayUnreachable)
    }
    if state == .relayUnavailable { return .relayUnavailable }
    let attempts = health.reconnectAttempts
    let stale = lastConnectedAt.map { now.timeIntervalSince($0) >= staleAfter } ?? true
    if health.pendingPath == .relay, state != .disconnected || attempts > 0 {
      return attempts >= ReconnectSchedule.attemptLimit && stale ? .outage(.relayConnectFailed) : .dialing(.viaRelay)
    }
    if state == .disconnected { return .disconnected }
    let tailscale = HostEndpoint.isTailscale(endpoint)
    if attempts >= ReconnectSchedule.attemptLimit, stale { return .outage(.desktopUnreachable(checkTailscale: tailscale)) }
    if attempts >= warningAttempts { return .outage(.connectFailed(checkTailscale: tailscale)) }
    if case .reconnecting = state { return .dialing(.reconnecting) }
    return .dialing(attempts > 0 ? .reconnecting : .connecting)
  }
}

/// Hides a drop that heals quickly, so a header does not flash (connection-status/calm-status-reveal.ts).
struct CalmConnection: Sendable {
  typealias Instant = ContinuousClock.Instant
  static let revealDelay: Duration = .seconds(5)
  static let minimumVisible: Duration = .seconds(2)
  static let healthyHold: Duration = .seconds(1)

  private var downSince: Instant?
  private var shownAt: Instant?
  private var healthySince: Instant?

  /// Whether the outage shows now, and how long until that can change by itself.
  /// `healing` is a drop after a connection that a redial may still mend.
  mutating func step(connected: Bool, healing: Bool, now: Instant) -> (visible: Bool, recheckIn: Duration?) {
    guard connected else {
      healthySince = nil
      let since = downSince ?? now
      downSince = since
      if shownAt == nil, !healing || now - since >= Self.revealDelay { shownAt = now }
      return (shownAt != nil, shownAt == nil ? since + Self.revealDelay - now : nil)
    }
    guard downSince != nil else { return (false, nil) }
    let healthy = healthySince ?? now
    healthySince = healthy
    let hideAt = max(healthy + Self.healthyHold, shownAt.map { $0 + Self.minimumVisible } ?? now)
    if now >= hideAt {
      self = CalmConnection()
      return (false, nil)
    }
    return (shownAt != nil, hideAt - now)
  }

  /// Time spent in the background is not an outage the user sat through.
  mutating func resumed() {
    if shownAt == nil { downSince = nil }
  }
}
