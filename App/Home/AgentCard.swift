import OrcaCore
import UIKit

/// An agent card (agents/MobileAgentListRows.tsx): dot, title and time; the latest words; where it runs, whether it is
/// unread, and its workers.
struct AgentCardConfiguration: UIContentConfiguration {
  let row: AgentListRow
  let place: String
  /// Whose home it is, when the footer names that home rather than the agent.
  var bot: Bot?
  /// nil on a row without workers.
  var workersOpen: Bool?
  var onToggleWorkers: () -> Void = {}

  func makeContentView() -> UIView & UIContentView { AgentCardView(configuration: self) }
  func updated(for state: UIConfigurationState) -> AgentCardConfiguration { self }
}

private final class AgentCardView: RowContentView, UIContentView {
  private let dot = AgentStatusDot()
  private let branch = LucideView(.cornerDownRight, size: 12, strokeWidth: 2, color: Palette.textMuted)
  private let fork = LucideView(.gitFork, size: 13, strokeWidth: 2, color: Palette.textSecondary)
  // agents/MobileAgentListRows.tsx: title 15/20, time 12, preview 14/19, place 12 under a 13 pt mark.
  private let title = TextLabel(size: 15, weight: .medium, lineHeight: 20)
  private let time = TextLabel(size: 12, color: Palette.textMuted, tabular: true)
  private let detail = TextLabel(size: 14, color: Palette.textSecondary, lineHeight: 19, lines: 2)
  private let mark = FilledIconView(size: 13)
  private let avatar = BotAvatarView(size: 14)
  private let place = TextLabel(size: 12, color: Palette.textMuted)
  private let bell = UIImageView(
    image: UIImage(systemName: "bell.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .medium)))
  private let workers = UIButton(type: .system)
  private lazy var dotInset = dot.centerXAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg + 6)
  private lazy var titleInset = titleLine.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg + 24)
  private let titleLine = UIStackView()

  var configuration: UIContentConfiguration { didSet { apply() } }

  init(configuration: AgentCardConfiguration) {
    self.configuration = configuration
    super.init(frame: .zero)
    titleLine.spacing = Spacing.xs
    titleLine.alignment = .center
    titleLine.addArrangedSubview(fork)
    titleLine.addArrangedSubview(title)
    titleLine.translatesAutoresizingMaskIntoConstraints = false
    bell.tintColor = Palette.statusAmber
    let footer = UIStackView(arrangedSubviews: [mark, avatar, place, bell])
    footer.axis = .horizontal
    footer.spacing = 6
    footer.alignment = .center
    footer.translatesAutoresizingMaskIntoConstraints = false
    workers.translatesAutoresizingMaskIntoConstraints = false
    workers.addAction(
      UIAction { [weak self] _ in (self?.configuration as? AgentCardConfiguration)?.onToggleWorkers() }, for: .primaryActionTriggered)
    for view in [branch, dot, titleLine, time, detail, footer, workers] as [UIView] { addSubview(view) }
    for view in [time, bell, workers] as [UIView] { view.setContentCompressionResistancePriority(.required, for: .horizontal) }
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    place.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    NSLayoutConstraint.activate([
      branch.trailingAnchor.constraint(equalTo: dot.leadingAnchor, constant: -4),
      branch.centerYAnchor.constraint(equalTo: dot.centerYAnchor),
      dotInset,
      dot.centerYAnchor.constraint(equalTo: title.centerYAnchor),
      titleInset,
      titleLine.topAnchor.constraint(equalTo: topAnchor, constant: 9),
      time.leadingAnchor.constraint(greaterThanOrEqualTo: titleLine.trailingAnchor, constant: Spacing.sm),
      time.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
      time.centerYAnchor.constraint(equalTo: titleLine.centerYAnchor),
      detail.leadingAnchor.constraint(equalTo: titleLine.leadingAnchor),
      detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
      detail.topAnchor.constraint(equalTo: titleLine.bottomAnchor, constant: 3),
      footer.leadingAnchor.constraint(equalTo: titleLine.leadingAnchor),
      footer.trailingAnchor.constraint(lessThanOrEqualTo: workers.leadingAnchor, constant: -Spacing.sm),
      footer.topAnchor.constraint(equalTo: detail.bottomAnchor, constant: 3),
      footer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
      workers.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
      workers.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
    ])
    apply()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// The workers toggle is small in the footer line, so it takes touches from around it.
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    if !workers.isHidden, workers.frame.insetBy(dx: -12, dy: -12).contains(point) { return workers }
    return super.hitTest(point, with: event)
  }

  private func apply() {
    guard let configuration = configuration as? AgentCardConfiguration else { return }
    let row = configuration.row
    dot.set(status: row.state.rawValue)
    let indent = CGFloat(min(row.depth, 3)) * 16
    dotInset.constant = Spacing.lg + 6 + indent
    titleInset.constant = Spacing.lg + 24 + indent
    branch.isHidden = row.depth == 0
    fork.isHidden = !row.forked
    title.font = .systemFont(ofSize: 15, weight: row.unread == true ? .semibold : .medium)
    title.text = row.title
    time.text = RelativeTime.short(row.timeAt)
    let words = Self.words(row)
    detail.runs = words
    detail.isHidden = words.isEmpty
    avatar.isHidden = configuration.bot == nil
    if let bot = configuration.bot { avatar.show(bot) }
    mark.icon = AgentMark.icon(for: row.agent.agentType)
    mark.isHidden = mark.icon == nil || configuration.bot != nil
    place.text = configuration.place
    bell.isHidden = row.unread != true
    let count = row.workers.count
    let workerWords = String(localized: "agents.list.workers", defaultValue: "\(count) workers")
    workers.isHidden = configuration.workersOpen == nil
    if let open = configuration.workersOpen {
      var button = UIButton.Configuration.plain()
      button.attributedTitle = AttributedString(
        workerWords, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 12, weight: .medium)]))
      button.image = (open ? Lucide.chevronDown : .chevronRight).image(size: 13, strokeWidth: 2)
      button.imagePlacement = .trailing
      button.imagePadding = 3
      button.contentInsets = .zero
      button.baseForegroundColor = Palette.textSecondary
      workers.configuration = button
      workers.accessibilityLabel = Self.toggleTitle(workerWords, open: open)
    }
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityLabel = [
      row.title, row.stale ? nil : row.state.label, row.unread == true ? String(localized: "agents.list.unread", defaultValue: "Unread") : nil,
      words.map(\.0).joined(), configuration.place, time.text,
    ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    accessibilityCustomActions = configuration.workersOpen.map { open in
      [
        UIAccessibilityCustomAction(name: Self.toggleTitle(workerWords, open: open)) { _ in
          configuration.onToggleWorkers()
          return true
        }
      ]
    }
  }

  private static func toggleTitle(_ workers: String, open: Bool) -> String {
    open
      ? String(localized: "agents.list.hideWorkers", defaultValue: "Hide \(workers)")
      : String(localized: "agents.list.showWorkers", defaultValue: "Show \(workers)")
  }

  /// The colour of a dot alone must not be what says a turn failed.
  private static func words(_ row: AgentListRow) -> [(String, UIColor)] {
    let group = row.stale ? nil : row.state.group
    let preview = MarkdownPreview.plain(AgentRowText.preview(row.agent, group: group, title: row.title))
    var words: [(String, UIColor)] = []
    if group == .failed { words.append((row.state.label, Palette.statusRed)) }
    if group == .needsYou, preview.isEmpty {
      words.append((String(localized: "agents.sections.needsYou", defaultValue: "Needs you"), Palette.agentQuestionText))
    }
    if !preview.isEmpty { words.append(((words.isEmpty ? "" : " · ") + preview, Palette.textSecondary)) }
    return words
  }
}
