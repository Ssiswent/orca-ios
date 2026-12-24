import Foundation

/// Why a review is read: opening it, the user's Refresh or a write (which passes the host's caches and may start its
/// stopped WSL distro), or the page's timer.
public enum ReviewReadIntent: Sendable { case open, refresh, background }

/// How soon an open review is read again (checks-detail-polling-policy.ts): a minute, two while its checks stay the
/// same, up to fifteen after failures, and not at all once a merged one's checks settle.
public struct ReviewPolling: Sendable, Equatable {
  /// The host's `prAutoRefresh`: `default`, `reduced`, `minimal` or `off`.
  public var cadence = "default"
  private var backoff: Double = 60
  private var signature: String?
  private var checksPending: Bool?
  private var failed = false

  public init() {}

  public mutating func accept(_ checks: [PullRequestCheck]) {
    let next = checks.map { "\($0.name):\($0.status):\($0.conclusion ?? "")" }.joined(separator: "\n")
    backoff = next == signature ? min(backoff * 2, 120) : 60
    signature = next
    checksPending = checks.isEmpty ? nil : checks.contains { $0.outcome == .pending }
    failed = false
  }

  public mutating func fail() {
    backoff = min(max(60, backoff * 2), 900)
    failed = true
  }

  /// Seconds until the next read; nil when nothing more is due.
  public func delay(for pr: PullRequestInfo) -> Double? {
    let factor: Double
    switch cadence {
    case "off": return nil
    case "reduced": factor = 5
    case "minimal": factor = 10
    default: factor = 1
    }
    let closed = pr.state == "closed"
    if failed { return max(closed ? 900 : 60, backoff) * factor }
    if closed { return 900 * factor }
    if pr.state == "merged", !(checksPending ?? (pr.checksStatus == "pending")) { return nil }
    return max(60 * factor, backoff)
  }
}
