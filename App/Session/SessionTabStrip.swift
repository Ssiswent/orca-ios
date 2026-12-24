import OrcaCore
import UIKit

/// The session's tabs as iGhostVT's strip draws them: every open tab as a chip in one glass capsule, sharing
/// its width as Safari's do and scrolling once they would get too narrow, the shown one on a soft capsule;
/// a glass + beside it for a new tab. A working agent's chip spins; one waiting on you carries the
/// attention dot. Each chip closes with its ×, or from its long-press menu.
final class SessionTabStrip: UIView {
  var onNewTab: (() -> Void)?
  var onSelect: ((SessionTab) -> Void)?
  /// The view is what was tapped, for a confirm to point at.
  var onClose: ((SessionTab, UIView) -> Void)?
  /// Whether a chip can be dragged out to stand beside another.
  var canDrag: ((SessionTab) -> Bool)?
  /// A chip's long press.
  var menu: ((SessionTab, UIView) -> UIMenu?)?

  private let capsule = UIVisualEffectView(effect: SessionTabStrip.tabGlass())
  private let addGlass = UIVisualEffectView(effect: SessionTabStrip.tabGlass())
  private let scroll = UIScrollView()
  private let chips = UIStackView()
  private let addButton = UIButton(configuration: .plain())
  private var terminalAppearance: UIUserInterfaceStyle = .unspecified

  /// Glass with a light dark tint: the chat scrolling under the strip reads muted rather than as words
  /// behind the tabs, while the glass still shows. A device renders the tint much stronger than the
  /// simulator; past a quarter it turns solid black.
  private static func tabGlass(tint: UIColor? = UIColor.black.withAlphaComponent(0.22)) -> UIGlassEffect {
    let glass = UIGlassEffect(style: .regular)
    glass.tintColor = tint
    glass.isInteractive = true
    return glass
  }

  func useTerminalAppearance(_ style: UIUserInterfaceStyle) {
    guard style != terminalAppearance else { return }
    terminalAppearance = style
    capsule.effect = style == .unspecified ? Self.tabGlass() : Self.tabGlass(tint: nil)
    addGlass.effect = style == .unspecified ? Self.tabGlass() : Self.tabGlass(tint: nil)
    for (chip, tab) in zip(chips.arrangedSubviews.compactMap { $0 as? TabChip }, tabs) { configure(chip, tab) }
  }
  private var tabs: [SessionTab] = []
  private var shownId: String?
  /// The tab in the pane beside.
  private var otherId: String?
  private var agentState: String?
  private var states: [String: AgentListState] = [:]
  /// A bot's Home chat, which has no ×.
  private var homeId: String?
  /// Pictures that stand in for a tab's icon.
  private var marks: [String: UIImage] = [:]

  /// The narrowest a chip gets before the strip scrolls instead.
  private static let minimumChip: CGFloat = 112
  static let height: CGFloat = 52

  init() {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false

    capsule.isHidden = true
    capsule.cornerConfiguration = .capsule()
    capsule.translatesAutoresizingMaskIntoConstraints = false
    scroll.showsHorizontalScrollIndicator = false
    scroll.alwaysBounceHorizontal = false
    // Beside a list the page's safe area reaches past the strip's own leading edge.
    scroll.contentInsetAdjustmentBehavior = .never
    scroll.translatesAutoresizingMaskIntoConstraints = false
    chips.spacing = 2
    chips.alignment = .center
    chips.translatesAutoresizingMaskIntoConstraints = false
    capsule.contentView.addSubview(scroll)
    scroll.addSubview(chips)

    addButton.configuration?.image = Lucide.plus.image(size: 18, strokeWidth: 2.2)
    addButton.configuration?.baseForegroundColor = Palette.textPrimary
    addButton.configuration?.cornerStyle = .capsule
    addButton.addAction(UIAction { [weak self] _ in self?.onNewTab?() }, for: .primaryActionTriggered)
    addButton.accessibilityLabel = String(localized: "session.sheets.newTab", defaultValue: "New tab")
    addButton.translatesAutoresizingMaskIntoConstraints = false

    addGlass.cornerConfiguration = .capsule()
    addGlass.translatesAutoresizingMaskIntoConstraints = false
    addSubview(capsule)
    addSubview(addGlass)
    addGlass.contentView.addSubview(addButton)
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: Self.height),
      capsule.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.md),
      capsule.trailingAnchor.constraint(equalTo: addGlass.leadingAnchor, constant: -Spacing.sm),
      capsule.centerYAnchor.constraint(equalTo: centerYAnchor),
      capsule.heightAnchor.constraint(equalToConstant: 40),
      addGlass.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.md),
      addGlass.centerYAnchor.constraint(equalTo: centerYAnchor),
      addGlass.widthAnchor.constraint(equalToConstant: 40),
      addGlass.heightAnchor.constraint(equalToConstant: 40),
      addButton.leadingAnchor.constraint(equalTo: addGlass.contentView.leadingAnchor),
      addButton.trailingAnchor.constraint(equalTo: addGlass.contentView.trailingAnchor),
      addButton.topAnchor.constraint(equalTo: addGlass.contentView.topAnchor),
      addButton.bottomAnchor.constraint(equalTo: addGlass.contentView.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: capsule.contentView.leadingAnchor, constant: 4),
      scroll.trailingAnchor.constraint(equalTo: capsule.contentView.trailingAnchor, constant: -4),
      scroll.topAnchor.constraint(equalTo: capsule.contentView.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: capsule.contentView.bottomAnchor),
      chips.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
      chips.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
      chips.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      chips.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      chips.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// `agentState`: the shown tab's, which the page knows better than the list; `states`: every tab's.
  func show(tabs: [SessionTab], shownId: String?, otherId: String? = nil, agentState: String?, states: [String: AgentListState], homeId: String?, marks: [String: UIImage]) {
    guard
      tabs != self.tabs || shownId != self.shownId || agentState != self.agentState || states != self.states
        || homeId != self.homeId || otherId != self.otherId || marks != self.marks
    else { return }
    let moved = shownId != self.shownId || tabs.map(\.id) != self.tabs.map(\.id)
    let same = tabs.map(\.id) == self.tabs.map(\.id)
    self.tabs = tabs
    // With nothing open, + stands alone.
    capsule.isHidden = tabs.isEmpty
    self.shownId = shownId
    self.otherId = otherId
    self.agentState = agentState
    self.states = states
    self.homeId = homeId
    self.marks = marks
    if same, chips.arrangedSubviews.count == tabs.count {
      for (chip, tab) in zip(chips.arrangedSubviews.compactMap { $0 as? TabChip }, tabs) { configure(chip, tab) }
    } else {
      chips.arrangedSubviews.forEach { $0.removeFromSuperview() }
      for tab in tabs {
        let chip = TabChip()
        chip.addAction(UIAction { [weak self, weak chip] _ in
          guard let self, let chip, let tab = self.tabs.first(where: { $0.id == chip.tabId }) else { return }
          UISelectionFeedbackGenerator().selectionChanged()
          self.onSelect?(tab)
        }, for: .touchUpInside)
        chip.addInteraction(UIContextMenuInteraction(delegate: self))
        let drag = UIDragInteraction(delegate: self)
        // Off by default on a phone.
        drag.isEnabled = true
        chip.addInteraction(drag)
        chip.onClose = { [weak self, weak chip] in
          guard let self, let chip, let tab = self.tabs.first(where: { $0.id == chip.tabId }) else { return }
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          self.onClose?(tab, chip)
        }
        chips.addArrangedSubview(chip)
        // Equal shares of the capsule, as Safari's tabs; past the minimum the strip scrolls.
        let count = CGFloat(tabs.count)
        let width = chip.widthAnchor.constraint(
          equalTo: scroll.frameLayoutGuide.widthAnchor, multiplier: 1 / count, constant: -(count - 1) * chips.spacing / count)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([width, chip.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumChip)])
        configure(chip, tab)
      }
      setNeedsLayout()
    }
    if moved { revealShown() }
  }

  private func configure(_ chip: TabChip, _ tab: SessionTab) {
    let shown = tab.id == shownId
    let agent = tab.agentId
    let title = tab.id == homeId ? String(localized: "bots.tabs.homeTitle", defaultValue: "Home") : tab.label
    // The workspace's state stands in for the shown tab's on a host that doesn't say it tab by tab.
    let state = shown && (states[tab.id] == nil || tab.chatSessionId != nil) ? agentState : states[tab.id]?.rawValue
    chip.show(
      id: tab.id, title: title, mark: marks[tab.id] == nil ? AgentMark.icon(for: agent) : nil,
      logo: marks[tab.id] ?? AgentMark.logo(for: agent, size: 14), icon: tab.icon,
      shown: shown, fill: shown && tabs.count > 1 ? 0.12 : tab.id == otherId ? 0.05 : 0, state: state, unread: tab.unread && !shown, isPath: tab.titleIsPath,
      closable: tab.id != homeId, terminalAppearance: terminalAppearance)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    // The scroll view sits deeper, and takes its new width only on its own pass.
    capsule.layoutIfNeeded()
    if scroll.bounds.width != revealedWidth { reveal(animated: false) }
  }

  /// The width the shown tab was last brought into view at; a strip not laid out yet, or folded open, needs it again.
  private var revealedWidth: CGFloat = 0

  private func revealShown() {
    layoutIfNeeded()
    reveal(animated: window != nil)
  }

  /// Worked out from the widths, as the chips themselves are laid out later.
  private func reveal(animated: Bool) {
    let visible = scroll.bounds.width
    guard visible > 0, let index = tabs.firstIndex(where: { $0.id == shownId }) else { return }
    let count = CGFloat(tabs.count)
    let share = max(Self.minimumChip, (visible - (count - 1) * chips.spacing) / count)
    revealedWidth = visible
    let start = CGFloat(index) * (share + chips.spacing)
    let end = CGFloat(tabs.count) * (share + chips.spacing) - chips.spacing
    let offset = min(max(scroll.contentOffset.x, start + share + 8 - visible), start - 8)
    scroll.setContentOffset(CGPoint(x: max(0, min(offset, end - visible)), y: 0), animated: animated)
  }
}

extension SessionTabStrip: UIContextMenuInteractionDelegate {
  func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint)
    -> UIContextMenuConfiguration?
  {
    guard let chip = interaction.view as? TabChip, let tab = tabs.first(where: { $0.id == chip.tabId }) else { return nil }
    return UIContextMenuConfiguration(actionProvider: { [weak self] _ in self?.menu?(tab, chip) })
  }
}

extension SessionTabStrip: UIDragInteractionDelegate {
  func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession) -> [UIDragItem] {
    guard let chip = interaction.view as? TabChip, let tab = tabs.first(where: { $0.id == chip.tabId }), canDrag?(tab) == true
    else { return [] }
    // Nothing in it for other apps.
    let item = UIDragItem(itemProvider: NSItemProvider())
    item.localObject = SessionTabDrag(strip: self, id: tab.id)
    return [item]
  }

  func dragInteraction(_ interaction: UIDragInteraction, sessionIsRestrictedToDraggingApplication session: any UIDragSession) -> Bool { true }

  func dragInteraction(_ interaction: UIDragInteraction, previewForLifting item: UIDragItem, session: any UIDragSession)
    -> UITargetedDragPreview?
  {
    guard let chip = interaction.view as? TabChip else { return nil }
    return UITargetedDragPreview(view: chip, parameters: chip.dragShape)
  }

  func dragInteraction(_ interaction: UIDragInteraction, willAnimateLiftWith animator: any UIDragAnimating, session: any UIDragSession) {
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
  }

  // The chip stays in the strip, faded, while its copy is out.
  func dragInteraction(_ interaction: UIDragInteraction, sessionWillBegin session: any UIDragSession) {
    UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
    UIView.animate(withDuration: 0.2) { interaction.view?.alpha = 0.35 }
  }

  func dragInteraction(_ interaction: UIDragInteraction, session: any UIDragSession, didEndWith operation: UIDropOperation) {
    UIView.animate(withDuration: 0.2) { interaction.view?.alpha = 1 }
  }
}

/// One tab: its agent's mark or its kind's icon (a spinner while its agent works), and its title. The shown
/// tab reads in the primary colour on a soft capsule; the rest are bare, secondary text.
private final class TabChip: UIControl {
  private(set) var tabId: String?
  var onClose: (() -> Void)?
  private let close = UIButton(type: .system)
  private let fill = UIView()
  private let mark = FilledIconView(size: 14)
  private let logo = UIImageView()
  private let icon = LucideView(.squareTerminal, size: 14, strokeWidth: 2.1, color: Palette.textSecondary)
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let dot = UIView()
  private let title = TextLabel(size: 14, lines: 1)

  init() {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    fill.isUserInteractionEnabled = false
    fill.layer.cornerRadius = 16
    fill.layer.cornerCurve = .continuous
    fill.translatesAutoresizingMaskIntoConstraints = false
    addSubview(fill)
    spinner.transform = CGAffineTransform(scaleX: 0.65, y: 0.65)
    spinner.hidesWhenStopped = true
    spinner.color = Palette.textSecondary
    dot.layer.cornerRadius = 3
    dot.translatesAutoresizingMaskIntoConstraints = false
    title.lineBreakMode = .byTruncatingTail
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    logo.contentMode = .scaleAspectFit
    logo.translatesAutoresizingMaskIntoConstraints = false
    let row = UIStackView(arrangedSubviews: [dot, spinner, mark, logo, icon, title])
    row.spacing = 6
    row.alignment = .center
    row.isUserInteractionEnabled = false
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    // The × closes the tab in one tap, as iGhostVT's chips do; it is its own target, not the chip's.
    var closeConfig = UIButton.Configuration.plain()
    closeConfig.image = Lucide.x.image(size: 12, strokeWidth: 2.4)
    closeConfig.baseForegroundColor = Palette.textMuted
    closeConfig.contentInsets = .init(top: 6, leading: 6, bottom: 6, trailing: 6)
    close.configuration = closeConfig
    close.accessibilityLabel = String(localized: "session.tabMenu.closeTab", defaultValue: "Close tab")
    close.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .primaryActionTriggered)
    close.translatesAutoresizingMaskIntoConstraints = false
    addSubview(close)
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: 32),
      fill.leadingAnchor.constraint(equalTo: leadingAnchor),
      fill.trailingAnchor.constraint(equalTo: trailingAnchor),
      fill.topAnchor.constraint(equalTo: topAnchor),
      fill.bottomAnchor.constraint(equalTo: bottomAnchor),
      row.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
      row.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -2),
      close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      close.centerYAnchor.constraint(equalTo: centerYAnchor),
      close.widthAnchor.constraint(equalToConstant: 26),
      close.heightAnchor.constraint(equalToConstant: 26),
      row.centerYAnchor.constraint(equalTo: centerYAnchor),
      // Centred in the chip when there is room, as before the ×.
      { let center = row.centerXAnchor.constraint(equalTo: centerXAnchor); center.priority = .defaultHigh; return center }(),
      dot.widthAnchor.constraint(equalToConstant: 6),
      dot.heightAnchor.constraint(equalToConstant: 6),
      logo.widthAnchor.constraint(equalToConstant: 14),
      logo.heightAnchor.constraint(equalToConstant: 14),
    ])
    isAccessibilityElement = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(
    id: String, title text: String, mark agentMark: FilledIcon?, logo agentLogo: UIImage? = nil, icon kind: Lucide, shown: Bool,
    fill amount: CGFloat, state: String?, unread: Bool, isPath: Bool, closable: Bool,
    terminalAppearance: UIUserInterfaceStyle
  ) {
    tabId = id
    title.text = text
    title.font = .systemFont(ofSize: 14, weight: shown || unread ? .semibold : .regular)
    title.lineBreakMode = isPath ? .byTruncatingHead : .byTruncatingTail
    let titleColor = shown || unread ? Palette.textPrimary : Palette.textSecondary
    // The tab can be created before the new workspace traits propagate through the glass.
    title.textColor = terminalAppearance == .unspecified
      ? titleColor : titleColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: terminalAppearance))
    fill.backgroundColor = amount > 0 ? Palette.textPrimary.withAlphaComponent(amount) : .clear
    let working = state == "working" || state == "monitoring"
    if working { spinner.startAnimating() } else { spinner.stopAnimating() }
    mark.icon = agentMark
    mark.isHidden = agentMark == nil || working
    logo.image = agentLogo
    logo.isHidden = agentLogo == nil || working
    icon.icon = kind
    icon.isHidden = agentMark != nil || agentLogo != nil || working
    let attention = ["permission", "waiting", "blocked", "failed"].contains(state ?? "")
    dot.isHidden = working || !(attention || unread)
    dot.backgroundColor = AgentStatusDot.color(for: attention ? state ?? "idle" : "done")
    let word =
      working || attention
      ? state.flatMap(AgentListState.init)?.word : unread ? String(localized: "agents.list.unread", defaultValue: "Unread") : nil
    accessibilityLabel = [text, word].compactMap { $0 }.joined(separator: ", ")
    close.isHidden = !closable
    accessibilityTraits = shown ? [.button, .selected] : .button
    close.configuration?.baseForegroundColor = shown ? Palette.textSecondary : Palette.textMuted
  }

  var dragShape: UIDragPreviewParameters {
    let shape = UIDragPreviewParameters()
    shape.backgroundColor = Palette.bgRaised
    shape.visiblePath = UIBezierPath(roundedRect: bounds, cornerRadius: bounds.height / 2)
    return shape
  }

  override var isHighlighted: Bool {
    didSet { alpha = isHighlighted ? 0.6 : 1 }
  }
}
