import Foundation
import OrcaCore

/// What a request that never got its answer says on screen; `error.localizedDescription` reads it.
extension ConnectionError: @retroactive LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .timedOut: String(localized: "orcaios.connection.timedOut", defaultValue: "Your computer didn’t answer in time.")
    case .interrupted, .notSent, .streamEndedBeforeReady:
      String(localized: "connection.rpcClientStreamRegistry.interrupted", defaultValue: "Connection interrupted")
    case .closed: String(localized: "connection.connectionHealth.disconnected", defaultValue: "Disconnected")
    case .authenticationRejected:
      String(localized: "connection.connectionHealth.pairingInvalid", defaultValue: "Pairing invalid — re-pair with your desktop")
    case .handshakeFailed: String(localized: "connection.connectionHealth.connectFailed", defaultValue: "Can't connect")
    case .invalidEndpoint: String(localized: "diagnostics.hostReachability.invalidEndpoint", defaultValue: "invalid endpoint")
    }
  }
}
