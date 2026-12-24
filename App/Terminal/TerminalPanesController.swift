import OrcaCore
import UIKit

/// The terminals of a workspace: the one its tab shows, or two at once (TerminalPaneView.tsx). It keeps the last
/// few, so going back to one is instant and brings only what it missed.
final class TerminalPanesController: UIViewController, WorkspaceContent {
  /// Makes the terminal for a tab.
  var makeTerminal: ((SessionTab, String) -> TerminalTabController?)?
  /// The other pane took the keys, so its tab is the one selected.
  var onSelect: ((SessionTab.ID) -> Void)?

  private(set) var focused: TerminalTabController?
  var isSplit: Bool { panes.count == 2 }
  private var tabs: [SessionTab] = []
  private var activeId: SessionTab.ID?
  private var pair: [SessionTab.ID]?
  private var panes: [Pane] = []
  private var kept: [TerminalTabController] = []
  private static let limit = 3
  /// The computer's own terminal preferences, read once for every terminal here.
  private let api: HostAPI
  private var settings: TerminalHostSettings?
  private var settingsTask: Task<Void, Never>?

  private let column = UIStackView()
  private let row = UIStackView()
  private let toolbarSlot = UIStackView()
  private var fillsScreen: NSLayoutConstraint!
  private var abovesKeyboard: NSLayoutConstraint!

  /// One terminal on screen, with its heading while there are two.
  private final class Pane: UIView {
    let tabId: SessionTab.ID
    let terminal: TerminalTabController
    let heading = TerminalPaneHeading()

    init(tabId: SessionTab.ID, terminal: TerminalTabController) {
      self.tabId = tabId
      self.terminal = terminal
      super.init(frame: .zero)
      let stack = UIStackView(arrangedSubviews: [heading, terminal.view])
      stack.axis = .vertical
      stack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(stack)
      stack.pin(to: self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  }

  init(api: HostAPI) {
    self.api = api
    super.init(nibName: nil, bundle: nil)
    readSettings()
  }

  /// Read when the page opens, and again with each terminal shown until the computer has answered.
  private func readSettings() {
    guard settings == nil, settingsTask == nil else { return }
    settingsTask = Task { [weak self, api] in
      let settings = try? await api.terminalHostSettings()
      guard let self else { return }
      self.settingsTask = nil
      guard let settings else { return }
      self.settings = settings
      for terminal in self.kept { terminal.adopt(settings) }
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    row.distribution = .fillEqually
    row.spacing = 1
    column.axis = .vertical
    column.spacing = Spacing.xs
    column.addArrangedSubview(row)
    column.addArrangedSubview(toolbarSlot)
    column.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(column)
    fillsScreen = column.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    // Two panes share what is above the keyboard; a single one makes its own room.
    abovesKeyboard = column.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -Spacing.sm)
    NSLayoutConstraint.activate([
      column.topAnchor.constraint(equalTo: view.topAnchor),
      column.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      column.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      fillsScreen,
    ])
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    updateDirection()
  }

  // MARK: Showing

  /// Brings the tab on screen, in the pane it has or in place of one.
  func show(_ tab: SessionTab, among all: [SessionTab]) {
    loadViewIfNeeded()
    readSettings()
    adopt(all)
    activeId = tab.id
    layOut()
  }

  /// The tabs changed while this is on screen: names, agents, colours, or a terminal the computer restarted.
  func refresh(_ all: [SessionTab]) {
    adopt(all)
    guard activeId != nil else { return }
    let stands = visibleIds == panes.map(\.tabId) && panes.allSatisfy { pane in handle(pane.tabId) == pane.terminal.handle }
    if stands { update() } else { layOut() }
  }

  private func adopt(_ all: [SessionTab]) {
    tabs = all.filter { if case .terminal = $0.kind { true } else { false } }
    if pair?.contains(where: { id in !tabs.contains { $0.id == id } }) == true { pair = nil }
    let handles = Set(tabs.compactMap(\.terminalHandle))
    kept.removeAll { !handles.contains($0.handle) }
  }

  private func handle(_ id: SessionTab.ID) -> String? { tabs.first { $0.id == id }?.terminalHandle }

  private var visibleIds: [SessionTab.ID] {
    guard let activeId else { return [] }
    return TerminalPaneLayout.visible(active: activeId, pair: pair, open: tabs.filter { $0.terminalHandle != nil }.map(\.id))
  }

  private func layOut() {
    let ids = visibleIds
    if ids.count == 2 { pair = ids }
    let next = ids.compactMap { id -> Pane? in
      guard let tab = tabs.first(where: { $0.id == id }), let handle = tab.terminalHandle else { return nil }
      if let pane = panes.first(where: { $0.tabId == id && $0.terminal.handle == handle }) { return pane }
      guard let terminal = terminal(tab, handle) else { return nil }
      return Pane(tabId: id, terminal: terminal)
    }
    for pane in panes where !next.contains(where: { $0 === pane }) {
      pane.terminal.close()
      pane.terminal.willMove(toParent: nil)
      pane.removeFromSuperview()
      pane.terminal.removeFromParent()
    }
    let added = next.filter { pane in !panes.contains { $0 === pane } }
    panes = next
    for pane in added { addChild(pane.terminal) }
    for (index, pane) in next.enumerated() { row.insertArrangedSubview(pane, at: index) }
    for pane in added {
      pane.terminal.didMove(toParent: self)
      pane.heading.addAction(UIAction { [weak self, weak pane] _ in self?.select(pane) }, for: .touchUpInside)
      pane.terminal.onFocus = { [weak self, weak pane] in self?.select(pane) }
    }
    let splits = next.count == 2
    fillsScreen.isActive = false
    abovesKeyboard.isActive = false
    (splits ? abovesKeyboard : fillsScreen).isActive = true
    update()
    updateDirection()
  }

  private func terminal(_ tab: SessionTab, _ handle: String) -> TerminalTabController? {
    guard let terminal = kept.first(where: { $0.handle == handle }) ?? makeTerminal?(tab, handle) else { return nil }
    if let settings { terminal.adopt(settings) }
    kept.removeAll { $0 === terminal }
    kept.append(terminal)
    if kept.count > Self.limit { kept.removeFirst() }
    return terminal
  }

  private func update() {
    let splits = panes.count == 2
    let before = focused
    focused = panes.first { $0.tabId == activeId }?.terminal
    for pane in panes {
      guard let tab = tabs.first(where: { $0.id == pane.tabId }) else { continue }
      let active = pane.terminal === focused
      pane.terminal.update(agent: tab.terminalAgent, colors: tab.terminalColors, contrast: tab.terminalMinimumContrast)
      pane.heading.isHidden = !splits
      pane.heading.show(title: tab.title, agent: tab.terminalAgent?.id, isFocused: active)
      pane.terminal.lendsToolbar = splits
    }
    for view in toolbarSlot.arrangedSubviews where !splits || view !== focused?.toolbar { view.removeFromSuperview() }
    if splits, let toolbar = focused?.toolbar, toolbar.superview !== toolbarSlot { toolbarSlot.addArrangedSubview(toolbar) }
    toolbarSlot.isHidden = !splits
    view.backgroundColor = focused?.view.backgroundColor
    // The keys follow the pane, and so does an open keyboard.
    if let before, before !== focused {
      before.closePanels()
      if before.terminal.isFirstResponder { focused?.terminal.becomeFirstResponder() }
    }
  }

  private func select(_ pane: Pane?) {
    guard let pane, pane.tabId != activeId, panes.contains(where: { $0 === pane }) else { return }
    onSelect?(pane.tabId)
  }

  private func updateDirection() {
    let size = view.bounds.size
    guard panes.count == 2, size.width > 0 else { return }
    let columns = PhoneSettings.terminalSplitLayout.isSideBySide(
      width: size.width, height: size.height, windowWidth: Double(view.window?.bounds.width ?? size.width))
    let axis: NSLayoutConstraint.Axis = columns ? .horizontal : .vertical
    if row.axis != axis { row.axis = axis }
  }

  // MARK: Leaving

  func close() {
    for pane in panes { pane.terminal.close() }
  }

  // MARK: Layout menu

  /// One terminal or two, once there are two to show (MobileSessionTerminalLayoutSheet.tsx).
  func layoutMenu() -> UIMenu? {
    let splits = panes.count == 2
    guard splits || tabs.count(where: { $0.terminalHandle != nil }) > 1 else { return nil }
    let wide = TerminalPaneLayout.fitsSideBySide(windowWidth: Double(view.window?.bounds.width ?? view.bounds.width))
    let saved = PhoneSettings.terminalSplitLayout
    let one = UIAction(
      title: String(localized: "session.terminalLayoutSheet.oneTerminal", defaultValue: "One terminal"),
      image: Lucide.squareTerminal.image(size: 18), state: splits ? .off : .on
    ) { [weak self] _ in self?.split(nil) }
    let layouts: [TerminalPaneLayout] = wide ? TerminalPaneLayout.allCases : [.stacked]
    return UIMenu(
      title: String(localized: "session.header.terminalLayout", defaultValue: "Terminal layout"), image: Lucide.layoutGrid.image(size: 18),
      children: [one] + layouts.map { layout in
        // Too narrow for columns, every split draws as rows.
        let isOn = splits && (!wide || saved == layout)
        return UIAction(title: Self.name(layout), image: Self.icon(layout).image(size: 18), state: isOn ? .on : .off) { [weak self] _ in
          // Picking what is on keeps the layout saved for a wider window.
          if !isOn { self?.split(layout) }
        }
      })
  }

  private func split(_ layout: TerminalPaneLayout?) {
    guard let layout else {
      pair = nil
      return layOut()
    }
    PhoneSettings.terminalSplitLayout = layout
    if panes.count < 2, let activeId, let other = tabs.first(where: { $0.id != activeId && $0.terminalHandle != nil }) {
      pair = [activeId, other.id]
    }
    layOut()
  }

  private static func name(_ layout: TerminalPaneLayout) -> String {
    switch layout {
    case .auto: String(localized: "session.terminalLayoutSheet.auto", defaultValue: "Auto")
    case .sideBySide: String(localized: "session.terminalLayoutSheet.sideBySide", defaultValue: "Side by side")
    case .stacked: String(localized: "session.terminalLayoutSheet.stacked", defaultValue: "Stacked")
    }
  }

  private static func icon(_ layout: TerminalPaneLayout) -> Lucide {
    switch layout {
    case .auto: .layoutGrid
    case .sideBySide: .columns2
    case .stacked: .rows2
    }
  }
}

/// The name over a pane. Tapping it gives that pane the keys, so it is a full touch target.
private final class TerminalPaneHeading: UIControl {
  private let mark = UIImageView()
  private let title = TextLabel(size: 13, weight: .medium)
  private let line = UIView()

  init() {
    super.init(frame: .zero)
    backgroundColor = Palette.bgBase
    mark.contentMode = .scaleAspectFit
    mark.tintColor = Palette.textSecondary
    let content = UIStackView(arrangedSubviews: [mark, title])
    content.spacing = Spacing.sm
    content.alignment = .center
    content.isUserInteractionEnabled = false
    for view in [content, line] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }
    let height = heightAnchor.constraint(equalToConstant: 44)
    height.priority = .required - 1
    NSLayoutConstraint.activate([
      height,
      content.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: Spacing.md),
      content.trailingAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -Spacing.md),
      content.centerYAnchor.constraint(equalTo: centerYAnchor),
      line.leadingAnchor.constraint(equalTo: leadingAnchor),
      line.trailingAnchor.constraint(equalTo: trailingAnchor),
      line.bottomAnchor.constraint(equalTo: bottomAnchor),
      line.heightAnchor.constraint(equalToConstant: 1),
    ])
    isAccessibilityElement = true
    accessibilityTraits = .button
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(title name: String, agent: String?, isFocused: Bool) {
    title.text = name
    title.textColor = isFocused ? Palette.textPrimary : Palette.textSecondary
    mark.image = agent.flatMap(AgentMark.icon)?.image(size: 14)
    mark.isHidden = mark.image == nil
    line.backgroundColor = isFocused ? Palette.textPrimary : Palette.borderSubtle
    accessibilityLabel = isFocused
      ? String(localized: "session.terminalPaneView.focusedPane", defaultValue: "\(name), focused")
      : String(localized: "session.terminalPaneView.tapToFocusPane", defaultValue: "\(name), tap to focus")
  }

  override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }
}
