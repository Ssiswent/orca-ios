import OrcaCore
import UIKit

/// The page's title and the item's description, folded to three lines (items/MobileBotItemDescription.tsx).
struct BotItemTitleConfiguration: UIContentConfiguration {
  var title: String
  var description: String?
  var whole: Bool
  var width: CGFloat
  var toggle: () -> Void
  var onURL: (URL) -> Void
  var onPath: (String) -> Void

  func makeContentView() -> UIView & UIContentView { BotItemTitleView(configuration: self) }
  func updated(for state: UIConfigurationState) -> BotItemTitleConfiguration { self }
}

private final class BotItemTitleView: RowContentView, UIContentView {
  private let title = TextLabel(size: 22, weight: .semibold, lines: 0)
  private let body = ChatAnswerMarkdownView()
  private let clip = UIView()
  private let more = UIButton(configuration: .plain())
  private lazy var folded = clip.heightAnchor.constraint(equalToConstant: 0)
  private lazy var open = clip.heightAnchor.constraint(equalTo: body.heightAnchor)

  var configuration: UIContentConfiguration { didSet { apply() } }

  init(configuration: BotItemTitleConfiguration) {
    self.configuration = configuration
    super.init(frame: .zero)
    clip.clipsToBounds = true
    body.translatesAutoresizingMaskIntoConstraints = false
    clip.addSubview(body)
    more.contentHorizontalAlignment = .leading
    more.addAction(
      UIAction { [weak self] _ in (self?.configuration as? BotItemTitleConfiguration)?.toggle() }, for: .primaryActionTriggered)
    let column = UIStackView(arrangedSubviews: [title, clip, more])
    column.axis = .vertical
    column.spacing = Spacing.sm
    column.translatesAutoresizingMaskIntoConstraints = false
    addSubview(column)
    NSLayoutConstraint.activate([
      body.topAnchor.constraint(equalTo: clip.topAnchor), body.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
      body.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
      column.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.sm),
      column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.xs),
      column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
      column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
    ])
    title.accessibilityTraits = .header
    apply()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func apply() {
    guard let row = configuration as? BotItemTitleConfiguration else { return }
    title.text = row.title
    let text = row.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    clip.isHidden = text.isEmpty
    body.onOpenURL = row.onURL
    body.onOpenPath = row.onPath
    body.setWidth(row.width - 8)
    body.show(text, streaming: false, identity: "description")
    // Three lines of the chat's own prose.
    let short = ceil(ChatProse.bodySize * 1.45 * 3)
    let long = !text.isEmpty && body.intrinsicContentSize.height > short + 8
    more.isHidden = !long
    var style = UIButton.Configuration.plain()
    style.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0)
    style.baseForegroundColor = Palette.textMuted
    style.attributedTitle = AttributedString(
      row.whole
        ? String(localized: "bots.items.view.showLess", defaultValue: "Show less")
        : String(localized: "bots.items.view.showMore", defaultValue: "Show more"),
      attributes: .init([.font: UIFont.systemFont(ofSize: 14, weight: .medium)]))
    more.configuration = style
    let folds = long && !row.whole
    (folds ? open : folded).isActive = false
    folded.constant = short
    (folds ? folded : open).isActive = true
  }
}

/// The waiting question over the comment box: what the box replies to, and the way back to its answers.
final class BotItemAskStrip: UIView {
  var onOpen: (() -> Void)?
  var onHide: (() -> Void)?
  private let surface = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
  private let words = TextLabel(size: 14, lines: 2)
  private let open = UIControl()
  private let chevron = LucideView(.chevronUp, size: 16, color: Palette.textMuted)
  private let hide = UIButton(configuration: .plain())

  init() {
    super.init(frame: .zero)
    surface.cornerConfiguration = .corners(radius: .fixed(18))
    let dot = UIView()
    dot.backgroundColor = Palette.agentQuestion
    dot.layer.cornerRadius = 4
    let row = UIStackView(arrangedSubviews: [dot, words, chevron])
    row.spacing = 10
    row.alignment = .center
    row.isUserInteractionEnabled = false
    hide.setContentCompressionResistancePriority(.required, for: .horizontal)
    hide.setContentHuggingPriority(.required, for: .horizontal)
    let line = UIStackView(arrangedSubviews: [open, hide])
    line.alignment = .fill
    for (view, parent) in [(surface, self as UIView), (line, surface.contentView), (row, open)] as [(UIView, UIView)] {
      view.translatesAutoresizingMaskIntoConstraints = false
      parent.addSubview(view)
    }
    line.pin(to: surface.contentView)
    NSLayoutConstraint.activate([
      surface.topAnchor.constraint(equalTo: topAnchor), surface.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
      surface.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.md),
      surface.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.md),
      row.topAnchor.constraint(equalTo: open.topAnchor, constant: 10), row.bottomAnchor.constraint(equalTo: open.bottomAnchor, constant: -10),
      row.leadingAnchor.constraint(equalTo: open.leadingAnchor, constant: 14),
      row.trailingAnchor.constraint(equalTo: open.trailingAnchor, constant: -12),
      dot.widthAnchor.constraint(equalToConstant: 8), dot.heightAnchor.constraint(equalToConstant: 8),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 50),
    ])
    open.isAccessibilityElement = true
    open.addAction(UIAction { [weak self] _ in self?.onOpen?() }, for: .touchUpInside)
    hide.configuration?.title = String(localized: "bots.items.comment.hideReplyingTo", defaultValue: "Hide")
    hide.configuration?.baseForegroundColor = Palette.textMuted
    hide.addAction(UIAction { [weak self] _ in self?.onHide?() }, for: .primaryActionTriggered)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ question: String, replies: Bool, opens: Bool, hides: Bool) {
    let head = String(localized: "bots.items.comment.replyingTo", defaultValue: "Replying to:") + " "
    words.runs = (replies ? [(head, Palette.textMuted)] : []) + [(question, Palette.textPrimary)]
    chevron.isHidden = !opens
    open.isUserInteractionEnabled = opens
    open.accessibilityTraits = opens ? .button : .staticText
    let expand = String(localized: "chat.promptStrip.expand", defaultValue: "Expand")
    open.accessibilityLabel = opens ? "\(expand): \(question)" : head + question
    hide.isHidden = !hides
  }
}

/// "4 of 6" with the item before and after it, under the comment box (items/MobileBotItemStepRow.tsx).
final class BotItemStepRow: UIView {
  var onStep: ((Int) -> Void)?
  private let place = TextLabel(size: 13, color: Palette.textMuted, alignment: .center, tabular: true)
  private let previous = UIButton(configuration: .plain())
  private let following = UIButton(configuration: .plain())

  init() {
    super.init(frame: .zero)
    previous.configuration?.image = Lucide.chevronLeft.image(size: 18)
    following.configuration?.image = Lucide.chevronRight.image(size: 18)
    previous.accessibilityLabel = String(localized: "bots.items.view.previous", defaultValue: "Previous item")
    following.accessibilityLabel = String(localized: "bots.items.view.next", defaultValue: "Next item")
    previous.addAction(UIAction { [weak self] _ in self?.onStep?(-1) }, for: .primaryActionTriggered)
    following.addAction(UIAction { [weak self] _ in self?.onStep?(1) }, for: .primaryActionTriggered)
    let row = UIStackView(arrangedSubviews: [previous, place, following])
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
      row.centerXAnchor.constraint(equalTo: centerXAnchor), row.heightAnchor.constraint(equalToConstant: 36),
      place.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(index: Int, total: Int, online: Bool) {
    place.text = String(localized: "bots.items.view.placeOf", defaultValue: "\(index) of \(total)")
    previous.isEnabled = online && index > 1
    following.isEnabled = online && index < total
  }
}
