import Testing

@testable import OrcaCore

struct BranchBaseTests {
  private let stacked = ReviewBase(state: "open", baseRefName: "feature-1")
  private let commit = String(repeating: "a1", count: 20)

  private func resolve(_ saved: BranchBase.Saved, _ review: ReviewBase?, upstream: String? = nil) -> BranchBase {
    BranchBase(saved, review: review, upstream: upstream, comparesUpstream: upstream != nil)
  }

  @Test func theReviewsBaseComesBeforeTheProjects() {
    let base = resolve(.init(repo: "origin/main"), stacked)
    #expect(base.base == "origin/feature-1" && base.compare == "origin/feature-1" && base.compareFallback == "origin/main")
    #expect(resolve(.init(fallback: "refs/remotes/origin/main"), stacked).base == "refs/remotes/origin/feature-1")
    #expect(resolve(.init(repo: "main", fallback: "upstream/main"), stacked).base == "upstream/feature-1")
  }

  @Test func aSavedBaseWinsAndAPinnedCommitFollows() {
    #expect(resolve(.init(worktree: "origin/dev", repo: "origin/main"), stacked).base == "origin/dev")
    let pinned = resolve(.init(worktree: commit, repo: "origin/main"), ReviewBase(state: "merged", baseRefName: "feature-1"))
    #expect(pinned.base == "origin/feature-1" && pinned.compareFallback == commit)
    // No remote to write the base with.
    #expect(resolve(.init(worktree: commit, repo: "main"), stacked).base == commit)
  }

  @Test func aClosedReviewOrOneOnTheSameBaseMovesNothing() {
    #expect(resolve(.init(repo: "origin/main"), ReviewBase(state: "merged", baseRefName: "feature-1")).base == "origin/main")
    let same = resolve(.init(repo: "origin/main"), ReviewBase(state: "draft", baseRefName: "main"))
    #expect(same == resolve(.init(repo: "origin/main"), nil))
  }

  @Test func comparingWithTheUpstreamLeavesTheRebaseTarget() {
    let base = resolve(.init(fallback: "origin/main"), stacked, upstream: "origin/mine")
    #expect(base.base == "origin/feature-1" && base.compare == "origin/mine" && base.compareFallback == nil)
    #expect(resolve(.init(repo: "origin/main"), stacked, upstream: "origin/mine").compare == "origin/main")
  }

  @Test func theDefaultIsReadOnlyWhenItMayDecide() {
    #expect(BranchBase.needsDefault(.init(), review: nil))
    #expect(!BranchBase.needsDefault(.init(repo: "origin/main"), review: nil))
    #expect(BranchBase.needsDefault(.init(repo: "origin/main"), review: stacked))
    #expect(!BranchBase.needsDefault(.init(repo: "origin/feature-1"), review: stacked))
    #expect(!BranchBase.needsDefault(.init(worktree: "origin/dev"), review: stacked))
  }
}
