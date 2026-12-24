import Foundation
import Testing

@testable import OrcaCore

private let now = 1_800_000_000_000.0
private let hour = 3_600_000.0

private func tab(_ id: String, _ fields: [String: JSONValue] = [:]) -> SessionTab {
  var json: [String: JSONValue] = ["id": .string(id), "type": "terminal", "title": "claude", "terminal": .string("h-\(id)"), "leafId": "l"]
  json.merge(fields) { $1 }
  return SessionTab(.object(json))!
}

private func status(_ state: String, _ more: [String: JSONValue] = [:], ago: Double = 0) -> JSONValue {
  .object(
    ["agentType": "claude", "state": .string(state), "updatedAt": .number(now - ago), "stateStartedAt": .number(now - ago)]
      .merging(more) { $1 })
}

@Suite struct SessionTabRowsTests {
  @Test func namesPanesAsTheDesktopDoes() {
    let chat = SessionTab(["id": "c", "type": "agent-session", "title": "", "sessionId": "abc", "agent": "claude"])!
    // sha256("abc")
    #expect(chat.paneKey == "structured-agent-session-abc:ba7816bf-8f01-4fea-a141-40de5dae2223")
    #expect(PaneKey(chat.paneKey!)?.chatSessionId == "abc")
    let pane = tab("p2", ["parentTabId": "t", "leafId": "two"])
    #expect(pane.paneKey == "t:two")
    var tabs = SessionTabs()
    tabs.tabs = [tab("p1", ["parentTabId": "t", "leafId": "one"]), pane, chat]
    #expect(tabs.agentTab(sessionId: nil, paneKey: "t:two")?.id == "p2")
    #expect(tabs.agentTab(sessionId: nil, paneKey: "t:gone") == nil)
    #expect(tabs.agentTab(sessionId: nil, paneKey: chat.paneKey)?.id == "c")
  }

  @Test func readsStatusAndAsks() {
    let question = tab("a", ["agentStatus": status("waiting", ["interactivePrompt": #"{"questions":[{"question":"Which  one?"}]}"#])])
    #expect(question.ask(now: now) == .question("Which one?"))
    let approval = tab("b", ["agentStatus": status("waiting", ["interactivePrompt": #"{"approval":{"tool":"Bash","summary":"ls"}}"#])])
    #expect(approval.ask(now: now) == .allow(tool: "Bash", detail: "ls"))
    let blocked = tab("c", ["agentStatus": status("blocked", ["toolName": "Edit", "toolInput": "a.swift"])])
    #expect(blocked.ask(now: now) == .allow(tool: "Edit", detail: "a.swift"))
    #expect(tab("d", ["agentStatus": status("waiting", ["toolName": "Edit"])]).ask(now: now) == nil)
    #expect(tab("e", ["agentStatus": status("working", ["restoredUnconfirmed": true])]).state(now: now) == nil)
    #expect(blocked.stop(now: now) == .waiting)
    #expect(tab("f", ["agentStatus": status("done")]).stop(now: now) == nil)
  }

  @Test func tellsAnAgentsTabFromTheShellItLeft() {
    #expect(!tab("a", ["title": "zsh", "agentStatus": status("done")]).holdsAgent)
    #expect(tab("a", ["title": "zsh", "agentStatus": status("working")]).holdsAgent)
    #expect(!tab("a", ["title": "zsh"]).holdsAgent)
    #expect(tab("a", ["title": "✳ Fix build", "launchAgent": "claude"]).plainTitle == "Fix build")
    #expect(tab("a", ["title": "~/code/my app"]).titleIsPath)
    #expect(!tab("a", ["title": "Pull Request #1 · owner/repo"]).titleIsPath)
  }

  @Test func splitsAreOneEntryWithTheMostUrgentState() {
    let tabs = [
      tab("p1", ["parentTabId": "t", "leafId": "one", "agentStatus": status("working")]), tab("x"),
      tab("p2", [
        "parentTabId": "t", "leafId": "two", "agentStatus": status("waiting"), "parentLayout": ["activeLeafId": "two"],
      ]),
    ]
    let entries = tabs.entries(now: now)
    #expect(entries.map(\.id) == ["t", "x"])
    #expect(entries[0].group == .needsYou)
    #expect(entries[0].defaultPane.id == "p2")
    #expect(tabs.desktopCount == 2)
    var last: [String: String] = [:]
    #expect(tabs.neighbor(of: "x", step: 1, lastPane: &last)?.id == "p2")
    #expect(tabs.neighbor(of: "p1", step: -1, lastPane: &last)?.id == "x")
    #expect(tabs.neighbor(of: "x", step: -1, lastPane: &last)?.id == "p1")
    #expect([tab("only")].neighbor(of: "only", step: 1, lastPane: &last) == nil)
  }

  @Test func bulkCloseKeepsPinnedUnsavedAndItsOwnSplit() {
    let tabs = [
      tab("p1", ["parentTabId": "t"]), tab("p2", ["parentTabId": "t"]), tab("pin", ["isPinned": true]),
      SessionTab(["id": "doc", "type": "markdown", "title": "a", "relativePath": "a.md", "isDirty": true])!, tab("x"),
    ]
    #expect(tabs.closableOthers(than: "p1").map(\.id) == ["x"])
    #expect(tabs.closableOthers(than: "gone").isEmpty)
  }

  @Test func finishedAndOlder() {
    let done = tab("done", ["agentStatus": status("done", ago: 30 * hour)])
    let unread = tab("unread", ["agentStatus": status("done", ago: 30 * hour), "unread": true])
    let shell = tab("shell", ["title": "zsh", "agentStatus": status("done", ago: 30 * hour)])
    let some = [done, unread, shell]
    #expect(some.finished(now: now, shown: nil).map(\.id) == ["done"])
    #expect(some.finished(now: now, shown: "done").isEmpty)
    #expect(some.older(now: now, shown: nil).isEmpty)
    let many = some + (0..<7).map { tab("t\($0)") }
    #expect(many.older(now: now, shown: nil) == ["done"])
    #expect(many.older(now: now, shown: "done").isEmpty)
  }

  @Test func otherWorkspacesPutWaitingFirst() {
    func workspace(_ id: String, at: Double, agents: [JSONValue] = [], _ more: [String: JSONValue] = [:]) -> Worktree {
      Worktree(.object(["worktreeId": .string(id), "repoId": "r", "repo": "r", "displayName": .string(id), "lastActivityAt": .number(at), "agents": .array(agents)].merging(more) { $1 }))!
    }
    let waiting: JSONValue = ["paneKey": "t:l", "state": "waiting", "updatedAt": .number(now), "stateStartedAt": .number(now)]
    let rows = OtherWorkspace.rows(
      [
        workspace("here", at: 9), workspace("old", at: 1), workspace("asks", at: 0, agents: [waiting]), workspace("new", at: 8),
        workspace("mid", at: 5), workspace("far", at: 10, ["hostId": "runtime:x"]),
      ], current: "here", now: now)
    #expect(rows.map(\.name) == ["asks", "new", "mid"])
    #expect(rows[0].waiting?.paneKey == "t:l" && rows[0].activityAt == nil)
  }
}
