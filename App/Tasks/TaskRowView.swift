import OrcaCore
import UIKit

/// A Tasks row (task-list/TaskListRow.tsx): the state glyph, the title with the mark of an agent working on it, and
/// one line of what's next, its priority and its age.
struct TaskRowContent: UIContentConfiguration, Equatable {
  struct Lead: Equatable {
    var text: String
    var color: UIColor
  }

  var item: TaskItem
  var lead: Lead?
  var line: String
  /// The agent on a linked workspace, shown with its mark.
  var agent: String?

  init(_ item: TaskItem, section: TaskSection?, workspace: Worktree?) {
    self.item = item
    agent = workspace?.agents.max { ($0.updatedAt ?? 0) < ($1.updatedAt ?? 0) }?.agentType
    if let workspace, workspace.needsAttention {
      line = String(localized: "tasks.row.needsYou", defaultValue: "Needs you")
    } else if let workspace, workspace.isWorking {
      line = String(format: String(localized: "tasks.row.workingIn", defaultValue: "Working in %1$@"), workspace.repo)
    } else if section == .review {
      line = [item.reference, item.workItem?.author ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    } else {
      line = item.reference
      lead = Self.lead(item)
    }
  }

  /// What blocks an open review or what's next for it, in a word (task-row-lines.ts reviewStatus).
  private static func lead(_ item: TaskItem) -> Lead? {
    guard let work = item.workItem, work.kind == .pr, work.state != "merged", work.state != "closed" else { return nil }
    if work.state == "draft" { return Lead(text: String(localized: "tasks.row.draft", defaultValue: "Draft"), color: Palette.textMuted) }
    guard let review = work.review else { return nil }
    if item.provider == .gitlab {
      if review.hasConflicts {
        return Lead(
          text: String(localized: "auto.components.right.sidebar.gitlab.mr.merge.state.96b05e374c", defaultValue: "Conflicts"),
          color: Palette.statusRed)
      }
    } else if work.hasMergeStatus, let chip = chip(PullRequestMergeState(review).kind, review: review) {
      return chip
    }
    if review.checksSummary?.outcome == "failure" {
      return Lead(
        text: String(localized: "auto.components.github.pr.merge.state.87fa36ac83", defaultValue: "Checks failed"),
        color: Palette.statusRed)
    }
    return review.reviewDecision == "APPROVED"
      ? Lead(text: String(localized: "tasks.row.approved", defaultValue: "Approved"), color: Palette.statusGreen) : nil
  }

  private static func chip(_ kind: String, review: PullRequestInfo) -> Lead? {
    let (warning, danger, neutral) = (Palette.agentQuestionText, Palette.statusRed, Palette.textSecondary)
    switch kind {
    case "review_required":
      return Lead(
        text: String(localized: "auto.components.github.pr.merge.state.1f8eb81c0e", defaultValue: "Approval required"), color: warning)
    case "changes_requested":
      return Lead(
        text: String(localized: "auto.components.github.pr.merge.state.c606463dc2", defaultValue: "Changes requested"), color: danger)
    case "conflicts":
      return Lead(text: String(localized: "auto.components.github.pr.merge.state.7e8bbe3cd7", defaultValue: "Conflicts"), color: danger)
    case "merge_queue":
      return Lead(
        text: String(localized: "auto.components.github.pr.merge.state.b169f943e1", defaultValue: "Merge when ready"), color: warning)
    case "merge_queue_auto_merge_on":
      return Lead(
        text: String(localized: "auto.components.github.pr.merge.state.autoMergeOn", defaultValue: "Auto-merge on"),
        color: Palette.statusGreen)
    case "behind":
      return Lead(text: String(localized: "auto.components.github.pr.merge.state.039c072f94", defaultValue: "Behind"), color: warning)
    case "blocked":
      return Lead(text: String(localized: "auto.components.github.pr.merge.state.bf5e4c6c92", defaultValue: "Blocked"), color: warning)
    case "mergeable_checks_failed":
      if let summary = review.checksSummary, summary.cancelled ?? 0 > 0, summary.failed == summary.cancelled {
        return Lead(
          text: String(localized: "auto.components.editor.CheckRunDetailsPanel.91a4c7e2b0", defaultValue: "Cancelled"), color: neutral)
      }
      return Lead(
        text: String(localized: "auto.components.github.pr.merge.state.87fa36ac83", defaultValue: "Checks failed"), color: danger)
    case "mergeable_checks_pending":
      return Lead(
        text: String(localized: "auto.components.github.pr.merge.state.4e2507176b", defaultValue: "Checks pending"), color: warning)
    case "mergeable_checks_passed", "mergeable":
      return Lead(
        text: String(localized: "auto.components.github.pr.merge.state.def355ff38", defaultValue: "Able to merge"),
        color: Palette.statusGreen)
    case "checking":
      return Lead(text: String(localized: "auto.components.github.pr.merge.state.f958920f3a", defaultValue: "Checking"), color: neutral)
    default: return nil
    }
  }

  func makeContentView() -> UIView & UIContentView { TaskRowView(self) }
  func updated(for state: UIConfigurationState) -> TaskRowContent { self }
}

final class TaskRowView: RowContentView, UIContentView {
  private let glyph = UIImageView()
  private let title = TextLabel(size: 15, lines: 2)
  private let agent = FilledIconView(size: 16)
  private let priority = TaskPriorityView()
  private let line = TextLabel(size: 13, color: Palette.textSecondary)
  private let age = TextLabel(size: 13, color: Palette.textMuted, tabular: true)

  var configuration: UIContentConfiguration { didSet { apply() } }

  init(_ configuration: TaskRowContent) {
    self.configuration = configuration
    super.init(frame: .zero)
    glyph.contentMode = .center
    agent.alpha = 0.55
    for view in [glyph, agent, priority, age] as [UIView] {
      view.setContentHuggingPriority(.required, for: .horizontal)
      view.setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    line.setContentHuggingPriority(.defaultLow, for: .horizontal)
    line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let top = UIStackView(arrangedSubviews: [title, agent])
    top.spacing = Spacing.sm
    top.alignment = .top
    let bottom = UIStackView(arrangedSubviews: [priority, line, age])
    bottom.spacing = 6
    bottom.alignment = .center
    let text = UIStackView(arrangedSubviews: [top, bottom])
    text.axis = .vertical
    text.spacing = 3
    let row = UIStackView(arrangedSubviews: [glyph, text])
    row.spacing = Spacing.md
    row.alignment = .top
    addSubview(row)
    row.pin(to: self, insets: UIEdgeInsets(top: Spacing.md, left: Spacing.lg, bottom: Spacing.md, right: Spacing.lg))
    NSLayoutConstraint.activate([
      glyph.widthAnchor.constraint(equalToConstant: 20), glyph.heightAnchor.constraint(equalToConstant: 20),
    ])
    apply()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func apply() {
    guard let content = configuration as? TaskRowContent else { return }
    let state = TaskGlyph(content.item)
    glyph.image = state.icon.image(size: 18)
    glyph.tintColor = state.color
    title.text = content.item.title
    agent.icon = AgentMark.icon(for: content.agent)
    agent.isHidden = agent.icon == nil
    priority.priority = content.item.priority
    priority.isHidden = content.item.priority == nil
    if let lead = content.lead {
      line.runs = [(lead.text, lead.color), (" · \(content.line)", Palette.textSecondary)]
    } else {
      line.runs = [(content.line, Palette.textSecondary)]
    }
    age.text = content.item.openedAt.flatMap { RelativeTime.short($0.timeIntervalSince1970 * 1000) }
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityLabel = [
      content.item.title, state.label,
      content.item.priority.map {
        "\(String(localized: "tasks.options.priority", defaultValue: "Priority")): \(TrackerIssueGlyph.priorityLabel($0))"
      }, content.lead?.text, content.line, age.text,
    ].compactMap { $0 }.joined(separator: ", ")
  }
}

/// Linear's priority marks in grey: bars from High to Low, a filled square with "!" for Urgent.
final class TaskPriorityView: UIView {
  var priority: Int? { didSet { setNeedsDisplay() } }

  init() {
    super.init(frame: .zero)
    isOpaque = false
    backgroundColor = .clear
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: TaskPriorityView, _: UITraitCollection) in
      view.setNeedsDisplay()
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var intrinsicContentSize: CGSize { CGSize(width: 14, height: 14) }

  override func draw(_ rect: CGRect) {
    guard let priority else { return }
    if priority == 1 {
      Palette.textMuted.setFill()
      UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 14, height: 14), cornerRadius: 3).fill()
      Palette.bgPanel.setFill()
      UIBezierPath(roundedRect: CGRect(x: 6.2, y: 3, width: 1.6, height: 5), cornerRadius: 0.8).fill()
      UIBezierPath(ovalIn: CGRect(x: 6, y: 9.4, width: 2, height: 2)).fill()
      return
    }
    for (index, bar) in [(x: 1.0, height: 4.0), (x: 5.5, height: 7), (x: 10, height: 10)].enumerated() {
      Palette.textMuted.withAlphaComponent(index < 5 - priority ? 1 : 0.3).setFill()
      UIBezierPath(roundedRect: CGRect(x: bar.x, y: 12 - bar.height, width: 3, height: bar.height), cornerRadius: 1).fill()
    }
  }
}
