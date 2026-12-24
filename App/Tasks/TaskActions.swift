import OrcaCore
import UIKit

/// A task's state as its row and page show it.
struct TaskGlyph {
  let icon: Lucide
  let color: UIColor
  let label: String

  init(_ item: TaskItem) {
    switch item {
    case .github(let work), .gitlab(let work):
      let glyph = TaskStateGlyph(work)
      (icon, color, label) = (glyph.icon, glyph.color, glyph.label)
    case .linear(let issue), .jira(let issue):
      let glyph = TrackerIssueGlyph(issue)
      (icon, color) = (glyph.icon, glyph.color)
      label = issue.state ?? String(localized: "common.unknown", defaultValue: "Unknown")
    case .todo(let todo):
      (icon, color, label) = (.circleDot, Palette.statusAmber, Self.action(todo.actionName))
    }
  }

  /// Why GitLab put an item in the todo list; a reason this app doesn't know reads as the host names it.
  private static func action(_ name: String) -> String {
    switch name {
    case "assigned": String(localized: "tasks.itemMapping.gitlabTodoAction.assigned", defaultValue: "assigned")
    case "mentioned": String(localized: "tasks.itemMapping.gitlabTodoAction.mentioned", defaultValue: "mentioned")
    case "build_failed": String(localized: "tasks.itemMapping.gitlabTodoAction.buildFailed", defaultValue: "build failed")
    case "marked": String(localized: "tasks.itemMapping.gitlabTodoAction.marked", defaultValue: "marked")
    case "approval_required":
      String(localized: "tasks.itemMapping.gitlabTodoAction.approvalRequired", defaultValue: "approval required")
    case "unmergeable": String(localized: "tasks.itemMapping.gitlabTodoAction.unmergeable", defaultValue: "unmergeable")
    case "directly_addressed":
      String(localized: "tasks.itemMapping.gitlabTodoAction.directlyAddressed", defaultValue: "directly addressed")
    case "merge_train_removed":
      String(localized: "tasks.itemMapping.gitlabTodoAction.mergeTrainRemoved", defaultValue: "merge train removed")
    case "review_requested":
      String(localized: "tasks.itemMapping.gitlabTodoAction.reviewRequested", defaultValue: "review requested")
    case "review_submitted":
      String(localized: "tasks.itemMapping.gitlabTodoAction.reviewSubmitted", defaultValue: "review submitted")
    case "ok_to_merge": String(localized: "tasks.itemMapping.gitlabTodoAction.okToMerge", defaultValue: "ok to merge")
    case "member_access_requested":
      String(localized: "tasks.itemMapping.gitlabTodoAction.memberAccessRequested", defaultValue: "member access requested")
    case "": String(localized: "worktree.workspaceStatus.todo", defaultValue: "Todo")
    default: name.replacingOccurrences(of: "_", with: " ")
    }
  }
}

/// A Linear issue's state dot in its own colour; Jira's status by category.
struct TrackerIssueGlyph {
  let icon: Lucide
  let color: UIColor

  init(_ issue: TrackerIssue) {
    switch (issue.provider, issue.stateType) {
    case (.linear, _):
      icon = issue.stateType == "completed" ? .circleCheck : (issue.stateType == "canceled" ? .circleX : .circleDot)
      color = issue.stateColor.flatMap { UIColor(hex: $0) } ?? Palette.textSecondary
    case (.jira, "done"):
      (icon, color) = (.circleCheck, Palette.statusGreen)
    case (.jira, "indeterminate"):
      (icon, color) = (.circleDot, Palette.accentBlue)
    case (.jira, _):
      (icon, color) = (.circleDot, Palette.textSecondary)
    }
  }

  static func priorityLabel(_ priority: Int) -> String {
    switch priority {
    case 0: String(localized: "tasks.itemFieldEditors.none", defaultValue: "None")
    case 1: String(localized: "tasks.hostedReview.priorityUrgent", defaultValue: "Urgent")
    case 2: String(localized: "chat.sessionOptionCopy.high", defaultValue: "High")
    case 3: String(localized: "chat.sessionOptionCopy.medium", defaultValue: "Medium")
    case 4: String(localized: "chat.sessionOptionCopy.low", defaultValue: "Low")
    default: "P\(priority)"
    }
  }
}

/// The words of a task's actions, and starting a workspace from one.
@MainActor
enum TaskActions {
  static func openTitle(_ provider: TaskProvider) -> String {
    switch provider {
    case .github: String(localized: "tasks.projectDetailDrawer.openInGitHub", defaultValue: "Open in GitHub")
    case .gitlab: String(localized: "tasks.itemComments.openInGitLab", defaultValue: "Open in GitLab")
    case .linear: String(localized: "tasks.itemComments.openInLinear", defaultValue: "Open in Linear")
    case .jira: String(localized: "tasks.itemComments.openInJira", defaultValue: "Open in Jira")
    }
  }

  static func stateTitle(_ item: TaskItem, closing: Bool) -> String {
    switch (item.workItem?.kind, item.provider, closing) {
    case (.pr, .gitlab, true): String(localized: "tasks.itemComments.closeMergeRequest", defaultValue: "Close merge request")
    case (.pr, .gitlab, false): String(localized: "tasks.itemComments.reopenMergeRequest", defaultValue: "Reopen merge request")
    case (.pr, _, true): String(localized: "tasks.itemComments.closePullRequest", defaultValue: "Close pull request")
    case (.pr, _, false): String(localized: "tasks.itemComments.reopenPullRequest", defaultValue: "Reopen pull request")
    case (_, _, true): String(localized: "tasks.itemComments.closeIssue", defaultValue: "Close issue")
    case (_, _, false): String(localized: "tasks.itemComments.reopenIssue", defaultValue: "Reopen issue")
    }
  }

  static func stateConfirm(_ item: TaskItem, closing: Bool) -> (title: String, message: String, confirm: String)? {
    guard let work = item.workItem else { return nil }
    let n = work.number
    switch (work.kind, item.provider, closing) {
    case (.pr, .gitlab, true):
      return (
        String(localized: "tasks.hostedReview.closeMergeRequestTitle", defaultValue: "Close Merge Request"),
        String(format: String(localized: "tasks.hostedReview.closeMrConfirm", defaultValue: "Close MR #%1$@?"), "\(n)"),
        String(localized: "tasks.hostedReview.closeMrLabel", defaultValue: "Close MR")
      )
    case (.pr, .gitlab, false):
      return (
        String(localized: "tasks.hostedReview.reopenMergeRequestTitle", defaultValue: "Reopen Merge Request"),
        String(format: String(localized: "tasks.hostedReview.reopenMrConfirm", defaultValue: "Reopen MR #%1$@?"), "\(n)"),
        String(localized: "tasks.hostedReview.reopenMrLabel", defaultValue: "Reopen MR")
      )
    case (.pr, _, true):
      return (
        String(localized: "tasks.hostedReview.closePullRequestTitle", defaultValue: "Close Pull Request"),
        String(format: String(localized: "tasks.hostedReview.closePrConfirm", defaultValue: "Close PR #%1$@?"), "\(n)"),
        String(localized: "tasks.hostedReview.closePrLabel", defaultValue: "Close PR")
      )
    case (.pr, _, false):
      return (
        String(localized: "tasks.hostedReview.reopenPullRequestTitle", defaultValue: "Reopen Pull Request"),
        String(format: String(localized: "tasks.hostedReview.reopenPrConfirm", defaultValue: "Reopen PR #%1$@?"), "\(n)"),
        String(localized: "tasks.hostedReview.reopenPrLabel", defaultValue: "Reopen PR")
      )
    case (_, _, true):
      let title = String(localized: "tasks.hostedReview.closeIssueTitle", defaultValue: "Close Issue")
      return (
        title, String(format: String(localized: "tasks.hostedReview.closeIssueConfirm", defaultValue: "Close Issue #%1$@?"), "\(n)"),
        title
      )
    case (_, _, false):
      let title = String(localized: "tasks.hostedReview.reopenIssueTitle", defaultValue: "Reopen Issue")
      return (
        title,
        String(format: String(localized: "tasks.hostedReview.reopenIssueConfirm", defaultValue: "Reopen Issue #%1$@?"), "\(n)"),
        title
      )
    }
  }

  static func updateFailed(_ item: TaskItem) -> String {
    switch (item.provider, item.workItem?.kind) {
    case (.linear, _): String(localized: "tasks.itemActions.updateLinearIssueFailed", defaultValue: "Failed to update Linear issue")
    case (.gitlab, _): String(localized: "tasks.itemActions.updateGitLabItemFailed", defaultValue: "Failed to update GitLab item")
    case (_, .pr):
      String(localized: "tasks.itemActions.updateGitHubPullRequestFailed", defaultValue: "Failed to update GitHub pull request")
    default: String(localized: "tasks.itemActions.updateGitHubIssueFailed", defaultValue: "Failed to update GitHub issue")
    }
  }

  static func mergeConfirm(_ method: String, gitLab: Bool, number: Int) -> String {
    let format =
      switch (method, gitLab) {
      case ("squash", true):
        String(localized: "tasks.hostedMerge.confirmGitLabSquash", defaultValue: "Squash and merge merge request #%1$@?")
      case ("rebase", true):
        String(localized: "tasks.hostedMerge.confirmGitLabRebase", defaultValue: "Rebase and merge merge request #%1$@?")
      case (_, true): String(localized: "tasks.hostedMerge.confirmGitLabMerge", defaultValue: "Merge merge request #%1$@?")
      case ("squash", _): String(localized: "tasks.hostedMerge.confirmGitHubSquash", defaultValue: "Squash and merge PR #%1$@?")
      case ("rebase", _): String(localized: "tasks.hostedMerge.confirmGitHubRebase", defaultValue: "Rebase and merge PR #%1$@?")
      default: String(localized: "tasks.hostedMerge.confirmGitHubMerge", defaultValue: "Merge PR #%1$@?")
      }
    return String(format: format, "\(number)")
  }

  /// What the host said, else the action's own words.
  static func message(_ error: Error, fallback: String) -> String {
    switch error {
    case TaskActionFailure.hostTooOld:
      return String(localized: "tasks.github.needsNewerOrca", defaultValue: "Editing GitHub items needs a newer version.")
    case TaskActionFailure.notFound: return String(localized: "tasks.itemDetail.notFound", defaultValue: "Details not found")
    case TaskActionFailure.refused(let reason): return reason.isEmpty ? fallback : reason
    case let error as RPCError: return error.message.isEmpty ? fallback : error.message
    case let error as TaskMessage: return error.errorDescription ?? fallback
    default: return fallback
    }
  }

  /// A Linear issue's team's states, to move it to one (mobile-tasks-linear-status-picker.tsx).
  static func pickLinearState(
    _ issue: TrackerIssue, api: HostAPI, from presenter: UIViewController, pick: @escaping (LinearState) -> Void
  ) {
    guard let teamId = issue.teamId else { return }
    var states: [LinearState]?
    var failed = false
    let sheet = TaskSheetViewController(
      title: String(localized: "tasks.filterPickers.changeStatus", defaultValue: "Change Status"), subtitle: issue.identifier
    ) { sheet in
      guard let states, !states.isEmpty else {
        let message =
          failed
          ? String(localized: "tasks.filterPickers.statesFailed", defaultValue: "Couldn't load states. Reopen to try again.")
          : states == nil
            ? String(localized: "tasks.filterPickers.loadingStates", defaultValue: "Loading states...")
            : String(localized: "tasks.filterPickers.noStates", defaultValue: "No states available")
        return [TaskSheetSection(rows: [TaskSheetRow(title: message, disabled: true)])]
      }
      return [
        TaskSheetSection(
          rows: states.map { state in
            TaskSheetRow(
              title: state.name, subtitle: state.type, selected: state.name == issue.state && state.type == issue.stateType,
              dot: state.color.flatMap { UIColor(hex: $0) } ?? Palette.textSecondary
            ) { [weak sheet] in
              sheet?.dismiss(animated: true)
              pick(state)
            }
          })
      ]
    }
    Task { [weak sheet] in
      do {
        states = try await api.linearStates(teamId: teamId, workspaceId: issue.workspaceId)
      } catch { failed = true }
      sheet?.reload()
    }
    presenter.presentTaskSheet(sheet)
  }

  /// A Linear or Jira issue names no repository, so more than one asks which first.
  static func startWorkspace(
    _ item: TaskItem, session: HostSession, from presenter: UIViewController, onCreated: @escaping (String) -> Void
  ) {
    let start: WorkspaceStart
    switch item {
    case .github(let work): start = .workItem(work)
    case .gitlab(let work): start = .gitlab(work)
    case .linear(let issue): start = .linear(issue)
    case .jira(let issue): start = .jira(issue)
    case .todo: return
    }
    let projects = session.repos.filter { !$0.isHidden }
    if item.workItem != nil || projects.count < 2 {
      presenter.present(
        NewWorkspaceViewController.sheet(session: session, projects: session.repos, start: start, onCreated: onCreated),
        animated: true)
      return
    }
    let sheet = TaskSheetViewController(
      title: String(localized: "tasks.tasksCreateDrawers.createWorkspaceIn", defaultValue: "Create Workspace In"),
      subtitle: item.reference
    ) { [weak presenter] sheet in
      [
        TaskSheetSection(
          rows: projects.map { project in
            TaskSheetRow(
              title: project.displayName, dot: project.badgeColor.flatMap { UIColor(hex: $0) } ?? Palette.textSecondary,
              navigates: true
            ) { [weak sheet] in
              sheet?.dismiss(animated: true) {
                presenter?.present(
                  NewWorkspaceViewController.sheet(
                    session: session, projects: [project], start: start, onCreated: onCreated), animated: true)
              }
            }
          })
      ]
    }
    presenter.presentTaskSheet(sheet)
  }
}

/// Every check of a task's pull request, most severe first; one with a page opens it.
final class TaskChecksViewController: UIViewController {
  private let checks: [PullRequestCheck]

  init(checks: [PullRequestCheck], subtitle: String) {
    self.checks = PullRequestCheck.sortedBySeverity(checks)
    super.init(nibName: nil, bundle: nil)
    title = String(localized: "tasks.itemDetailContent.checks", defaultValue: "Checks")
    navigationItem.subtitle = subtitle
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// What the checks say in a word (mobile-tasks-item-detail-content.tsx checksValue).
  static func verdict(_ checks: [PullRequestCheck]) -> (text: String, color: UIColor) {
    let summary = PullRequestCheck.summarize(checks)
    let failing = summary.failed - (summary.cancelled ?? 0)
    if failing > 0 {
      return (
        String(format: String(localized: "tasks.itemDetailContent.checksFailing", defaultValue: "%1$lld failing"), failing),
        Palette.statusRed
      )
    }
    if summary.pending > 0 {
      return (
        String(format: String(localized: "tasks.itemDetailContent.checksPending", defaultValue: "%1$lld pending"), summary.pending),
        Palette.textSecondary
      )
    }
    if summary.failed > 0 {
      return (String(localized: "tasks.itemDetailContent.checksCancelled", defaultValue: "Cancelled"), Palette.textSecondary)
    }
    if summary.passed > 0 {
      return (String(localized: "tasks.itemDetailContent.checksPassed", defaultValue: "All passed"), Palette.statusGreen)
    }
    return (String(localized: "tasks.itemDetailContent.checksUnresolved", defaultValue: "Unresolved"), Palette.textSecondary)
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    installRows(
      checks.map { check in
        let (icon, color, word) = Self.glyph(check)
        let url = check.url.flatMap(URL.init(string:))
        return ListRowView(
          title: check.name, leading: LucideView(icon, size: 18, strokeWidth: 2.1, color: color), value: word,
          navigates: url != nil, onPress: url.map { url in { UIApplication.shared.open(url) } })
      }, inset: ListRowView.leadingInset)
  }

  private static func glyph(_ check: PullRequestCheck) -> (Lucide, UIColor, String) {
    switch check.outcome {
    case .failed where check.isCancelled:
      (.circleMinus, Palette.textMuted, String(localized: "tasks.itemDetailContent.checksCancelled", defaultValue: "Cancelled"))
    case .failed: (.circleX, Palette.statusRed, String(localized: "tasks.itemDetailPage.checkFailed", defaultValue: "Failed"))
    case .pending: (.circle, Palette.textMuted, String(localized: "tasks.itemDetailPage.checkPending", defaultValue: "Pending"))
    case .passed where check.conclusion?.lowercased() == "skipped":
      (.circleMinus, Palette.textMuted, String(localized: "tasks.itemDetailPage.checkSkipped", defaultValue: "Skipped"))
    case .passed: (.circleCheck, Palette.statusGreen, String(localized: "tasks.itemDetailPage.checkPassed", defaultValue: "Passed"))
    case .neutral: (.circleMinus, Palette.textMuted, String(localized: "tasks.itemDetailPage.checkNeutral", defaultValue: "Neutral"))
    }
  }
}

/// A Linear issue's sub-issues, each opening its own page.
final class TaskSubIssuesViewController: UIViewController {
  private let issue: TrackerIssue
  private let onSelect: (TrackerIssue) -> Void

  init(issue: TrackerIssue, onSelect: @escaping (TrackerIssue) -> Void) {
    self.issue = issue
    self.onSelect = onSelect
    super.init(nibName: nil, bundle: nil)
    title = String(localized: "tasks.itemDetailContent.subIssues", defaultValue: "Sub-issues")
    navigationItem.subtitle = issue.identifier
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    installRows(
      issue.children.map { child in
        let glyph = TrackerIssueGlyph(child)
        return ListRowView(
          title: child.title, subtitle: [child.identifier, child.state].compactMap { $0 }.joined(separator: " · "),
          leading: LucideView(glyph.icon, size: 18, strokeWidth: 2.1, color: glyph.color), navigates: true
        ) { [weak self] in
          Haptics.select()
          self?.onSelect(child)
        }
      }, inset: ListRowView.leadingInset)
  }
}

extension UIViewController {
  /// A page that is one group of rows.
  fileprivate func installRows(_ rows: [ListRowView], inset: CGFloat) {
    view.backgroundColor = Palette.bgBase
    navigationItem.largeTitleDisplayMode = .never
    let scroll = UIScrollView()
    scroll.alwaysBounceVertical = true
    let group = ListGroupView(rows: rows, separatorInset: inset)
    scroll.translatesAutoresizingMaskIntoConstraints = false
    group.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    scroll.addSubview(group)
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: view.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      group.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: Spacing.md),
      group.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Spacing.xl),
      group.leadingAnchor.constraint(equalTo: scroll.safeAreaLayoutGuide.leadingAnchor, constant: Spacing.lg),
      group.trailingAnchor.constraint(equalTo: scroll.safeAreaLayoutGuide.trailingAnchor, constant: -Spacing.lg),
    ])
  }
}
