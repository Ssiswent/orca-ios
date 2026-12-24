import Testing

@testable import OrcaCore

@Suite struct TaskFolderReviewTests {
  private func checkout(_ path: String, _ changes: [JSONValue] = []) -> JSONValue {
    ["rootPath": .string(path), "displayName": "x", "relativePath": "x", "branch": .null, "changes": .array(changes)]
  }
  private let worktree: JSONValue = [
    "path": "/task/web", "taskFolderRoot": "/task",
    "taskFolderMembers": [
      ["kind": "git", "repoId": "r1", "checkoutPath": "/task/web/"], ["kind": "git", "repoId": "r2", "checkoutPath": "/task/api"],
      ["kind": "folder", "repoId": "r3", "checkoutPath": "/task/docs"],
    ],
  ]

  @Test func namesItsAnchorAndCountsChanges() throws {
    let review = try #require(
      TaskFolderReview(
        worktree: worktree,
        status: [
          "repositories": [
            checkout("/task/api", [["path": "a", "staged": true, "unstaged": true, "untracked": false]]),
            checkout("/task/web/", [["path": "b", "staged": true, "unstaged": false, "untracked": false, "unmerged": true]]),
          ]
        ]))
    #expect(review.anchor == "/task/web/")
    #expect(review.changeCount == 2)
    #expect(review.repoIds == ["r1", "r2"])
    #expect(review.checkouts.map { $0.changes[0].status } == [.stagedAndUnstaged, .conflict])
  }

  @Test func oneCheckoutIsAnOrdinaryWorkspaceUnlessACompanionIsMissing() {
    let status: JSONValue = ["repositories": [checkout("/task/web")]]
    #expect(TaskFolderReview(worktree: worktree, status: status) != nil)
    let alone: JSONValue = [
      "path": "/task/web", "taskFolderRoot": "/task", "taskFolderMembers": [["kind": "git", "checkoutPath": "/task/web"]],
    ]
    #expect(TaskFolderReview(worktree: alone, status: status) == nil)
  }
}
