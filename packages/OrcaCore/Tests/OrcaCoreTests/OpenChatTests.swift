import Foundation
import Testing

@testable import OrcaCore

@Suite struct OpenChatTests {
  /// A host that answers each method with a result, or refuses it with the code given; asked methods are kept.
  private func api(_ answers: [String: Result<JSONValue, RPCError>]) async -> (HostAPI, LockedBox<[String]>) {
    let asked = LockedBox<[String]>([])
    let host = FakeHost { request, socket in
      guard let method = request["method"]?.stringValue else { return }
      if method.hasPrefix("orchestration.") || method == "agentSession.reveal" || method == "terminal.focus" {
        asked.set(asked.get() + [method])
      }
      switch answers[method] {
      case .success(let result): socket.succeed(request, result)
      case .failure(let error): 
        socket.reply(["id": request["id"] ?? .null, "ok": false, "error": ["code": .string(error.code), "message": "no"]])
      case nil: socket.succeed(request, .null)
      }
    }
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    return (HostAPI(connection: connection, clientId: "phone"), asked)
  }

  private let refused = Result<JSONValue, RPCError>.failure(RPCError(code: "method_not_found", message: "", data: nil))
  private func sender(_ party: JSONValue) -> AgentMail.Sender { AgentMail.Sender(["party": party])! }

  @Test func asksWhereAChatIsBeforeBringingItBack() async throws {
    let (api, asked) = await api([
      "orchestration.partyLocation": .success(["location": ["kind": "chat", "sessionId": "new", "worktreeId": "w"]]),
      "agentSession.reveal": .success(["ok": true, "sessionId": "new", "workspaceId": "w2", "agent": "claude", "readable": true]),
    ])
    guard case .chat("w2", "new") = try await api.openChat("old") else {
      Issue.record("wrong place")
      return
    }
    #expect(asked.get() == ["orchestration.partyLocation", "agentSession.reveal"])
  }

  @Test func anOlderHostIsAskedToBringItBackDirectly() async throws {
    let (api, _) = await api([
      "orchestration.partyLocation": refused,
      "agentSession.reveal": .success(["ok": true, "sessionId": "s", "workspaceId": "w", "agent": "claude", "readable": true]),
    ])
    guard case .chat("w", "s") = try await api.openChat("s") else {
      Issue.record("wrong place")
      return
    }
  }

  @Test func tellsALostChatFromOneNotFound() async throws {
    let (lost, _) = await api(["orchestration.partyLocation": .success(["location": .null, "lost": "chat"])])
    await #expect(throws: ChatOpenFailure(.gone)) { try await lost.openChat("s") }
    let (missing, _) = await api(["orchestration.partyLocation": .success(["location": .null])])
    await #expect(throws: ChatOpenFailure(.unknown)) { try await missing.openChat("s") }
  }

  @Test func aRemovedWorkspaceIsNamed() async throws {
    let (api, _) = await api([
      "orchestration.partyLocation": refused,
      "agentSession.reveal": .success([
        "ok": false, "refusal": ["code": "agent_session_workspace_removed", "details": ["workspaceKind": "folder"]],
      ]),
    ])
    await #expect(throws: ChatOpenFailure(.folderRemoved)) { try await api.openChat("s") }
  }

  @Test func opensASendersTerminal() async throws {
    let (api, asked) = await api([
      "orchestration.partyOpen": refused,
      "orchestration.partyLocation": .success(["location": ["kind": "terminal", "handle": "term_1"]]),
      "terminal.focus": .success(["focus": ["worktreeId": "w"]]),
      "session.tabs.list": .success([
        "tabs": [["id": "t:l", "type": "terminal", "terminal": "term_1", "parentTabId": "t", "leafId": "l", "title": "x"]]
      ]),
    ])
    guard case .terminal("w", "t:l") = try await api.openSender(sender(["address": "term_1"])) else {
      Issue.record("wrong place")
      return
    }
    #expect(asked.get() == ["orchestration.partyOpen", "orchestration.partyLocation", "terminal.focus"])
  }

  @Test func onlySomeSendersHaveAPlace() {
    #expect(!sender(["address": "dispatch:1", "orcaSessionId": "s"]).canOpen)
    #expect(!sender(["address": "run:1"]).canOpen)
    #expect(sender(["address": "run:1", "terminalHandle": "term_1"]).canOpen)
  }
}
