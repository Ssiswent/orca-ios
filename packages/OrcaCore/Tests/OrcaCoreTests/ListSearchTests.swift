import Testing

@testable import OrcaCore

@Suite struct ListSearchTests {
  @Test func matchesPhrasesAccentsAndWordStarts() throws {
    #expect(ListSearch("  ") == nil)
    #expect(try #require(ListSearch("CAFE")).ranges(in: "Le café") == [3..<7])
    let words = try #require(ListSearch("rev eng"))
    #expect(words.ranges(in: "Eng - Reviewer") == [0..<3, 6..<9])
    // A word only counts at a word's start.
    #expect(words.ranges(in: "Eng - Preview") == nil)
    // An unspaced script starts a word anywhere, and breaks the one beside it.
    #expect(try #require(ListSearch("rev 审查")).ranges(in: "代码审查Review") == [2..<7])
  }

  @Test func cutsASnippetToItsFirstMatch() {
    let text = "Look through every open pull request and leave a review"
    let cut = ListSearch.snippet(text, [49..<55])
    #expect(cut.text == "…request and leave a review" && cut.ranges == [21..<27])
    #expect(ListSearch.snippet("short", [1..<2]).text == "short")
  }

  @Test func findsAnAutomationByWhatItsRowDoesNotShow() throws {
    func match(_ query: String) throws -> AutomationSearchMatch? {
      AutomationSearchMatch(
        try #require(ListSearch(query)), name: "Nightly", line: "Daily 9:00 · orca", agent: "Claude", prompt: "Check\nthe flaky tests")
    }
    #expect(try match("night")?.name == [0..<5])
    #expect(try match("orca")?.line == [13..<17])
    let prompt = try #require(try match("flaky"))
    #expect(prompt.snippet == "Check the flaky tests" && prompt.snippetRanges == [10..<15])
    // The agent isn't on the row, so nothing is marked.
    let agent = try #require(try match("claude"))
    #expect(agent.snippet == nil && agent.name.isEmpty && agent.line.isEmpty)
    // Words may span the fields.
    #expect(try match("nightly flaky")?.name == [0..<7])
    #expect(try match("codex") == nil)
  }

  @Test func readsWhetherARunsPaneIsLeft() {
    let scope: JSONValue = ["hostIds": ["local"], "omittedHostIds": []]
    func read(_ reply: JSONValue, limit: Int? = nil) -> (pane: AutomationRunPane, retry: Int?) {
      AutomationRun.pane(reply, tabId: "t", leafId: "l", workspaceId: "w", ptyId: "p", limit: limit)
    }
    func terminal(_ extra: [String: JSONValue]) -> JSONValue {
      .object(["worktreeId": "w", "tabId": "t", "leafId": "l", "ptyId": "p", "connected": true].merging(extra) { $1 })
    }
    #expect(read(["terminals": [terminal([:])]]).pane == .available)
    #expect(read(["terminals": [terminal(["verdict": "unverifiable"])]]).pane == .unverifiable)
    let gone: JSONValue = [
      "terminals": [terminal(["verdict": "exited"])], "hostScope": scope, "totalCount": 1, "truncated": false,
    ]
    #expect(read(gone).pane == .gone)
    // An answer that doesn't say what it covers proves nothing.
    #expect(read(["terminals": []]).pane == .unverifiable)
    let cut: JSONValue = ["terminals": [], "hostScope": scope, "totalCount": 40, "truncated": true]
    #expect(read(cut).retry == 40 && read(cut, limit: 40).retry == nil)
  }

  @Test func readsABlockedAgentsPrompt() {
    #expect(AutomationRun.blockedPrompt("Automation agent is blocked: codex-update-prompt.") == "update-prompt")
    #expect(AutomationRun.blockedPrompt("Automation agent is blocked: trust-workspace") == "trust-workspace")
    #expect(AutomationRun.blockedPrompt("Something else") == nil)
  }
}
