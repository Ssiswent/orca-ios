import Foundation
import Testing

@testable import OrcaCore

@Suite struct AgentHistoryScanTests {
  private func session(_ fields: [String: JSONValue] = [:]) -> AgentHistorySession {
    var json: [String: JSONValue] = ["id": "s", "agent": "claude"]
    json.merge(fields) { $1 }
    return AgentHistorySession(.object(json))!
  }

  private func issue(_ kind: String?, _ message: String, host: String? = nil) -> AgentHistoryIssue {
    var json: [String: JSONValue] = ["agent": "claude", "path": "/t", "message": .string(message)]
    if let kind { json["kind"] = .string(kind) }
    if let host { json["executionHostId"] = .string(host) }
    return AgentHistoryIssue(.object(json))!
  }

  private func worktree(_ path: String, repo: String = "r", prior: [String] = []) -> Worktree {
    Worktree([
      "worktreeId": .string("\(repo)::\(path)"), "repoId": .string(repo), "path": .string(path),
      "priorWorktreeIds": .array(prior.map(JSONValue.string)),
    ])!
  }

  private func setup(_ project: String, _ repo: String, _ path: String) -> AgentHistoryProjectSetup {
    AgentHistoryProjectSetup(["projectId": .string(project), "repoId": .string(repo), "path": .string(path)])!
  }

  @Test func onlyKindlessIssuesCountAsSkipped() {
    let issues = [
      issue(nil, "bad json"), issue("host", "unreachable", host: "ssh:a"), issue("host", "unreachable", host: "ssh:a"),
      issue("host", "unreachable", host: "ssh:b"), issue("later-kind", "note"),
    ]
    let empty = AgentHistoryListing(sessions: [], issues: issues)
    #expect(empty.blockingIssue?.executionHostId == "ssh:a")
    #expect(empty.notices.map(\.executionHostId) == ["ssh:b", nil])
    #expect(empty.skipped.map(\.message) == ["bad json"])
    let listed = AgentHistoryListing(sessions: [session()], issues: issues)
    #expect(listed.blockingIssue == nil)
    #expect(listed.notices.count == 3)
  }

  @Test func aWorkspaceKeepsTheFoldersItMovedFrom() {
    let open = worktree(
      "/w/new",
      prior: ["r::/w/old", "r::/w/taken", "other::/w/else", "r::relative", "r::/f::workspace:01234567-89ab-cdef-0123-456789abcdef"])
    let paths = AgentHistoryScope.workspacePaths(open, worktrees: [open, worktree("/w/taken/")])
    #expect(paths == ["/w/new", "/w/old", "/f"])
  }

  @Test func aProjectSpansItsReposAndSetups() {
    let open = worktree("/a")
    let worktrees = [open, worktree("/b", repo: "r2", prior: ["r2::/b-old"]), worktree("/c", repo: "r3")]
    let setups = [setup("p", "r", "/a"), setup("p", "r2", "/b-root"), setup("q", "r3", "/c")]
    #expect(
      AgentHistoryScope.projectPaths(open, worktrees: worktrees, repos: [], setups: setups) == ["/a", "/b", "/b-root", "/b-old"])
    #expect(AgentHistoryScope.projectPaths(open, worktrees: worktrees, repos: [], setups: []) == ["/a"])
  }

  @Test func priorFoldersStopAtTheHostsCap() {
    let open = worktree("/open")
    let others = (0..<62).map { worktree("/w\($0)", prior: ["r::/old\($0)"]) }
    let paths = AgentHistoryScope.projectPaths(open, worktrees: [open] + others, repos: [], setups: [])
    #expect(paths.count == 64)
    #expect(paths.last == "/old0")
  }

  @Test func matchesFoldersNotPrefixes() {
    #expect(AgentHistoryScope.contains(session(["cwd": "/w/app/src"]), paths: ["/w/app/"]))
    #expect(!AgentHistoryScope.contains(session(["cwd": "/w/apple"]), paths: ["/w/app"]))
    #expect(AgentHistoryScope.contains(session(["cwd": "c:\\Work\\App"]), paths: ["C:/work/app"]))
    #expect(AgentHistoryScope.contains(session(), paths: []))
  }

  @Test func leavesOutACountTheHostCannotGive() {
    let acp = session(["agent": "cursor", "filePath": "/h/.cursor/acp-sessions/x/store.db", "messageCount": 0])
    #expect(acp.knownMessageCount == nil)
    #expect(session(["agent": "cursor", "filePath": "/h/chats/store.db", "messageCount": 4]).knownMessageCount == 4)
  }

  @Test func antigravityIdeSessionsContinueFromTheTranscript() {
    let row = { (path: String) in self.session(["agent": "antigravity", "filePath": .string(path)]) }
    #expect(row("/h/.gemini/antigravity-ide/brain/x/t.jsonl").continuesFromTranscript)
    #expect(row("/g/antigravity-acp/brain/x").continuesFromTranscript)
    #expect(!row("/h/.gemini/antigravity-cli/brain/x").continuesFromTranscript)
    #expect(!row("/h/elsewhere/brain/x").continuesFromTranscript)
  }

  @Test func aChatsRowFollowsItsLiveName() {
    let worktree = Worktree([
      "worktreeId": "w", "repoId": "r", "path": "/w",
      "agents": [
        [
          "paneKey": "p", "state": "done", "structuredHostOwned": true, "orcaSessionId": "c",
          "conversationName": "Renamed", "conversationForked": true,
        ]
      ],
    ])!
    let names = AgentHistorySession.chatNames(in: [worktree])
    let row = session(["title": "Old", "structuredSession": ["sessionId": "c", "workspaceId": "w"]]).named(names)
    #expect(row.title == "Renamed")
    #expect(row.forked)
    #expect(session(["title": "Old"]).named(names).title == "Old")
  }

  @Test func resumesInTheWorkspaceThatMovedAway() throws {
    let moved = worktree("/w/new", prior: ["r::/w/old"])
    let target = try session(["cwd": "/w/old/src"]).resumeTarget(worktrees: [moved], repos: [], activeWorktreeId: nil)
    #expect(target.id == moved.id)
  }

  @Test func findsTheRoomOfAMemberThatLeft() {
    let reply: JSONValue = [
      "groups": [
        ["id": "g1", "members": [["botId": "b", "sessionId": "bot-group-member-1"]]],
        ["id": "g2", "members": [], "threads": [["id": "t", "members": [], "formerSessionIds": ["bot-group-member-2"]]]],
      ]
    ]
    #expect(HostAPI.groupRoom(ofSession: "bot-group-member-1", in: reply) == BotGroupRoom(groupId: "g1"))
    #expect(HostAPI.groupRoom(ofSession: "bot-group-member-2", in: reply) == BotGroupRoom(groupId: "g2", threadId: "t"))
    #expect(HostAPI.groupRoom(ofSession: "bot-group-member-3", in: reply) == nil)
  }
}
