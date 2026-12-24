import CryptoKit
import Foundation

public enum PairingError: Error, Equatable {
  /// Neither the direct endpoint nor the relay answered.
  case unreachable
  /// The desktop refused the scanned code: it was used, rotated or revoked.
  case rejected
  /// Nothing answered, or a later step went unanswered, for this long.
  case timedOut(seconds: Int)
  /// The link gives access to a server's runtime, for another kind of Orca client.
  case runtimeLink
  /// Only the relay reached the desktop, and it did not finish giving this phone relay access.
  case relaySetupFailed
}

/// Turns a scanned offer into a saved host: connects by whichever path answers first, installs a relay
/// credential when the offer has a relay, and swaps the scanned code for a credential only this phone holds.
/// Mirrors `pre-profile-pairing-coordinator.ts` in stablyai/orca. Cancelling the task closes every socket.
public enum PairingFlow {
  /// `timeout` bounds each step, not the whole: a slow dial must not eat the time the desktop needs afterwards.
  public static func pair(
    _ offer: PairingOffer, name: String, deviceLabel: String = "iPhone", dialer: any WebSocketDialer = URLSessionWebSocketDialer(),
    director: any RelayDirector = HTTPRelayDirector(), timeout: Duration = .seconds(25),
    onLog: (@Sendable (ConnectionLogEntry) -> Void)? = nil
  ) async throws -> PairedHost {
    guard offer.scope != .runtime else {
      throw PairingError.runtimeLink
    }
    let candidates = candidates(for: offer).map { OrcaConnection(configuration: $0, dialer: dialer, director: director) }
    let logs = candidates.map { connection in
      Task {
        for await entry in await connection.logEvents() { onLog?(entry) }
      }
    }
    defer {
      for connection in candidates { Task { await connection.close() } }
      // The closing connections end their streams; cancelling covers one that never started.
      for log in logs { log.cancel() }
    }
    return try await withTaskCancellationHandler {
      var (connection, status) = try await race(candidates, timeout: timeout)
      if connection == nil, HostEndpoint.isLoopback(offer.endpoint), offer.relay != nil {
        // A simulator on the desktop's own machine; no phone can answer there.
        let last = OrcaConnection(configuration: direct(offer), dialer: dialer, director: director)
        await last.start()
        defer { if connection == nil { Task { await last.close() } } }
        if let answer = try? await last.request("status.get", [:], timeout: .seconds(4)) { (connection, status) = (last, answer) }
      }
      guard let connection else { throw PairingError.timedOut(seconds: Int(timeout.components.seconds)) }
      defer { Task { await connection.close() } }
      return try await finish(offer, name: name, deviceLabel: deviceLabel, over: connection, status: status, timeout: timeout)
    } onCancel: {
      for connection in candidates { Task { await connection.close() } }
    }
  }

  /// What the user can compare with the desktop before trusting a link: the pinned key, shortened.
  public static func fingerprint(publicKeyB64: String) -> String? {
    guard let key = Data(base64Encoded: publicKeyB64), key.count == 32, key.base64EncodedString() == publicKeyB64 else { return nil }
    let hex = SHA256.hash(data: key).prefix(8).map { String(format: "%02X", $0) }.joined()
    return stride(from: 0, to: 16, by: 4).map { start in
      String(hex.dropFirst(start).prefix(4))
    }.joined(separator: " ")
  }

  private static func direct(_ offer: PairingOffer) -> OrcaConnection.Configuration {
    var configuration = OrcaConnection.Configuration(offer: offer)
    configuration.authRejectionLimit = 1
    configuration.relay = nil
    configuration.relayCredential = nil
    return configuration
  }

  private static func candidates(for offer: PairingOffer) -> [OrcaConnection.Configuration] {
    guard offer.relay != nil else { return [direct(offer)] }
    var relayed = OrcaConnection.Configuration(offer: offer)
    relayed.authRejectionLimit = 1
    relayed.connectionMode = .relayOnly
    let undialable = HostEndpoint.isLoopback(offer.endpoint) || HostEndpoint.isLinkLocal(offer.endpoint)
    return undialable ? [relayed] : [direct(offer), relayed]
  }

  /// The first path to answer a status read wins. Nil when none did in time; throws when the desktop refused the code.
  private static func race(_ candidates: [OrcaConnection], timeout: Duration) async throws -> (OrcaConnection?, JSONValue) {
    for connection in candidates { await connection.start() }
    return try await withThrowingTaskGroup(of: (OrcaConnection, Result<JSONValue, Error>).self) { group in
      for connection in candidates {
        group.addTask {
          do {
            return (connection, .success(try await status(over: connection, timeout: timeout)))
          } catch {
            return (connection, .failure(error))
          }
        }
      }
      var refused = false
      var answered = false
      for try await (connection, result) in group {
        switch result {
        case .success(let status):
          for other in candidates where other !== connection { await other.close() }
          group.cancelAll()
          return (connection, status)
        case .failure(let error):
          if await connection.state == .authFailed { refused = true }
          if case ConnectionError.timedOut = error {} else { answered = true }
        }
      }
      try Task.checkCancellation()
      if refused { throw PairingError.rejected }
      if answered, candidates.count == 1 { throw PairingError.unreachable }
      return (nil, .null)
    }
  }

  /// Keeps asking while the connection redials, so a first failed dial does not lose the race.
  private static func status(over connection: OrcaConnection, timeout: Duration) async throws -> JSONValue {
    let deadline = ContinuousClock.now + timeout
    while true {
      do {
        return try await connection.request("status.get", [:], timeout: max(deadline - .now, .milliseconds(1)))
      } catch is RPCError {
        // It answered; a host that will not describe itself can still be paired.
        return [:]
      } catch let error as ConnectionError where error == .notSent || error == .interrupted {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw ConnectionError.timedOut(method: "status.get") }
        try await Task.sleep(for: .milliseconds(20))
      }
    }
  }

  private static func finish(
    _ offer: PairingOffer, name: String, deviceLabel: String, over connection: OrcaConnection, status: JSONValue, timeout: Duration
  ) async throws -> PairedHost {
    let described = HostStatus(status)
    var host = PairedHost(name: described.machineName ?? fallbackName(offer, name), offer: offer)
    if status["capabilities"] != nil || described.machineName != nil { host.knownMachine = KnownMachine(described) }
    let viaRelay = await connection.path == .relay

    if let relay = offer.relay {
      // The token never leaves the phone; the host stores only its hash.
      let token = RelayCrypto.newToken()
      let pending = RelayCredentialBundle.Pending(token: token, hash: RelayCrypto.hash(token), reqId: RelayCrypto.newRequestId("install"))
      do {
        let provisioned = try await connection.request(
          "pairing.provisionRelay", ["reqId": .string(pending.reqId), "newResumeTokenHash": .string(pending.hash)], timeout: timeout)
        let endpoints = try await connection.request(
          "pairing.getEndpoints", ["installReqId": .string(pending.reqId)], timeout: timeout)
        guard let installed = endpoints["installStatus"]?["result"], endpoints["installStatus"]?["state"]?.stringValue == "committed",
          installed == provisioned
        else { throw PairingError.relaySetupFailed }
        host.relay = RelayEndpoint(endpoints["relay"]) ?? RelayEndpoint(offer: relay)
        host.relayCredentials = RelayCredentialBundle(installed: pending, result: installed)
      } catch {
        try Task.checkCancellation()
        // Without a relay credential a phone away from the desktop's network could never come back to it.
        // One that is on it still pairs, and installs the relay later over its live connection.
        if viaRelay { throw PairingError.relaySetupFailed }
      }
    }
    try Task.checkCancellation()

    if described.supports(HostCapability.deviceKey) {
      var key = DeviceKey()
      if let deviceId = try? await connection.registerDeviceKey(key, label: deviceLabel) {
        key.state = .active
        key.deviceId = deviceId
        key.reportedLabel = deviceLabel
        host.deviceKey = key
        try Task.checkCancellation()
        return host
      }
    }
    if described.supports(HostCapability.ticketExchange) {
      // Once this phone signs in with its own token, the code shown on the desktop stops working.
      let deviceToken = NaCl.randomBytes(24).map { String(format: "%02x", $0) }.joined()
      if (try? await connection.request("pairing.exchangeTicket", ["deviceToken": .string(deviceToken)], timeout: timeout)) != nil {
        host.deviceToken = deviceToken
      }
    }
    try Task.checkCancellation()
    return host
  }

  private static func fallbackName(_ offer: PairingOffer, _ name: String) -> String {
    guard let host = URL(string: offer.endpoint)?.host, !HostEndpoint.isLoopback(offer.endpoint) else { return name }
    return host
  }
}
