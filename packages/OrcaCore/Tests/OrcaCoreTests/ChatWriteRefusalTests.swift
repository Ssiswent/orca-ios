import Testing

@testable import OrcaCore

struct ChatWriteRefusalTests {
  private func said(
    _ code: String, _ details: JSONValue? = nil, _ write: ChatWriteKind, agent: String? = "claude", hasRetry: Bool = false
  ) -> [String] {
    ChatWriteRefusal(code: code, message: "log prose", details: details, write: write)
      .sentences(agent: agent, hasRetry: hasRetry) { $0.capitalized }
      .map { ([String($0.key.dropFirst("session.".count))] + $0.values).joined(separator: "|") }
  }

  @Test func namesTheReasonAndTheNextStep() {
    #expect(
      said("agent_session_operation_invalid", ["reason": "promptPending"], .send)
        == ["writeNotice.promptPending", "writeNotice.notDoneSend", "writeNotice.answerFirst"])
    #expect(said("agent_session_operation_invalid", ["reason": "promptPending"], .clear) == ["writeNotice.clearAfterAnswer"])
    #expect(
      said("agent_session_operation_invalid", ["reason": "turnActive"], .compact)
        == ["writeNotice.agentStillWorking", "writeNotice.runCompactWhenDone"])
    #expect(said("agent_session_already_resolved", nil, .answer) == ["writeNotice.questionChanged"])
  }

  /// A Retry beside the words is the step; any other step is still said.
  @Test func aRetryButtonReplacesOnlyTheRetryStep() {
    let reason: JSONValue = ["reason": "journalUnavailable"]
    #expect(said("agent_session_journal_unreadable", reason, .send, hasRetry: true) == ["writeNotice.historyUnavailable", "writeNotice.notDoneSend"])
    #expect(said("agent_session_journal_unreadable", ["reason": "journalStorageFull"], .send, hasRetry: true).last == "writeNotice.freeDiskSpace")
  }

  @Test func aFailedStartSaysWhatToFix() {
    #expect(
      said("agent_session_operation_invalid", ["reason": "notSignedIn", "account": "system"], .send)
        == ["writeNotice.notDoneSend", "failure.claudeSystemNotSignedIn|claude auth login"])
    #expect(
      said("agent_session_operation_invalid", ["reason": "notSignedIn"], .send, agent: "pi")
        == ["writeNotice.notDoneSend", "failure.interactiveAgentNotSignedIn|Pi|pi|/login", "failure.thenSendAgain"])
    #expect(
      said("structured_agent_session_unsupported", ["agentInstallation": ["agent": "codex", "installedVersion": "0.1.0", "minimumVersion": "0.2.0"]], .send)
        == ["writeNotice.notDoneSend", "failure.cliTooOld|Codex|0.1.0|0.2.0"])
  }

  @Test func anUnknownCodeSaysOnlyThatItDidNotHappen() {
    #expect(said("from_a_newer_host", ["reason": "whatever"], .option) == ["writeNotice.notDoneOption"])
    #expect(said(ChatWriteRefusal.unknownOutcome, nil, .send) == ["writeNotice.outcomeUnknown"])
  }

  @Test func onlyAnAnswerFromBeforeTheMethodRanProvesNothingHappened() {
    #expect(ChatWriteRefusal(RPCError(code: "method_not_found", message: "", data: nil), write: .goal).code == "structured_agent_session_unsupported")
    #expect(ChatWriteRefusal(RPCError(code: "runtime_error", message: "boom", data: nil), write: .goal).code == ChatWriteRefusal.unknownOutcome)
    let named = RPCError(code: "x", message: "", data: ["refusal": ["code": "agent_session_conflict", "details": ["reason": "chatStarting"]]])
    #expect(ChatWriteRefusal(named, write: .send).details?["reason"]?.stringValue == "chatStarting")
  }
}
