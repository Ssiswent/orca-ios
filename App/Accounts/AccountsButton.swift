import UIKit

/// The accounts page's button: bgRaised, 12 pt corners, 44 pt tall,
/// a centred 14 pt semibold label; the primary one is textPrimary with bgBase text, a destructive one red text.
final class AccountsButton: UIButton {
  var label = "" { didSet { configuration?.attributedTitle = AttributedString(label, attributes: titleAttributes) } }
  var onPress: (() -> Void)?
  private let primary: Bool
  var destructive = false { didSet { configuration?.attributedTitle = AttributedString(label, attributes: titleAttributes) } }

  private var titleAttributes: AttributeContainer {
    AttributeContainer([
      .font: UIFont.systemFont(ofSize: Typography.bodySize, weight: .semibold),
      .foregroundColor: destructive ? Palette.statusRed : primary ? Palette.bgBase : Palette.textPrimary,
    ])
  }

  override var menu: UIMenu? {
    didSet { showsMenuAsPrimaryAction = menu != nil }
  }

  override var isEnabled: Bool {
    didSet { alpha = isEnabled ? 1 : 0.45 }
  }

  init(primary: Bool = false) {
    self.primary = primary
    super.init(frame: .zero)
    var configuration = UIButton.Configuration.plain()
    configuration.background.backgroundColor = primary ? Palette.textPrimary : Palette.bgRaised
    configuration.background.cornerRadius = 12
    configuration.contentInsets = .init(top: Spacing.sm, leading: Spacing.lg, bottom: Spacing.sm, trailing: Spacing.lg)
    configuration.titleLineBreakMode = .byTruncatingTail
    self.configuration = configuration
    configurationUpdateHandler = { button in
      button.alpha = !button.isEnabled ? 0.45 : button.isHighlighted ? Feedback.pressedOpacity : 1
    }
    heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    addAction(UIAction { [weak self] _ in self?.onPress?() }, for: .primaryActionTriggered)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
