import CryptoKit
import Foundation

/// A key a host knows this phone by. The seed never leaves the phone.
public struct DeviceKey: Sendable, Equatable, Codable {
  /// The host's id for this phone.
  public var deviceId: String
  var seed: Data

  static func newSeed() -> Data { Data(NaCl.randomBytes(32)) }

  static func publicKeyB64(seed: Data) throws -> String {
    Base64.encode(Array(try Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation))
  }

  /// `orca-device-proof/v1 \0 purpose \0 transcriptHash` (device-key-proof.ts): one connection, one purpose.
  func proof(_ purpose: String, transcriptHash: [UInt8]) throws -> [UInt8] {
    let message = Array("orca-device-proof/v1\0\(purpose)\0".utf8) + transcriptHash
    return Array(try Curve25519.Signing.PrivateKey(rawRepresentation: seed).signature(for: message))
  }
}

/// An agent another person shared with a paired desktop's account, as that desktop lists it (bot-share-phone.ts).
public struct SharedAgentListing: Sendable, Equatable {
  public var shareId: String
  public var botId: String
  public var botName: String
  public var ownerName: String
  /// The desktop's id for the agent's host.
  public var environmentId: String

  init?(_ json: JSONValue) {
    guard let shareId = json["shareId"]?.stringValue, let botId = json["botId"]?.stringValue,
      let botName = json["botName"]?.stringValue, let ownerName = json["ownerName"]?.stringValue,
      let environmentId = json["environmentId"]?.stringValue
    else { return nil }
    self.shareId = shareId
    self.botId = botId
    self.botName = botName
    self.ownerName = ownerName
    self.environmentId = environmentId
  }
}

/// A share waiting for Accept or Decline. Nothing of it can be reached before that.
public struct SharedAgentRequest: Sendable, Equatable, Identifiable {
  public enum Service: String, Sendable, CaseIterable { case github, slack, linear, google }

  public var shareId: String
  public var botId: String
  public var botName: String
  public var ownerName: String
  public var purpose: String?
  /// What it uses, in the order an invite says them; ones this app can't name are left out.
  public var services: [Service]
  /// Its look, as far as its owner's card says.
  public var face: Bot

  public var id: String { shareId }
  public var ownerShortName: String { ownerName.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ownerName }

  init?(_ json: JSONValue) {
    guard let shareId = json["shareId"]?.stringValue, let botId = json["botId"]?.stringValue,
      let botName = json["botName"]?.stringValue, let ownerName = json["ownerName"]?.stringValue
    else { return nil }
    self.shareId = shareId
    self.botId = botId
    self.botName = botName
    self.ownerName = ownerName
    purpose = json["botPurpose"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    let card = json["agentCard"]
    let named = Set((card?["services"]?.arrayValue ?? []).compactMap(\.stringValue))
    services = Service.allCases.filter { named.contains($0.rawValue) }
    var look: [String: JSONValue] = [:]
    if let mascot = card?["mascot"]?.stringValue {
      look["avatar"] = .string("mascot:" + mascot)
      look["avatarColor"] = card?["color"]
      look["avatarOutfit"] = card?["outfit"]
    }
    face = Bot(face: .object(look), id: botId, name: botName)
  }
}

/// A desktop's answer to `sharedBots.phone.list`.
public struct SharedAgentsList: Sendable, Equatable {
  public var shares: [SharedAgentListing]
  public var requests: [SharedAgentRequest]

  init(_ json: JSONValue) {
    shares = (json["shares"]?.arrayValue ?? []).compactMap(SharedAgentListing.init)
    requests = (json["requests"]?.arrayValue ?? []).compactMap(SharedAgentRequest.init)
  }
}

/// The keys this phone makes to ask for a share: only their public halves and the credential's hash leave it.
struct SharedAgentAsk {
  let seed: Data
  /// What would hold messages in Orca Cloud; the host needs its hash to add this phone.
  let credential: String
  private let seal = NaCl.generateKeyPair()

  /// Asking again keeps the key and credential, so the host renews this phone's one row.
  init(keeping kept: SharedAgent?) {
    seed = kept?.deviceKey.seed ?? DeviceKey.newSeed()
    credential = kept?.credential ?? RelayCrypto.newToken()
  }

  func params(shareId: String) throws -> JSONValue {
    [
      "shareId": .string(shareId), "devicePublicKey": .string(try DeviceKey.publicKeyB64(seed: seed)),
      "sealKey": .string(Base64.encode(seal.publicKey)), "credentialHash": .string(RelayCrypto.hash(credential)),
    ]
  }

  /// The share as this phone keeps it; nil unless the offer opens with this ask's key, is for this agent, and names
  /// the host key the desktop pinned.
  func accept(_ grant: JSONValue, share: SharedAgentListing, on pairedHostId: UUID, sessionId: UUID) -> SharedAgent? {
    guard grant["v"]?.intValue == 1, grant["shareId"]?.stringValue == share.shareId, let hostKey = grant["hostKey"]?.stringValue,
      Base64.decodeCanonical(hostKey, length: 32) != nil, let sealed = grant["sealedOffer"]?.stringValue,
      let offer = Self.open(sealed, secretKey: seal.secretKey).flatMap({ JSONValue.parse(String(decoding: $0, as: UTF8.self)) }),
      offer["v"]?.intValue == 1, offer["botId"]?.stringValue == share.botId, offer["hostPublicKeyB64"]?.stringValue == hostKey,
      let deviceId = offer["deviceId"]?.stringValue, !deviceId.isEmpty, let relay = RelayEndpoint(offer["relay"]),
      relay.cellUrl.hasPrefix("https://"), relay.directorUrl.hasPrefix("https://"),
      let invite = offer["relay"]?["inviteToken"]?.stringValue, let expiresAt = offer["relay"]?["inviteExpiresAt"]?.doubleValue
    else { return nil }
    let token = RelayCrypto.newToken()
    return SharedAgent(
      pairedHostId: pairedHostId, sessionId: sessionId, shareId: share.shareId, botId: share.botId, botName: share.botName,
      ownerName: share.ownerName, environmentId: share.environmentId, hostKey: hostKey,
      deviceKey: DeviceKey(deviceId: deviceId, seed: seed), credential: credential, relay: relay,
      invite: .init(token: invite, expiresAt: expiresAt),
      pending: .init(token: token, hash: RelayCrypto.hash(token), reqId: RelayCrypto.newRequestId("share")))
  }

  /// `ephemeral public key ‖ nonce ‖ box`, base64 (bot-team-share-seal.ts).
  static func open(_ sealed: String, secretKey: [UInt8]) -> [UInt8]? {
    guard let bytes = Data(base64Encoded: sealed).map(Array.init), bytes.count > NaCl.keyLength + NaCl.nonceLength + NaCl.macLength,
      let key = NaCl.boxBeforeNM(secretKey: secretKey, peerPublicKey: Array(bytes.prefix(NaCl.keyLength)))
    else { return nil }
    let body = bytes.dropFirst(NaCl.keyLength)
    return NaCl.secretboxOpen(box: body.dropFirst(NaCl.nonceLength), nonce: Array(body.prefix(NaCl.nonceLength)), key: key)
  }
}

/// An agent shared with a paired desktop's account that this phone has its own key to. Credentials: Keychain only.
public struct SharedAgent: Sendable, Equatable, Codable {
  struct Invite: Sendable, Equatable, Codable {
    var token: String
    /// Milliseconds since 1970.
    var expiresAt: Double
  }

  /// The desktop that got this phone its key: the agent is listed under it.
  public var pairedHostId: UUID
  /// Names its session, cache and drafts on this phone.
  public var sessionId: UUID
  public var shareId: String
  public var botId: String
  public var botName: String
  public var ownerName: String
  public var environmentId: String
  /// The host key the desktop pinned.
  var hostKey: String
  var deviceKey: DeviceKey
  var credential: String
  var relay: RelayEndpoint
  /// Until it is spent.
  var invite: Invite?
  var pending: RelayCredentialBundle.Pending
  var resume: RelayCredentialBundle?

  /// Only a fresh key, through the desktop, would reach the host.
  func needsKey(nowMs: Double) -> Bool {
    if let resume { return resume.usable(nowMs: nowMs).isEmpty }
    return (invite?.expiresAt ?? 0) <= nowMs
  }

  var connectionConfiguration: OrcaConnection.Configuration {
    var configuration = OrcaConnection.Configuration(endpoint: "", deviceToken: "", hostPublicKeyB64: hostKey)
    configuration.connectionMode = .relayOnly
    configuration.deviceKey = deviceKey
    configuration.relay = relay
    configuration.relayCredential = resume.map(RelayCredentialSource.resume) ?? invite.map { .invite($0.token) }
    configuration.pendingInstall = pending
    return configuration
  }
}

/// The shares kept on this phone, in one Keychain item.
struct SharedAgentStore {
  let storage: any SecretStorage

  func load() throws -> [SharedAgent] {
    try storage.read().map { try JSONDecoder().decode([SharedAgent].self, from: $0) } ?? []
  }

  func save(_ agents: [SharedAgent]) throws {
    try storage.write(try JSONEncoder().encode(agents))
  }
}

extension HostAPI {
  /// Nil when team sharing is off there; throws when the desktop couldn't answer or is too old to.
  func sharedAgents() async throws -> SharedAgentsList? {
    do {
      return SharedAgentsList(try await connection.request("sharedBots.phone.list", nil, timeout: .seconds(15)))
    } catch let error as RPCError where error.message == "shared_bot_phone_refused" {
      return nil
    }
  }

  /// Whether the desktop took this phone's Accept or Decline as its own answer.
  func answerSharedAgent(shareId: String, accept: Bool) async throws -> Bool {
    let reply = try await connection.request(
      accept ? "sharedBots.phone.accept" : "sharedBots.phone.decline", ["shareId": .string(shareId)])
    return reply["answered"]?.boolValue == true
  }
}
