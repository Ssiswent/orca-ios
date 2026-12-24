import CryptoKit
import Foundation

/// A server a paired desktop passes this phone on to: a WSL distro, a VM, another Orca
/// (mobile-relay-hosts-contract.ts).
public struct RelayedServer: Sendable, Equatable, Identifiable {
  public enum Health: String, Sendable { case local, available, connecting, blocked, disconnected, error }
  public enum Relay: String, Sendable {
    case ready, unavailable
    /// The server's Orca is too old to be passed on to.
    case updateNeeded = "update-needed"
  }
  /// The desktop's own WSL distro, which only the desktop can bring up.
  public enum Reach: Sendable, Equatable { case stopped, unavailable }

  /// `runtime:<id>`, unique only within its desktop.
  public let id: String
  public var label: String
  public var health: Health
  public var relay: Relay
  public var reach: Reach?
  /// The server's store identity, the same when this phone also pairs with it directly.
  public var installationId: String?

  /// The desktop installed it over SSH and keeps it up to date.
  public var isManaged: Bool

  /// Nil for an entry without what a server needs; words a newer desktop adds don't drop the entry.
  init?(_ json: JSONValue) {
    guard let id = json["hostId"]?.stringValue, id.hasPrefix("runtime:"), id.count > 8, let label = json["label"]?.stringValue else {
      return nil
    }
    self.id = id
    self.label = label
    health = json["health"]?.stringValue.flatMap(Health.init) ?? .error
    relay = json["relay"]?.stringValue.flatMap(Relay.init) ?? .unavailable
    reach =
      json["stoppedOnDesktop"]?.boolValue == true
      ? .stopped : json["unavailableOnDesktop"]?.boolValue == true ? .unavailable : nil
    installationId = json["installationId"]?.stringValue
    isManaged = json["managedOverSsh"]?.boolValue == true
  }

  /// As the desktop sent it, for keeping.
  var json: JSONValue {
    var fields: [String: JSONValue] = [
      "hostId": .string(id), "label": .string(label), "health": .string(health.rawValue), "relay": .string(relay.rawValue),
    ]
    fields["stoppedOnDesktop"] = reach == .stopped ? true : nil
    fields["unavailableOnDesktop"] = reach == .unavailable ? true : nil
    fields["managedOverSsh"] = isManaged ? true : nil
    fields["installationId"] = installationId.map(JSONValue.string)
    return .object(fields)
  }

  static func list(_ reply: JSONValue) -> [RelayedServer]? {
    reply["hosts"]?.arrayValue?.compactMap(RelayedServer.init)
  }

  /// Waiting on its status reads as connecting.
  var connection: ConnectionState {
    switch relay {
    case .ready: .connected
    case .unavailable where health == .connecting || health == .available: .connecting
    case .unavailable, .updateNeeded: .disconnected
    }
  }

  /// Keeps drafts, caches and links of one server apart from its desktop's, the same on every launch.
  static func sessionId(_ id: String, on computer: UUID) -> UUID {
    let hash = Array(SHA256.hash(data: Data("\(computer.uuidString)\n\(id)".utf8)))
    return hash.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
  }
}

/// What a desktop said instead of a server's workspaces.
public enum RelayedRowsFailure: Error, Sendable, Equatable {
  /// The desktop hasn't read them yet; it says when it has.
  case notReadYet
  /// They no longer fit one reply.
  case tooMany
}

extension HostCapability {
  /// Without it a desktop ignores the server's name in a request and runs it itself.
  public static let desktopRelay = "mobile.desktop-relay.v1"
  static let relayedRowDeltas = "mobile.relay-host-worktree-deltas.v1"
}

extension HostAPI {
  /// The same calls, answered by a server behind this desktop.
  func reaching(server id: String, answers: HostAnswers?) -> HostAPI {
    HostAPI(link: HostLink(connection.base, executionHost: id), clientId: clientId, answers: answers)
  }

  /// Nil when the reply makes no sense.
  func relayedServers() async throws -> [RelayedServer]? {
    RelayedServer.list(try await connection.base.request("mobileRelay.hosts.list"))
  }

  /// Reads this server's workspaces, which its desktop keeps. One without row changes refuses any other param.
  func refreshRelayed(_ catalog: inout WorktreeCatalog, deltas: Bool) async throws {
    guard let id = connection.executionHost else { return }
    func read() async throws -> WorktreeCatalog.Outcome {
      var params: [String: JSONValue] = ["hostId": .string(id)]
      if deltas {
        params["afterSnapshotId"] = catalog.snapshotId.map(JSONValue.string) ?? .null
        params["acceptRowDelta"] = true
      }
      let reply = try await connection.base.request("mobileRelay.hosts.worktrees", .object(params))
      if reply["worktrees"] == .null {
        throw reply["tooLarge"]?.boolValue == true ? RelayedRowsFailure.tooMany : .notReadYet
      }
      return catalog.apply(reply)
    }
    if try await read() == .needsFullRead { _ = try await read() }
  }
}
