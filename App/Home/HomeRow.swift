import OrcaCore
import UIKit

/// A Home row of two lines (home/MobileHomeFeedAskRow.tsx): whose it is on the left, its name, then a few words with
/// how many more there are and its age.
struct HomeRowConfiguration: UIContentConfiguration {
  enum Leading {
    case bot(Bot)
    case agent(String?)
    case icon(Lucide)
  }

  var leading: Leading
  var title: String
  var words: String
  var more = 0
  /// Epoch milliseconds.
  var at: Double?
  var unread = false

  func makeContentView() -> UIView & UIContentView { HomeRowView(configuration: self) }
  func updated(for state: UIConfigurationState) -> HomeRowConfiguration { self }
}

private final class HomeRowView: RowContentView, UIContentView {
  private let avatar = BotAvatarView(size: 22)
  private let mark = FilledIconView(size: 18)
  private let logo = UIImageView()
  private let glyph = LucideView(.folder, size: 18, strokeWidth: 2, color: Palette.textSecondary)
  private let title = TextLabel(size: 16, weight: .medium, lineHeight: 21)
  private let words = TextLabel(size: 14, color: Palette.textMuted, lineHeight: 19)
  private let more = TextLabel(size: 14, color: Palette.textMuted, lineHeight: 19, tabular: true)
  private let time = TextLabel(size: 12, color: Palette.textMuted, tabular: true)

  var configuration: UIContentConfiguration { didSet { apply() } }

  init(configuration: HomeRowConfiguration) {
    self.configuration = configuration
    super.init(frame: .zero)
    logo.translatesAutoresizingMaskIntoConstraints = false
    let line = UIStackView(arrangedSubviews: [words, more, UIView(), time])
    line.spacing = Spacing.sm
    line.alignment = .center
    line.translatesAutoresizingMaskIntoConstraints = false
    words.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    for label in [more, time] { label.setContentCompressionResistancePriority(.required, for: .horizontal) }
    for view in [avatar, mark, logo, glyph, title, line] as [UIView] { addSubview(view) }
    for view in [avatar, mark, logo, glyph] as [UIView] {
      view.centerXAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg + 11).isActive = true
      view.centerYAnchor.constraint(equalTo: title.centerYAnchor).isActive = true
    }
    NSLayoutConstraint.activate([
      title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg + 22 + Spacing.md),
      title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Spacing.lg),
      title.topAnchor.constraint(equalTo: topAnchor, constant: 9),
      line.leadingAnchor.constraint(equalTo: title.leadingAnchor),
      line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      line.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 1),
      line.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
    ])
    apply()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func apply() {
    guard let row = configuration as? HomeRowConfiguration else { return }
    for view in [avatar, mark, logo, glyph] as [UIView] { view.isHidden = true }
    switch row.leading {
    case .bot(let bot):
      avatar.isHidden = false
      avatar.show(bot)
    case .agent(let type):
      if let icon = AgentMark.icon(for: type) {
        mark.isHidden = false
        mark.icon = icon
      } else if let image = AgentMark.logo(for: type, size: 18) {
        logo.isHidden = false
        logo.image = image
      } else {
        glyph.isHidden = false
        glyph.icon = .squareTerminal
      }
    case .icon(let icon):
      glyph.isHidden = false
      glyph.icon = icon
    }
    title.font = .systemFont(ofSize: 16, weight: row.unread ? .semibold : .medium)
    title.text = row.title
    words.text = row.words
    more.text = "+\(row.more)"
    more.isHidden = row.more == 0
    time.text = row.at.map { RelativeTime.short($0) } ?? ""
    time.isHidden = row.at == nil
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityLabel = [
      row.title, row.unread ? String(localized: "agents.list.unread", defaultValue: "Unread") : nil, row.words,
      row.more > 0 ? "+\(row.more)" : nil, time.text,
    ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
  }
}
