import Foundation

/// The branch's PR or MR, as far as choosing a base needs it.
public struct ReviewBase: Sendable, Equatable {
  public var state: String
  public var baseRefName: String?

  public init(state: String, baseRefName: String?) {
    self.state = state
    self.baseRefName = baseRefName
  }
}

/// What the branch is compared with and rebased onto (source-control-base-ref-resolution.ts, mobile-branch-base-ref.ts).
public struct BranchBase: Sendable, Equatable {
  /// The base PRs and rebases target.
  public var base: String?
  /// What "On this branch" compares with: the base, or the branch's upstream when the desktop is set to.
  public var compare: String?
  /// Set when `compare` is the review's base: what to compare with while the host lacks that ref.
  public var compareFallback: String?

  /// The bases on record: the workspace's own, the project's, and the repo's default.
  struct Saved: Sendable, Equatable {
    var worktree: String?
    var repo: String?
    var fallback: String?

    init(worktree: String? = nil, repo: String? = nil, fallback: String? = nil) {
      self.worktree = Self.clean(worktree)
      self.repo = Self.clean(repo)
      self.fallback = Self.clean(fallback)
    }

    static func clean(_ ref: String?) -> String? {
      guard let ref = ref?.trimmingCharacters(in: .whitespacesAndNewlines), !ref.isEmpty else { return nil }
      return ref
    }
  }

  /// `upstream` is the branch's upstream when the desktop compares with it, else nil.
  init(_ saved: Saved, review: ReviewBase?, upstream: String?, comparesUpstream: Bool) {
    let recorded = saved.worktree ?? saved.repo ?? saved.fallback
    let reviewed = Self.follows(review, worktree: saved.worktree) ? Self.ref(for: review, like: [saved.repo, saved.fallback]) : nil
    // A pinned commit stands in for a review base no known remote can name.
    base = reviewed ?? recorded
    let pinned = saved.worktree ?? saved.repo
    let upstream = Saved.clean(upstream)
    compare = comparesUpstream ? pinned ?? upstream ?? base : base
    let without = comparesUpstream ? pinned ?? upstream ?? recorded : recorded
    compareFallback = without == compare ? nil : without
  }

  /// Whether the repo's default has a say: nothing is on record, or the review's base has to borrow its remote.
  static func needsDefault(_ saved: Saved, review: ReviewBase?) -> Bool {
    guard saved.worktree ?? saved.repo != nil else { return true }
    return follows(review, worktree: saved.worktree) && !targets(saved.repo, branch: Saved.clean(review?.baseRefName) ?? "")
  }

  /// A saved base wins; a commit pinned from a review follows that review's base instead.
  private static func follows(_ review: ReviewBase?, worktree: String?) -> Bool {
    guard let review, Saved.clean(review.baseRefName) != nil else { return false }
    if let worktree { return worktree.count == 40 && worktree.utf8.allSatisfy { Character(UnicodeScalar($0)).isHexDigit } }
    return review.state == "open" || review.state == "draft"
  }

  /// The review's base branch written as the known refs are: the one that already names it, else on the same remote.
  private static func ref(for review: ReviewBase?, like candidates: [String?]) -> String? {
    guard let branch = Saved.clean(review?.baseRefName) else { return nil }
    let known = candidates.compactMap { $0 }
    if let named = known.first(where: { targets($0, branch: branch) }) { return named }
    return known.lazy.compactMap { rewrite($0, branch: branch) }.first
  }

  private static func rewrite(_ ref: String, branch: String) -> String? {
    if ref.hasPrefix("refs/heads/") { return "refs/heads/\(branch)" }
    let prefix = ref.hasPrefix("refs/remotes/") ? "refs/remotes/" : ""
    let rest = ref.dropFirst(prefix.count)
    guard let slash = rest.firstIndex(of: "/"), slash > rest.startIndex else { return nil }
    return "\(prefix)\(rest[..<slash])/\(branch)"
  }

  private static func targets(_ ref: String?, branch: String) -> Bool {
    guard let ref, !branch.isEmpty else { return false }
    if ref.hasPrefix("refs/heads/") { return ref.dropFirst("refs/heads/".count) == branch }
    let remote = ref.hasPrefix("refs/remotes/")
    let short = remote ? ref.dropFirst("refs/remotes/".count) : ref[...]
    if !remote, short == branch { return true }
    guard let slash = short.firstIndex(of: "/"), slash > short.startIndex else { return false }
    return short[short.index(after: slash)...] == branch
  }
}
