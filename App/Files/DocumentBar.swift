import UIKit

/// What a document has to say and the next step, on glass over its foot: a conflict, a draft found, unsaved text.
final class DocumentBar: UIVisualEffectView {
  struct Action {
    var title: String
    var isBusy = false
    var run: () -> Void
  }

  struct Content {
    var text: String?
    var color: UIColor = Palette.textSecondary
    /// The way out, beside the text.
    var quiet: Action?
    var primary: Action?
  }

  private let label = TextLabel("", size: Typography.metaSize, lines: 3)
  private let quiet = UIButton(configuration: .plain())
  private let primary = UIButton(configuration: .filled())
  private var content: Content?

  init() {
    super.init(effect: UIGlassEffect(style: .regular))
    cornerConfiguration = .corners(radius: 26)
    quiet.configuration?.baseForegroundColor = Palette.textPrimary
    primary.configuration?.baseBackgroundColor = Palette.textPrimary
    primary.configuration?.baseForegroundColor = Palette.bgBase
    primary.configuration?.cornerStyle = .capsule
    quiet.addAction(UIAction { [weak self] _ in self?.content?.quiet?.run() }, for: .touchUpInside)
    primary.addAction(UIAction { [weak self] _ in self?.content?.primary?.run() }, for: .touchUpInside)
    for button in [quiet, primary] {
      button.setContentCompressionResistancePriority(.required, for: .horizontal)
      button.setContentHuggingPriority(.required, for: .horizontal)
    }
    label.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let row = UIStackView(arrangedSubviews: [label, quiet, primary])
    row.spacing = Spacing.sm
    row.alignment = .center
    contentView.addSubview(row)
    row.pin(to: contentView, insets: UIEdgeInsets(top: 6, left: Spacing.lg, bottom: 6, right: 6))
    contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ content: Content?) {
    self.content = content
    isHidden = content == nil
    guard let content else { return }
    label.text = content.text ?? ""
    label.textColor = content.color
    for (button, action) in [(quiet, content.quiet), (primary, content.primary)] {
      button.isHidden = action == nil
      button.configuration?.title = action?.title
      button.configuration?.showsActivityIndicator = action?.isBusy ?? false
      button.isEnabled = !(action?.isBusy ?? false)
    }
  }
}

/// Lets touches between its views through to what is under it.
final class PassthroughStackView: UIStackView {
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let hit = super.hitTest(point, with: event)
    return hit === self || (hit is UIStackView) ? nil : hit
  }
}
