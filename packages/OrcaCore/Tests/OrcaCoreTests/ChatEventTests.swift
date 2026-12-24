import Testing

@testable import OrcaCore

struct ChatEventTests {
  @Test func readsACIResultFromItsId() throws {
    let id = "orca:pr-event%3Agithub.com%2Facme%2Fweb%2342%3A0123456789abcdef%3A1"
    let body: JSONValue = ["kind": "status", "presentation": "pull-request-event", "tone": "failure", "text": "CI failed", "ciResultAt": 5]
    let event = try #require(CIResultEvent(itemId: id, body))
    #expect(event.repo == "web" && event.number == 42 && event.failed && event.at == 5 && event.shortSha == "0123456")
    #expect(event.pullRequestURL?.absoluteString == "https://github.com/acme/web/pull/42")
    #expect(CIResultEvent(itemId: "orca:other", body) == nil)
  }

  @Test func readsAPiGoalStep() throws {
    func event(_ payload: String) -> PiGoalEvent? {
      PiGoalEvent([
        "kind": "status", "presentation": "pi-goal-event",
        "providerFrame": ["provider": "pi", "kind": "custom:pi-goal-event", "payload": ["head": .string(payload), "byteLength": 1]],
      ])
    }
    let limited = try #require(event(#"{"kind":"budget_limited","objective":" Ship it ","usage":{"tokensUsed":1234,"tokenBudget":2000000}}"#))
    #expect(limited.kind == .budgetLimited && limited.objective == "Ship it" && limited.usage == .tokens(1234, budget: 2_000_000))
    #expect(event(#"{"kind":"complete","usage":{"timeUsedSeconds":61}}"#)?.usage == .seconds(61))
    #expect(event(#"{"kind":"new"}"#) == nil)
    #expect([PiGoalEvent.tokens(999), PiGoalEvent.tokens(1234), PiGoalEvent.tokens(2_000_000)] == ["999", "1.2K", "2M"])
  }

  @Test func readsCodexBrowserCompletion() {
    func body(_ text: String) -> JSONValue { ["role": "assistant", "blocks": [["type": "text", "text": .string(text)]]] }
    #expect(codexBrowserCompletion(itemId: "codex:1", body("::browser-complete{title=\"Checked the page\"}\n")) == "Checked the page")
    #expect(codexBrowserCompletion(itemId: "claude:1", body("::browser-complete{title=\"x\"}")) == nil)
    #expect(codexBrowserCompletion(itemId: "codex:1", body("Done ::browser-complete{title=\"x\"}")) == nil)
  }

  @Test func readsHowAThoughtEnded() {
    func thought(_ state: String?) -> TranscriptItem.Reasoning? {
      var body: [String: JSONValue] = ["kind": "message", "role": "reasoning", "blocks": [], "completedAt": 9]
      if let state { body["state"] = .string(state) }
      return TranscriptItem(["itemId": "r", "body": .object(body)])?.reasoning
    }
    #expect(thought("completed")?.completedAt == 9)
    #expect(thought("interrupted") == .init(isCompleted: false, completedAt: nil))
    #expect(thought(nil) == nil)
  }
}
