import Foundation
import Testing

@testable import OrcaCore

@Suite struct DeviceKeyTests {
  /// A desktop that lists this phone by key once it registers one.
  static func keyedHost(token: String = "token", capabilities: JSONValue = ["pairing.device-key.v1"]) -> FakeHost {
    let host = LockedBox<FakeHost?>(nil)
    let made = FakeHost(acceptedToken: token) { request, socket in
      switch request["method"]?.stringValue {
      case "status.get":
        socket.succeed(request, ["machineName": "Studio", "capabilities": capabilities])
      case "pairing.registerDeviceKey":
        let key = request["params"]?["devicePublicKeyB64"]?.stringValue
        guard socket.verify(request["params"]?["deviceProofB64"], by: key, purpose: .register) else {
          socket.reply(["id": request["id"] ?? .null, "ok": false, "error": ["code": "bad_proof", "message": ""]])
          return
        }
        host.get()?.deviceKeys["phone-1"] = key
        socket.succeed(request, ["deviceId": "phone-1", "credentialRevision": 1])
      default:
        socket.succeed(request, [:])
      }
    }
    host.set(made)
    return made
  }

  @MainActor
  @Test func anExistingPairingMovesToItsOwnKeyAndKeepsWorking() async throws {
    let host = Self.keyedHost()
    let store = PairedHostStore(storage: MemoryStorage())
    let paired = PairedHost(
      name: "Studio", offer: PairingOffer(endpoint: "ws://host.test:6768", deviceToken: "token", publicKeyB64: host.publicKeyB64))
    try await store.add(paired)
    let session = HostSession(host: paired, clientId: "install", dialer: host, logStore: nil) { edit in
      (try? await store.change(paired.id, pairedAt: paired.pairedAt, edit)) != nil
    }
    session.start()
    defer { session.stop() }
    await eventually("the key signs in on a second socket") { session.signedInDeviceId == "phone-1" }
    let saved = try #require(try await store.hosts().first)
    #expect(saved.deviceKey?.state == .active)
    #expect(saved.deviceKey?.deviceId == "phone-1")
    #expect(saved.deviceToken == "token", "a downgraded desktop still needs it")
    #expect(host.signIns.map { $0["deviceToken"]?.stringValue } == ["token", nil])
    await session.refresh()
    #expect(host.seenRequests.last?["deviceToken"] == nil)
  }

  private func signIn(refusal: String) async -> (host: FakeHost, connection: OrcaConnection, revoked: LockedBox<Bool>) {
    let host = OrcaConnectionTests.echoHost()
    var key = DeviceKey()
    key.state = .active
    key.deviceId = "phone-1"
    host.deviceKeys["phone-1"] = key.publicKeyB64
    host.deviceKeyRefusal = refusal
    var config = host.configuration()
    config.deviceKey = key
    let revoked = LockedBox(false)
    config.onDeviceKeyRevoked = { revoked.set($0.state == .revoked) }
    let connection = OrcaConnection(configuration: config, dialer: host)
    await connection.start()
    return (host, connection, revoked)
  }

  @Test func aDesktopThatForgotTheKeyStillTakesTheToken() async throws {
    let (host, connection, revoked) = await signIn(refusal: "bad_auth")
    #expect(try await connection.request("echo", 1, timeout: .seconds(2)) == ["echo": 1])
    #expect(host.dialCount == 2)
    host.lastSocket?.drop()
    await eventually("a new socket") { host.dialCount == 3 }
    _ = try await connection.request("echo", 1, timeout: .seconds(2))
    #expect(host.signIns.filter { $0["deviceId"] != nil }.count == 1, "the refused key is not offered again")
    #expect(revoked.get() == false)
    await connection.close()
  }

  @Test func aRevokedKeyNeverFallsBackToTheToken() async throws {
    let (host, connection, revoked) = await signIn(refusal: "device_revoked")
    await waitFor(.authFailed, on: connection)
    #expect(host.dialCount == 1)
    #expect(revoked.get())
    // Nor after a relaunch.
    var config = host.configuration()
    var key = DeviceKey()
    key.state = .revoked
    config.deviceKey = key
    let relaunched = OrcaConnection(configuration: config, dialer: host)
    await relaunched.start()
    #expect(await relaunched.state == .authFailed)
    #expect(host.dialCount == 1)
  }

  @Test func pairingRegistersAKeyBeforeAskingForATokenOfItsOwn() async throws {
    let host = Self.keyedHost(token: "scanned", capabilities: ["pairing.device-key.v1", "pairing.ticket-exchange.v1"])
    let offer = PairingOffer(endpoint: "ws://192.168.1.20:6768", deviceToken: "scanned", publicKeyB64: host.publicKeyB64)
    let paired = try await PairingFlow.pair(offer, name: "Desktop", dialer: host, timeout: .seconds(5))
    #expect(paired.deviceKey?.deviceId == "phone-1")
    #expect(!host.seenRequests.contains { $0["method"] == "pairing.exchangeTicket" })
    let connection = OrcaConnection(configuration: paired.connectionConfiguration, dialer: host)
    await connection.start()
    _ = try await connection.request("status.get", timeout: .seconds(2))
    #expect(await connection.authenticatedDeviceId == "phone-1")
    await connection.close()
  }

  @Test func refusesARuntimeLinkBeforeDialing() async throws {
    let host = Self.keyedHost()
    let offer = PairingOffer(endpoint: "ws://host.test:6768", deviceToken: "token", publicKeyB64: host.publicKeyB64, scope: .runtime)
    await #expect(throws: PairingError.runtimeLink) { try await PairingFlow.pair(offer, name: "Desktop", dialer: host) }
    #expect(host.dialCount == 0)
  }

  @Test func readsAListSavedBeforeTheseFieldsExisted() throws {
    let old = """
      [{"id":"6F1B0C1E-4C2B-4A53-9B52-0C5B1B7A3C11","name":"Studio","personalName":"Mine","endpoint":"ws://10.0.0.1:6768",
      "deviceToken":"t","publicKeyB64":"AQ==","pairedAt":700000000,"savedConnectionMode":"relayOnly"}]
      """
    let hosts = try JSONDecoder().decode([PairedHost].self, from: Data(old.utf8))
    #expect(hosts.first?.deviceToken == "t")
    #expect(hosts.first?.connectionMode == .relayOnly)
    #expect(hosts.first?.deviceKey == nil)
  }

  @Test func namesThePhoneTheWayTheDesktopExpects() {
    #expect(DeviceLabel.resolve(deviceName: "iPhone", isPad: false) == "iPhone")
    #expect(DeviceLabel.resolve(deviceName: "", isPad: true) == "iPad")
    #expect(DeviceLabel.resolve(deviceName: "Hua’s iPhone", isPad: false) == "Hua’s iPhone")
  }
}

@Suite struct HostPathTests {
  @Test func followsAMovedAddressOnlyWhenTheDesktopOwnsIt() {
    let lan = "ws://192.168.1.5:6768", tail = "ws://100.90.0.3:6768"
    func list(_ saved: String, _ origin: PairedHost.EndpointOrigin?, _ endpoints: [String], _ cross: Bool) -> [String] {
      DirectEndpointCandidates.list(saved: saved, origin: origin, endpoints: endpoints, crossPaths: cross)
    }
    let moved = ["ws://10.0.0.9:6768", "ws://192.168.1.77:6768", tail]
    #expect(list(lan, .host, moved, false) == ["ws://192.168.1.77:6768", "ws://10.0.0.9:6768"])
    #expect(list(lan, .host, moved, true).last == tail)
    #expect(list(lan, .manual, moved, true).isEmpty)
    #expect(list(lan, .host, [lan, tail], false).isEmpty)
    #expect(list(lan, .host, [lan, tail], true) == [lan, tail])
    #expect(list(tail, .host, [lan], true) == [lan])
  }

  @Test func leavesTheRelayOnlyAfterRepeatedFasterProbes() {
    let start = ContinuousClock.now
    var policy = DirectReturnPolicy()
    let streak = [0, 5, 10].map { policy.recordFaster(at: start + .seconds($0)) }
    #expect(streak == [false, false, true])
    policy.recordNoGain(at: start)
    #expect(policy.nextDelay(at: start) == .seconds(60))
    policy.recordArrival()
    let arrival = [61, 64].map { policy.recordFaster(at: start + .seconds($0)) }
    #expect(arrival == [false, true])
    #expect(DirectReturnPolicy.isFaster(direct: .milliseconds(80), relay: .milliseconds(90)) == false)
    #expect(DirectReturnPolicy.isFaster(direct: .milliseconds(10), relay: .milliseconds(90)))
  }

  @Test func aHostPairedOnTheLanGainsARelayWhenTheDesktopHasOne() async throws {
    let host = FakeHost { request, socket in
      let params = request["params"] ?? .null
      let result: JSONValue = ["v": 1, "reqId": params["installReqId"] ?? params["reqId"] ?? .null,
                               "authorizationMode": "authenticated-direct", "currentVersion": 1,
                               "resumeExpiresAt": .number(RelayTests.farFuture)]
      switch request["method"]?.stringValue {
      case "pairing.getEndpoints":
        var reply: [String: JSONValue] = ["v": 1, "relay": [
          "directorUrl": "https://director.test", "cellUrl": "https://cell-9.test", "assignmentEpoch": 4, "relayHostId": "AbCdEf0123_-xyZ9"]]
        if params["installReqId"] != nil { reply["installStatus"] = ["state": "committed", "result": result] }
        socket.succeed(request, .object(reply))
      case "pairing.provisionRelay":
        socket.succeed(request, result)
      default:
        socket.succeed(request, [:])
      }
    }
    let updates = RelayUpdates()
    let journal = LockedBox<RelayCredentialBundle.Pending?>(nil)
    var config = host.configuration()
    config.onRelayUpdate = { updates.record($0, $1) }
    config.onRelayInstall = { pending in
      journal.set(pending)
      return true
    }
    let connection = OrcaConnection(configuration: config, dialer: host)
    await connection.start()
    await eventually("relay credentials") { updates.last != nil }
    #expect(updates.last?.0.cellUrl == "https://cell-9.test")
    #expect(updates.last?.1.current.token == journal.get()?.token)
    // Away from the LAN the same connection now has another way in.
    host.directReachable = false
    host.lastSocket?.drop()
    await eventually("the relay") { host.dialedURLs.last?.host == "cell-9.test" }
    _ = try await connection.request("echo", timeout: .seconds(2))
    #expect(await connection.path == .relay)
    await connection.close()
  }
}
