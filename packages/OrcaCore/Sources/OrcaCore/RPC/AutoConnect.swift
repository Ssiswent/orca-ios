import Foundation

/// Which paired desktops are dialed without being asked for (transport/hosts/home-host-auto-connect.ts): the last few
/// used, and one more for each of those that plainly isn't answering.
public struct AutoConnect: Sendable {
  public struct Host: Sendable, Equatable {
    public var id: UUID
    /// When it last connected, or was paired.
    public var lastUsed: Date
    public var connected: Bool
    /// Between one attempt and its outcome.
    public var dialing: Bool
    /// It is known not to be coming: it dropped this phone, or the relay says it is away.
    public var refused: Bool
    public var attempts: Int
    /// Failures that make it one that isn't answering.
    public var patience: Int

    public init(id: UUID, lastUsed: Date, connected: Bool, dialing: Bool, refused: Bool, attempts: Int, patience: Int) {
      self.id = id
      self.lastUsed = lastUsed
      self.connected = connected
      self.dialing = dialing
      self.refused = refused
      self.attempts = attempts
      self.patience = patience
    }
  }

  static let limit = 3
  static let ceiling = 6
  /// Failures before a direct address counts as not answering: one that never connected, and one that has.
  static let coldPatience = 3
  static let knownPatience = 6

  private var stalled: Set<UUID> = []
  /// Failures while the phone itself was offline say nothing of the desktop.
  private var discounted: [UUID: Int] = [:]

  public init() {}

  /// The desktops to dial now, the last used first.
  public mutating func admit(_ hosts: [Host], online: Bool) -> [UUID] {
    let known = Set(hosts.map(\.id))
    stalled.formIntersection(known)
    discounted = discounted.filter { known.contains($0.key) }
    for host in hosts {
      if host.connected {
        stalled.remove(host.id)
        discounted[host.id] = nil
      } else if !online {
        discounted[host.id] = host.attempts
      } else if !host.dialing {
        // A count below the noted one started over since.
        let failures = discounted[host.id].map { host.attempts >= $0 ? host.attempts - $0 : host.attempts } ?? host.attempts
        if host.refused || failures >= host.patience { stalled.insert(host.id) }
      }
    }
    var admitted: [UUID] = []
    var active = 0
    for host in hosts.sorted(by: { ($0.lastUsed, $1.id.uuidString) > ($1.lastUsed, $0.id.uuidString) }) {
      guard active < Self.limit, admitted.count < Self.ceiling else { break }
      admitted.append(host.id)
      if !stalled.contains(host.id) { active += 1 }
    }
    // One no longer in turn doesn't keep a place open for another later.
    stalled.formIntersection(admitted)
    return admitted
  }
}
