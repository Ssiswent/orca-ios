import Testing

@testable import OrcaCore

@Suite struct PullRequestEditTests {
  private func pr() throws -> PullRequestInfo {
    try #require(PullRequestInfo(["number": 7, "title": "Old", "state": "open", "url": "https://x/7"]))
  }
  private func details() throws -> PullRequestDetails {
    try #require(
      PullRequestDetails([
        "item": ["number": 7, "title": "Old"], "body": "b",
        "comments": [
          ["id": 1, "author": "a", "body": "one", "createdAt": "", "url": "", "threadId": "t", "isResolved": false],
          ["id": 2, "author": "a", "body": "two", "createdAt": "", "url": ""],
        ],
      ]))
  }

  @Test(arguments: [
    PullRequestEdit.title("New"), .body("n"), .open(false), .draft(true), .autoMerge(true), .reviewer("ann", requested: true),
    .comment(2, body: "x"), .deleteComment(1), .resolve(thread: "t", true),
  ])
  func showsAtOnceAndGoesBack(_ edit: PullRequestEdit) throws {
    let (before, detailsBefore) = (try pr(), Optional(try details()))
    var (pr, details) = (before, detailsBefore)
    #expect(edit.landed(pr, details) != true)
    edit.apply(&pr, &details)
    #expect(edit.landed(pr, details) == true)
    edit.revert(&pr, &details, to: before, detailsBefore)
    #expect(pr == before && details == detailsBefore)
  }

  @Test func cannotTellADeletedCommentFromAFailedRead() throws {
    var none = try details()
    none.comments = []
    #expect(PullRequestEdit.deleteComment(1).landed(try pr(), none) == nil)
  }
}
