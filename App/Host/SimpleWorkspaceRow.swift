import OrcaCore
import UIKit

/// A pull request's state as the workspace rows draw it.
enum PullRequestGlyph {
  static func icon(_ state: String) -> Lucide {
    switch state {
    case "merged": .gitMerge
    case "closed": .gitPullRequestClosed
    case "draft": .gitPullRequestDraft
    default: .gitPullRequest
    }
  }

  static func color(_ state: String) -> UIColor {
    switch state {
    case "merged": Palette.statusPurple
    case "closed": Palette.statusRed
    case "draft": Palette.textMuted
    default: Palette.statusGreen
    }
  }

  static func label(_ state: String) -> String {
    switch state {
    case "merged": String(localized: "hostScreen.workspaceDetailsSheet.merged", defaultValue: "Merged")
    case "closed": String(localized: "hostScreen.workspaceDetailsSheet.closed", defaultValue: "Closed")
    case "draft": String(localized: "hostScreen.workspaceDetailsSheet.draft", defaultValue: "Draft")
    default: String(localized: "hostScreen.workspaceDetailsSheet.prOpen", defaultValue: "Open")
    }
  }
}

/// One workspace on a list (home/list-style/SimpleWorkspaceRow.tsx): its state, name and pull request with the agents
/// in it on the right; then the latest chat, where it lives and when it last changed.
struct SimpleWorkspaceRowConfiguration: UIContentConfiguration {
  var worktree: Worktree
  /// The project heading above the row: a main checkout named the same reads as its branch, and the project isn't repeated.
  var projectName: String?
  /// The computer, on a list that spans several.
  var computer: String?
  /// What keeps that computer from being reached, beside its name.
  var computerProblem: String?
  /// A rename the host hasn't taken, under its real name.
  var unsavedName: String?
  var showsChat = true
  var depth = 0
  var childCount = 0
  var childrenNeedingYou = 0
  var childrenCollapsed = false
  /// Rows from the phone's store can't be opened yet.
  var dimmed = false
  var onToggleChildren: (() -> Void)?

  func makeContentView() -> UIView & UIContentView { SimpleWorkspaceRowView(configuration: self) }
  func updated(for state: UIConfigurationState) -> SimpleWorkspaceRowConfiguration { self }
}

final class SimpleWorkspaceRowView: RowContentView, UIContentView {
  /// lg 16 + the 20 pt state lane + md 12.
  static let textInset: CGFloat = Spacing.lg + 20 + Spacing.md
  static func indent(depth: Int) -> CGFloat { CGFloat(min(depth, 2)) * 20 }

  private let dot = AgentStatusDot()
  private let moon = LucideView(.moon, size: 14, strokeWidth: 2, color: Palette.textMuted)
  private let name = TextLabel(size: 16, lineHeight: 21)
  private let prIcon = UIImageView()
  private let prNumber = TextLabel(size: 13, weight: .medium, tabular: true)
  private let faces = UIStackView()
  private let failed = TextLabel(
    String(localized: "agents.sections.failed", defaultValue: "Failed"), size: 13, weight: .medium, color: Palette.statusRed)
  private let chat = TextLabel(size: 14, color: Palette.textMuted, lineHeight: 19)
  private let place = TextLabel(size: 14, color: Palette.textMuted, lineHeight: 19)
  private let time = TextLabel(size: 13, color: Palette.textMuted, lineHeight: 17, tabular: true)
  private let unsaved = TextLabel(size: 13, color: Palette.textSecondary, lineHeight: 18)
  private let children = UIButton(configuration: .plain())
  private var laneX: NSLayoutConstraint!
  private var textLeading: NSLayoutConstraint!

  var configuration: UIContentConfiguration { didSet { apply() } }

  init(configuration: SimpleWorkspaceRowConfiguration) {
    self.configuration = configuration
    super.init(frame: .zero)
    faces.spacing = 1
    faces.alignment = .center
    moon.translatesAutoresizingMaskIntoConstraints = false
    let pr = UIStackView(arrangedSubviews: [prIcon, prNumber])
    pr.spacing = 1
    pr.alignment = .center
    let titleSpacer = UIView()
    let titleLine = UIStackView(arrangedSubviews: [name, pr, titleSpacer, failed, faces])
    titleLine.spacing = 6
    titleLine.alignment = .center
    let placeSpacer = UIView()
    let placeLine = UIStackView(arrangedSubviews: [chat, place, placeSpacer, time])
    // By baseline, a line with the place alone would hang below the empty spacer.
    placeLine.alignment = .center
    placeLine.setCustomSpacing(Spacing.sm, after: placeSpacer)
    let pencil = UIImageView(image: Lucide.pencilLine.image(size: 12, strokeWidth: 2))
    pencil.tintColor = Palette.textSecondary
    pencil.setContentHuggingPriority(.required, for: .horizontal)
    pencil.setContentCompressionResistancePriority(.required, for: .horizontal)
    let unsavedLine = UIStackView(arrangedSubviews: [pencil, unsaved])
    unsavedLine.spacing = 5
    unsavedLine.alignment = .center
    unsaved.numberOfLines = 1
    let text = UIStackView(arrangedSubviews: [titleLine, unsavedLine, placeLine, children])
    text.axis = .vertical
    text.spacing = 1
    text.translatesAutoresizingMaskIntoConstraints = false
    for spacer in [titleSpacer, placeSpacer] { spacer.setContentHuggingPriority(.init(1), for: .horizontal) }
    for view in [prIcon, prNumber, failed, faces, time] as [UIView] {
      view.setContentCompressionResistancePriority(.required, for: .horizontal)
      view.setContentHuggingPriority(.required, for: .horizontal)
    }
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    chat.setContentCompressionResistancePriority(.init(240), for: .horizontal)
    place.setContentCompressionResistancePriority(.init(230), for: .horizontal)
    children.contentHorizontalAlignment = .leading
    children.isAccessibilityElement = false
    children.addAction(
      UIAction { [weak self] _ in (self?.configuration as? SimpleWorkspaceRowConfiguration)?.onToggleChildren?() },
      for: .primaryActionTriggered)
    addSubview(dot)
    addSubview(moon)
    addSubview(text)
    laneX = dot.centerXAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg + 10)
    textLeading = text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.textInset)
    NSLayoutConstraint.activate([
      laneX, textLeading,
      dot.centerYAnchor.constraint(equalTo: titleLine.centerYAnchor),
      moon.centerXAnchor.constraint(equalTo: dot.centerXAnchor),
      moon.centerYAnchor.constraint(equalTo: dot.centerYAnchor),
      titleLine.heightAnchor.constraint(greaterThanOrEqualToConstant: 21),
      text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      text.topAnchor.constraint(equalTo: topAnchor, constant: 11),
      text.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -11),
    ])
    isAccessibilityElement = true
    accessibilityTraits = .button
    apply()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func apply() {
    guard let row = configuration as? SimpleWorkspaceRowConfiguration else { return }
    let worktree = row.worktree
    alpha = row.dimmed ? 0.6 : 1
    laneX.constant = Spacing.lg + 10 + Self.indent(depth: row.depth)
    textLeading.constant = Self.textInset + Self.indent(depth: row.depth)

    // Green is news: once read, a live or finished workspace settles to the idle dot.
    var status = worktree.displayStatus
    if status == "active" || status == "done", !worktree.unread { status = "inactive" }
    let sleeping = worktree.isSleeping && status == "inactive"
    moon.isHidden = !sleeping
    dot.isHidden = sleeping
    dot.set(status: status)

    var title = worktree.displayName.isEmpty ? worktree.repo : worktree.displayName
    if worktree.isMainWorktree, title == row.projectName {
      let branch = worktree.branch.replacingOccurrences(of: "refs/heads/", with: "")
      title = branch.isEmpty ? String(localized: "orcaios.host.projectFolder", defaultValue: "Project folder") : branch
    }
    name.font = .systemFont(ofSize: 16, weight: worktree.unread || status == "permission" ? .medium : .regular)
    name.text = title

    if let pr = worktree.linkedPR {
      let color = PullRequestGlyph.color(pr.state)
      prIcon.image = PullRequestGlyph.icon(pr.state).image(size: 14)
      prIcon.tintColor = color
      prNumber.textColor = color
      prNumber.text = "\(pr.number)"
    }
    prIcon.superview?.isHidden = worktree.linkedPR == nil

    failed.isHidden = status != "failed"
    faces.arrangedSubviews.forEach { $0.removeFromSuperview() }
    var kinds: [String] = []
    for agent in worktree.agents.sorted(by: { ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0) }) {
      if let type = agent.agentType, !kinds.contains(type) { kinds.append(type) }
    }
    for kind in kinds.prefix(3) {
      let mark = FilledIconView(size: 14)
      mark.icon = AgentMark.icon(for: kind)
      mark.alpha = 0.55
      if mark.icon != nil { faces.addArrangedSubview(mark) }
    }
    if kinds.count > 3 { faces.addArrangedSubview(TextLabel("+\(kinds.count - 3)", size: 13, color: Palette.textMuted)) }
    faces.isHidden = !failed.isHidden || faces.arrangedSubviews.isEmpty

    unsaved.text = row.unsavedName.map {
      String(format: String(localized: "components.worktreeListRow.unsavedName", defaultValue: "Unsaved name: %1$@"), $0)
    }
    unsaved.superview?.isHidden = row.unsavedName == nil
    let conversation = row.showsChat ? worktree.latestConversation.map(MarkdownPreview.plain) : nil
    let location = [row.projectName == nil ? worktree.repo : nil, row.computer].compactMap { $0 }.filter { !$0.isEmpty }
      .joined(separator: " · ")
    chat.text = conversation
    chat.isHidden = conversation == nil
    let lead = conversation != nil && !location.isEmpty ? " · " + location : location
    place.runs = [(lead, Palette.textMuted)] + (row.computerProblem.map { [(" · " + $0, Palette.statusAmber)] } ?? [])
    place.isHidden = location.isEmpty
    time.text = RelativeTime.short(worktree.activityAt)
    time.isHidden = time.text == nil
    time.superview?.isHidden = chat.isHidden && place.isHidden && time.isHidden

    let childLine = configureChildren(row)
    accessibilityLabel = [
      title, worktree.unread ? String(localized: "agents.list.unread", defaultValue: "Unread") : nil,
      worktree.linkedPR.map {
        String(
          format: String(localized: "homeWorkspaces.simple.pullRequest", defaultValue: "Pull request %1$@"),
          PullRequestGlyph.label($0.state))
      },
      row.unsavedName == nil ? nil : unsaved.text, failed.isHidden ? nil : failed.text, conversation, location.isEmpty ? nil : location, row.computerProblem, childLine, time.text,
    ].compactMap { $0 }.joined(separator: ", ")
  }

  /// The folding line takes the row's whole foot, edge to edge: a finger that lands just off its words would open the
  /// workspace instead.
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard let hit = super.hitTest(point, with: event) else { return nil }
    guard !children.isHidden, point.y >= children.convert(children.bounds, to: self).minY - 6 else { return hit }
    return children
  }

  /// The line that folds a parent's children, naming how many wait on you.
  private func configureChildren(_ row: SimpleWorkspaceRowConfiguration) -> String? {
    children.isHidden = row.childCount == 0 || row.onToggleChildren == nil
    guard !children.isHidden, let toggle = row.onToggleChildren else {
      accessibilityCustomActions = nil
      return nil
    }
    let count = String.localizedStringWithFormat(String(localized: "homeWorkspaces.simple.children"), row.childCount)
    let needing =
      row.childrenNeedingYou > 0
      ? String.localizedStringWithFormat(String(localized: "agents.sections.needYouCount"), row.childrenNeedingYou) : nil
    var attributes = AttributeContainer()
    attributes.font = .systemFont(ofSize: 14)
    var title = AttributedString(count, attributes: attributes)
    if let needing {
      title += AttributedString(" · ", attributes: attributes)
      attributes.foregroundColor = Palette.agentQuestionText
      title += AttributedString(needing, attributes: attributes)
    }
    var button = UIButton.Configuration.plain()
    button.baseForegroundColor = Palette.textMuted
    button.attributedTitle = title
    button.image = (row.childrenCollapsed ? Lucide.chevronRight : Lucide.chevronDown).image(size: 13)
    button.imagePlacement = .trailing
    button.imagePadding = 4
    button.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 2, trailing: 0)
    children.configuration = button
    accessibilityCustomActions = [
      UIAccessibilityCustomAction(
        name: row.childrenCollapsed
          ? String(localized: "orcaios.host.showChildWorkspaces", defaultValue: "Show child workspaces")
          : String(localized: "orcaios.host.hideChildWorkspaces", defaultValue: "Hide child workspaces")
      ) { _ in
        toggle()
        return true
      }
    ]
    return [count, needing].compactMap { $0 }.joined(separator: ", ")
  }
}

/// Ends a project whose quiet workspaces are folded away: "3 more", or "Show fewer".
struct MoreRowConfiguration: UIContentConfiguration {
  var title: String
  var open: Bool

  func makeContentView() -> UIView & UIContentView { MoreRowView(configuration: self) }
  func updated(for state: UIConfigurationState) -> MoreRowConfiguration { self }
}

private final class MoreRowView: RowContentView, UIContentView {
  private let chevron = UIImageView()
  private let label = TextLabel(size: 14, color: Palette.textSecondary, lineHeight: 19)
  var configuration: UIContentConfiguration { didSet { apply() } }

  init(configuration: MoreRowConfiguration) {
    self.configuration = configuration
    super.init(frame: .zero)
    chevron.tintColor = Palette.textMuted
    chevron.translatesAutoresizingMaskIntoConstraints = false
    addSubview(chevron)
    addSubview(label)
    let height = heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
    height.priority = .init(999)
    NSLayoutConstraint.activate([
      height,
      chevron.centerXAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg + 10),
      chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: SimpleWorkspaceRowView.textInset),
      label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Spacing.lg),
      label.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    isAccessibilityElement = true
    accessibilityTraits = .button
    apply()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func apply() {
    guard let row = configuration as? MoreRowConfiguration else { return }
    label.text = row.title
    chevron.image = (row.open ? Lucide.chevronUp : Lucide.chevronDown).image(size: 16)
    accessibilityLabel = row.title
  }
}
