import OrcaCore
import UIKit

/// The toolbar's Shortcuts panel (MobileTerminalPhoneDockKeys.tsx): named Ctrl combos, the few keys the toolbar
/// lacks, the agent's keys, the reader's own and attachments. It covers the terminal's lower rows rather than
/// resizing the terminal, and stays open while keys are sent.
final class TerminalShortcutsPanel: UIView {
  var onKey: ((KeyboardBarKey) -> Void)?
  var onSmartKey: ((TerminalAgent.Key) -> Void)?
  var onAddKey: (() -> Void)?
  var onDeleteKey: ((KeyboardBarKey, _ source: UIView) -> Void)?
  var latch: ((KeyboardBarKey) -> TerminalKeyControl.Latch)?

  static let maxHeight: CGFloat = 445
  static let minHeight: CGFloat = 224
  static let maxWidth: CGFloat = 560

  private let card = GlassSurface(interactive: true)
  private let column = UIStackView()
  private var agent: TerminalAgent?
  private var custom: [KeyboardBarKey] = []
  private var columns = 0
  private var sends = true
  private var keys: [(key: KeyboardBarKey, control: TerminalKeyControl)] = []
  private var smartKeys: TerminalSmartKeysView?

  private static let named: [(String, String)] = [
    ("c", String(localized: "session.terminalToolbar.interrupt", defaultValue: "Interrupt")),
    ("l", String(localized: "session.terminalToolbar.clearScreen", defaultValue: "Clear screen")),
    ("r", String(localized: "session.terminalToolbar.searchHistory", defaultValue: "Search history")),
    ("d", String(localized: "session.terminalToolbar.endInput", defaultValue: "End input")),
    ("z", String(localized: "session.terminalToolbar.suspend", defaultValue: "Suspend")),
    ("w", String(localized: "session.terminalToolbar.deleteWord", defaultValue: "Delete word")),
  ]

  init() {
    super.init(frame: .zero)
    accessibilityLabel = String(localized: "session.terminalToolbar.shortcuts", defaultValue: "Shortcuts")
    card.cornerConfiguration = .corners(radius: .fixed(Radius.floating))
    card.clipsToBounds = true
    addSubview(card)
    card.pin(to: self)
    let scroll = TerminalKeyScrollView()
    scroll.showsVerticalScrollIndicator = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    column.axis = .vertical
    column.spacing = Spacing.sm
    column.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(column)
    card.contentView.addSubview(scroll)
    scroll.pin(to: card.contentView)
    let content = scroll.contentLayoutGuide
    let fitted = scroll.heightAnchor.constraint(equalTo: column.heightAnchor, constant: 2 * Spacing.md)
    fitted.priority = .defaultLow
    NSLayoutConstraint.activate([
      column.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Spacing.md),
      column.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Spacing.md),
      column.topAnchor.constraint(equalTo: content.topAnchor, constant: Spacing.md),
      column.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Spacing.md),
      column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -2 * Spacing.md),
      fitted,
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(agent: TerminalAgent?, custom: [KeyboardBarKey]) {
    guard agent != self.agent || custom != self.custom else { return }
    self.agent = agent
    self.custom = custom
    if columns > 0 { rebuild() }
  }

  func update(sends: Bool) {
    self.sends = sends
    for (key, control) in keys {
      control.isEnabled = sends
      control.latch = latch?(key) ?? .off
    }
    smartKeys?.isEnabled = sends
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let next = bounds.width > 440 ? 3 : 2
    if bounds.width > 0, next != columns {
      columns = next
      rebuild()
    }
  }

  private func rebuild() {
    for view in column.arrangedSubviews { view.removeFromSuperview() }
    keys = []
    smartKeys = nil
    if let agent, !agent.smartKeys.isEmpty {
      let group = TerminalSmartKeysView(agent: agent, surface: .cell)
      group.onKey = { [weak self] in self?.onSmartKey?($0) }
      smartKeys = group
      column.addArrangedSubview(group)
    }
    heading(String(localized: "session.terminalToolbar.shortcuts", defaultValue: "Shortcuts"))
    grid(Self.named.compactMap { letter, name in
      guard let bytes = TerminalKeyBytes(.character(letter), .control) else { return nil }
      let control = TerminalKeyControl(word: name, combo: bytes.barLabel, surface: .cell)
      control.accessibilityLabel = name
      return cell(.combo(bytes), control)
    }, columns: columns)
    heading(String(localized: "session.terminalMoreKeys.keys", defaultValue: "Keys"))
    let extra: [KeyboardBarKey] = [
      .alt, .combo(TerminalKeyBytes(.tab, .shift)), .combo(TerminalKeyBytes(.home)), .combo(TerminalKeyBytes(.end)),
      .combo(TerminalKeyBytes(.pageUp)), .combo(TerminalKeyBytes(.pageDown)),
    ]
    grid(extra.map { cell($0, TerminalKeyControl($0.glyph, surface: .cell)) }, columns: 3 * (columns - 1))
    heading(String(localized: "session.terminalMoreKeys.yourKeys", defaultValue: "Your keys"))
    let own: [UIView] = custom.map { key in
      let control = TerminalKeyControl(key.glyph, surface: .cell)
      control.accessibilityHint = String(
        localized: "session.terminalMoreKeys.deleteKeyHint", defaultValue: "Long press to delete this key")
      control.onHold = { [weak self, weak control] in
        guard let control else { return }
        self?.onDeleteKey?(key, control)
      }
      return cell(key, control)
    }
    let add = TerminalKeyControl(
      icon: Lucide.plus.image(size: 15), word: String(localized: "session.terminalMoreKeys.add", defaultValue: "Add"))
    add.accessibilityLabel = String(localized: "session.terminalMoreKeys.addCustomKey", defaultValue: "Add custom key")
    add.onPress = { [weak self] in self?.onAddKey?() }
    grid(own + [add], columns: 3 * (columns - 1))
    if let last = column.arrangedSubviews.last { column.setCustomSpacing(Spacing.lg, after: last) }
    grid([
      cell(.action(.photo), TerminalKeyControl(icon: Lucide.image.image(size: 16), word: KeyboardBarKey.action(.photo).displayName)),
      cell(.action(.file), TerminalKeyControl(icon: Lucide.paperclip.image(size: 16), word: KeyboardBarKey.action(.file).displayName)),
    ], columns: 2)
    update(sends: sends)
  }

  private func cell(_ key: KeyboardBarKey, _ control: TerminalKeyControl) -> TerminalKeyControl {
    if control.accessibilityLabel == nil { control.accessibilityLabel = key.spokenName }
    control.onPress = { [weak self] in self?.onKey?(key) }
    keys.append((key, control))
    return control
  }

  private func heading(_ text: String) {
    if let last = column.arrangedSubviews.last { column.setCustomSpacing(Spacing.lg, after: last) }
    let label = TextLabel(text, size: 13, weight: .medium, color: Palette.textSecondary)
    label.accessibilityTraits = .header
    column.addArrangedSubview(label)
  }

  private func grid(_ views: [UIView], columns: Int) {
    for start in stride(from: 0, to: views.count, by: columns) {
      let slice = Array(views[start..<min(start + columns, views.count)])
      // Empty places keep a short last row's keys the width of the others.
      let row = UIStackView(arrangedSubviews: slice + (slice.count..<columns).map { _ in UIView() })
      row.distribution = .fillEqually
      row.spacing = Spacing.sm
      column.addArrangedSubview(row)
    }
  }
}
