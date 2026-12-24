import Foundation
import Testing

@testable import OrcaCore

@Suite struct TaskItemsTests {
  private func repo(_ id: String) -> TaskRepo { TaskRepo(["id": .string(id), "displayName": .string(id)])! }

  private func github(_ number: Int, created: String?, repo id: String = "r", kind: String = "pr", _ extra: [String: JSONValue] = [:])
    -> GitHubWorkItem
  {
    var json: [String: JSONValue] = [
      "number": .number(Double(number)), "title": .string("T\(number)"), "type": .string(kind), "state": "open",
      "url": .string("https://github.com/acme/\(id)/\(kind == "pr" ? "pull" : "issues")/\(number)"),
    ]
    if let created { json["createdAt"] = .string(created + "T00:00:00Z") }
    return GitHubWorkItem(.object(json.merging(extra) { $1 }), repo: repo(id))!
  }

  private func todo(_ id: Int, _ action: String, url: String = "https://gitlab.com/a/b/-/merge_requests/1") -> TaskItem {
    .todo(
      GitLabTodo([
        "id": .number(Double(id)), "actionName": .string(action), "targetUrl": .string(url), "projectPath": "a/b",
        "updatedAt": "2026-01-01T00:00:00Z",
      ])!)
  }

  @Test func forYouShowsEachTaskOnceWithStuckOnesFirst() {
    let stuck = github(1, created: "2026-01-01", ["mergeable": "CONFLICTING"])
    let fine = github(2, created: "2026-02-01")
    let streams = [
      TaskLists.Stream(section: .review, items: [.github(fine)]),
      TaskLists.Stream(section: .mine, items: [.github(github(3, created: "2026-03-01")), .github(fine), .github(stuck)]),
      TaskLists.Stream(section: nil, items: [todo(9, "mentioned"), todo(10, "build_failed")]),
    ]
    let sections = TaskLists.forYou(streams, search: "")
    #expect(sections.map(\.section) == [.review, .mine])
    #expect(sections[0].items.map(\.id) == ["github:r:pr:2"])
    #expect(sections[1].items.map(\.id) == ["github:r:pr:1", "todo:10", "github:r:pr:3"])
    #expect(TaskLists.forYou(streams, search: "t3 R").flatMap(\.items).map(\.id) == ["github:r:pr:3"])
  }

  @Test func otherSourcesWaitForGitHubToReachThem() {
    let github = [github(9, created: "2026-03-01"), github(8, created: "2026-02-01")].map(TaskItem.github)
    func linear(_ id: String, _ day: String) -> TaskItem {
      .linear(TrackerIssue(linear: ["id": .string(id), "identifier": .string(id), "title": "x", "createdAt": .string(day + "T00:00:00Z")])!)
    }
    let others = [linear("A", "2026-01-01"), linear("B", "2026-02-15")]
    #expect(TaskLists.merge(github: github, others: others, githubHasMore: true).map(\.reference) == ["r #9", "B", "r #8"])
    #expect(TaskLists.merge(github: github, others: others, githubHasMore: false).map(\.reference) == ["r #9", "B", "r #8", "A"])
  }

  @Test func rowsPastAnUnfinishedProjectAreHeld() {
    let busy = [github(20, created: "2026-03-02"), github(19, created: "2026-03-01")]
    let quiet = [github(3, created: "2026-03-03", repo: "q"), github(2, created: "2025-01-01", repo: "q")]
    let page = busy + [quiet[0], quiet[1]]
    #expect(TaskLists.ordered(page, lastPage: busy, perRepoLimit: 2, more: true).map(\.number) == [3, 20, 19])
    #expect(TaskLists.ordered(page, lastPage: busy, perRepoLimit: 2, more: false).map(\.number) == [3, 20, 19, 2])
    // No dates to merge two projects by: the order they came in.
    let undated = [github(1, created: nil), github(5, created: nil, repo: "q")]
    #expect(TaskLists.ordered(undated, lastPage: undated, perRepoLimit: 1, more: true) == undated)
  }

  @Test func refreshKeepsLaterPagesAndDropsWhatLeft() {
    let loaded = [9, 8, 7, 6].map { github($0, created: nil) }
    let first = [10, 8].map { github($0, created: nil) }
    #expect(TaskLists.refreshed(loaded, firstPage: first, perRepoLimit: 2).map(\.number) == [10, 8, 7, 6])
    #expect(TaskLists.refreshed(loaded, firstPage: first, perRepoLimit: 3).map(\.number) == [10, 8])
  }

  @Test func qualifiers() {
    #expect(TaskSearch.hasQualifier("fix label:bug") && TaskSearch.hasQualifier("-author:me"))
    #expect(!TaskSearch.hasQualifier("note: later") && !TaskSearch.hasQualifier("login"))
  }

  @Test func workspaceMatchesTheSameRepositoryOnly() throws {
    func worktree(_ id: String, _ url: String?, status: String = "inactive") -> Worktree? {
      var link: [String: JSONValue] = ["provider": "github", "type": "pr", "number": 4]
      if let url { link["url"] = .string(url) }
      return Worktree([
        "worktreeId": .string("r::/\(id)"), "repoId": "r", "repo": "r", "path": .string("/\(id)"), "branch": "b", "displayName": .string(id),
        "status": .string(status), "linkedItems": .array([.object(link)]),
      ])
    }
    let item = TaskItem.github(github(4, created: nil))
    let other = try #require(worktree("other", "https://github.com/else/r/pull/4"))
    let bare = try #require(worktree("bare", nil))
    let exact = try #require(worktree("exact", "https://github.com/ACME/r/pull/4", status: "working"))
    #expect(item.workspace(in: [other]) == nil)
    #expect(item.workspace(in: [other, bare])?.id == bare.id)
    #expect(item.workspace(in: [bare, exact])?.id == exact.id)
  }

  @Test func commentsThreadAndConfirm() throws {
    let comments = [("1", "t"), ("2", nil), ("3", "t")].map { id, thread -> TaskComment in
      var json: [String: JSONValue] = [
        "id": .string(id), "body": "hi\r\n", "viewerDidAuthor": true, "createdAt": "2026-01-01T00:00:00Z",
      ]
      if let thread { json["threadId"] = .string(thread) }
      return TaskComment(.object(json))!
    }
    #expect(TaskComment.threads(comments).map { $0.map(\.id) } == [["1", "3"], ["2"]])
    let sent = try #require(ISO8601DateFormatter().date(from: "2026-01-01T00:02:00Z"))
    #expect(comments[1].confirms("hi", sent: sent, known: []))
    #expect(!comments[1].confirms("hi", sent: sent, known: ["2"]))
    #expect(!comments[1].confirms("hi", sent: sent.addingTimeInterval(600), known: []))
  }

  @Test func aForksIssueNamesItsUpstream() {
    #expect(github(7, created: nil, kind: "issue").repositorySlug?.owner == "acme")
  }
}
