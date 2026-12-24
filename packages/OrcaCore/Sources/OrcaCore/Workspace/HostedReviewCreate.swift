import Foundation

/// Where Create is, for the line under its form (hosted-review-copy.ts).
public enum HostedReviewCreateStep: Sendable, Equatable {
  case fastForwarding, staging, generatingMessage, committing, publishing, pushing, forcePushing, creating
}

/// Why Create stopped before the review was made.
public enum HostedReviewCreateFailure: Error, Sendable, Equatable {
  case branchChanged
  case unresolvedConflicts
  case nothingStaged
  case messageNotGenerated
  /// Someone typed a commit message while one was being written; theirs is read before it is used.
  case reviewCommitMessage
  case commit(CommitFailure)
  case blocked(HostedReviewBlock, provider: String)
  /// A git step the host refused; `message` is its reason, empty when it gave none.
  case step(HostedReviewCreateStep, message: String)
  /// The host refused the review itself; `reason` is its code, when it sends one.
  case refused(message: String, reason: String?, pushed: Bool)
}

/// What keeps a branch from opening a review (mobile-pr-create.ts getMobilePrCreateBlockMessage).
public enum HostedReviewBlock: Sendable, Equatable {
  /// The host couldn't check whether the branch already has one.
  case lookupUnconfirmed
  case dirty, detachedHead, defaultBranch, noUpstream, needsSync, authRequired, unsupportedProvider, existingReview
  case forkHeadUnsupported, baseNotOnRemote, notReady
}

extension HostedReviewEligibility {
  /// Nil when Create can go ahead, pushing first or not.
  public var block: HostedReviewBlock? {
    if reviewLookupOutcome == "unavailable" { return .lookupUnconfirmed }
    if canCreate || needsPush, blockedReason != "existing_review" {
      // A host that predates the lookup outcome can't rule out a review it didn't find.
      return reviewLookupOutcome == nil ? .lookupUnconfirmed : nil
    }
    return switch blockedReason {
    case "dirty": .dirty
    case "detached_head": .detachedHead
    case "default_branch": .defaultBranch
    case "no_upstream": .noUpstream
    case "needs_sync": .needsSync
    case "auth_required": .authRequired
    case "unsupported_provider": .unsupportedProvider
    case "existing_review": .existingReview
    case "fork_head_unsupported": .forkHeadUnsupported
    case "base_not_on_remote": .baseNotOnRemote
    default: .notReady
    }
  }

  public var supportsDraft: Bool { provider != "bitbucket" }

  /// Create can commit, publish or sync the branch into shape itself (source-control-create-review-intent.ts).
  public func canPrepare(
    stagedCount: Int, hasStageableChanges: Bool, hasUnresolvedConflicts: Bool, upstream: GitUpstreamStatus?, commitsAhead: Int?
  ) -> Bool {
    if hasUnresolvedConflicts || canCreate || !isSupported { return false }
    if reviewLookupOutcome == "unavailable", defaultBaseRef == nil { return false }
    let hasChanges = stagedCount > 0 || hasStageableChanges
    switch blockedReason {
    case "dirty": return hasChanges
    case "no_upstream": return hasChanges || (commitsAhead ?? 0) > 0
    case "needs_push": return true
    // A diverged branch is synced by hand; one only behind is fast-forwarded.
    case "needs_sync": return upstream?.needsForcePush == true || upstream?.isBehindOnly == true
    default: return false
    }
  }

  /// The push or pull the branch still needs, or nil when there is none to make.
  func remoteStep(upstream: GitUpstreamStatus?, commitsAhead: Int?) -> HostedReviewCreateStep? {
    if canCreate { return nil }
    switch blockedReason {
    case "no_upstream": return (commitsAhead ?? 0) > 0 ? .publishing : nil
    case "needs_push": return .pushing
    case "needs_sync":
      if upstream?.needsForcePush == true { return .forcePushing }
      return upstream?.isBehindOnly == true ? .fastForwarding : nil
    default: return nil
    }
  }
}

/// A review's base as the provider's API names it (hosted-review-refs.ts).
public enum HostedReviewBase {
  public static func branchName(_ ref: String) -> String {
    let ref = ref.trimmingCharacters(in: .whitespaces)
    if ref.hasPrefix("refs/heads/") { return String(ref.dropFirst("refs/heads/".count)) }
    if ref.hasPrefix("refs/remotes/") {
      let rest = ref.dropFirst("refs/remotes/".count)
      return rest.firstIndex(of: "/").map { String(rest[rest.index(after: $0)...]) } ?? String(rest)
    }
    for remote in ["origin/", "upstream/"] where ref.hasPrefix(remote) { return String(ref.dropFirst(remote.count)) }
    return ref
  }

  /// Search results as branch names, once each. A branch whose own name starts like a remote is left out: the
  /// create call would read it as that remote's branch.
  public static func options(_ refs: [BranchRef]) -> [String] {
    var seen = Set<String>()
    return refs.compactMap { ref in
      let local = ref.localBranchName.trimmingCharacters(in: .whitespaces)
      let name = local.isEmpty || local.hasPrefix("refs/") ? branchName(ref.refName) : local
      guard !name.isEmpty, branchName(name) == name, seen.insert(name).inserted else { return nil }
      return name
    }
  }
}

/// Create from the form to an open review: the branch is committed, published and synced on the way
/// (mobile-hosted-review-create-intent-runner.ts).
public struct HostedReviewCreateIntent: Sendable {
  public struct Fields: Sendable, Equatable {
    public var title: String
    public var body: String
    public var base: String
    public var draft: Bool

    public init(title: String, body: String, base: String, draft: Bool) {
      self.title = title
      self.body = body
      self.base = base
      self.draft = draft
    }
  }

  public struct Created: Sendable, Equatable {
    public var number: Int?
    public var url: String
    public var provider: String
    /// The branch already had this one open.
    public var existing: Bool
    /// False when the review is up but the workspace couldn't be linked to it.
    public var linked: Bool
  }

  let api: HostAPI
  let worktreeId: String
  let branch: String
  let baseRef: String?

  /// `baseRef`: what the branch is counted against when it has yet to be published.
  public init(api: HostAPI, worktreeId: String, branch: String, baseRef: String?) {
    self.api = api
    self.worktreeId = worktreeId
    self.branch = branch
    self.baseRef = baseRef
  }

  /// `commitMessage` answers what the commit box holds now, `didCommit` hears what was committed.
  public func run(
    fields: Fields, commitMessage: @Sendable () async -> String, didCommit: @Sendable (String) async -> Void,
    progress: @Sendable (HostedReviewCreateStep) async -> Void
  ) async throws -> Created {
    var status = try await readStatus()
    // Behind only: caught up first, so the new commit doesn't diverge it.
    if status.upstream?.isBehindOnly == true {
      await progress(.fastForwarding)
      try await step(.fastForwarding) { try await api.gitFastForward(worktreeId: worktreeId) }
      status = try await readStatus()
    }
    if !status.entries.isEmpty {
      status = try await commitChanges(status, commitMessage: commitMessage, didCommit: didCommit, progress: progress)
    }

    var eligibility = try await readEligibility(status, base: fields.base)
    var pushed = false
    for _ in 0..<2 {
      var ahead: Int?
      if eligibility.blockedReason == "no_upstream", let baseRef {
        ahead = try? await api.gitBranchCompare(worktreeId: worktreeId, baseRef: baseRef)?.commitsAhead
      }
      guard let remote = eligibility.remoteStep(upstream: status.upstream, commitsAhead: ahead) else { break }
      await progress(remote)
      try await step(remote) {
        switch remote {
        case .fastForwarding: try await api.gitFastForward(worktreeId: worktreeId)
        default:
          try await api.gitPush(
            worktreeId: worktreeId, publish: remote == .publishing, forceWithLease: remote == .forcePushing)
        }
      }
      if remote != .fastForwarding { pushed = true }
      status = try await readStatus()
      eligibility = try await readEligibility(status, base: fields.base)
    }
    if let block = eligibility.block { throw HostedReviewCreateFailure.blocked(block, provider: eligibility.provider) }
    if eligibility.needsPush {
      await progress(.pushing)
      try await step(.pushing) { try await api.gitPush(worktreeId: worktreeId) }
      pushed = true
    }

    await progress(.creating)
    let provider = eligibility.provider
    let reply = try await api.createHostedReview(
      worktreeId: worktreeId, provider: provider, base: fields.base, head: branch, title: fields.title, body: fields.body,
      draft: fields.draft && eligibility.supportsDraft)
    let number: Int?
    let url: String
    let existing: Bool
    switch reply {
    case .created(let made, let link): (number, url, existing) = (made, link, false)
    case .existing(let found, let link): (number, url, existing) = (found, link, true)
    case .refused(let message, let reason):
      throw HostedReviewCreateFailure.refused(message: message, reason: reason, pushed: pushed)
    }
    var linked = true
    if let number {
      do {
        try await api.setLinkedPullRequest(
          worktreeId: worktreeId, number: number, provider: provider, baseRef: fields.base.trimmingCharacters(in: .whitespaces))
      } catch { linked = false }
    }
    return Created(number: number, url: url, provider: provider, existing: existing, linked: linked)
  }

  private func commitChanges(
    _ before: GitStatus, commitMessage: @Sendable () async -> String, didCommit: @Sendable (String) async -> Void,
    progress: @Sendable (HostedReviewCreateStep) async -> Void
  ) async throws -> GitStatus {
    var status = before
    if status.entries.contains(where: { $0.conflictStatus == "unresolved" }) { throw HostedReviewCreateFailure.unresolvedConflicts }
    let paths = status.entries.filter(\.canStage).map(\.path)
    if !paths.isEmpty {
      await progress(.staging)
      try await step(.staging) { try await api.gitStage(worktreeId: worktreeId, paths: paths) }
      status = try await readStatus()
    }
    let staged = status.entries.filter { $0.area == .staged }
    if staged.isEmpty { throw HostedReviewCreateFailure.nothingStaged }

    var message = await commitMessage().trimmingCharacters(in: .whitespacesAndNewlines)
    if message.isEmpty {
      await progress(.generatingMessage)
      guard let generated = try? await api.generateCommitMessage(worktreeId: worktreeId) else {
        throw HostedReviewCreateFailure.messageNotGenerated
      }
      guard await commitMessage().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw HostedReviewCreateFailure.reviewCommitMessage
      }
      message = generated
    }

    await progress(.committing)
    let refusal: String?
    do {
      let outcome = try await api.gitCommit(worktreeId: worktreeId, message: message)
      refusal = outcome.success ? nil : outcome.error ?? ""
    } catch let error as RPCError {
      refusal = error.message
    }
    if let refusal {
      // A hook may have rewritten files on its way to failing; staged again, a retry commits what it wrote.
      if let after = try? await readStatus() {
        let rewritten = after.entries.filter(\.canStage).map(\.path)
        if !rewritten.isEmpty { try? await api.gitStage(worktreeId: worktreeId, paths: rewritten) }
      }
      throw HostedReviewCreateFailure.commit(CommitFailure(error: refusal, message: message, staged: staged))
    }
    await didCommit(message)
    return try await readStatus()
  }

  /// The status now, as long as the branch is still the one the form was opened on.
  private func readStatus() async throws -> GitStatus {
    let status = try await api.gitStatus(worktreeId: worktreeId)
    guard status.branch == branch else { throw HostedReviewCreateFailure.branchChanged }
    return status
  }

  private func readEligibility(_ status: GitStatus, base: String) async throws -> HostedReviewEligibility {
    let eligibility = try? await api.hostedReviewEligibility(
      worktreeId: worktreeId, branch: branch, hasUncommittedChanges: !status.entries.isEmpty, upstream: status.upstream,
      linkedPR: nil, base: base, wake: true)
    guard let eligibility else { throw HostedReviewCreateFailure.blocked(.lookupUnconfirmed, provider: "github") }
    return eligibility
  }

  /// A refusal keeps the host's reason; a lost connection goes through as it is.
  private func step(_ step: HostedReviewCreateStep, _ work: () async throws -> Void) async throws {
    do { try await work() } catch let error as RPCError {
      throw HostedReviewCreateFailure.step(step, message: error.message)
    }
  }
}
