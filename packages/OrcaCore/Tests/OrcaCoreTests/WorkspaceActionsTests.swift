import Foundation
import Testing

@testable import OrcaCore

@Suite struct WorkspaceActionsTests {
  static func row(_ id: String, _ extra: [String: JSONValue] = [:]) -> Worktree {
    Worktree(.object(["worktreeId": .string(id), "repoId": "r1", "displayName": .string(id)].merging(extra) { $1 }))!
  }

  @Test func quietWorkspacesFoldButASectionKeepsOne() {
    let now: Double = 1_000_000_000_000
    let old = JSONValue.number(now - 72 * 3_600_000)
    let rows = [
      Self.row("busy", ["lastActivityAt": old, "liveTerminalCount": 1]), Self.row("quiet", ["lastActivityAt": old]),
      Self.row("open", ["lastActivityAt": old, "isActive": true]),
      Self.row("parent", ["lastActivityAt": old]),
      Self.row("child", ["lastActivityAt": .number(now), "parentWorktreeId": "parent"]),
    ]
    let split = WorkspaceFold.split(Worktree.lineage(rows), now: now)
    #expect(split.folded.map(\.entry.id) == ["quiet"])
    #expect(split.shown.map(\.entry.id) == ["busy", "open", "parent"])
    let quiet = WorkspaceFold.split(Worktree.lineage([Self.row("a", ["lastActivityAt": old]), Self.row("b", ["lastActivityAt": old])]), now: now)
    #expect(quiet.shown.map(\.entry.id) == ["a"])
    #expect(quiet.folded.map(\.entry.id) == ["b"])
  }

  @Test func listStateNamesWhyNothingShows() {
    func state(_ connection: ConnectionState, loaded: Bool = false, rows: Int = 0, error: String? = nil) -> WorkspaceListState? {
      .select(connection: connection, loaded: loaded, rows: rows, sections: rows, error: error)
    }
    #expect(state(.authFailed, rows: 3) == .authFailed)
    #expect(state(.disconnected) == .unreachable)
    #expect(state(.reconnecting(attempt: 1)) == .loading)
    #expect(state(.reconnecting(attempt: 4)) == .unreachable)
    #expect(state(.reconnecting(attempt: 4), rows: 2) == nil)
    #expect(state(.connected) == .loading)
    #expect(state(.connected, error: "no") == .failed("no"))
    #expect(state(.connected, loaded: true) == .empty)
    #expect(state(.connected, loaded: true, rows: 1) == nil)
  }

  @Test func linksPutReviewsFirstAndDoNotRepeatOldFields() {
    let row = Self.row(
      "a",
      [
        "linkedIssue": 4, "linkedPR": ["number": 12, "state": "open", "title": "Fix", "url": "https://x/pull/12"],
        "linkedLinearIssue": "ENG-1",
        "linkedItems": [
          ["provider": "github", "type": "issue", "number": 4, "title": "Bug"],
          ["provider": "linear", "type": "issue", "number": 0, "linearIdentifier": "ENG-1"],
        ],
      ])
    #expect(row.links.map(\.label) == ["PR #12", "Issue #4", "ENG-1"])
    #expect(row.links[0].title == "Fix")
  }

  @Test func groupHooksAreTrustedUnderTheGroup() {
    let row = Self.row("folder:w1", ["repoId": "folder-workspace:g1"])
    #expect(row.hookTrustId == #"group-hooks:["local","g1"]"#)
    #expect(Self.row("a").hookTrustId == "r1")
  }

  @Test func archiveScriptWaitsForTrust() async throws {
    let trusted = LockedBox<JSONValue>([:])
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "repo.hooks": socket.succeed(request, ["archiveTrust": ["contentHash": "h1", "scriptContent": "rm x"]])
      default: socket.succeed(request, ["ui": ["trustedOrcaHooks": trusted.get()]])
      }
    }
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    let api = HostAPI(connection: connection, clientId: "p")
    guard case .ask(let prompt, _) = await api.archiveHookDecision(for: Self.row("a"), repoIds: ["r1"]) else {
      Issue.record("an untrusted script must ask")
      return
    }
    #expect(prompt.versionOnly == false)
    #expect(await api.archiveHookDecision(for: Self.row("a"), repoIds: ["r1"], approvedHash: "h1") == .run)
    trusted.set(["r1": ["all": ["approvedAt": 1]]])
    #expect(await api.archiveHookDecision(for: Self.row("a"), repoIds: ["r1"]) == .run)
    // The same id on two computers: only this exact script counts.
    guard case .ask(let versioned, _) = await api.archiveHookDecision(for: Self.row("a"), repoIds: ["r1", "r1"]) else {
      Issue.record("repo-wide trust must not cover a second computer")
      return
    }
    #expect(versioned.versionOnly)
  }
}
