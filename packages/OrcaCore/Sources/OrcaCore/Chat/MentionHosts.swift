import CryptoKit
import Foundation

/// A computer's own list of the servers it is paired with (`pairedServerAsks.servers`), and who it is itself.
public struct PairedServerRead: Sendable, Equatable {
  public struct Server: Sendable, Equatable {
    public var environmentId: String
    /// The server's key fingerprint, the same on every computer paired with it.
    public var key: String?
    /// Its Orca can send asks.
    public var isSupported: Bool

    public init(environmentId: String, key: String?, isSupported: Bool) {
      self.environmentId = environmentId
      self.key = key
      self.isSupported = isSupported
    }
  }

  public var installationId: String
  public var servers: [Server]

  public init(installationId: String, servers: [Server]) {
    self.installationId = installationId
    self.servers = servers
  }

  func key(of environmentId: String) -> String? {
    servers.first { $0.environmentId == environmentId && $0.isSupported }?.key
  }
}

/// Another computer or server whose bots an `@` can name from a chat (bot-mention-targets.ts).
public struct MentionHost: Sendable, Equatable {
  /// How the token names it: a server the chat's computer is paired with, or a computer paired with the chat's server.
  public enum Scope: Sendable, Equatable { case server(String), client(String) }

  /// The session it is read through.
  public var id: UUID
  public var scope: Scope

  /// The hosts to list, servers first, each machine once.
  /// - active: the session the chat runs in; `environment` when that is a server behind `computer`.
  /// - servers: the servers behind `computer`, with what it says they are.
  /// - directKey: the fingerprint of the key this phone pinned for the chat's own computer.
  public static func all(
    active: UUID, activeInstallation: String?, environment: String?, computer: UUID, directKey: String?,
    servers: [(id: UUID, environment: String, installation: String?)], reads: [(id: UUID, read: PairedServerRead)]
  ) -> [MentionHost] {
    var seen: Set<UUID> = [active]
    var machines = Set([activeInstallation].compactMap(\.self))
    var hosts: [MentionHost] = []
    func add(_ id: UUID, _ installation: String?, _ scope: Scope) {
      guard !seen.contains(id), !(installation.map(machines.contains) ?? false) else { return }
      seen.insert(id)
      if let installation { machines.insert(installation) }
      hosts.append(MentionHost(id: id, scope: scope))
    }
    // A server doesn't know its computer's other servers.
    if environment == nil {
      for server in servers { add(server.id, server.installation, .server(server.environment)) }
    }
    let key = environment.map { environment in reads.first { $0.id == computer }?.read.key(of: environment) } ?? directKey
    if let key {
      for (id, read) in reads where read.servers.contains(where: { $0.key == key && $0.isSupported }) {
        add(id, read.installationId, .client(read.installationId))
      }
    }
    return hosts
  }

  /// The key as `pairedServerAsks.servers` spells it: the SHA-256 in base64url without padding.
  public static func fingerprint(publicKeyB64: String) -> String? {
    guard let key = Data(base64Encoded: publicKeyB64), !key.isEmpty else { return nil }
    return Data(SHA256.hash(data: key)).base64EncodedString()
      .replacing("+", with: "-").replacing("/", with: "_").trimmingCharacters(in: CharacterSet(charactersIn: "="))
  }
}

extension RelayedServer {
  /// The server's id in its computer's own list, as a mention names it.
  public var environmentId: String? { String(id.dropFirst("runtime:".count)).removingPercentEncoding }
}

extension HostAPI {
  /// Nil when it doesn't say who it is. A computer too old to list its servers has none.
  public func pairedServers() async throws -> PairedServerRead? {
    guard let installation = try await status().installationId, !installation.isEmpty else { return nil }
    do {
      let rows = try await connection.request("pairedServerAsks.servers", [:])["servers"]?.arrayValue ?? []
      return PairedServerRead(
        installationId: installation,
        servers: rows.compactMap { row in
          row["environmentId"]?.stringValue.map {
            .init(environmentId: $0, key: row["serverKey"]?.stringValue, isSupported: row["supported"]?.boolValue == true)
          }
        })
    } catch is RPCError {
      return PairedServerRead(installationId: installation, servers: [])
    }
  }
}
