import Foundation
import Testing

@testable import OrcaCore

/// A branch the fake host moves along as Create commits and pushes it.
private actor FakeBranch {
  var dirty = true
  var staged = false
  var published = false
  var branch = "feature"
  var movesOnStage = false
  var commitFails = false
  var calls: [String] = []
  var creates: [JSONValue] = []

  init(movesOnStage: Bool = false, commitFails: Bool = false) {
    self.movesOnStage = movesOnStage
    self.commitFails = commitFails
  }

  func answer(_ method: String, _ params: JSONValue?) -> JSONValue {
    if method.hasPrefix("git.") && method != "git.status" && method != "git.branchCompare" || method == "worktree.set" {
      calls.append(method)
    }
    switch method {
    case "git.status":
      return [
        "branch": .string("refs/heads/\(branch)"), "head": "h",
        "entries": dirty ? [["path": "a.ts", "status": "modified", "area": staged ? "staged" : "unstaged"]] : [],
        "upstreamStatus": ["hasUpstream": .bool(published), "ahead": 0, "behind": 0],
      ]
    case "git.bulkStage":
      staged = true
      if movesOnStage { branch = "other" }
    case "git.commit":
      if commitFails { return ["success": false, "error": "lint failed"] }
      dirty = false
      return ["success": true]
    case "git.push": published = params?["publish"] == true
    case "git.branchCompare": return ["summary": ["status": "ready", "commitsAhead": 1, "baseRef": "origin/main"]]
    case "hostedReview.getCreationEligibility":
      return [
        "provider": "github", "canCreate": .bool(!dirty && published), "reviewLookupOutcome": "not_found",
        "blockedReason": dirty ? "dirty" : published ? .null : "no_upstream",
      ]
    case "hostedReview.create":
      creates.append(params ?? .null)
      return ["ok": false, "error": "exists", "existingReview": ["number": 7, "url": "https://x/7"]]
    default: break
    }
    return [:]
  }
}

@Suite struct HostedReviewCreateTests {
  private func intent(_ branch: FakeBranch) async -> HostedReviewCreateIntent {
    let host = FakeHost { request, socket in
      let method = request["method"]?.stringValue ?? ""
      Task { socket.succeed(request, await branch.answer(method, request["params"])) }
    }
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    await waitFor(.connected, on: connection)
    return HostedReviewCreateIntent(
      api: HostAPI(connection: connection, clientId: "c"), worktreeId: "r::/w", branch: "feature", baseRef: "origin/main")
  }

  private let fields = HostedReviewCreateIntent.Fields(title: "T", body: "", base: "main", draft: false)

  @Test func dirtyUnpublishedBranchIsCommittedPublishedAndAdoptsItsReview() async throws {
    let branch = FakeBranch()
    let intent = await intent(branch)
    let created = try await intent.run(
      fields: fields, commitMessage: { "msg" }, didCommit: { #expect($0 == "msg") }, progress: { _ in })
    #expect(created == .init(number: 7, url: "https://x/7", provider: "github", existing: true, linked: true))
    #expect(await branch.calls == ["git.bulkStage", "git.commit", "git.push", "worktree.set"])
    #expect(await branch.creates.first?["head"] == "feature")
  }

  @Test func stopsWhenTheBranchMoves() async throws {
    let branch = FakeBranch(movesOnStage: true)
    let intent = await intent(branch)
    await #expect(throws: HostedReviewCreateFailure.branchChanged) {
      try await intent.run(fields: fields, commitMessage: { "msg" }, didCommit: { _ in }, progress: { _ in })
    }
    #expect(await branch.calls == ["git.bulkStage"])
  }

  @Test func failedCommitKeepsItsOutput() async throws {
    let branch = FakeBranch(commitFails: true)
    let intent = await intent(branch)
    let error = await #expect(throws: HostedReviewCreateFailure.self) {
      try await intent.run(fields: fields, commitMessage: { "msg" }, didCommit: { _ in }, progress: { _ in })
    }
    guard case .commit(let failure) = error else {
      Issue.record("not a commit failure")
      return
    }
    #expect(failure.error == "lint failed" && failure.message == "msg" && failure.staged.map(\.path) == ["a.ts"])
    #expect(await branch.creates.isEmpty)
  }

  @Test func blocks() throws {
    func block(_ fields: [String: JSONValue]) throws -> HostedReviewBlock? {
      try #require(HostedReviewEligibility(.object(["provider": "github"].merging(fields) { $1 }))).block
    }
    #expect(try block(["canCreate": true, "reviewLookupOutcome": "not_found"]) == nil)
    #expect(try block(["canCreate": true]) == .lookupUnconfirmed)
    #expect(try block(["blockedReason": "needs_push", "reviewLookupOutcome": "unavailable"]) == .lookupUnconfirmed)
    #expect(try block(["blockedReason": "existing_review", "reviewLookupOutcome": "found"]) == .existingReview)
    #expect(try block(["blockedReason": "something_new", "reviewLookupOutcome": "not_found"]) == .notReady)
  }

  @Test func baseNames() {
    #expect(HostedReviewBase.branchName("refs/remotes/fork/feature/a") == "feature/a")
    #expect(HostedReviewBase.branchName("origin/main") == "main")
    #expect(HostedReviewBase.branchName("feature/origin/x") == "feature/origin/x")
    let refs = [
      BranchRef(refName: "refs/heads/main", localBranchName: "main"),
      BranchRef(refName: "refs/remotes/origin/main", localBranchName: "main"),
      BranchRef(refName: "refs/heads/origin/odd", localBranchName: "origin/odd"),
    ]
    #expect(HostedReviewBase.options(refs) == ["main"])
  }
}
