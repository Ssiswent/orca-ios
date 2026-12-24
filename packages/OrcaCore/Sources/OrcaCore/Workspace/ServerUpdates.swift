import Foundation
import Observation

extension HostCapability {
  /// The desktop answers for the servers it manages over SSH: their version, and moving them to its own.
  public static let managedServersFromPhone = "managedServer.mobile.v1"
  /// The server gives a phone that reaches it through a desktop a pairing of its own.
  public static let ownPairingForPhone = "pairing.delegated-phone-server-offers.v1"
}

/// One server a desktop manages over SSH, as the phone follows its update (host-managed-server-update.ts). The desktop
/// does the work, so closing the page never stops it.
@MainActor
@Observable
public final class ManagedServerUpdate {
  public struct Status: Sendable, Equatable {
    public var activeVersion: String?
    /// The Orca release behind `activeVersion`, when the desktop knows it.
    public var activeAppVersion: String?
    /// The desktop's own build, when Update would move the server to it.
    public var availableUpdate: String?
    /// A recovery or migration holds updates; the desktop shows why.
    var isHeld: Bool

    init(_ json: JSONValue) {
      activeVersion = json["activeVersion"]?.stringValue
      activeAppVersion = json["activeAppVersion"]?.stringValue
      availableUpdate = json["availableUpdate"]?.stringValue
      isHeld = [json["recovery"], json["migration"]].contains { $0 != nil && $0 != .null }
    }
  }

  /// What the user has to accept before the desktop goes on.
  public enum Consent: Sendable, Equatable {
    /// Terminals run there, and keep running.
    case terminals
    /// It couldn't count them; those the server runs itself end.
    case uncountedTerminals
    /// Messages sent meanwhile may be cut off.
    case olderChats
  }

  public enum Run: Sendable, Equatable {
    case updating
    case updated
    case asking(Consent)
    /// In the desktop's own words; empty when it said nothing.
    case failed(String)
  }

  public private(set) var status: Status?
  public private(set) var run: Run?

  @ObservationIgnored private let connection: OrcaConnection
  @ObservationIgnored private let selector: String

  /// `connection` is the desktop's own.
  init(connection: OrcaConnection, serverId: String) {
    self.connection = connection
    selector = String(serverId.dropFirst("runtime:".count))
  }

  /// Something to show: an update to offer, or one under way.
  public var isDue: Bool { run != nil || (status?.availableUpdate != nil && status?.isHeld != true) }

  /// The desktop has no newer build to give it, yet is itself offered an Orca the server is short of.
  public func waitsForComputer(offered: String?) -> Bool {
    guard let offered, let status, !status.isHeld, status.availableUpdate == nil, let active = status.activeAppVersion else { return false }
    return !AppVersion.reached(active, offered)
  }

  /// False when the desktop didn't answer.
  @discardableResult
  public func read() async -> Bool {
    // Counting the server's terminals would cost it a connection.
    let params: JSONValue = ["selector": .string(selector), "skipTerminalCensus": true]
    guard let reply = try? await connection.request("managedServer.status", params, timeout: .seconds(30)) else { return false }
    let next = Status(reply)
    if status != next { status = next }
    return true
  }

  /// `accepted` answers what the desktop asked. `isConnected`: whether the desktop still reaches the server, asked only
  /// after a lost reply. False when the update was refused.
  @discardableResult
  public func update(accepting accepted: Consent? = nil, isConnected: () async -> Bool) async -> Bool {
    guard run != .updating else { return true }
    let before = status?.activeVersion
    var params: [String: JSONValue] = ["selector": .string(selector)]
    if let accepted {
      var consent: [String: JSONValue] = ["incumbentVersion": before.map(JSONValue.string) ?? .null]
      switch accepted {
      case .terminals: break
      case .uncountedTerminals: consent["uncounted"] = true
      case .olderChats: consent["legacyChatHandoff"] = true
      }
      params["pastLiveTerminals"] = .object(consent)
    }
    run = .updating
    var isLost = false
    do {
      // It uploads and starts a new build over SSH, minutes on a slow link.
      let reply = try await connection.request("managedServer.update", .object(params), timeout: .seconds(900))
      if let consent = accepted == nil ? Self.consent(reply) : nil {
        run = .asking(consent)
      } else if reply["outcome"]?.stringValue == "deferred" {
        run = .failed(reply["reason"]?.stringValue ?? "")
      } else {
        if let active = reply["activeVersion"]?.stringValue {
          status?.activeVersion = active
          if status?.availableUpdate == active { status?.availableUpdate = nil }
        }
        run = .updated
      }
    } catch {
      isLost = true
      run = .failed((error as? RPCError)?.message ?? error.localizedDescription)
    }
    let refused: Bool = if case .failed = run { !isLost } else { false }
    // A lost reply proves nothing. The desktop's line to the server may be down, and a read would make it dial.
    if isLost, !(await isConnected()) { return true }
    await read()
    if isLost, case .failed = run, let before, let now = status?.activeVersion, now != before { run = .updated }
    return !refused
  }

  /// Closes a question or a finished result; one under way goes on.
  public func settle() {
    if run != .updating { run = nil }
  }

  private static func consent(_ reply: JSONValue) -> Consent? {
    guard reply["outcome"]?.stringValue == "deferred", reply["forceable"]?.boolValue == true else { return nil }
    switch reply["code"]?.stringValue {
    case "orcad_update_terminals_running": return .terminals
    case "orcad_update_legacy_chats": return .olderChats
    case "orcad_update_terminal_census_unavailable", "orcad_update_daemon_protocol_unverifiable": return .uncountedTerminals
    default: return nil
    }
  }
}

extension HostAPI {
  public enum OwnPairing: Sendable, Equatable {
    /// An `orca://pair` link to confirm.
    case link(String)
    /// Why the server gives none, in its words.
    case refused(String)
  }

  /// Asks this server for a pairing of the phone's own, so it stays reachable while the desktop sleeps.
  public func ownPairing() async throws -> OwnPairing {
    let reply = try await connection.request("pairing.delegatedMobileDevice.createOffer", [:], timeout: .seconds(60))
    if reply["available"]?.boolValue == true, let link = reply["pairingUrl"]?.stringValue, !link.isEmpty { return .link(link) }
    return .refused(reply["guidance"]?.stringValue ?? "")
  }
}
