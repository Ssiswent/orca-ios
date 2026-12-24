import CryptoKit
import Foundation

/// This phone's own Ed25519 key for one desktop, which signs in instead of the shared bearer token.
/// Mirrors `mobile-device-key.ts` and `host-device-key-store.ts` in stablyai/orca.
public struct DeviceKey: Sendable, Equatable, Codable {
  public enum State: String, Sendable, Codable {
    /// Saved before it is offered, so a lost reply is retried with the same key.
    case pending
    case active
    /// The desktop revoked this device. Kept so the bearer token never signs in around the revocation.
    case revoked
  }

  public var state: State
  public var publicKeyB64: String
  /// The 32-byte seed.
  public var secretKeyB64: String
  /// The name the desktop gave this device; set once registered.
  public var deviceId: String?
  /// The label the desktop last accepted for it.
  public var reportedLabel: String?

  public init() {
    let key = Curve25519.Signing.PrivateKey()
    state = .pending
    publicKeyB64 = key.publicKey.rawRepresentation.base64EncodedString()
    secretKeyB64 = key.rawRepresentation.base64EncodedString()
  }

  enum Purpose: String {
    case auth, register
  }

  /// `orca-device-proof/v1 \0 purpose \0 transcriptHash`: one connection, one purpose.
  static func proofMessage(_ purpose: Purpose, transcriptHash: [UInt8]) -> Data {
    Data("orca-device-proof/v1\0\(purpose.rawValue)\0".utf8) + Data(transcriptHash)
  }

  func proof(_ purpose: Purpose, transcriptHashB64: String) throws -> String {
    guard let seed = Data(base64Encoded: secretKeyB64), let hash = Data(base64Encoded: transcriptHashB64), hash.count == 32 else {
      throw E2EEError.notReady
    }
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    return try key.signature(for: Self.proofMessage(purpose, transcriptHash: Array(hash))).base64EncodedString()
  }
}

/// How a phone names itself in the desktop's device list (pairing/mobile-device-label.ts).
public enum DeviceLabel {
  /// The user's own name for the phone when the system gives it, else its kind.
  public static func resolve(deviceName: String, isPad: Bool) -> String {
    let name = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !isGeneric(name) else { return isPad ? "iPad" : "iPhone" }
    var label = ""
    for character in name where (label + String(character)).utf16.count <= 64 { label.append(character) }
    return label
  }

  static func isGeneric(_ label: String) -> Bool {
    label.isEmpty
      || label.range(
        of: "^(Mobile( Device)?|Orca Mobile|Unknown|iPhone|iPad|Android)$", options: [.regularExpression, .caseInsensitive]) != nil
  }
}

/// Why the host refused this socket's sign-in: `{ type: "e2ee_error", error: { code, deviceId? } }`.
struct AuthRejection: Error, Equatable {
  var code: String?
  var deviceId: String?

  init(code: String? = nil, deviceId: String? = nil) {
    self.code = code
    self.deviceId = deviceId
  }

  init?(reply: String) {
    guard let reply = JSONValue.parse(reply), reply["type"]?.stringValue == "e2ee_error" else { return nil }
    code = reply["error"]?["code"]?.stringValue
    deviceId = reply["error"]?["deviceId"]?.stringValue
  }

  enum Disposition: Equatable {
    /// The desktop could not read its device list just now.
    case retry
    /// A desktop that no longer knows the key still takes the token.
    case useToken
    case revoked
    case reject
  }

  func disposition(for key: DeviceKey?) -> Disposition {
    if code == "registry_unavailable" { return .retry }
    guard let key else { return .reject }
    if code == "device_revoked" { return deviceId == key.deviceId ? .revoked : .reject }
    return .useToken
  }
}
