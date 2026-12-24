import Foundation
import Testing

@testable import OrcaCore

private final class Script: @unchecked Sendable {
  private let lock = NSLock()
  private var states: [JSONValue]
  private var runtime = "r1"
  private var version = "1.4.0"
  init(_ states: [JSONValue]) { self.states = states }

  func snapshot() -> JSONValue {
    lock.withLock {
      let status = states.count > 1 ? states.removeFirst() : states[0]
      return ["appVersion": .string(version), "runtimeId": .string(runtime), "status": status]
    }
  }

  func restart(to version: String) {
    lock.withLock {
      runtime = "r2"
      self.version = version
      states = [["state": "idle"]]
    }
  }
}

@MainActor
@Suite struct HostUpdatesTests {
  private static let quick = HostOrcaUpdate.Timing(operation: .seconds(2), reconnect: .milliseconds(300), poll: .milliseconds(2))

  private func update(_ script: Script, impacts: [JSONValue] = [["chats": [], "terminalPtyIds": []]], onInstall: @escaping @Sendable (Script) -> Void = { _ in })
    async -> (HostOrcaUpdate, FakeHost, OrcaConnection)
  {
    let reads = Script(impacts)
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "updater.getStatus", "updater.check", "updater.download":
        socket.succeed(request, script.snapshot())
      case "updater.restartImpact":
        socket.succeed(request, reads.snapshot()["status"]!)
      case "updater.install":
        socket.succeed(request, ["accepted": true, "fromVersion": "1.4.0", "targetVersion": "1.5.0", "runtimeId": "r1"])
        onInstall(script)
        socket.drop()
      default:
        socket.succeed(request, [:])
      }
    }
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    await waitFor(.connected, on: connection)
    return (HostOrcaUpdate(connection: HostLink(connection), timing: Self.quick), host, connection)
  }

  @Test func downloadsAsksThenRestartsOntoTheNewProcess() async {
    let script = Script([
      ["state": "available", "version": "1.5.0"], ["state": "downloading", "version": "1.5.0", "percent": 0],
      ["state": "downloading", "version": "1.5.0", "percent": 60], ["state": "downloaded", "version": "1.5.0"],
    ])
    let (update, _, connection) = await update(script) { $0.restart(to: "1.5.0") }
    await update.download()
    #expect(update.phase == .downloaded && update.dueVersion(installed: "1.4.0") == "1.5.0")
    #expect(update.impact == .ready(try! OrcaRestartImpact(["chats": [], "terminalPtyIds": []])))
    await update.restart()
    #expect(update.phase == .updated(version: "1.5.0"))
    #expect(update.dueVersion(installed: "1.5.0") == nil)
    await connection.close()
  }

  @Test func showsWhatNowStopsInsteadOfRestartingOverIt() async {
    let script = Script([["state": "downloaded", "version": "1.5.0"]])
    let busy: JSONValue = ["chats": [["sessionId": "c1", "title": "Fix"]], "terminalPtyIds": []]
    let (update, host, connection) = await update(script, impacts: [["chats": [], "terminalPtyIds": []], busy])
    await update.download()
    await update.restart()
    #expect(update.phase == .downloaded)
    #expect(update.impact == .ready(try! OrcaRestartImpact(busy)))
    #expect(!host.seenRequests.contains { $0["method"]?.stringValue == "updater.install" })
    await connection.close()
  }

  @Test func saysWhenTheDesktopNeverComesBackAndWaitsAgainWithoutASecondInstall() async {
    let script = Script([["state": "downloaded", "version": "1.5.0"]])
    let (update, host, connection) = await update(script)
    await update.download()
    await update.restart()
    #expect(update.phase == .failed(.notBack))
    script.restart(to: "1.5.0")
    await update.restart()
    #expect(update.phase == .updated(version: "1.5.0"))
    #expect(host.seenRequests.filter { $0["method"]?.stringValue == "updater.install" }.count == 1)
    await connection.close()
  }

  @Test func reportsTheDesktopsOwnFailure() async {
    let script = Script([["state": "error", "message": "disk full", "messageCode": "x"]])
    let (update, _, connection) = await update(script)
    await update.download()
    #expect(update.phase == .failed(.host(message: "disk full", code: "x", reason: nil)))
    await connection.close()
  }

  @Test func atNightItRestartsOnlyWhenNothingWouldStop() async {
    let ready = Script([["state": "downloaded", "version": "1.5.0"]])
    let (quiet, _, first) = await update(ready) { $0.restart(to: "1.5.0") }
    #expect(await quiet.updateQuietly() == .updated(version: "1.5.0"))
    #expect(await quiet.updateQuietly() == .current)
    await first.close()

    let busy: JSONValue = ["chats": [["sessionId": "c1", "title": "Fix"]], "terminalPtyIds": []]
    for impact in [busy, ["odd": true]] {
      let (held, host, second) = await update(Script([["state": "downloaded", "version": "1.5.0"]]), impacts: [impact])
      #expect(await held.updateQuietly() == .busy)
      #expect(!host.seenRequests.contains { $0["method"]?.stringValue == "updater.install" })
      await second.close()
    }
  }

  @Test func aNightThatFailsLeavesTheUpdateOffered() async {
    let (update, _, connection) = await update(Script([["state": "available", "version": "1.5.0"], ["state": "available", "version": "1.5.0"], ["state": "error", "message": "disk full"]]))
    #expect(await update.updateQuietly() == .failed)
    #expect(update.phase == nil)
    await connection.close()
  }

  @Test func notesCoverTheReleasesInBetween() {
    let data = Data("""
      [{"version":"1.4.322","title":"d","description":""},{"version":"1.4.321","title":"c","description":"C","releaseNotesUrl":"https://orca.dev/c"},
       {"version":"1.4.318","title":"b","description":"B","releaseNotesUrl":"javascript:x"},{"version":"1.4.296","title":"a","description":"A"},{"title":"odd"}]
      """.utf8)
    let notes = OrcaReleaseNote.between("1.4.296", and: "1.4.321", in: data)
    #expect(notes.map(\.version) == ["1.4.321", "1.4.318"])
    #expect(notes.map { $0.page != nil } == [true, false])
    #expect(OrcaReleaseNote.between("1.4.296", and: "1.4.321", in: Data("<html>".utf8)).isEmpty)
  }

  @Test func theNextTryIsAlwaysAtNight() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
      calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
    #expect(NightHours.next(after: at(25, 14), calendar: calendar) == at(26, 1))
    #expect(NightHours.next(after: at(25, 0, 30), calendar: calendar) == at(25, 1))
    #expect(NightHours.next(after: at(25, 1, 8), calendar: calendar) == at(25, 1, 38))
    #expect(NightHours.next(after: at(25, 5, 45), calendar: calendar) == at(26, 1))
    #expect(NightHours.contains(at(25, 5, 59), calendar: calendar) && !NightHours.contains(at(25, 6), calendar: calendar))
  }

  @Test func comparesVersions() {
    #expect(AppVersion.reached("1.4.231", "1.4.230") && AppVersion.reached("v1.4.230", "1.4.230"))
    #expect(!AppVersion.reached("1.4.230-rc.2", "1.4.230") && AppVersion.reached("1.4.230-rc.10", "1.4.230-rc.9"))
    #expect(!AppVersion.reached("dev", "1.0.0") && !AppVersion.reached(nil, "1.0.0"))
  }

  @Test func cliRowsKeepWhatLandedAndSettleLostRuns() {
    let updates = HostAgentCLIUpdates(connection: OrcaConnection(configuration: FakeHost { _, _ in }.configuration(), dialer: FakeHost { _, _ in }))
    let row: JSONValue = [
      "agent": "codex", "installedVersion": "1.0.0", "latestVersion": "1.1.0", "command": "npm i -g codex", "runnable": true,
      "models": [["id": "m", "name": "GPT", "minVersion": "1.1.0"]],
    ]
    let page: JSONValue = [
      "agent": "kimi", "installedVersion": "1", "latestVersion": "2", "command": "https://kimi.example/update", "runnable": false,
    ]
    updates.take(["updates": [page, row, ["agent": "codex"], ["agent": "unknown-one"]]])
    #expect(updates.rows.map(\.agent) == ["codex", "kimi"])
    #expect(updates.rows[0].canStart && updates.rows[0].update?.models == ["GPT"])
    #expect(updates.rows[1].update?.manual == .page(URL(string: "https://kimi.example/update")!))
    updates.take(["updates": [], "current": ["codex"]])
    #expect(updates.rows.isEmpty)
  }

  @Test func anOlderFailureLeavesTheReleaseOfferedNow() async {
    let host = FakeHost { request, socket in
      if request["method"] == "agentCliUpdate.run" {
        return socket.succeed(request, ["ok": false, "output": "no", "latestVersion": "1.1.0"])
      }
      socket.succeed(request, [:])
    }
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    await waitFor(.connected, on: connection)
    let updates = HostAgentCLIUpdates(connection: connection)
    func offer(_ version: String) {
      updates.take([
        "updates": [["agent": "codex", "installedVersion": "1.0.0", "latestVersion": .string(version), "command": "x", "runnable": true]]
      ])
    }
    offer("1.1.0")
    #expect(await updates.run("codex"))
    #expect(updates.rows[0].run == .failed(output: "no", command: nil, target: "1.1.0"))
    offer("1.2.0")
    #expect(updates.rows[0].run == nil && updates.runs["codex"] != nil)
    await connection.close()
  }

  @Test func offersOnlyALaterRelease() {
    #expect(AppVersion.isNewer("0.1.11", than: "0.1.10"))
    #expect(AppVersion.isNewer("v0.2.0", than: "0.1.10"))
    #expect(!AppVersion.isNewer("0.1.10", than: "0.1.10"))
    #expect(!AppVersion.isNewer("0.1.9", than: "0.1.10"))
    #expect(!AppVersion.isNewer("nightly", than: "0.1.10") && !AppVersion.isNewer("0.2.0", than: "?"))
  }

  @Test func missingStatsAreNotZeros() {
    #expect(StatsSummary([:]) == nil)
    let partial = StatsSummary(["totalAgentsSpawned": 0, "totalPRsCreated": "many"])
    #expect(partial?.agentsSpawned == 0 && partial?.prsCreated == nil && partial?.agentTimeMs == nil)
  }
}
