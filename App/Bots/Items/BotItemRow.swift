import OrcaCore
import UIKit

/// One row of the Items tab (items/MobileBotItemRow.tsx, MobileBotNeedsYouAskRow.tsx): a glyph, a title over what
/// it asks or waits on, its age, and under a Needs you row the answers that can be given from here.
struct BotItemRowConfiguration: UIContentConfiguration {
  struct Chip {
    var label: String
    var quiet = false
    var action: () -> Void
  }

  /// What an approval's answers allow, over them.
  struct Consent {
    var prompt: TranscriptItem.Prompt
    var opened: Bool
    var toggle: () -> Void
  }

  struct Owner {
    var bot: Bot
    var session: HostSession
    var source: String?
  }

  enum Glyph {
    case image(UIImage, UIColor?)
    case spinner
  }

  var glyph: Glyph
  var number: Int?
  var title: String
  /// Whose it is, and where it comes from, in a list of several bots'.
  var owner: Owner?
  var dimmed = false
  var strong = false
  var line: String?
  var lines = 1
  var unseen = false
  var trailing: String?
  /// The first of the pictures its question carries.
  var thumbnail: ImageViewerController.Source?
  var consent: Consent?
  var chips: [Chip] = []
  /// The row's width, so its answers wrap right the first time it is measured.
  var width: CGFloat = 0

  func makeContentView() -> UIView & UIContentView { BotItemRowView(configuration: self) }
  func updated(for state: UIConfigurationState) -> BotItemRowConfiguration { self }
}

private final class BotItemRowView: RowContentView, UIContentView {
  private let glyph = UIImageView()
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let title = TextLabel(size: 15, lines: 2)
  private let line = TextLabel(size: 13, color: Palette.textSecondary, lines: 1)
  private let ownerFace = BotAvatarView(size: 14, circular: true)
  private let ownerName = TextLabel(size: 12, color: Palette.textMuted)
  private lazy var owner = UIStackView(arrangedSubviews: [ownerFace, ownerName])
  private let dot = UIView()
  private let trailing = TextLabel(size: 12, color: Palette.textMuted, tabular: true)
  private let thumb = UIImageView()
  private let consent = BotAskConsentView()
  private let chips = FlowView()
  private var load: Task<Void, Never>?

  var configuration: UIContentConfiguration { didSet { apply() } }

  init(configuration: BotItemRowConfiguration) {
    self.configuration = configuration
    super.init(frame: .zero)
    glyph.contentMode = .center
    spinner.transform = CGAffineTransform(scaleX: 0.75, y: 0.75)
    spinner.color = Palette.statusAmber
    dot.backgroundColor = Palette.accentBlue
    dot.layer.cornerRadius = 3.5
    thumb.contentMode = .scaleAspectFill
    thumb.clipsToBounds = true
    thumb.layer.cornerRadius = 8
    thumb.layer.cornerCurve = .continuous
    thumb.backgroundColor = Palette.bgRaised
    let text = UIStackView(arrangedSubviews: [title, owner, line])
    owner.spacing = 5
    owner.alignment = .center
    text.axis = .vertical
    text.spacing = 3
    let age = UIStackView(arrangedSubviews: [dot, trailing])
    age.spacing = 5
    age.alignment = .center
    let end = UIStackView(arrangedSubviews: [age, thumb])
    end.axis = .vertical
    end.alignment = .trailing
    end.spacing = 6
    // The words take all the room the age leaves.
    for label in [title, line] { label.setContentHuggingPriority(.init(100), for: .horizontal) }
    let narrow = end.widthAnchor.constraint(equalToConstant: 0)
    narrow.priority = .init(200)
    let row = UIStackView(arrangedSubviews: [text, end])
    row.alignment = .top
    row.spacing = Spacing.sm
    let column = UIStackView(arrangedSubviews: [row, consent, chips])
    column.axis = .vertical
    column.spacing = Spacing.sm
    for view in [glyph, spinner, column] as [UIView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }
    trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
    trailing.setContentHuggingPriority(.required, for: .horizontal)
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    NSLayoutConstraint.activate([
      narrow,
      glyph.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      glyph.widthAnchor.constraint(equalToConstant: 18),
      glyph.heightAnchor.constraint(equalToConstant: 18),
      glyph.topAnchor.constraint(equalTo: column.topAnchor),
      spinner.centerXAnchor.constraint(equalTo: glyph.centerXAnchor),
      spinner.centerYAnchor.constraint(equalTo: glyph.centerYAnchor),
      column.leadingAnchor.constraint(equalTo: glyph.trailingAnchor, constant: 10),
      column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      column.topAnchor.constraint(equalTo: topAnchor, constant: 12),
      column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
      dot.widthAnchor.constraint(equalToConstant: 7),
      dot.heightAnchor.constraint(equalToConstant: 7),
      thumb.widthAnchor.constraint(equalToConstant: 40),
      thumb.heightAnchor.constraint(equalToConstant: 40),
    ])
    apply()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func apply() {
    guard let configuration = configuration as? BotItemRowConfiguration else { return }
    switch configuration.glyph {
    case .image(let image, let tint):
      glyph.image = image
      glyph.tintColor = tint
      glyph.isHidden = false
      spinner.stopAnimating()
    case .spinner:
      glyph.isHidden = true
      spinner.startAnimating()
    }
    title.font = .systemFont(ofSize: 15, weight: configuration.strong ? .semibold : .regular)
    title.runs =
      (configuration.number.map { [("#\($0) ", Palette.textMuted)] } ?? [])
      + [(configuration.title, configuration.dimmed ? Palette.textSecondary : Palette.textPrimary)]
    owner.isHidden = configuration.owner == nil
    if let shown = configuration.owner {
      ownerFace.show(shown.bot, session: shown.session)
      ownerName.text = [shown.bot.name, shown.source].compactMap { $0 }.joined(separator: " · ")
    }
    line.text = configuration.line
    line.numberOfLines = configuration.lines
    line.isHidden = configuration.line?.isEmpty != false
    dot.isHidden = !configuration.unseen
    trailing.text = configuration.trailing
    trailing.isHidden = configuration.trailing == nil
    load?.cancel()
    thumb.isHidden = configuration.thumbnail == nil
    switch configuration.thumbnail {
    case .image(let image): thumb.image = image
    case .load(let read):
      thumb.image = nil
      load = Task { [weak self] in
        let image = await read(false)
        guard !Task.isCancelled else { return }
        self?.thumb.image = image
      }
    case nil: thumb.image = nil
    }
    consent.show(configuration.consent)
    chips.isHidden = configuration.chips.isEmpty
    if chips.bounds.width == 0 { chips.measured = configuration.width - Spacing.lg * 2 - 28 }
    chips.show(
      configuration.chips.map { chip in
        var style = UIButton.Configuration.gray()
        style.cornerStyle = .capsule
        style.title = chip.label
        style.titleLineBreakMode = .byTruncatingTail
        style.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 13, bottom: 7, trailing: 13)
        style.baseForegroundColor = chip.quiet ? Palette.textSecondary : Palette.textPrimary
        style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
          var attributes = $0
          attributes.font = .systemFont(ofSize: 14, weight: .medium)
          return attributes
        }
        let button = UIButton(
          configuration: style,
          primaryAction: UIAction { _ in
            Haptics.select()
            chip.action()
          })
        button.accessibilityLabel = String(localized: "bots.needs.actionFor", defaultValue: "\(chip.label): \(configuration.title)")
        return button
      })
  }
}

/// What an approval would let the agent do: why, the path outside its reach and the command, a long one cut short
/// until it is opened (NeedsYouApprovalContext).
private final class BotAskConsentView: UIStackView {
  override init(frame: CGRect) {
    super.init(frame: frame)
    axis = .vertical
    spacing = 6
  }

  required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ consent: BotItemRowConfiguration.Consent?) {
    arrangedSubviews.forEach { $0.removeFromSuperview() }
    defer { isHidden = arrangedSubviews.isEmpty }
    guard let consent else { return }
    let prompt = consent.prompt
    let command = prompt.command
    let whole = command?.command ?? (prompt.detail == prompt.explanation ? nil : prompt.detail) ?? ""
    let preview = String(whole.split(separator: "\n", omittingEmptySubsequences: false).prefix(4).joined(separator: "\n").prefix(512))
    // Allowing it also lets it out of the sandbox, which is never left for Details.
    let rest = consent.opened || command?.leavesSandbox == true ? command?.otherArguments : nil
    let text = consent.opened ? whole : preview
    if let words = prompt.explanation, !words.isEmpty { line(ChatPromptCard.localized(explanation: words, of: prompt)) }
    if let reason = prompt.reason, !reason.isEmpty {
      line(reason, label: String(localized: "chat.permission.reason", defaultValue: "Reason: "))
    }
    if let path = prompt.blockedPath, !path.isEmpty, !text.contains(path), rest?.contains(path) != true {
      line(path, label: String(localized: "chat.permission.needsAccessTo", defaultValue: "Needs access to: "))
    }
    if !text.isEmpty { code(text) }
    if let rest { code(rest) }
    guard preview != whole || (command?.otherArguments != nil && command?.leavesSandbox == false) else { return }
    var style = UIButton.Configuration.plain()
    style.title =
      consent.opened
      ? String(localized: "common.hideDetails", defaultValue: "Hide details") : String(localized: "common.details", defaultValue: "Details")
    style.image = (consent.opened ? Lucide.chevronUp : .chevronDown).image(size: 14)
    style.imagePlacement = .trailing
    style.imagePadding = 4
    style.contentInsets = .init(top: 4, leading: 0, bottom: 4, trailing: 0)
    style.baseForegroundColor = Palette.textSecondary
    style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
      var attributes = $0
      attributes.font = .systemFont(ofSize: 13, weight: .medium)
      return attributes
    }
    let button = UIButton(
      configuration: style,
      primaryAction: UIAction { _ in
        Haptics.select()
        consent.toggle()
      })
    button.contentHorizontalAlignment = .leading
    addArrangedSubview(button)
  }

  private func line(_ text: String, label: String = "") {
    let view = TextLabel(size: 13, lines: 0)
    view.runs = [(label, Palette.textPrimary), (text, Palette.textSecondary)].filter { !$0.0.isEmpty }
    addArrangedSubview(view)
  }

  private func code(_ text: String) {
    let label = TextLabel(size: 12, lines: 0)
    label.font = Typography.mono(12)
    label.text = text
    let box = UIView()
    box.backgroundColor = Palette.translucentFill
    box.layer.cornerRadius = Radius.control
    box.layer.cornerCurve = .continuous
    box.addSubview(label)
    label.pin(to: box, insets: .init(top: 6, left: 8, bottom: 6, right: 8))
    addArrangedSubview(box)
  }
}

/// Lays its views out in rows, wrapping where the next no longer fits.
final class FlowView: UIView {
  private let gap: CGFloat = 8
  var measured: CGFloat = 0

  func show(_ views: [UIView]) {
    subviews.forEach { $0.removeFromSuperview() }
    views.forEach(addSubview)
    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  @discardableResult
  private func place(width: CGFloat, set: Bool) -> CGFloat {
    var at = CGPoint.zero
    var row: CGFloat = 0
    for view in subviews {
      let fit = view.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
      let size = CGSize(width: min(width, ceil(fit.width)), height: ceil(fit.height))
      if at.x > 0, at.x + size.width > width {
        at = CGPoint(x: 0, y: at.y + row + gap)
        row = 0
      }
      if set {
        let x = effectiveUserInterfaceLayoutDirection == .rightToLeft ? width - at.x - size.width : at.x
        view.frame = CGRect(origin: CGPoint(x: x, y: at.y), size: size)
      }
      at.x += size.width + gap
      row = max(row, size.height)
    }
    return at.y + row
  }

  override var intrinsicContentSize: CGSize {
    CGSize(width: UIView.noIntrinsicMetric, height: subviews.isEmpty ? 0 : place(width: max(1, measured), set: false))
  }

  override func systemLayoutSizeFitting(
    _ target: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority, verticalFittingPriority vertical: UILayoutPriority
  ) -> CGSize {
    CGSize(width: target.width, height: place(width: target.width, set: false))
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    if measured != bounds.width {
      measured = bounds.width
      invalidateIntrinsicContentSize()
    }
    place(width: bounds.width, set: true)
  }
}
