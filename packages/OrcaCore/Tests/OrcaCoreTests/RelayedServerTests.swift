import Foundation
import Testing

@testable import OrcaCore

@Suite struct RelayedServerTests {
  private static let ubuntu: JSONValue = ["hostId": "runtime:ubuntu", "label": "Ubuntu", "health": "available", "relay": "ready"]

  @Test func keepsWhatItCanReadOfAServer() {
    let list = RelayedServer.list([
      "hosts": [
        Self.ubuntu, ["hostId": "local", "label": "Mac", "health": "local", "relay": "ready"], ["hostId": "runtime:unnamed"],
        ["hostId": "runtime:new", "label": "New", "health": "dreaming", "relay": "someday", "stoppedOnDesktop": true],
      ]
    ])
    #expect(list?.map(\.id) == ["runtime:ubuntu", "runtime:new"])
    #expect(list?.last?.health == .error)
    #expect(list?.last?.relay == .unavailable)
    #expect(list?.last?.reach == .stopped)
    #expect(list?.last.map { RelayedServer($0.json) } == list?.last)
    #expect(RelayedServer.list(["hosts": "none"]) == nil)
  }

  @Test func saysHowAServerStands() throws {
    func state(_ health: String, _ relay: String) throws -> ConnectionState {
      try #require(RelayedServer(["hostId": "runtime:a", "label": "A", "health": .string(health), "relay": .string(relay)])).connection
    }
    #expect(try state("error", "ready") == .connected)
    #expect(try state("available", "unavailable") == .connecting)
    #expect(try state("connecting", "unavailable") == .connecting)
    #expect(try state("disconnected", "unavailable") == .disconnected)
    #expect(try state("available", "update-needed") == .disconnected)
  }

  @Test func everyFrameToAServerNamesIt() async throws {
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "session.tabs.subscribe": socket.stream(request, ["type": "snapshot"])
      default: socket.succeed(request, .null)
      }
    }
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    let link = HostLink(connection, executionHost: "runtime:ubuntu")
    _ = try await link.request("one", nil, envelope: ["executionHost": "local", "contract": 1])
    _ = try await link.requestIfConnected("two")
    await link.notify("three")
    let tabs = await link.subscribe("session.tabs.subscribe", release: .requestKeyed(method: "session.tabs.unsubscribe") { _ in [:] })
    var events = tabs.events.makeAsyncIterator()
    _ = try await events.next()
    host.lastSocket?.drop()
    _ = try await events.next()
    await link.unsubscribe(tabs.requestId)
    _ = try await HostLink(connection).request("own")
    let named = host.seenRequests.filter { $0["executionHost"] == "runtime:ubuntu" }.compactMap { $0["method"]?.stringValue }
    #expect(named == ["one", "two", "three", "session.tabs.subscribe", "session.tabs.subscribe", "session.tabs.unsubscribe"])
    #expect(host.seenRequests.first { $0["method"] == "one" }?["contract"] == 1)
    #expect(host.seenRequests.first { $0["method"] == "own" }?["executionHost"] == nil)
    // A server only borrows the connection.
    await link.close()
    #expect(await connection.state == .connected)
    await connection.close()
  }

  @MainActor
  private func desktop(relays: Bool, servers: LockedBox<[JSONValue]>, rows: LockedBox<JSONValue>) -> (FakeHost, HostSession) {
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "status.get":
        let own: [JSONValue] = relays ? [.string(HostCapability.desktopRelay)] : []
        socket.succeed(request, ["capabilities": .array(request["executionHost"] == nil ? own : ["on-server.v1"])])
      case "runtime.clientEvents.subscribe": socket.stream(request, ["type": "ready", "subscriptionId": "events"])
      case "mobileRelay.hosts.list": socket.succeed(request, ["hosts": .array(servers.get())])
      case "mobileRelay.hosts.worktrees": socket.succeed(request, rows.get())
      case "worktree.ps": socket.succeed(request, ["worktrees": []])
      default: socket.succeed(request, [:])
      }
    }
    let offer = PairingOffer(endpoint: "ws://host.test:6768", deviceToken: "token", publicKeyB64: host.publicKeyB64)
    return (host, HostSession(host: PairedHost(name: "Mac", offer: offer), clientId: "phone", dialer: host, logStore: nil))
  }

  @MainActor
  @Test func aServerIsReadThroughItsDesktopOnlyOnceOpened() async throws {
    let servers = LockedBox<[JSONValue]>([Self.ubuntu])
    let rows = LockedBox<JSONValue>(["worktrees": .null])
    let (host, session) = desktop(relays: true, servers: servers, rows: rows)
    session.start()
    await eventually("the servers") { session.servers.map(\.id) == ["runtime:ubuntu"] }
    let server = try #require(session.session(forServer: "runtime:ubuntu"))
    #expect(server === session.serverSession(id: server.host.id))
    #expect(server.host.id != session.host.id)
    #expect(server.name == "Ubuntu")
    #expect(!host.seenRequests.contains { $0["executionHost"] != nil })

    server.connect()
    await eventually("the server's own capabilities") { server.status?.capabilities == ["on-server.v1"] }
    #expect(session.status?.capabilities == [HostCapability.desktopRelay])
    await eventually("rows the desktop has yet to read") { server.rowsFailure == .notReadYet }
    #expect(server.isLoading)
    rows.set(["worktrees": [["worktreeId": "w1", "repoId": "r1", "hostId": "runtime:ubuntu"]]])
    let events = try #require(host.seenRequests.first { $0["method"] == "runtime.clientEvents.subscribe" })
    host.lastSocket?.stream(events, ["type": "relayHostRowsChanged", "hostId": "runtime:ubuntu"])
    await eventually("the rows") { server.worktrees.map(\.id) == ["w1"] }
    #expect(server.rowsFailure == nil)
    #expect(session.worktrees.isEmpty)

    servers.set([["hostId": "runtime:ubuntu", "label": "Ubuntu", "health": "connecting", "relay": "unavailable", "stoppedOnDesktop": true]])
    host.lastSocket?.stream(events, ["type": "relayHostsChanged"])
    await eventually("the stop") { server.server?.reach == .stopped && server.connectionState == .connecting }
    #expect(session.connectionState == .connected)
    session.stop()
  }

  @MainActor
  @Test func aDesktopThatDoesNotPassRequestsOnIsNotAskedTo() async throws {
    let (host, session) = desktop(relays: false, servers: LockedBox([Self.ubuntu]), rows: LockedBox(.null))
    session.start()
    await eventually("the desktop") { session.status != nil && !session.isLoading }
    #expect(session.servers.isEmpty)
    #expect(session.session(forServer: "runtime:ubuntu") == nil)
    #expect(!host.seenRequests.contains { $0["method"]?.stringValue?.hasPrefix("mobileRelay.") == true })
    session.stop()
  }
}
