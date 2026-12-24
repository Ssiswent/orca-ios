import Foundation
import Security

/// What a desktop last said about itself, for its row while it is offline (host-catalog/host-profile.ts).
public struct KnownMachine: Sendable, Equatable, Codable {
  public var name: String?
  public var platform: String?
  public var kind: String?
  public var model: String?
  public var installationId: String?
  public var appVersion: String?

  public init(_ status: HostStatus) {
    name = status.machineName
    platform = status.hostPlatform
    kind = status.hostKind
    model = status.hostModel
    installationId = status.installationId
    appVersion = status.appVersion.map { String($0.prefix(64)) }
  }
}

/// A desktop this phone has paired with. The token and pinned key are credentials: they live in the Keychain only.
public struct PairedHost: Sendable, Equatable, Codable, Identifiable {
  public var id: UUID
  public var name: String
  /// The name this phone gives the desktop (Edit host); nil shows the name the desktop reports.
  public var personalName: String?
  public var endpoint: String
  public var deviceToken: String
  public var publicKeyB64: String
  public var pairedAt: Date
  /// Set when the desktop serves this phone through Orca's relay as well.
  public var relay: RelayEndpoint?
  public var relayCredentials: RelayCredentialBundle?
  /// A relay install the host has not confirmed yet, kept so a lost reply is reconciled instead of repeated.
  public var relayInstall: RelayCredentialBundle.Pending?
  /// This phone's own key for the desktop; nil until the desktop has taken one.
  public var deviceKey: DeviceKey?
  /// Who chose `endpoint`; nil until the desktop lists it as its own. Only the desktop's are ever moved for it.
  public var endpointOrigin: EndpointOrigin?
  public var knownMachine: KnownMachine?
  public var lastConnectedAt: Date?
  // Older Keychain entries omit this field. An unknown choice must not break the entire host list.
  private var savedConnectionMode: String?

  public enum EndpointOrigin: String, Sendable, Codable {
    case host, manual
  }

  /// The routing policy for this pairing only. Automatic keeps the last successful path in memory.
  public var connectionMode: HostConnectionMode {
    get { savedConnectionMode.flatMap(HostConnectionMode.init(rawValue:)) ?? .automatic }
    set { savedConnectionMode = newValue == .automatic ? nil : newValue.rawValue }
  }

  public init(id: UUID = UUID(), name: String, offer: PairingOffer, pairedAt: Date = Date()) {
    self.id = id
    self.name = name
    self.endpoint = offer.endpoint
    self.deviceToken = offer.deviceToken
    self.publicKeyB64 = offer.publicKeyB64
    self.pairedAt = pairedAt
  }

  /// The computer an agent shared with this account runs on: reached over the relay only, by its owner's grant.
  init(sharedAgent: SharedAgent) {
    id = sharedAgent.sessionId
    name = sharedAgent.ownerName
    endpoint = ""
    deviceToken = ""
    publicKeyB64 = sharedAgent.hostKey
    pairedAt = .distantPast
    relay = sharedAgent.relay
    relayCredentials = sharedAgent.resume
    connectionMode = .relayOnly
  }

  public var connectionConfiguration: OrcaConnection.Configuration {
    var configuration = OrcaConnection.Configuration(endpoint: endpoint, deviceToken: deviceToken, hostPublicKeyB64: publicKeyB64)
    configuration.connectionMode = connectionMode
    configuration.deviceKey = deviceKey
    configuration.relayInstall = relayInstall
    if let relay, let relayCredentials {
      configuration.relay = relay
      configuration.relayCredential = .resume(relayCredentials)
    }
    return configuration
  }

  public var hasRelay: Bool {
    relay != nil && relayCredentials != nil
  }

  /// Local eligibility only. The relay still has to accept the credential when dialled.
  public var hasUsableRelay: Bool {
    guard relay != nil, let relayCredentials else {
      return false
    }
    return !relayCredentials.usable(nowMs: Date().timeIntervalSince1970 * 1000).isEmpty
  }
}

/// Where the encoded host list is kept.
public protocol SecretStorage: Sendable {
  func read() throws -> Data?
  func write(_ data: Data) throws
}

public struct KeychainError: Error, Equatable {
  public let status: OSStatus
}

/// One generic-password item, readable after first unlock so a background reconnect can still authenticate.
public struct KeychainStorage: SecretStorage {
  private let service: String
  private let account: String

  public init(service: String = "com.thm.orcaios", account: String = "paired-hosts") {
    self.service = service
    self.account = account
  }

  private var query: [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
  }

  public func read() throws -> Data? {
    var lookup = query
    lookup[kSecReturnData as String] = true
    lookup[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    let status = SecItemCopyMatching(lookup as CFDictionary, &item)
    if status == errSecItemNotFound {
      return nil
    }
    guard status == errSecSuccess else {
      throw KeychainError(status: status)
    }
    return item as? Data
  }

  public func write(_ data: Data) throws {
    let attributes: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
    }
    guard status == errSecSuccess else {
      throw KeychainError(status: status)
    }
  }
}

/// The paired hosts, in pairing order.
public actor PairedHostStore {
  private let storage: any SecretStorage
  private var cached: [PairedHost]?

  public init(storage: any SecretStorage = KeychainStorage()) {
    self.storage = storage
  }

  public func hosts() throws -> [PairedHost] {
    if let cached {
      return cached
    }
    let hosts = try storage.read().map { try JSONDecoder().decode([PairedHost].self, from: $0) } ?? []
    cached = hosts
    return hosts
  }

  /// Adds a host. Pairing the same desktop again renews its credentials and keeps who it is here: its id
  /// (which its history, drafts and delivered notifications name), the name the user gave it and its route order.
  @discardableResult
  public func add(_ host: PairedHost) throws -> [PairedHost] {
    var hosts = try hosts()
    if let index = hosts.firstIndex(where: { $0.publicKeyB64 == host.publicKeyB64 }) {
      var renewed = host
      renewed.id = hosts[index].id
      renewed.personalName = hosts[index].personalName
      renewed.connectionMode = hosts[index].connectionMode
      renewed.knownMachine = host.knownMachine ?? hosts[index].knownMachine
      renewed.lastConnectedAt = hosts[index].lastConnectedAt
      hosts[index] = renewed
    } else {
      hosts.append(host)
    }
    try save(hosts)
    return hosts
  }

  /// Reads, edits and writes one host in a single actor turn. `pairedAt` names the pairing the change comes from,
  /// so a connection that outlived a re-pairing cannot write over the new credentials. Nil when there is no such host.
  @discardableResult
  public func change(
    _ id: PairedHost.ID, pairedAt: Date, _ edit: @Sendable (inout PairedHost) -> Void
  ) throws -> [PairedHost]? {
    guard var host = try hosts().first(where: { $0.id == id && $0.pairedAt == pairedAt }) else {
      return nil
    }
    let before = host
    edit(&host)
    return host == before ? try hosts() : try update(host)
  }

  @discardableResult
  public func update(_ host: PairedHost) throws -> [PairedHost] {
    var hosts = try hosts()
    guard let index = hosts.firstIndex(where: { $0.id == host.id }) else {
      return hosts
    }
    hosts[index] = host
    try save(hosts)
    return hosts
  }

  /// Merge only editable fields. The relay may have rotated credentials while the editor was open.
  @discardableResult
  public func updateSettings(_ edited: PairedHost) throws -> [PairedHost] {
    let current = try hosts()
    guard var saved = current.first(where: { $0.id == edited.id }) else {
      return current
    }
    saved.personalName = edited.personalName
    if saved.endpoint != edited.endpoint {
      // Another address may lead to another copy of the desktop.
      saved.knownMachine?.installationId = nil
    }
    saved.endpoint = edited.endpoint
    saved.endpointOrigin = edited.endpointOrigin
    saved.connectionMode = edited.connectionMode
    return try update(saved)
  }

  /// Read and write in the same actor turn so a relay refresh cannot undo an edit or restore a removed host.
  @discardableResult
  public func updateRelay(
    for id: PairedHost.ID, endpoint: RelayEndpoint, credentials: RelayCredentialBundle
  ) throws -> [PairedHost] {
    let current = try hosts()
    guard var saved = current.first(where: { $0.id == id }) else {
      return current
    }
    saved.relay = endpoint
    saved.relayCredentials = credentials
    return try update(saved)
  }

  @discardableResult
  public func remove(_ id: PairedHost.ID) throws -> [PairedHost] {
    let hosts = try hosts().filter { $0.id != id }
    try save(hosts)
    return hosts
  }

  private func save(_ hosts: [PairedHost]) throws {
    try storage.write(try JSONEncoder().encode(hosts))
    cached = hosts
  }
}
