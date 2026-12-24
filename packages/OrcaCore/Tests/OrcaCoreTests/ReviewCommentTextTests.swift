import Testing

@testable import OrcaCore

@Suite struct ReviewCommentTextTests {
  @Test func severityComesFromTheEmphasisedWord() {
    #expect(ReviewCommentSeverity(body: "_⚠️ Potential issue_ | _🟠 Major_\n\nThe lock leaks") == .major)
    #expect(ReviewCommentSeverity(body: "**Critical:** drops errors") == .critical)
    #expect(ReviewCommentSeverity(body: "_🧹 Nitpick_") == .trivial)
    #expect(ReviewCommentSeverity(body: "The **majority** of callers") == nil)
    #expect(ReviewCommentSeverity(body: "A major change") == nil)
  }

  @Test func previewDropsLabelsAndMarkup() {
    func preview(_ body: String) -> ReviewCommentPreview { .init(body: body, hidingSeverity: true) }
    #expect(preview("_⚠️ Potential issue_ | _🟠 Major_\n\n**The lock leaks.**\n\nSee `run()`.") == .text("The lock leaks. See run()."))
    #expect(preview("**Critical:** The handler drops errors") == .text("The handler drops errors"))
    #expect(preview("**Major** — **Title**\nbody") == .text("Title body"))
    #expect(preview("```suggestion\nlet x = 1\n```") == .suggestion)
    #expect(preview("```swift\nlet x = 1\n```") == .wordless)
    #expect(preview("Hi\n<details><summary>Log</summary>\nlong\n</details>") == .text("Hi"))
  }

  @Test func hunkLinesNumberBackFromTheAnchor() throws {
    let comment = try #require(
      PullRequestComment([
        "id": 1, "line": 12, "startLine": 11, "side": "RIGHT", "diffHunk": "@@ -9,3 +9,4 @@\n a\n b\n-old\n+new\n c",
      ]))
    let lines = ReviewHunkLine.lines(of: comment)
    #expect(lines.map(\.number) == [11, 12])
    #expect(lines.map(\.text) == ["new", "c"])
  }
}

@Suite struct GitLabMergeRequestTests {
  private func review(_ fields: [String: JSONValue]) throws -> PullRequestInfo {
    try #require(
      PullRequestInfo(
        gitLab: .object(
          ["provider": "gitlab", "number": 7, "title": "T", "state": "open", "url": "u", "status": "success", "updatedAt": ""]
            .merging(fields) { $1 })))
  }

  @Test func mergeStateFollowsGitLabsOwnStatus() throws {
    #expect(try PullRequestMergeState(review(["mergeable": "MERGEABLE"])).directMergeAvailable)
    let blocked = try PullRequestMergeState(review(["mergeable": "UNKNOWN", "mergeStateStatus": "discussions_not_resolved"]))
    #expect(blocked.kind == "unresolved_threads" && !blocked.directMergeAvailable && blocked.autoMergeAction == nil)
    #expect(try review(["mergeStateStatus": "conflict"]).hasConflicts)
    #expect(try review([:]).label == "!7" && review([:]).mergeMethods.defaultMethod == "merge")
  }

  @Test func detailsReadIntoThePullRequestModel() throws {
    let json: JSONValue = [
      "item": ["number": 7, "title": "T"], "body": "B",
      "comments": [
        ["id": 1, "author": "a", "body": "x", "threadId": "t1"],
        ["id": 2, "author": "b", "body": "y", "threadId": "t2", "isResolved": false],
      ],
      "reviewers": [["username": "Ann"], ["username": "bob"]],
      "approvalState": ["approvalsLeft": 1, "approvedBy": [["username": "ann"]]],
      "pipelineJobs": [
        ["id": 5, "name": "unit", "stage": "test", "status": "failed"],
        ["id": 6, "name": "lint", "stage": "", "status": "failed", "allowFailure": true],
        ["id": 8, "name": "deploy", "stage": "ship", "status": "manual"],
      ],
    ]
    let details = try #require(PullRequestDetails(gitLab: json))
    #expect(details.comments.map(\.threadId) == [nil, "t2"])
    #expect(details.reviewRequests.map(\.login) == ["bob"] && details.latestReviews.map(\.login) == ["ann"])
    let checks = PullRequestDetails.gitLabChecks(json)
    #expect(checks.map(\.name) == ["test: unit", "lint", "ship: deploy"])
    #expect(checks.map(\.outcome) == [.failed, .neutral, .neutral])
  }

  @Test func checkFailureSkipsTheRunnersOwnLine() {
    let details = PullRequestCheckRunDetails([
      "annotations": [
        ["annotationLevel": "failure", "message": "Process completed with exit code 1.", "path": ".github"],
        ["annotationLevel": "failure", "message": "expected 2", "path": "a.ts", "startLine": 4],
      ],
      "jobs": [["name": "ok", "conclusion": "success"], ["name": "bad", "conclusion": "failure", "logTail": "boom"]],
    ])
    #expect(details.failure?.locator == "a.ts:4")
    #expect(details.jobs.map(\.name) == ["bad"])
  }
}
