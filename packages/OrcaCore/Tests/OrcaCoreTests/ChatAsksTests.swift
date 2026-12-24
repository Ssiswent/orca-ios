import Foundation
import Testing

@testable import OrcaCore

@MainActor
@Suite struct ChatAsksTests {
  nonisolated static func approval(_ id: String, state: String = "open", actions: [JSONValue] = ["allow", "deny"], expiresAt: String? = nil) -> JSONValue {
    var approval: [String: JSONValue] = [
      "v": 1, "approvalId": .string(id), "state": .string(state), "worker": ["handle": "w", "dispatchId": "d-1", "taskId": "t"],
      "summary": ["title": "Run a command?", "tool": "Bash", "detail": "rm x", "reason": nil], "allowedActions": .array(actions),
      "allowForSession": true,
    ]
    if let expiresAt { approval["expiresAt"] = .string(expiresAt) }
    return ["type": "approval", "entry": ["approval": .object(approval), "at": "x", "worker": ["partyKey": "p1", "label": "Fix tests"]]]
  }

  @Test func onlyRequestsThatCanBeAnsweredShow() async throws {
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "agentSession.subscribe": socket.stream(request, ChatSessionModelTests.snapshot())
      case "orchestration.workerApprovalsSubscribe":
        socket.stream(request, ["type": "begin"])
        for frame in [
          Self.approval("closed", state: "answered"), Self.approval("mute", actions: []),
          Self.approval("late", expiresAt: "2020-01-01T00:00:00.000Z"), Self.approval("open"),
        ] { socket.stream(request, frame) }
        socket.stream(request, ["type": "complete"])
      default: socket.succeed(request, [:])
      }
    }
    let model = await ChatSessionModelTests.model(host, capabilities: [HostCapability.workerApprovals])
    model.start()
    await eventually("the request") { model.workerApprovals.map(\.id) == ["open"] }
    let ask = try #require(model.workerApprovals.first)
    #expect(ask.decisions == [.allow, .allowForSession, .deny])
    #expect(await model.answer(ask, .deny) == nil)
    let sent = try #require(host.seenRequests.first { $0["method"] == "orchestration.approvalAnswer" })
    #expect(sent["orchestrationContractVersion"] == 1)
    #expect(sent["params"]?["dispatch"] == "d-1")
    #expect(sent["params"]?["reason"] == "Denied by the owner.")
    #expect(model.workerApprovals.isEmpty)
    await model.stopAndClose()
  }

  @Test func aClosedRequestSaysWhoAnswered() throws {
    func receipt(_ outcome: JSONValue, state: String = "answered") -> WorkerReceipt? {
      WorkerReceipt([
        "approval": [
          "approvalId": "a", "state": .string(state), "worker": ["dispatchId": "d-1"],
          "summary": ["title": "Run a command?", "tool": "Bash", "detail": #"{"command":"ls -l"}"#], "outcome": outcome,
        ], "at": "2026-12-24T01:00:05Z", "askedAt": "2026-12-24T01:00:00.000Z", "worker": ["label": "Fix tests"],
      ])
    }
    let denied = try #require(receipt(["by": "coordinator", "decision": "deny", "reason": "no", "reasonDelivered": false]))
    #expect(denied.sentence == .coordinatorDenied && denied.tone == .denied && denied.detail == "ls -l" && denied.reasonWasMessage)
    #expect(denied.closedAt - denied.askedAt == 5000)
    #expect(receipt(["by": "person", "decision": "allow"])?.sentence == .youAllowed)
    #expect(receipt(["by": "person", "decision": nil])?.sentence == .unanswered)
    #expect(receipt(["by": "worker-ended", "decision": nil])?.tone == .closed)
    #expect(receipt(["by": "terminal-only", "decision": nil]) == nil)
    #expect(receipt(nil, state: "open") == nil)
  }

  @Test func aWorkersStateComesFromItsIdentity() {
    let row: JSONValue = ["id": "a", "dispatchId": "d-1", "name": "n", "title": "", "state": "running", "startedAt": 1000]
    func list(_ state: String, _ settlement: JSONValue) -> [DockWorker] {
      DockWorker.list(["revision": 1, "rows": [row], "identities": [["id": "a", "state": .string(state), "settlement": settlement], ["id": "gone"]]])
    }
    let working = list("needs-you", nil)
    #expect(working.map(\.name) == ["n"])
    #expect(working[0].needsYou)
    #expect(!list("unexpected", nil)[0].hasFailed)
    #expect(list("unexpected", "failed")[0].hasFailed)
    #expect(working[0].staysInSight && list("coordinator", nil)[0].staysInSight && !list("running", nil)[0].staysInSight)
  }

  @Test func aPairedServersAskNamesItsAgent() {
    let ask = PairedServerAsk([
      "messageId": "m", "botId": "b", "from": ["label": "x", "sender": ["name": "Codex", "bot": ["name": "Ada"]]], "subject": "Hi", "body": "",
      "kind": "server_access",
    ])
    #expect(ask?.from == "Ada")
    #expect(ask?.words == "Hi")
    #expect(ask?.isServerAccess == true)
  }
}
