import Foundation

/// Where to look for a desktop whose saved address may have moved (host-catalog/host-direct-endpoint-refresh.ts).
enum DirectEndpointCandidates {
  /// Addresses worth dialing, best first. Only the desktop can say an address is no longer its own, so nothing is
  /// offered for one the user typed. `crossPaths`, for a phone on the relay, also tries the desktop's other kind of address.
  static func list(saved: String, origin: PairedHost.EndpointOrigin?, endpoints: [String], crossPaths: Bool) -> [String] {
    let listed = endpoints.contains(saved)
    guard origin == .host, !endpoints.isEmpty, !listed || crossPaths else { return [] }
    var unique: [String] = []
    for endpoint in endpoints where !unique.contains(endpoint) { unique.append(endpoint) }
    let tailscale = HostEndpoint.isTailscale(saved)
    let sameKind = listed ? [saved] : nearestFirst(saved, unique.filter { HostEndpoint.isTailscale($0) == tailscale })
    guard crossPaths else { return sameKind }
    let otherKind = unique.filter { HostEndpoint.isTailscale($0) != tailscale }
    // The phone's Tailscale may be off too, so a moved tailnet address waits behind the LAN.
    return listed || !tailscale ? sameKind + otherKind : otherKind + sameKind
  }

  /// A DHCP move stays in its subnet, so the address nearest the old one is the likeliest.
  private static func nearestFirst(_ saved: String, _ candidates: [String]) -> [String] {
    let old = HostEndpoint.addressSegments(saved)
    func shared(_ endpoint: String) -> Int {
      zip(old, HostEndpoint.addressSegments(endpoint)).prefix { $0 == $1 }.count
    }
    return candidates.enumerated()
      .sorted { (shared($0.element), -$0.offset) > (shared($1.element), -$1.offset) }
      .map(\.element)
  }
}

/// When a phone on the relay may go back to a direct address that answers again (mobile-endpoint-hysteresis.ts):
/// often enough to be useful, never on one lucky sample.
struct DirectReturnPolicy {
  typealias Instant = ContinuousClock.Instant

  private var successes = 0
  private var firstSuccess: Instant?
  private var lastSuccess: Instant?
  private var pausedUntil: Instant?
  private var fellBackAt: Instant?
  private var arrived = false
  private var arrivalUpgradeAt: Instant?

  /// True once the direct path has earned the switch.
  mutating func recordFaster(at now: Instant) -> Bool {
    if let last = lastSuccess, now - last > .seconds(15) { resetStreak() }
    let first = firstSuccess ?? now
    firstSuccess = first
    lastSuccess = now
    successes += 1
    if arrived {
      let rested = arrivalUpgradeAt.map { now - $0 >= .seconds(60) } ?? true
      guard successes >= 2, now - first >= .seconds(3), rested else { return false }
      arrived = false
      arrivalUpgradeAt = now
      return true
    }
    let settled = fellBackAt.map { now - $0 >= .seconds(60) } ?? true
    return successes >= 3 && now - first >= .seconds(10) && settled
  }

  /// No answer, or one no better than the relay's.
  mutating func recordNoGain(at now: Instant) {
    arrived = false
    resetStreak()
    pausedUntil = now + .seconds(60)
  }

  /// A live direct connection was lost to the relay: stay there a while.
  mutating func recordFallback(at now: Instant) {
    fellBackAt = now
    resetStreak()
  }

  /// Joining another network is fresh evidence, so fewer samples are enough.
  mutating func recordArrival() {
    arrived = true
    pausedUntil = nil
    resetStreak()
  }

  mutating func resetStreak() {
    successes = 0
    firstSuccess = nil
    lastSuccess = nil
  }

  func nextDelay(at now: Instant) -> Duration {
    let base: Duration = arrived ? .seconds(3) : successes > 0 ? .seconds(5) : .seconds(15)
    return max(base, pausedUntil.map { $0 - now } ?? .zero)
  }

  /// Round trips jitter by tens of milliseconds on a phone, so only a clear gap counts.
  static func isFaster(direct: Duration?, relay: Duration?) -> Bool {
    guard let direct else { return false }
    guard let relay else { return true }
    return relay - direct >= max(.milliseconds(15), relay / 4)
  }
}

/// Keeps one host on its best path while it is connected: follows the desktop's own addresses when they move,
/// and leaves the relay when a direct address answers again. Mirrors `host-direct-endpoint-follower.ts` and
/// `mobile-direct-return-probe.ts` in stablyai/orca.
@MainActor
final class HostPathKeeper {
  private let connection: OrcaConnection
  private let dialer: any WebSocketDialer
  private let host: () -> PairedHost
  private let save: (@escaping @Sendable (inout PairedHost) -> Void) async -> Void
  private let clock = ContinuousClock()

  private var foreground = true
  private var onRelay = false
  private var connected = false
  private var unsupported = false
  private var nextCandidate = 0
  private var missedAt: ContinuousClock.Instant?
  private var follow: Task<Void, Never>?
  private var returning: Task<Void, Never>?
  private var policy = DirectReturnPolicy()

  private static let dialsPerRead = 3
  private static let missRetry: Duration = .seconds(60)

  init(
    connection: OrcaConnection, dialer: any WebSocketDialer, host: @escaping () -> PairedHost,
    save: @escaping (@escaping @Sendable (inout PairedHost) -> Void) async -> Void
  ) {
    self.connection = connection
    self.dialer = dialer
    self.host = host
    self.save = save
  }

  func connected(over path: ConnectionPath?) {
    if path == .relay, !onRelay, connected { policy.recordFallback(at: clock.now) }
    connected = true
    onRelay = path == .relay
    unsupported = false
    nextCandidate = 0
    refresh()
    watchForReturn()
  }

  func disconnected() {
    returning?.cancel()
    follow?.cancel()
  }

  func networkMoved() {
    follow?.cancel()
    follow = nil
    nextCandidate = 0
    missedAt = nil
    policy.recordArrival()
    if onRelay {
      refresh()
      watchForReturn()
    }
  }

  func setForeground(_ foreground: Bool) {
    self.foreground = foreground
    policy.resetStreak()
    if foreground {
      refresh()
      watchForReturn()
    } else {
      disconnected()
    }
  }

  func stop() {
    foreground = false
    disconnected()
  }

  // MARK: Following the desktop's address

  private func refresh() {
    guard foreground, !unsupported, follow == nil, host().connectionMode != .relayOnly, host().endpointOrigin != .manual else { return }
    follow = Task { [weak self] in
      await self?.readEndpoints()
      if !Task.isCancelled { self?.follow = nil }
    }
  }

  private func readEndpoints() async {
    let reply: JSONValue
    do {
      reply = try await connection.request("pairing.getDirectEndpoints", [:], timeout: .seconds(15))
    } catch let error as RPCError where error.isMethodUnavailable {
      unsupported = true
      return
    } catch {
      return
    }
    guard !Task.isCancelled else { return }
    let endpoints = (reply["endpoints"]?.arrayValue ?? []).compactMap(\.stringValue)
    if host().endpointOrigin == nil, endpoints.contains(host().endpoint) {
      await save { $0.endpointOrigin = .host }
    }
    if let missedAt, clock.now - missedAt < Self.missRetry { return }
    let crossing = onRelay
    let saved = host().endpoint
    let candidates = DirectEndpointCandidates.list(
      saved: saved, origin: host().endpointOrigin, endpoints: endpoints, crossPaths: crossing)
    guard !candidates.isEmpty else { return }
    for _ in 0..<min(Self.dialsPerRead, candidates.count) {
      guard !Task.isCancelled, foreground, !crossing || onRelay else { return }
      let candidate = candidates[nextCandidate % candidates.count]
      guard await roundTrip(to: candidate) != nil else {
        nextCandidate += 1
        continue
      }
      nextCandidate = 0
      if candidate == saved {
        // It answers after all: nothing to move.
        missedAt = clock.now
      } else if !Task.isCancelled, !crossing || onRelay {
        await save { row in
          guard row.endpoint == saved, row.endpointOrigin == .host else { return }
          row.endpoint = candidate
        }
        policy.recordArrival()
        watchForReturn()
      }
      return
    }
    missedAt = clock.now
  }

  // MARK: Leaving the relay

  private func watchForReturn() {
    returning?.cancel()
    guard foreground, onRelay, host().connectionMode == .automatic else { return }
    returning = Task { [weak self] in
      while !Task.isCancelled {
        guard let self, (try? await Task.sleep(for: policy.nextDelay(at: clock.now))) != nil else { return }
        let endpoint = host().endpoint
        guard onRelay, Self.isWorthDialing(endpoint) else { continue }
        async let relayTrip = connection.sampleRoundTrip()
        let direct = await roundTrip(to: endpoint)
        let relay = await relayTrip
        guard !Task.isCancelled, onRelay else { return }
        guard DirectReturnPolicy.isFaster(direct: direct, relay: relay) else {
          policy.recordNoGain(at: clock.now)
          continue
        }
        if policy.recordFaster(at: clock.now) { await connection.returnToDirect() }
      }
    }
  }

  private static func isWorthDialing(_ endpoint: String) -> Bool {
    if HostEndpoint.isLinkLocal(endpoint) || HostEndpoint.isLoopback(endpoint) { return false }
    return !HostEndpoint.isPrivate(endpoint) || NetworkFingerprint.current().local != nil
  }

  /// Signs in at a direct address over a socket of its own, and times one round trip there.
  private func roundTrip(to endpoint: String) async -> Duration? {
    var configuration = host().connectionConfiguration
    configuration.endpoint = endpoint
    configuration.connectionMode = .automatic
    configuration.relay = nil
    configuration.relayCredential = nil
    configuration.authRejectionLimit = 1
    let limit: Duration = HostEndpoint.isTailscale(endpoint) ? .seconds(12) : .seconds(4)
    configuration.connectTimeout = limit
    let probe = OrcaConnection(configuration: configuration, dialer: dialer)
    await probe.start()
    defer { Task { await probe.close() } }
    guard (try? await probe.request("status.get", ["probe": true], timeout: limit)) != nil else { return nil }
    return await probe.sampleRoundTrip()
  }
}
