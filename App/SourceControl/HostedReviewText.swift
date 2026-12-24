import OrcaCore
import UIKit

/// How a review is named and what creating one says, in its provider's words (hosted-review-copy.ts).
@MainActor
enum HostedReviewText {
  /// "pull request", or GitLab's "merge request".
  static func review(_ provider: String?) -> String {
    provider == "gitlab"
      ? String(localized: "sourceControl.hostedReview.mrCopy.reviewLabel", defaultValue: "merge request")
      : String(localized: "sourceControl.hostedReview.prCopy.reviewLabel", defaultValue: "pull request")
  }

  static func title(_ provider: String?) -> String {
    provider == "gitlab"
      ? String(localized: "sourceControl.hostedReview.mrCopy.titleLabel", defaultValue: "Merge Request")
      : String(localized: "sourceControl.hostedReview.prCopy.titleLabel", defaultValue: "Pull Request")
  }

  static func short(_ provider: String?) -> String {
    provider == "gitlab"
      ? String(localized: "sourceControl.hostedReview.mrCopy.shortLabel", defaultValue: "MR")
      : String(localized: "sourceControl.hostedReview.prCopy.shortLabel", defaultValue: "PR")
  }

  static func progress(_ step: HostedReviewCreateStep) -> String {
    switch step {
    case .fastForwarding: String(localized: "sourceControl.hostedReviewCopy.updatingBranch", defaultValue: "Updating branch...")
    case .staging: String(localized: "sourceControl.hostedReviewCopy.stagingChanges", defaultValue: "Staging changes...")
    case .generatingMessage:
      String(localized: "sourceControl.hostedReviewCopy.generatingCommitMessage", defaultValue: "Generating commit message...")
    case .committing: String(localized: "sourceControl.hostedReviewCopy.committingChanges", defaultValue: "Committing changes...")
    case .publishing: String(localized: "sourceControl.hostedReviewCopy.publishingBranch", defaultValue: "Publishing branch...")
    case .pushing: String(localized: "sourceControl.hostedReviewCopy.pushingCommits", defaultValue: "Pushing commits...")
    case .forcePushing: String(localized: "sourceControl.hostedReviewCopy.forcePushing", defaultValue: "Force pushing with lease...")
    case .creating: String(localized: "sourceControl.hostedReviewCopy.creatingReview", defaultValue: "Creating review...")
    }
  }

  static func block(_ block: HostedReviewBlock, provider: String?) -> String {
    let format =
      switch block {
      case .lookupUnconfirmed:
        String(
          localized: "sourceControl.prCreate.lookupUnconfirmed",
          defaultValue: "Orca could not confirm whether this branch already has a %1$@. Try again in a moment.")
      case .dirty: String(localized: "sourceControl.prCreate.dirty", defaultValue: "Commit changes before creating a %1$@.")
      case .detachedHead:
        String(localized: "sourceControl.prCreate.detachedHead", defaultValue: "Check out a branch before creating a %1$@.")
      case .defaultBranch:
        String(localized: "sourceControl.prCreate.defaultBranch", defaultValue: "Switch to a feature branch before creating a %1$@.")
      case .noUpstream:
        String(localized: "sourceControl.prCreate.noUpstream", defaultValue: "Publish commits before creating a %1$@.")
      case .needsSync:
        String(localized: "sourceControl.prCreate.needsSync", defaultValue: "Sync this branch before creating a %1$@.")
      case .authRequired:
        String(localized: "sourceControl.prCreate.authRequired", defaultValue: "Authenticate before creating a %1$@.")
      case .unsupportedProvider:
        provider == "gitlab"
          ? String(
            localized: "sourceControl.prCreate.unsupportedMergeRequests",
            defaultValue: "Creating merge requests is not supported for this repo.")
          : String(
            localized: "sourceControl.prCreate.unsupportedPullRequests",
            defaultValue: "Creating pull requests is not supported for this repo.")
      case .existingReview:
        String(localized: "sourceControl.prCreate.existingReview", defaultValue: "A %1$@ already exists for this branch.")
      case .forkHeadUnsupported:
        String(
          localized: "sourceControl.prCreate.forkHeadUnsupported", defaultValue: "Creating a %1$@ from this fork is not supported.")
      case .baseNotOnRemote:
        String(localized: "sourceControl.prCreate.baseNotOnRemote", defaultValue: "Push the base branch before creating a %1$@.")
      case .notReady:
        String(localized: "sourceControl.prCreate.notReady", defaultValue: "This branch is not ready for a %1$@ yet.")
      }
    return String(format: format, review(provider))
  }

  static func failure(_ error: Error, provider: String?) -> String {
    guard let failure = error as? HostedReviewCreateFailure else { return PullRequestController.message(error) }
    switch failure {
    case .branchChanged:
      return String(
        localized: "sourceControl.hostedReviewCreateIntent.branchChanged",
        defaultValue: "Branch changed while preparing the pull request.")
    case .unresolvedConflicts:
      return String(
        localized: "sourceControl.hostedReviewCreateIntent.resolveConflicts",
        defaultValue: "Resolve conflicts before creating a pull request.")
    case .nothingStaged:
      return String(
        localized: "sourceControl.hostedReviewCreateIntent.resolveOrStageChanges",
        defaultValue: "Resolve or stage changes before creating a pull request.")
    case .messageNotGenerated:
      return String(
        localized: "sourceControl.hostedReviewCreateIntent.generateMessageFailed",
        defaultValue: "Could not generate a commit message. Add one in Source Control, then retry.")
    case .reviewCommitMessage:
      return String(
        localized: "sourceControl.hostedReviewCreateIntent.reviewCommitMessage",
        defaultValue: "Review the commit message, then retry Create PR.")
    case .commit(let failure): return failure.summary
    case .blocked(let block, let provider): return self.block(block, provider: provider)
    case .step(let step, let message): return message.isEmpty ? stepFailure(step) : message
    case .refused(let message, let reason, let pushed):
      return refusal(message, reason: reason, pushed: pushed, provider: provider)
    }
  }

  private static func stepFailure(_ step: HostedReviewCreateStep) -> String {
    switch step {
    case .fastForwarding:
      String(
        localized: "sourceControl.hostedReviewGitPreparation.updateBranchFailed",
        defaultValue: "Could not update the remote branch. Retry Create PR.")
    case .staging:
      String(localized: "sourceControl.hostedReviewGitPreparation.stageFailed", defaultValue: "Failed to stage changes")
    case .publishing:
      String(localized: "sourceControl.hostedReviewRemotePrerequisite.publishFailed", defaultValue: "Failed to publish branch")
    case .forcePushing:
      String(
        localized: "sourceControl.hostedReviewRemotePrerequisite.forcePushFailed", defaultValue: "Failed to force push with lease")
    case .pushing, .generatingMessage, .committing, .creating:
      String(localized: "sourceControl.hostedReviewRemotePrerequisite.pushFailed", defaultValue: "Failed to push commits")
    }
  }

  private static func refusal(_ message: String, reason: String?, pushed: Bool, provider: String?) -> String {
    let detail =
      reason == "base_and_title_required"
      ? String(
        localized: "sourceControl.createReviewFailure.baseAndTitleRequired", defaultValue: "base branch and title are required.")
      : nil
    let fallback = String(
      localized: "sourceControl.hostedReviewService.createFailed", defaultValue: "Failed to create pull request")
    if pushed {
      let bare = message.replacingOccurrences(of: "^Create (PR|MR) failed:\\s*", with: "", options: [.regularExpression, .caseInsensitive])
      return String(
        format: String(
          localized: "sourceControl.hostedReviewCreate.pushSucceeded",
          defaultValue: "Push succeeded, but %1$@ creation failed: %2$@"),
        short(provider), detail ?? (bare.isEmpty ? fallback : bare))
    }
    guard let detail else { return message.isEmpty ? fallback : message }
    return String(
      format: String(localized: "sourceControl.createReviewFailure.withDetail", defaultValue: "Create %1$@ failed: %2$@"),
      short(provider), detail)
  }

  /// What to say about a review that opened, but not quite as asked.
  static func warning(_ created: HostedReviewCreateIntent.Created) -> String? {
    let title = title(created.provider)
    if created.existing {
      guard let number = created.number else {
        return String(format: String(localized: "sourceControl.prCreate.existing", defaultValue: "%1$@ is already open."), title)
      }
      return String(
        format: String(localized: "sourceControl.prCreate.existingNumber", defaultValue: "%1$@ #%2$@ is already open."), title,
        "\(number)")
    }
    if created.linked { return nil }
    return String(
      format: String(
        localized: "sourceControl.prCreate.createdNotRefreshed",
        defaultValue: "%1$@ created, but Orca could not refresh it yet."), title)
  }

  // MARK: Stacks

  /// "Merge through #12 · 3 PRs"; nil for a PR outside a stack.
  static func stackMergeLabel(_ pr: PullRequestInfo) -> String? {
    guard let stack = pr.stack else { return nil }
    return String.localizedStringWithFormat(
      pr.mergeQueueRequired == true
        ? String(localized: "pullRequest.prActionsState.queueThrough", defaultValue: "Queue through #%1$@ · %2$lld PRs")
        : String(localized: "pullRequest.prActionsState.mergeThrough", defaultValue: "Merge through #%1$@ · %2$lld PRs"),
      "\(pr.number)", stack.position)
  }

  /// What merging a stacked PR takes with it.
  static func stackScope(_ pr: PullRequestInfo) -> String? {
    guard pr.stack != nil else { return nil }
    return pr.mergeQueueRequired == true
      ? String(
        localized: "pullRequest.prActionsState.queueStackMessage",
        defaultValue: "GitHub will add this pull request and every pull request below it to the merge queue.")
      : String(
        localized: "pullRequest.prActionsState.mergeStackMessage",
        defaultValue: "GitHub will merge this pull request and every pull request below it in the stack.")
  }

  /// Why a stacked PR can't merge: the lowest PR in the way.
  static func stackHint(_ pr: PullRequestInfo) -> String? {
    guard let stack = pr.stack else { return nil }
    guard let blocker = stack.blocker else { return stackScope(pr) }
    let format =
      switch blocker.reason {
      case .draft: String(localized: "pullRequest.prActionsState.stackDraft", defaultValue: "#%1$@ is still a draft.")
      case .closed: String(localized: "pullRequest.prActionsState.stackClosed", defaultValue: "#%1$@ is closed.")
      case .conflicts: String(localized: "pullRequest.prActionsState.stackConflicts", defaultValue: "#%1$@ has merge conflicts.")
      case .changesRequested:
        String(localized: "pullRequest.prActionsState.stackChangesRequested", defaultValue: "#%1$@ has requested changes.")
      case .reviewRequired:
        String(localized: "pullRequest.prActionsState.stackReviewRequired", defaultValue: "#%1$@ still needs review approval.")
      case .behind: String(localized: "pullRequest.prActionsState.stackBehind", defaultValue: "#%1$@ must be updated.")
      case .blocked: String(localized: "pullRequest.prActionsState.stackBlocked", defaultValue: "#%1$@ is blocked.")
      }
    return String(format: format, "\(blocker.number)")
  }
}
