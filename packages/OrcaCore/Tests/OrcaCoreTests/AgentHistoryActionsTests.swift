import Foundation
import Testing

@testable import OrcaCore

@Suite struct AgentHistoryActionsTests {
  private func session(_ fields: [String: JSONValue]) -> AgentHistorySession {
    var json: [String: JSONValue] = ["id": "s", "agent": "claude", "sessionId": "abc", "filePath": "/t.jsonl"]
    json.merge(fields) { $1 }
    return AgentHistorySession(.object(json))!
  }

  private func worktree(_ id: String, _ path: String, host: String? = nil, archived: Bool = false) -> Worktree {
    var json: [String: JSONValue] = [
      "worktreeId": .string(id), "repoId": "r", "path": .string(path), "isArchived": .bool(archived),
    ]
    if let host { json["hostId"] = .string(host) }
    return Worktree(.object(json))!
  }

  @Test func picksTheClosestWorkspaceThatHoldsTheFolder() throws {
    let worktrees = [worktree("root", "/w"), worktree("near", "/w/app"), worktree("other", "/w/apple")]
    let target = try session(["cwd": "/w/app/src"]).resumeTarget(worktrees: worktrees, repos: [], activeWorktreeId: "other")
    #expect(target.id == "near")
  }

  @Test func fallsBackToTheOpenWorkspaceWhenItsOwnIsGone() throws {
    let worktrees = [worktree("gone", "/gone", archived: true), worktree("open", "/open")]
    let target = try session(["cwd": "/gone"]).resumeTarget(worktrees: worktrees, repos: [], activeWorktreeId: "open")
    #expect(target.id == "open")
    #expect(throws: AgentHistoryTargetRefusal.noWorkspace) {
      try session(["cwd": "/gone"]).resumeTarget(worktrees: worktrees, repos: [], activeWorktreeId: nil)
    }
  }

  @Test func staysOnTheComputerThatHoldsTheTranscript() throws {
    let repo = try #require(Repo(["id": "r", "displayName": "R", "connectionId": "my box"]))
    let remote = session(["cwd": "/w", "executionHostId": "ssh:my%20box"])
    #expect(try remote.resumeTarget(worktrees: [worktree("w", "/w")], repos: [repo], activeWorktreeId: nil).id == "w")
    #expect(throws: AgentHistoryTargetRefusal.differentHost) {
      try session(["cwd": "/w"]).resumeTarget(worktrees: [worktree("w", "/w")], repos: [repo], activeWorktreeId: nil)
    }
    #expect(throws: AgentHistoryTargetRefusal.runtimeHosted) {
      try session(["cwd": "/w"]).resumeTarget(
        worktrees: [worktree("w", "/w", host: "runtime:x")], repos: [], activeWorktreeId: "w")
    }
  }

  @Test func resumeLineTakesTheUsersCommandAndArguments() {
    let claude = session(["resumeCommand": "cd '/a b' && claude --resume 'abc'"])
    #expect(
      claude.resumeLine(posix: true, command: "cc", arguments: "--fast", codexHome: nil, movesCodexHome: false)
        == "cd '/a b' && cc --fast --resume 'abc'")
    #expect(
      claude.resumeLine(posix: false, command: "cc", arguments: "--fast", codexHome: nil, movesCodexHome: false)
        == "cd '/a b' && claude --resume 'abc'")
    let codex = session([
      "agent": "codex", "codexHome": "/x/codex-accounts/1/home",
      "resumeCommand": "cd '/a' && CODEX_HOME='/x/codex-accounts/1/home' codex resume 'abc'",
    ])
    #expect(codex.needsCodexHome)
    #expect(
      codex.resumeLine(posix: true, command: nil, arguments: "--yolo", codexHome: "/y", movesCodexHome: true)
        == "cd '/a' && CODEX_HOME='/y' codex resume 'abc'")
    #expect(
      codex.resumeLine(posix: true, command: nil, arguments: nil, codexHome: nil, movesCodexHome: true)
        == "cd '/a' && codex resume 'abc'")
  }

  @Test func launchReceiptsUnderclaim() throws {
    let base: [String: JSONValue] = [
      "outcome": ["kind": "terminal", "handle": "h", "paneKey": "t:l"], "worktreeId": "w",
      "receipt": ["mode": "terminal", "preferred": "structured", "reason": "agent_cli_too_old", "detail": "Too old."],
    ]
    let silent = try AgentLaunchResult(.object(base))
    #expect(!silent.promptDelivered && silent.paneKey == "t:l" && silent.notice == "Too old.")
    let sent = try AgentLaunchResult(.object(base.merging(["prompt": ["outcome": "unconfirmed"]]) { $1 }))
    #expect(sent.promptDelivered)
    let refusal = RPCError(code: "method_not_found", message: "", data: nil)
    #expect(AgentLaunchFailure(refusal, replayed: false) == .unsupported)
    #expect(AgentLaunchFailure(refusal, replayed: true) == .unconfirmed(nil))
  }
}
