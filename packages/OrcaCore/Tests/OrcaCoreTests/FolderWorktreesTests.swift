import Testing

@testable import OrcaCore

@Suite struct FolderWorktreesTests {
  private func row(_ id: String, _ extra: [String: JSONValue] = [:]) -> Worktree {
    Worktree(.object(["worktreeId": .string(id), "repoId": "r", "displayName": .string(id)].merging(extra) { $1 }))!
  }

  @Test func attachedWorktreesAreEverythingMadeUnderTheFolder() {
    let folder = row("folder:f", ["workspaceKind": "folder-workspace"])
    let inFolder: JSONValue = ["parentWorkspaceKey": "folder:f"]
    let rows = [
      folder, row("late", ["workspaceLineage": inFolder, "createdAt": 9, "isPinned": true]),
      row("early", ["workspaceLineage": inFolder, "createdAt": 1]), row("child", ["parentWorktreeId": "early", "createdAt": 5]),
      row("gone", ["workspaceLineage": inFolder, "isArchived": true]), row("other"),
    ]
    #expect(Worktree.attached(to: folder, in: rows).map(\.id) == ["early", "child", "late"])
    #expect(Worktree.lineage(rows).map(\.entry.id) == ["folder:f", "late", "other"])
  }

  @Test func repositoriesComeFromTheGroupAndItsFolder() {
    let groups: JSONValue = ["groups": [
      ["id": "g", "parentPath": "/code/app/"], ["id": "sub", "parentGroupId": "g"], ["id": "x", "parentPath": "/else"],
    ]]
    func repo(_ id: String, _ extra: [String: JSONValue]) -> JSONValue {
      .object(["id": .string(id), "displayName": .string(id)].merging(extra) { $1 })
    }
    let repos: JSONValue = ["repos": .array([
      repo("inside", ["path": "/code/app/api"]), repo("beside", ["path": "/code/apple"]),
      repo("grouped", ["path": "/far", "projectGroupId": "sub"]), repo("plain", ["path": "/code/app/docs", "kind": "folder"]),
      repo("ssh", ["path": "/code/app/ssh", "connectionId": "box"]),
    ])]
    #expect(HostAPI.folderRepositories(groupId: "g", repos: repos, groups: groups).map(\.id) == ["inside", "grouped"])
    #expect(HostAPI.folderRepositories(groupId: "sub", repos: repos, groups: groups).isEmpty)
  }

  @Test @MainActor func anUnconfirmedCreateIsNeverTakenForAFreshRefusal() {
    let taken = WorkspaceCreateFailure.refused("[worktree_create_exact_name_taken]")
    let setup = WorkspaceCreateFailure.refused("Setup decision required for this repository")
    #expect(FolderWorktreeCreator.outcome(of: taken, unconfirmed: false) == .needsForm)
    #expect(FolderWorktreeCreator.outcome(of: taken, unconfirmed: true) == .maybeCreated)
    #expect(FolderWorktreeCreator.outcome(of: setup, unconfirmed: true) == .needsSetupChoice)
    #expect(FolderWorktreeCreator.outcome(of: WorkspaceCreateFailure.uncertain, unconfirmed: false) == .maybeCreated)
  }
}
