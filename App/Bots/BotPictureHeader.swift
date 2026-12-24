import UIKit

/// A new bot's picture over its form: a tap on it, or on the small button at its corner, draws another.
final class BotPictureHeader: UIView {
  let avatar = BotAvatarView(size: 72)
  var onShuffle: () -> Void = {}

  init() {
    super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 104))
    addSubview(avatar)
    avatar.isUserInteractionEnabled = true
    avatar.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(shuffle)))
    var configuration = UIButton.Configuration.glass()
    configuration.cornerStyle = .capsule
    configuration.image = Lucide.shuffle.image(size: 14, strokeWidth: 2)
    configuration.baseForegroundColor = Palette.textPrimary
    configuration.contentInsets = .init(top: 6, leading: 6, bottom: 6, trailing: 6)
    let button = UIButton(configuration: configuration)
    button.accessibilityLabel = String(localized: "bots.new.shuffle", defaultValue: "Another picture")
    button.translatesAutoresizingMaskIntoConstraints = false
    button.addTarget(self, action: #selector(shuffle), for: .primaryActionTriggered)
    addSubview(button)
    NSLayoutConstraint.activate([
      avatar.centerXAnchor.constraint(equalTo: safeAreaLayoutGuide.centerXAnchor),
      avatar.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.md),
      button.centerXAnchor.constraint(equalTo: avatar.trailingAnchor, constant: -4),
      button.centerYAnchor.constraint(equalTo: avatar.bottomAnchor, constant: -4),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  @objc private func shuffle() {
    UISelectionFeedbackGenerator().selectionChanged()
    UIView.transition(with: avatar, duration: 0.2, options: .transitionCrossDissolve) { self.onShuffle() }
  }
}
