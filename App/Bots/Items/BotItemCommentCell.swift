import OrcaCore
import UIKit

/// One comment in an item's Activity, on its own card (items/MobileBotItemCommentCard.tsx): a face, who and when, the
/// question it answers, its words, pictures and files, and a question's lines with their answers. Also what the
/// agent's chat is doing until the next answer shows.
struct BotItemCommentConfiguration: UIContentConfiguration {
  enum Face {
    case bot(Bot)
    case person
    case initial(String)
  }

  struct Line {
    var question: String
    /// Set once answered: the line reads "Question → answer".
    var answer: String?
    /// The agent waits on it.
    var open: Bool
  }

  enum Notice {
    case sending
    case failed(String, retry: (() -> Void)?, discard: () -> Void)
  }

  var id: String
  var face: Face?
  var name: String?
  var time: String?
  var quote: (text: String, show: (() -> Void)?)?
  var text = ""
  var images: [ImageViewerController.Source] = []
  var files: [String] = []
  var lines: [Line] = []
  var ended: (text: String, show: (() -> Void)?)?
  var notice: Notice?
  /// What the chat is doing, in place of words.
  var doing: String?
  /// The list's width, so its words wrap right the first time it is measured.
  var width: CGFloat
  var onURL: ((URL) -> Void)?
  var onPath: ((String) -> Void)?
  var onImage: ((Int) -> Void)?

  func makeContentView() -> UIView & UIContentView { BotItemCommentView(configuration: self) }
  func updated(for state: UIConfigurationState) -> BotItemCommentConfiguration { self }
}

private final class BotItemCommentView: RowContentView, UIContentView {
  private let card = UIView()
  private let column = UIStackView()
  private let head = UIStackView()
  private let avatar = BotAvatarView(size: 24, circular: true)
  private let mark = LucideView(.userRound, size: 14, strokeWidth: 2.2, color: Palette.textSecondary)
  private let own = UIView()
  private let author = TextLabel(size: 15, weight: .semibold)
  private let time = TextLabel(size: 12, color: Palette.textMuted, tabular: true)
  private let quote = UIButton(configuration: .plain())
  private let body = ChatAnswerMarkdownView()
  private let images = ChatImageStack()
  private let extras = UIStackView()

  var configuration: UIContentConfiguration { didSet { apply() } }

  init(configuration: BotItemCommentConfiguration) {
    self.configuration = configuration
    super.init(frame: .zero)
    card.backgroundColor = Palette.bgPanel
    card.layer.cornerRadius = Radius.surface
    card.layer.cornerCurve = .continuous
    own.backgroundColor = Palette.bgRaised
    own.layer.cornerRadius = 12
    own.addSubview(mark)
    NSLayoutConstraint.activate([
      own.widthAnchor.constraint(equalToConstant: 24), own.heightAnchor.constraint(equalToConstant: 24),
      mark.centerXAnchor.constraint(equalTo: own.centerXAnchor), mark.centerYAnchor.constraint(equalTo: own.centerYAnchor),
    ])
    author.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    time.setContentCompressionResistancePriority(.required, for: .horizontal)
    for view in [avatar, own, author, time, UIView()] { head.addArrangedSubview(view) }
    head.spacing = Spacing.sm
    head.alignment = .center
    quote.contentHorizontalAlignment = .leading
    column.axis = .vertical
    column.spacing = Spacing.sm
    extras.axis = .vertical
    extras.spacing = 6
    for view in [head, quote, body, images, extras] as [UIView] { column.addArrangedSubview(view) }
    for (view, parent) in [(card, self as UIView), (column, card)] as [(UIView, UIView)] {
      view.translatesAutoresizingMaskIntoConstraints = false
      parent.addSubview(view)
    }
    NSLayoutConstraint.activate([
      card.topAnchor.constraint(equalTo: topAnchor, constant: 6), card.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
      card.leadingAnchor.constraint(equalTo: leadingAnchor), card.trailingAnchor.constraint(equalTo: trailingAnchor),
      column.topAnchor.constraint(equalTo: card.topAnchor, constant: Spacing.md),
      column.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -Spacing.md),
      column.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Spacing.lg),
      column.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Spacing.lg),
    ])
    apply()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func apply() {
    guard let row = configuration as? BotItemCommentConfiguration else { return }
    head.isHidden = row.face == nil
    avatar.isHidden = true
    own.isHidden = true
    switch row.face {
    case .bot(let bot):
      avatar.isHidden = false
      avatar.show(bot)
    case .initial(let name):
      avatar.isHidden = false
      avatar.show(initialOf: name)
    case .person: own.isHidden = false
    case nil: break
    }
    author.isHidden = row.doing == nil && row.name == nil
    author.font = .systemFont(ofSize: row.doing == nil ? 15 : 14, weight: row.doing == nil ? .semibold : .regular)
    author.runs = [(row.doing ?? row.name ?? "", row.doing == nil ? Palette.textPrimary : Palette.textMuted)]
    time.text = row.time
    time.isHidden = row.time == nil
    let quoted = row.quote
    quote.isHidden = quoted == nil
    if let quoted {
      var style = UIButton.Configuration.plain()
      style.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0)
      style.titleLineBreakMode = .byTruncatingTail
      style.attributedTitle = AttributedString(
        String(localized: "bots.items.comment.replyingTo", defaultValue: "Replying to:") + " " + quoted.text,
        attributes: .init([.font: UIFont.systemFont(ofSize: 13)]))
      style.baseForegroundColor = Palette.textMuted
      quote.configuration = style
      quote.isUserInteractionEnabled = quoted.show != nil
      quote.accessibilityLabel = String(
        localized: "bots.items.activity.replyingTo", defaultValue: "Replying to: \(quoted.text). Go to the question")
      quote.removeAction(identifiedBy: .init("show"), for: .primaryActionTriggered)
      quote.addAction(UIAction(identifier: .init("show")) { _ in quoted.show?() }, for: .primaryActionTriggered)
    }
    body.isHidden = row.text.isEmpty
    body.onOpenURL = row.onURL
    body.onOpenPath = row.onPath
    if !row.text.isEmpty {
      body.setWidth(row.width - Spacing.lg * 2)
      body.show(row.text, streaming: false, identity: row.id)
    }
    images.onOpen = row.onImage
    images.show(row.images)
    extras.arrangedSubviews.forEach { $0.removeFromSuperview() }
    for path in row.files { extras.addArrangedSubview(file(path, open: row.onPath)) }
    for (index, line) in row.lines.enumerated() { extras.addArrangedSubview(self.line(line, row, index)) }
    if let ended = row.ended { extras.addArrangedSubview(link(ended.text, action: ended.show)) }
    switch row.notice {
    case .sending:
      extras.addArrangedSubview(
        TextLabel(String(localized: "bots.items.ask.sending", defaultValue: "Sending…"), size: 13, color: Palette.textMuted))
    case .failed(let words, let retry, let discard):
      let icon = LucideView(.circleAlert, size: 13, color: Palette.statusRed)
      let views: [UIView] =
        [icon, TextLabel(words, size: 13, color: Palette.statusRed)]
        + (retry.map { [link(String(localized: "bots.items.activity.retry", defaultValue: "Retry"), strong: true, action: $0)] } ?? [])
        + [link(String(localized: "bots.items.activity.discard", defaultValue: "Discard"), action: discard), UIView()]
      let line = UIStackView(arrangedSubviews: views)
      line.spacing = Spacing.sm
      line.alignment = .center
      extras.addArrangedSubview(line)
    case nil: break
    }
    extras.isHidden = extras.arrangedSubviews.isEmpty
  }

  private func line(_ line: BotItemCommentConfiguration.Line, _ row: BotItemCommentConfiguration, _ index: Int) -> UIView {
    if let answer = line.answer {
      let label = TextLabel(size: 15, lines: 0)
      label.runs = [("\(BotItemAnswerText.line(line.question)) → ", Palette.textMuted), (answer, Palette.textSecondary)]
      return label
    }
    let view = ChatAnswerMarkdownView()
    view.onOpenURL = row.onURL
    view.onOpenPath = row.onPath
    view.alpha = line.open ? 1 : 0.6
    view.setWidth(row.width - Spacing.lg * 2)
    view.show(line.question, streaming: false, identity: "\(row.id):\(index)")
    return view
  }

  private func file(_ path: String, open: ((String) -> Void)?) -> UIView {
    var style = UIButton.Configuration.gray()
    let name = BotItemLinkName.file(path)
    style.title = name
    style.image = Lucide.file.image(size: 15)
    style.imagePadding = 6
    style.titleLineBreakMode = .byTruncatingMiddle
    style.baseForegroundColor = Palette.textPrimary
    style.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 12)
    let button = UIButton(configuration: style, primaryAction: UIAction { _ in open?(path) })
    let row = UIStackView(arrangedSubviews: [button, UIView()])
    return row
  }

  private func link(_ words: String, strong: Bool = false, action: (() -> Void)?) -> UIView {
    guard let action else { return TextLabel(words, size: 13, color: Palette.textMuted) }
    var style = UIButton.Configuration.plain()
    style.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0)
    style.baseForegroundColor = strong ? Palette.textPrimary : Palette.textMuted
    style.attributedTitle = AttributedString(words, attributes: .init([.font: UIFont.systemFont(ofSize: 13, weight: strong ? .medium : .regular)]))
    let button = UIButton(configuration: style, primaryAction: UIAction { _ in action() })
    button.contentHorizontalAlignment = .leading
    return button
  }
}

/// An Activity line that isn't a comment: a glyph, words, and when.
struct BotItemEventConfiguration: UIContentConfiguration {
  var icon: UIImage?
  var runs: [(String, UIColor)]
  var lines = 0
  /// Under the line: an edit's before and after, a worker's report.
  var details: [(text: String, color: UIColor, struck: Bool)] = []
  /// Set on a line that opens to its details.
  var expanded: Bool?
  var time: String?

  func makeContentView() -> UIView & UIContentView { BotItemEventView(configuration: self) }
  func updated(for state: UIConfigurationState) -> BotItemEventConfiguration { self }
}

private final class BotItemEventView: RowContentView, UIContentView {
  private let icon = UIImageView()
  private let words = TextLabel(size: 14, lines: 0)
  private let chevron = LucideView(.chevronRight, size: 12, color: Palette.textMuted)
  private let time = TextLabel(size: 12, color: Palette.textMuted, tabular: true)
  private let details = UIStackView()

  var configuration: UIContentConfiguration { didSet { apply() } }

  init(configuration: BotItemEventConfiguration) {
    self.configuration = configuration
    super.init(frame: .zero)
    icon.contentMode = .center
    icon.tintColor = Palette.textMuted
    details.axis = .vertical
    details.spacing = 2
    time.setContentCompressionResistancePriority(.required, for: .horizontal)
    time.setContentHuggingPriority(.required, for: .horizontal)
    let head = UIStackView(arrangedSubviews: [words, chevron, time])
    head.alignment = .top
    head.spacing = 6
    let column = UIStackView(arrangedSubviews: [head, details])
    column.axis = .vertical
    column.spacing = Spacing.xs
    for view in [icon, column] as [UIView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }
    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      icon.widthAnchor.constraint(equalToConstant: 16), icon.heightAnchor.constraint(equalToConstant: 18),
      icon.topAnchor.constraint(equalTo: column.topAnchor),
      column.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
      column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      column.topAnchor.constraint(equalTo: topAnchor, constant: 6),
      column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
    ])
    apply()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func apply() {
    guard let row = configuration as? BotItemEventConfiguration else { return }
    icon.image = row.icon
    words.numberOfLines = row.lines
    words.runs = row.runs
    time.text = row.time
    time.isHidden = row.time == nil
    chevron.isHidden = row.expanded == nil
    chevron.icon = row.expanded == true ? .chevronDown : .chevronRight
    details.arrangedSubviews.forEach { $0.removeFromSuperview() }
    for detail in row.expanded == false ? [] : row.details {
      details.addArrangedSubview(TextLabel(detail.struck ? "− \(detail.text)" : detail.text, size: 13, color: detail.color, lines: 0))
    }
    details.isHidden = details.arrangedSubviews.isEmpty
  }
}
