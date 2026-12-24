import Testing

@testable import OrcaCore

@Suite struct ConversationMovesTests {
  private func terminal(_ agent: String, orchestration: JSONValue = .null) -> JSONValue {
    [
      "id": "t", "type": "terminal", "terminal": "h1", "parentTabId": "p",
      "agentStatus": [
        "agentType": .string(agent), "paneKey": "p:l", "providerSession": ["id": "c1"], "orchestration": orchestration,
      ],
    ]
  }

  @Test func namesTheConversationATerminalHolds() throws {
    let tab = try #require(SessionTab(terminal("pi")))
    #expect(tab.conversation?.sessionId == "c1" && tab.conversation?.paneKey == "p:l" && tab.parentTabId == "p")
    #expect(SessionTab(terminal("pi", orchestration: ["dispatchStatus": "running"]))?.conversation == nil)
    #expect(SessionTab(terminal("pi", orchestration: ["dispatchStatus": "completed"]))?.conversation != nil)
    #expect(SessionTab(terminal("gemini"))?.conversation == nil)
  }

  @Test func closesOnlyThisConversationsAgent() throws {
    let source = try #require(SessionTab(terminal("antigravity"))?.conversation)
    #expect(source.holder(["childProcessEvidence": "children", "foregroundProcess": "/usr/local/bin/agy"]) == .agent)
    #expect(source.holder(["childProcessEvidence": "children", "foregroundProcess": "vim"]) == .other("vim"))
    #expect(source.holder(["childProcessEvidence": "children", "foregroundProcess": .null]) == .unknown)
    #expect(source.holder(["childProcessEvidence": "no-children", "foregroundProcess": "zsh"]) == .shell)
    #expect(source.holder(["childProcessEvidence": "unverifiable"]) == .unknown)
    #expect(source.holder(["verdict": "unverifiable", "hasChildProcesses": false]) == .unknown)
    #expect(TerminalConversation.agent(process: "codex-aarch64-apple-darwin") == "codex")
  }

  @Test func onlyAProvenRefusalSaysNothingOpened() {
    #expect(
      ChatCreateFailure(code: "structured_agent_session_unsupported", message: "no", reason: nil, beforeCommit: false)
        == .refused(message: "no", reason: nil))
    #expect(
      ChatCreateFailure(code: "agent_session_identity_required", message: "m", reason: "transcriptNotFound", beforeCommit: true)
        == .refused(message: "m", reason: "transcriptNotFound"))
    #expect(
      ChatCreateFailure(code: "agent_session_identity_required", message: "m", reason: "transcriptNotFound", beforeCommit: false)
        == .unconfirmed("m"))
    #expect(ChatCreateFailure(code: "runtime_error", message: "m", reason: nil, beforeCommit: true) == .unconfirmed("m"))
  }
}
