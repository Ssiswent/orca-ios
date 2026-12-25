import Foundation
import Testing

@testable import OrcaCore

@Suite struct ConnectionRevivalTests {
  /// Socket 1 goes quiet once `silent` is set, as after leaving Wi-Fi: no reply and no close.
  private func quietHost(_ silent: LockedBox<Bool>) -> FakeHost {
    FakeHost { request, socket in
      if socket.serial == 1, silent.get() { return }
      socket.succeed(request, [:])
    }
  }

  @Test(arguments: [RevivalReason.appResume, .networkChange])
  func aDeadSocketIsReplacedWithoutWaitingForTheIdleProbes(reason: RevivalReason) async throws {
    let silent = LockedBox(false)
    let host = quietHost(silent)
    var config = host.configuration()
    config.decisiveProbeTimeout = .milliseconds(40)
    config.lanResumeProbeTimeout = .milliseconds(40)
    let connection = OrcaConnection(configuration: config, dialer: host)
    await connection.start()
    _ = try await connection.request("echo")
    await connection.revive(reason)
    try await Task.sleep(for: .milliseconds(80))
    #expect(host.dialCount == 1, "an answering socket stays")
    silent.set(true)
    await connection.revive(reason)
    await eventually("a new socket") { host.dialCount == 2 }
    _ = try await connection.request("echo", timeout: .seconds(2))
    await connection.close()
  }

  @Test func aNetworkChangeEndsTheBackoffAndAStaleDial() async throws {
    let host = OrcaConnectionTests.echoHost()
    host.directSilent = true
    var config = host.configuration()
    config.staleDialAge = .milliseconds(50)
    // The later look would dial a third time if it came while a slow machine is still shaking hands.
    config.networkFollowUp = .seconds(10)
    let connection = OrcaConnection(configuration: config, dialer: host)
    await connection.start()
    await eventually("a dial into nothing") { host.dialCount == 1 }
    try await Task.sleep(for: .milliseconds(60))
    host.directSilent = false
    await connection.revive(.networkChange)
    _ = try await connection.request("echo", timeout: .seconds(2))
    #expect(host.dialCount == 2)
    await connection.close()
  }

  @Test func parkingHoldsTheRedialUntilTheAppReturns() async throws {
    let host = OrcaConnectionTests.echoHost()
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    _ = try await connection.request("echo")
    await connection.setParked(true)
    host.lastSocket?.drop()
    try await Task.sleep(for: .milliseconds(100))
    #expect(host.dialCount == 1)
    await connection.setParked(false)
    _ = try await connection.request("echo", timeout: .seconds(2))
    #expect(host.dialCount == 2)
    await connection.close()
  }

  @Test func parkingKeepsARelaySocketForTheReturn() async throws {
    let host = OrcaConnectionTests.echoHost()
    host.directReachable = false
    let connection = OrcaConnection(configuration: RelayTests.configuration(host, bundle: RelayTests.bundle()), dialer: host)
    await connection.start()
    #expect(try await connection.request("echo", 1) == ["echo": 1])
    #expect(await connection.path == .relay)
    let dials = host.dialCount
    await connection.setParked(true)
    try await Task.sleep(for: .milliseconds(100))
    #expect(await connection.state == .connected)
    await connection.setParked(false)
    #expect(try await connection.request("echo", 2, timeout: .seconds(2)) == ["echo": 2])
    #expect(host.dialCount == dials, "the session left behind is the one found")
    await connection.close()
  }

  @Test func aSignedOutDesktopIsNamedAtOnceAndAnOfflineOneOnTheSecondDial() async throws {
    var latch = RelayReachabilityLatch()
    latch.record(.hostOffline)
    #expect(latch.reported == .connecting)
    latch.record(.connecting)
    latch.record(.hostOffline)
    #expect(latch.reported == .connecting, "an unnamed failure breaks the streak")
    latch.record(.hostOffline)
    #expect(latch.reported == .hostOffline)
    latch.record(.signedOut, explicit: true)
    latch.record(.hostOffline)
    latch.record(.hostOffline)
    #expect(latch.reported == .signedOut)
  }

  @Test func theRelayKeepsItsOwnPaceWhileTheDesktopIsOff() async throws {
    let host = OrcaConnectionTests.echoHost()
    host.directReachable = false
    host.relayAnswer = { _ in (nil, RelayCloseCode.hostOffline.rawValue) }
    var config = RelayTests.configuration(host, bundle: RelayTests.bundle())
    // The relay's first wait is ten to twenty of these: room for direct rounds on a slow machine too.
    config.reconnectBaseDelay = .milliseconds(60)
    let connection = OrcaConnection(configuration: config, dialer: host)
    await connection.start()
    // The second relay dial names the desktop offline; counting then, not after a fixed wait.
    let deadline = ContinuousClock.now + .seconds(10)
    while await connection.health.relay != .hostOffline, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    let dialed = host.dialedURLs
    let relayDials = dialed.filter { $0.host == "cell-1.test" }.count
    #expect(await connection.health.relay == .hostOffline)
    #expect((2...6).contains(relayDials))
    #expect(dialed.count - relayDials > relayDials, "direct is still tried in between")
    await connection.close()
  }

  @Test func classifiesWhatTheUserIsTold() {
    func verdict(
      _ state: ConnectionState, _ attempts: Int, relay: RelayReachability = .connecting, pending: ConnectionPath? = .direct,
      endpoint: String = "ws://192.168.1.2:6768", last: Date? = nil
    ) -> ConnectionVerdict {
      .classify(
        state: state, health: ConnectionHealth(pendingPath: pending, reconnectAttempts: attempts, relay: relay),
        endpoint: endpoint, lastConnectedAt: last)
    }
    #expect(verdict(.reconnecting(attempt: 2), 2) == .dialing(.reconnecting))
    #expect(verdict(.reconnecting(attempt: 3), 3) == .outage(.connectFailed(checkTailscale: false)))
    #expect(verdict(.handshaking, 12, endpoint: "ws://100.90.1.2:6768") == .outage(.desktopUnreachable(checkTailscale: true)))
    // A desktop reached moments ago is not called unreachable yet.
    #expect(verdict(.handshaking, 12, last: Date()) == .outage(.connectFailed(checkTailscale: false)))
    #expect(verdict(.connecting, 0, pending: .relay) == .dialing(.viaRelay))
    #expect(verdict(.relayUnavailable, 1, relay: .credentialRefused) == .outage(.relayRefused(rePair: false)))
    #expect(verdict(.authFailed, 1, relay: .hostOffline) == .pairingInvalid)
    #expect(verdict(.connected, 0, relay: .hostOffline) == .connected)
  }

  @Test func aShortDropAfterAConnectionStaysHidden() {
    let start = ContinuousClock.now
    var calm = CalmConnection()
    // Down at 0 s, back at 5.5 s: hidden for five seconds, then shown long enough to read.
    let steps: [(connected: Bool, at: Double)] = [(false, 0), (false, 4), (false, 5), (true, 5.5), (true, 7)]
    let shown = steps.map { calm.step(connected: $0.connected, healing: true, now: start + .seconds($0.at)).visible }
    #expect(shown == [false, false, true, true, false])
    var first = CalmConnection()
    let firstConnect = first.step(connected: false, healing: false, now: start).visible
    #expect(firstConnect)
  }
}

@Suite struct StagedReplyTests {
  @Test func readsAnOversizedReplyInParts() async throws {
    let envelopes = LockedBox<[String: String]>([:])
    let host = FakeHost { request, socket in
      let id = request["id"]?.stringValue ?? ""
      switch request["method"]?.stringValue {
      case "worktree.ps":
        let text = (["id": .string(id), "ok": true, "result": ["name": "工作区 😀 end"]] as JSONValue).serialized()
        envelopes.set(["reply-1": text])
        socket.reply([
          "id": .string(id), "ok": false,
          "error": ["code": "reply_staged", "message": "", "data": ["replyId": "reply-1", "length": .number(Double(text.utf16.count))]],
        ])
      case "rpc.readStagedReply":
        let text = envelopes.get()[request["params"]?["replyId"]?.stringValue ?? ""] ?? ""
        let offset = request["params"]?["offset"]?.intValue ?? 0
        let units = Array(text.utf16)
        var end = min(offset + 7, units.count)
        if end < units.count, UTF16.isTrailSurrogate(units[end]) { end += 1 }
        socket.succeed(request, ["text": .string(String(decoding: units[offset..<end], as: UTF16.self))])
      default:
        socket.succeed(request, [:])
      }
    }
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    #expect(try await connection.request("worktree.ps") == ["name": "工作区 😀 end"])
    await connection.close()
  }

  @Test func refusesAReplyBeyondThePhonesLimit() {
    #expect(throws: RPCError.self) {
      try StagedReply(["replyId": "r", "length": .number(Double(StagedReply.maxLength + 1))])
    }
  }
}
