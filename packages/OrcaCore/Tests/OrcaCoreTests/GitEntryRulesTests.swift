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
}
