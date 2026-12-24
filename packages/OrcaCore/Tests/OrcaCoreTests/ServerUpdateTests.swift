import Foundation
import Testing

@testable import OrcaCore

private final class Desk: @unchecked Sendable {
  private let lock = NSLock()
  private var replies: [JSONValue]
  private(set) var asked: [JSONValue] = []
  var status: JSONValue = ["activeVersion": "b1", "activeAppVersion": "1.4.0", "availableUpdate": "b2"]
  init(_ replies: [JSONValue]) { self.replies = replies }

  func answer(_ request: JSONValue) -> JSONValue {
    lock.withLock {
      asked.append(request["params"] ?? .null)
      return replies.removeFirst()
    }
  }
}

@MainActor
@Suite struct ServerUpdateTests {
  private func update(_ desk: Desk) async -> (ManagedServerUpdate, OrcaConnection) {
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "managedServer.status": socket.succeed(request, desk.status)
      case "managedServer.update": socket.succeed(request, desk.answer(request))
      default: socket.succeed(request, [:])
      }
    }
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    await waitFor(.connected, on: connection)
    return (ManagedServerUpdate(connection: connection, serverId: "runtime:box"), connection)
  }

  @Test func asksBeforeGoingPastRunningTerminals() async {
    let desk = Desk([
      ["outcome": "deferred", "code": "orcad_update_terminals_running", "reason": "busy", "forceable": true],
      ["outcome": "updated", "activeVersion": "b2"],
    ])
    let (update, connection) = await update(desk)
    #expect(await update.read())
    #expect(update.isDue)
    #expect(await update.update { true })
    #expect(update.run == .asking(.terminals))
    desk.status = ["activeVersion": "b2"]
    #expect(await update.update(accepting: .terminals) { true })
    #expect(update.run == .updated)
    #expect(desk.asked.last?["selector"] == "box")
    #expect(desk.asked.last?["pastLiveTerminals"]?["incumbentVersion"] == "b1")
    update.settle()
    #expect(!update.isDue)
    await connection.close()
  }

  @Test func aRefusalKeepsTheDesktopsReason() async {
    let desk = Desk([["outcome": "deferred", "code": "other", "reason": "Recovery is running"]])
    let (update, connection) = await update(desk)
    #expect(await !update.update { true })
    #expect(update.run == .failed("Recovery is running"))
    await connection.close()
  }

  @Test func waitsForTheDesktopsOwnUpdate() async {
    let desk = Desk([])
    desk.status = ["activeVersion": "b1", "activeAppVersion": "1.4.0"]
    let (update, connection) = await update(desk)
    await update.read()
    #expect(!update.isDue)
    #expect(update.waitsForComputer(offered: "1.5.0"))
    #expect(!update.waitsForComputer(offered: "1.4.0") && !update.waitsForComputer(offered: nil))
    await connection.close()
  }
}
