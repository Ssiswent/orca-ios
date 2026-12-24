import OrcaCore
import UIKit

/// An agent a teammate shared (home/bots/MobileHomeBotListRow.tsx): its face, its name with the people mark, and who
/// shared it. Asleep while its owner's computer is away.
struct SharedAgentRowConfiguration: UIContentConfiguration {
  let row: SharedAgents.Row

  func makeContentView() -> UIView & UIContentView { SharedAgentRowView(configuration: self) }
  func updated(for state: UIConfigurationState) -> SharedAgentRowConfiguration { self }
}

/// A share waiting for an answer (home/bots/MobileSharedAgentRequestRows.tsx): the agent's row, dimmed, with a mail mark.
struct SharedAgentRequestRowConfiguration: UIContentConfiguration {
  let request: SharedAgentRequest
  let answering: Bool

  func makeContentView() -> UIView & UIContentView { SharedAgentRowView(configuration: self) }
  func updated(for state: UIConfigurationState) -> SharedAgentRequestRowConfiguration { self }
}

private final class SharedAgentRowView: RowContentView, UIContentView {
  private let face = BotFaceView(size: .row)
  private let badge = UIView()
  private let mail = LucideView(.mail, size: 10, strokeWidth: 2.5, color: Palette.textPrimary)
  private let name = TextLabel(size: 15)
  private let line = TextLabel(size: 13, color: Palette.textMuted)
  private let time = TextLabel(size: 12, color: Palette.textMuted, tabular: true)
  private let view = TextLabel(size: 13, weight: .semibold)
  private let spinner = UIActivityIndicatorView(style: .medium)

  var configuration: UIContentConfiguration { didSet { apply() } }

  init(configuration: UIContentConfiguration) {
    self.configuration = configuration
    super.init(frame: .zero)
    let people = LucideView(.users, size: 13, strokeWidth: 2, color: Palette.textMuted)
    let title = UIStackView(arrangedSubviews: [name, people])
    title.spacing = Spacing.xs
    title.alignment = .center
    let text = UIStackView(arrangedSubviews: [title, line])
    text.axis = .vertical
    text.spacing = 3
    text.alignment = .leading
    spinner.keepWidth()
    let trailing = UIStackView(arrangedSubviews: [time, view, spinner])
    trailing.alignment = .center
    for label in [name, line] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
    for label in [time, view] {
      label.setContentCompressionResistancePriority(.required, for: .horizontal)
      label.setContentHuggingPriority(.required, for: .horizontal)
    }
    badge.backgroundColor = Palette.bgBase
    badge.layer.cornerRadius = 8
    for child in [face, badge, text, trailing] as [UIView] {
      child.translatesAutoresizingMaskIntoConstraints = false
      addSubview(child)
    }
    mail.translatesAutoresizingMaskIntoConstraints = false
    badge.addSubview(mail)
    let hug = heightAnchor.constraint(equalToConstant: 62)
    hug.priority = .defaultLow
    NSLayoutConstraint.activate([
      heightAnchor.constraint(greaterThanOrEqualToConstant: 62), hug,
      face.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg - 4),
      face.centerYAnchor.constraint(equalTo: centerYAnchor),
      badge.widthAnchor.constraint(equalToConstant: 16), badge.heightAnchor.constraint(equalToConstant: 16),
      badge.trailingAnchor.constraint(equalTo: face.trailingAnchor), badge.bottomAnchor.constraint(equalTo: face.bottomAnchor),
      mail.centerXAnchor.constraint(equalTo: badge.centerXAnchor), mail.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
      text.leadingAnchor.constraint(equalTo: face.trailingAnchor, constant: 10),
      text.centerYAnchor.constraint(equalTo: centerYAnchor),
      text.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: Spacing.sm),
      text.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -Spacing.sm),
      trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    isAccessibilityElement = true
    accessibilityTraits = .button
    apply()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func apply() {
    if let shared = (configuration as? SharedAgentRowConfiguration)?.row {
      face.show(shared.face, session: shared.session, face: shared.isLive ? .idle : .asleep)
      face.alpha = 1
      name.text = shared.name
      name.textColor = shared.isLive ? Palette.textPrimary : Palette.textSecondary
      line.text = SharedAgentText.sharedBy(shared.listing.ownerName)
      time.text = RelativeTime.short(shared.bot.flatMap(SharedAgentText.activityAt))
      badge.isHidden = true
      view.isHidden = true
      spinner.stopAnimating()
      accessibilityLabel = [
        shared.name, line.text, shared.isLive ? nil : BotRowText.offline,
      ].compactMap { $0 }.joined(separator: ", ")
    } else if let configuration = configuration as? SharedAgentRequestRowConfiguration {
      let request = configuration.request
      face.show(request.face, face: .idle)
      face.alpha = 0.6
      name.text = request.botName
      name.textColor = Palette.textMuted
      line.text = String(localized: "bots.share.invite.invitedYou", defaultValue: "\(request.ownerName) invited you")
      time.text = nil
      badge.isHidden = false
      view.isHidden = configuration.answering
      view.text = String(localized: "bots.share.invite.view", defaultValue: "View invite")
      if configuration.answering { spinner.startAnimating() } else { spinner.stopAnimating() }
      accessibilityLabel = [request.botName, line.text].compactMap { $0 }.joined(separator: ", ")
    }
  }
}

@MainActor
enum SharedAgentText {
  static func sharedBy(_ owner: String) -> String {
    String(localized: "bots.share.sharedBy", defaultValue: "Shared by \(owner)")
  }

  static func reconnecting(_ owner: String) -> String {
    String(localized: "bots.shared.reconnecting", defaultValue: "Reconnecting to \(owner)’s computer…")
  }

  static func activityAt(_ bot: Bot) -> Double? { bot.raw["updatedAt"]?.doubleValue }

  /// Its owner stopped sharing it, or this account left.
  static func removed(_ row: SharedAgents.Row, back: @escaping () -> Void) -> UIContentUnavailableConfiguration {
    var config = UIContentUnavailableConfiguration.empty()
    config.image = Lucide.lock.image(size: 34, strokeWidth: 1.6)
    config.imageProperties.tintColor = Palette.textMuted
    config.text = String(localized: "bots.shared.removedTitle", defaultValue: "You no longer have access to \(row.name)")
    config.secondaryText = String(
      localized: "bots.shared.removedBody", defaultValue: "\(row.listing.ownerName) stopped sharing it with you.")
    var button = UIButton.Configuration.glass()
    button.title = String(localized: "bots.shared.backToBots", defaultValue: "Back to bots")
    config.button = button
    config.buttonProperties.primaryAction = UIAction { _ in back() }
    return config
  }
}

/// The bar's title on a shared agent's pages: its face and name over who shared it.
final class SharedAgentTitleView: UIView {
  private let avatar = BotAvatarView(size: 24, circular: true)
  private let name = TextLabel(size: 16, weight: .semibold)
  private let line = TextLabel(size: 11, color: Palette.textSecondary)
  private let dot = UIView()

  init() {
    super.init(frame: .zero)
    dot.layer.cornerRadius = 3
    dot.isHidden = true
    let below = UIStackView(arrangedSubviews: [dot, line])
    below.spacing = Spacing.xs
    below.alignment = .center
    let column = UIStackView(arrangedSubviews: [name, below])
    column.axis = .vertical
    column.alignment = .leading
    let row = UIStackView(arrangedSubviews: [avatar, column])
    row.spacing = Spacing.sm
    row.alignment = .center
    addSubview(row)
    row.pin(to: self)
    NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 6), dot.heightAnchor.constraint(equalToConstant: 6)])
    isAccessibilityElement = true
    accessibilityTraits = .header
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// `live` draws whether the agent's host is reached now.
  func show(_ row: SharedAgents.Row, title: String, line words: String, live: Bool? = nil) {
    avatar.show(row.face, session: row.session)
    name.text = title
    line.text = words
    dot.isHidden = live == nil
    dot.backgroundColor = live == true ? AgentColor.done : Palette.textMuted
    accessibilityLabel = [title, words, live == false ? BotRowText.offline : nil].compactMap { $0 }.joined(separator: ", ")
  }
}
