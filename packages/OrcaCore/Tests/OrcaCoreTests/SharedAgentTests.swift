import Foundation
import Testing

@testable import OrcaCore

@MainActor @Suite struct SharedAgentTests {
  /// The agent's host and the paired desktop that lists it, as far as a phone sees them.
  private final class Team: @unchecked Sendable {
    let shares = LockedBox<[String]>(["share-1"])
    let requests = LockedBox<[JSONValue]>([])
    let provisions = LockedBox(0)
    /// The offer names another host than the desktop pinned.
    let swapsHost = LockedBox(false)
    private(set) var owner: FakeHost!
    private(set) var desktop: FakeHost!

    init() {
      let installed = LockedBox<JSONValue?>(nil)
      owner = FakeHost { request, socket in
        let params = request["params"] ?? .null
        switch request["method"]?.stringValue {
        case "bots.list":
          socket.succeed(request, ["botsEnabled": true, "bots": [["id": "b1", "name": "Scout", "folderWorkspaceId": "w1"]]])
        case "pairing.provisionRelay":
          installed.set(["v": 1, "reqId": params["reqId"] ?? .null, "currentVersion": 1, "resumeExpiresAt": .number(RelayTests.farFuture)])
          socket.succeed(request, installed.get()!)
        case "pairing.getEndpoints":
          socket.succeed(
            request,
            [
              "relay": Self.relay, "installStatus": ["state": installed.get() == nil ? "not-found" : "committed", "result": installed.get() ?? .null],
            ])
        case "status.get": socket.succeed(request, ["machineName": "Studio", "capabilities": []])
        default:
          socket.reply(["id": request["id"] ?? .null, "ok": false, "error": ["code": "method_not_found", "message": "method_not_found"]])
        }
      }
      owner.relayAnswer = { $0 == "invite" ? ("invite", nil) : ("resume", nil) }
      let hostKey = owner.publicKeyB64
      desktop = FakeHost { [self] request, socket in
        let params = request["params"] ?? .null
        switch request["method"]?.stringValue {
        case "sharedBots.phone.list":
          let listed = shares.get().map { id -> JSONValue in
            ["shareId": .string(id), "botId": "b1", "botName": "Scout", "ownerName": "Ada Lovelace", "environmentId": "env-1"]
          }
          socket.succeed(request, ["shares": .array(listed), "requests": .array(requests.get())])
        case "sharedBots.phone.accept":
          requests.set([])
          shares.set(["share-1"])
          socket.succeed(request, ["answered": true])
        case "sharedBots.phone.provision":
          provisions.set(provisions.get() + 1)
          owner.deviceKeys["phone-1"] = params["devicePublicKey"]?.stringValue
          let offer: JSONValue = [
            "v": 1, "deviceId": "phone-1", "botId": "b1",
            "hostPublicKeyB64": .string(swapsHost.get() ? Base64.encode(NaCl.randomBytes(32)) : hostKey), "relay": Self.relay,
          ]
          socket.succeed(
            request,
            [
              "v": 1, "shareId": params["shareId"] ?? .null, "hostKey": .string(hostKey),
              "sealedOffer": .string(Self.seal(offer, to: params["sealKey"]?.stringValue ?? "")),
            ])
        case "runtime.clientEvents.subscribe": socket.stream(request, ["type": "ready"])
        default: socket.succeed(request, .null)
        }
      }
    }

    static let relay: JSONValue = [
      "v": 1, "directorUrl": "https://director.test", "cellUrl": "https://cell-1.test", "assignmentEpoch": 1,
      "relayHostId": "AbCdEf0123_-xyZ9", "inviteToken": "invite", "inviteExpiresAt": .number(RelayTests.farFuture), "e2eeFraming": 2,
    ]

    static func seal(_ value: JSONValue, to key: String) -> String {
      let ephemeral = NaCl.generateKeyPair()
      let shared = NaCl.boxBeforeNM(secretKey: ephemeral.secretKey, peerPublicKey: Base64.decodeCanonical(key, length: 32)!)!
      let nonce = NaCl.randomBytes(24)
      return Base64.encode(
        ephemeral.publicKey + nonce + NaCl.secretbox(message: Array(value.serialized().utf8), nonce: nonce, key: shared))
    }
  }

  private func paired(_ team: Team) -> HostSession {
    let offer = PairingOffer(endpoint: "ws://host.test:6768", deviceToken: "token", publicKeyB64: team.desktop.publicKeyB64)
    return HostSession(host: PairedHost(name: "Mac", offer: offer), clientId: "phone", dialer: team.desktop, logStore: nil)
  }

  private func until(_ done: () -> Bool) async throws {
    for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(10)) }
    try #require(done())
  }

  @Test func reachesAnAgentsHostWithItsOwnKeyAndKeepsItForTheNextLaunch() async throws {
    let team = Team()
    let storage = MemoryStorage()
    let desktop = paired(team)
    let agents = SharedAgents(clientId: "phone", storage: storage, dialer: team.owner)
    agents.follow(desktop)
    desktop.start()
    let id = desktop.host.id
    try await until { agents.rows(on: id).first?.bot != nil }
    #expect(agents.offersSharing(id))
    #expect(agents.rows(on: id)[0].isLive)
    try await until { (try? SharedAgentStore(storage: storage).load().first?.resume) != nil }
    let kept = try SharedAgentStore(storage: storage).load()[0]
    #expect(kept.invite == nil && !kept.needsKey(nowMs: 0))
    #expect(team.owner.seenRequests.allSatisfy { $0["deviceToken"] == nil })
    #expect(team.owner.signIns.allSatisfy { $0["deviceToken"] == nil && $0["clientCapabilities"]?.arrayValue?.isEmpty == false })
    // Nothing of the owner's own is asked for.
    #expect(!team.owner.seenRequests.contains { $0["method"] == "worktree.ps" })
    agents.forget(pairedHostId: id)

    // The next launch needs no desktop: it resumes with what it installed.
    try SharedAgentStore(storage: storage).save([kept])
    let next = SharedAgents(clientId: "phone", storage: storage, dialer: team.owner)
    next.load()
    try await until { next.rows(on: id).first?.isLive == true }
    #expect(team.owner.relayCredentials.last == kept.resume?.current.token)
    #expect(team.provisions.get() == 1)

    // Its owner stops sharing it.
    team.shares.set([])
    next.follow(desktop)
    await next.sync(desktop)
    #expect(next.rows(on: id).isEmpty)
    #expect(try SharedAgentStore(storage: storage).load().isEmpty)
    desktop.stop()
  }

  @Test func keysOfARemovedDesktopAreFoundAndClearedAgain() async throws {
    let team = Team()
    let storage = MemoryStorage()
    let desktop = paired(team)
    let agents = SharedAgents(clientId: "phone", storage: storage, dialer: team.owner)
    agents.load()
    agents.follow(desktop)
    desktop.start()
    let id = desktop.host.id
    try await until { (try? SharedAgentStore(storage: storage).load().first?.resume) != nil }
    #expect(agents.leftovers(pairedWith: [id]).isEmpty)
    desktop.stop()

    storage.refuses = true
    agents.forget(pairedHostId: id)
    #expect(agents.rows(on: id).isEmpty)
    #expect(agents.leftovers(pairedWith: []) == .init(unreadable: true))
    #expect(!agents.clearLeftovers(pairedWith: []).isEmpty)
    storage.refuses = false
    #expect(agents.leftovers(pairedWith: []) == .init(count: 1))
    #expect(agents.clearLeftovers(pairedWith: []).isEmpty)
    #expect(try SharedAgentStore(storage: storage).load().isEmpty)
  }

  @Test func aRemovedDesktopsAgentsStayGoneAtTheNextLaunch() async throws {
    let team = Team()
    let storage = MemoryStorage()
    let desktop = paired(team)
    let agents = SharedAgents(clientId: "phone", storage: storage, dialer: team.owner)
    agents.follow(desktop)
    desktop.start()
    try await until { (try? SharedAgentStore(storage: storage).load().first?.resume) != nil }
    desktop.stop()
    let next = SharedAgents(clientId: "phone", storage: storage, dialer: team.owner)
    #expect(next.clearLeftovers(pairedWith: []).isEmpty)
    #expect(next.rows(on: desktop.host.id).isEmpty)
    #expect(try SharedAgentStore(storage: storage).load().isEmpty)
  }

  @Test func refusesAnOfferFromAnotherHost() async throws {
    let team = Team()
    team.swapsHost.set(true)
    let desktop = paired(team)
    let agents = SharedAgents(clientId: "phone", storage: MemoryStorage(), dialer: team.owner)
    agents.follow(desktop)
    desktop.start()
    try await until { !agents.rows(on: desktop.host.id).isEmpty }
    // Listed, but with no line to it.
    #expect(agents.rows(on: desktop.host.id)[0].session == nil)
    #expect(team.owner.dialCount == 0)
    desktop.stop()
  }

  @Test func anInviteWaitsForAnAnswer() async throws {
    let team = Team()
    team.shares.set([])
    team.requests.set([
      [
        "shareId": "share-1", "botId": "b1", "botName": "Scout", "ownerName": "Ada Lovelace",
        "agentCard": ["mascot": "A1", "services": ["google", "fax", "github"]],
      ]
    ])
    let desktop = paired(team)
    let agents = SharedAgents(clientId: "phone", storage: MemoryStorage(), dialer: team.owner)
    agents.follow(desktop)
    desktop.start()
    let id = desktop.host.id
    try await until { !agents.requests(on: id).isEmpty }
    let request = agents.requests(on: id)[0]
    #expect(request.services == [.github, .google])
    #expect(request.ownerShortName == "Ada")
    #expect(request.face.mascotId == "A1")
    #expect(agents.rows(on: id).isEmpty)
    #expect(await agents.answer(request, on: id, accept: true))
    #expect(agents.requests(on: id).isEmpty)
    #expect(agents.rows(on: id).count == 1)
    desktop.stop()
  }

  @Test func aRefusedKeyIsAskedForAgainOnce() async throws {
    let team = Team()
    team.owner.relayAnswer = { _ in (nil, 4401) }
    let desktop = paired(team)
    let agents = SharedAgents(clientId: "phone", storage: MemoryStorage(), dialer: team.owner)
    agents.follow(desktop)
    desktop.start()
    try await until { team.provisions.get() == 2 }
    try await Task.sleep(for: .seconds(1.5))
    #expect(team.provisions.get() == 2)
    // The desktop still lists it.
    #expect(agents.rows(on: desktop.host.id).count == 1)
    desktop.stop()
  }
}
