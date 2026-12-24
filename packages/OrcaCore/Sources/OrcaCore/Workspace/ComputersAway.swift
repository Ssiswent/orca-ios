import Foundation

/// Home's Computers list: those not connected for a day fold away under "Not connected" (MobileHomeHostList.tsx).
public enum ComputersAway {
  static let after: TimeInterval = 24 * 60 * 60

  public struct Computer<ID: Sendable>: Sendable {
    public var id: ID
    public var connected: Bool
    public var seenAt: Date

    public init(id: ID, connected: Bool, seenAt: Date) {
      self.id = id
      self.connected = connected
      self.seenAt = seenAt
    }
  }

  /// One away computer needs no fold, and a list with nothing else would hide every computer.
  public static func split<ID>(_ computers: [Computer<ID>], now: Date) -> (shown: [ID], away: [ID]) {
    let isAway = { (computer: Computer<ID>) in !computer.connected && now.timeIntervalSince(computer.seenAt) > after }
    let away = computers.filter(isAway).map(\.id)
    guard away.count > 1, away.count < computers.count else { return (computers.map(\.id), []) }
    return (computers.filter { !isAway($0) }.map(\.id), away)
  }
}
