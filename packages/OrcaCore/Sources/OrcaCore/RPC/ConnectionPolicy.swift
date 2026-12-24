import Foundation

/// Why a host's connection is being looked at again (rpc/direct-rpc-client.ts notifyForeground).
public enum RevivalReason: Sendable, Equatable {
  /// A screen came back into view without the app having left.
  case focus
  /// The app returned from the background, where sockets die without a close event.
  case appResume
  /// The phone joined another network, or its address changed.
  case networkChange
}

/// How often an idle socket is checked, and when silence means it is gone.
public struct LivenessTiming: Sendable, Equatable {
  public var idle: Duration
  public var probeTimeout: Duration
  public var missedLimit: Int

  public init(idle: Duration, probeTimeout: Duration, missedLimit: Int) {
    self.idle = idle
    self.probeTimeout = probeTimeout
    self.missedLimit = missedLimit
  }

  /// rpc-session-liveness-watchdog.ts and mobile-relay-liveness-watchdog.ts.
  public static let direct = LivenessTiming(idle: .seconds(20), probeTimeout: .seconds(8), missedLimit: 3)
  public static let relay = LivenessTiming(idle: .seconds(15), probeTimeout: .seconds(4), missedLimit: 2)

  /// A timer that fired this late was asleep with the app, so the wait behind it proves nothing.
  static func wasSuspended(waited: Duration, for timeout: Duration) -> Bool {
    waited > max(timeout * 3 / 2, timeout + .seconds(2))
  }
}

/// How long a dial may take: to open the socket, then for each handshake reply after that.
struct DialBudget: Equatable {
  var open: Duration
  var reply: Duration
}

/// The waits between rounds of dialing (rpc/rpc-client-reconnect-schedule.ts), scaled from one base delay.
struct ReconnectSchedule: Sendable {
  static let attemptLimit = 12
  private static let steps: [Int] = [1, 2, 4, 8, 16, 30, 60, 120]
  private static let trickle = 180
  private static let dormantTailnet = 600

  var base: Duration = .milliseconds(500)

  func delay(attempt: Int, dormantTailnet: Bool = false) -> Duration {
    if attempt >= Self.attemptLimit {
      return base * (dormantTailnet ? Self.dormantTailnet : Self.trickle)
    }
    return base * Self.steps[min(max(attempt, 1), Self.steps.count) - 1]
  }
}

/// When the relay may be dialed again. Direct dials keep their own schedule meanwhile, so a desktop
/// that is off does not cost a relay dial every round. Mirrors mobile-relay-retry-delays.ts.
struct RelayPacing: Sendable {
  typealias Instant = ContinuousClock.Instant

  /// Everything scales from the reconnect base (500 ms), as the official constants do.
  var base: Duration = .milliseconds(500)
  private(set) var notBefore: Instant?
  private var offlineStreak = 0
  private var quickRedialSpent = false
  private var refusals = 0

  func isHeld(at now: Instant) -> Bool {
    notBefore.map { now < $0 } ?? false
  }

  /// The desktop is not attached to its cell: 10, 20, 40, then 60 s, each wait in the upper half.
  /// An attach timeout is the desktop re-seating after a relay restart, worth one quick redial.
  mutating func hostOffline(attachTimeout: Bool, at now: Instant, jitter: Double = .random(in: 0..<1)) {
    if attachTimeout, !quickRedialSpent {
      quickRedialSpent = true
      notBefore = now + base * (2 + 2 * jitter)
      return
    }
    offlineStreak += 1
    let ceiling = min(120, 20 * (1 << min(offlineStreak - 1, 8)))
    notBefore = now + base * (Double(ceiling) / 2 * (1 + jitter))
  }

  /// The director asked for a pause; it can only lengthen the wait.
  mutating func pause(_ duration: Duration, at now: Instant) {
    notBefore = max(notBefore ?? now, now + duration)
  }

  /// Every credential was refused: check again after a minute, then ever less often, up to 15 minutes.
  mutating func refusedDelay(jitter: Double = .random(in: 0..<1)) -> Duration {
    let units = min(1800, 120 * (1 << min(refusals, 8)))
    refusals += 1
    return base * (Double(units) * (0.75 + 0.5 * jitter))
  }

  /// The phone moved, came back, or the user asked: whatever was waited for may have changed.
  mutating func lift() {
    notBefore = nil
    offlineStreak = 0
    quickRedialSpent = false
  }

  mutating func connected() {
    lift()
    refusals = 0
  }
}

/// What the relay says about reaching a host (relay/relay-host-reachability.ts).
public enum RelayReachability: Sendable, Equatable {
  /// No verdict: nothing has failed, or only in ways that name no cause.
  case connecting
  /// The cell named the desktop's own sign-out as the reason.
  case signedOut
  /// The cell answered; the desktop is not attached to it.
  case hostOffline
  /// The relay refused this phone's credential.
  case credentialRefused
  /// The phone never reached the cell.
  case unreachable
}

/// One failure is a blip; the same verdict twice in a row is a state, kept until a connection succeeds.
struct RelayReachabilityLatch: Sendable {
  private(set) var reported = RelayReachability.connecting
  private var candidate = RelayReachability.connecting
  private var streak = 0

  /// `explicit` is a refusal the relay spelled out, which needs no second opinion.
  mutating func record(_ verdict: RelayReachability, explicit: Bool = false) {
    // A later unlabelled close only lost its reason.
    if reported == .signedOut { return }
    guard verdict != .connecting else {
      streak = 0
      return
    }
    streak = verdict == candidate ? streak + 1 : 1
    candidate = verdict
    if explicit || streak >= 2 { reported = verdict }
  }

  mutating func clear() {
    self = RelayReachabilityLatch()
  }
}

/// What the screens need to explain a connection beyond its state.
public struct ConnectionHealth: Sendable, Equatable {
  public var pendingPath: ConnectionPath?
  /// Failed rounds since the last connection that lasted.
  public var reconnectAttempts = 0
  public var relay = RelayReachability.connecting

  public init(pendingPath: ConnectionPath? = nil, reconnectAttempts: Int = 0, relay: RelayReachability = .connecting) {
    self.pendingPath = pendingPath
    self.reconnectAttempts = reconnectAttempts
    self.relay = relay
  }
}
