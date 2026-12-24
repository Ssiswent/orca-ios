import Testing

@testable import OrcaCore

@Suite struct GitEntryRulesTests {
  private func entry(_ fields: [String: JSONValue]) throws -> GitStatusEntry {
    try #require(GitStatusEntry(.object(["path": "src/new.swift", "area": "unstaged"].merging(fields) { $1 })))
  }

  @Test func conflictsOfferWhatTheirKindAllows() throws {
    #expect(try entry(["conflictStatus": "unresolved", "conflictKind": "both_modified"]).conflictResolutions == [.markResolved])
    #expect(
      try entry(["conflictStatus": "unresolved", "conflictKind": "deleted_by_us"]).conflictResolutions
        == [.keepFile, .keepDeletion])
    #expect(
      try entry(["status": "deleted", "conflictStatus": "unresolved", "conflictKind": "both_deleted"]).conflictResolutions
        == [.keepDeletion])
    #expect(try entry(["conflictStatus": "resolved_locally", "conflictKind": "both_modified"]).conflictResolutions.isEmpty)
    #expect(try entry(["conflictStatus": "unresolved", "conflictKind": "both_modified"]).canStage == false)
  }

  @Test func unstagingARenameSendsBothPaths() throws {
    let renamed = try entry(["area": "staged", "status": "renamed", "oldPath": "src/old.swift"])
    #expect(renamed.unstagePaths == ["src/new.swift", "src/old.swift"])
    #expect(try entry(["area": "staged"]).unstagePaths == ["src/new.swift"])
  }

  @Test func submoduleRowsWithOnlyInnerChangesStayPut() throws {
    let inner = try entry(["submodule": ["commitChanged": false]])
    #expect(!inner.canStage && !inner.canDiscard)
    let moved = try entry(["submodule": ["commitChanged": true, "restoreRecurses": true]])
    #expect(moved.canStage && moved.canDiscard)
  }

  @Test func branchCompareKeepsFilesInNameOrder() throws {
    let compare = try #require(
      GitBranchCompareSummary([
        "summary": ["baseRef": "refs/remotes/origin/main", "status": "ready", "headOid": "a", "mergeBase": "b"],
        "entries": [["path": "a/z.txt", "status": "added"], ["path": "z/a.txt", "status": "modified"]],
      ]))
    #expect(compare.baseName == "main")
    #expect(compare.canOpenFiles)
    #expect(compare.files.map(\.path) == ["z/a.txt", "a/z.txt"])
  }

  @Test func commitFailuresSayWhatStoppedThem() {
    let lint = CommitFailure(
      error: "npm warn Unknown env config\r\n\u{1B}[31m✖ eslint --fix\u{1B}[0m\n  3:1 error", message: "x", staged: [])
    #expect(lint.summary == "Lint failed during commit.")
    #expect(lint.hasDetails)
    #expect(lint.details.contains("✖ eslint --fix\n"))
    let hook = CommitFailure(error: "husky - pre-commit script failed (code 1)", message: "x", staged: [])
    #expect(hook.summary == "Pre-commit hook failed.")
    let plain = CommitFailure(error: "  Author identity unknown\n", message: "x", staged: [])
    #expect(plain.summary == "Author identity unknown")
    #expect(!plain.hasDetails)
    #expect(CommitFailure(error: "", message: "x", staged: []).summary == "Commit failed.")
    #expect(SourceControlPrompts.fixCommit(failure: lint).contains("Staged files at failure time (0):"))
  }

  @Test func aRebasedBranchReplacesItsRemote() {
    let rebased = GitUpstreamStatus([
      "hasUpstream": true, "ahead": 2, "behind": 2, "behindCommitsArePatchEquivalent": true,
    ])
    #expect(rebased?.needsForcePush == true)
    #expect(GitUpstreamStatus(["hasUpstream": true, "ahead": 2, "behind": 2])?.needsForcePush == false)
  }
}

@Suite struct CompactFolderTests {
  @Test func aFolderHoldingOnlyAFolderSharesItsRow() {
    let main = FileDirEntry(name: "main", isDirectory: true)
    #expect(FilePaths.onlyFolder(in: [main], hasMore: false) == "main")
    #expect(FilePaths.onlyFolder(in: [FileDirEntry(name: "node_modules", isDirectory: true), main], hasMore: false) == "main")
    #expect(FilePaths.onlyFolder(in: [main], hasMore: true) == nil)
    #expect(FilePaths.onlyFolder(in: [main, FileDirEntry(name: "a.txt", isDirectory: false)], hasMore: false) == nil)
    #expect(FilePaths.onlyFolder(in: [FileDirEntry(name: "loop", isDirectory: true, isSymlink: true)], hasMore: false) == nil)
    #expect(FilePaths.onlyFolder(in: [], hasMore: false) == nil)
  }
}
