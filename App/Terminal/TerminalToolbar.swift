import OrcaCore
import UIKit

/// A key of the toolbar, the shortcuts panel or the D-pad: fires on release, repeats while held when it
/// should, and answers a long press when it has one.
final class TerminalKeyControl: UIControl {
  enum Latch { case off, once, locked }
  enum Surface { case bar, cell }

  var onPress: (() -> Void)?
  var onHold: (() -> Void)?
  var repeats = false

  var latch = Latch.off { didSet { if latch != oldValue { updateLook() } } }
  /// The panel this key opens is open.
  var isOpen = false { didSet { if isOpen != oldValue { updateLook() } } }
  var isPrimary = false { didSet { updateLook() } }

  static let height: CGFloat = 44
  static let maxLabelWidth: CGFloat = 120
  private static let holdDelay = Duration.milliseconds(400)
  private static let repeatInterval = Duration.milliseconds(45)

  private let surface: Surface
  private let content: UIView
  private let labels: [UILabel]
  private let icon: UIImageView?
  private let lockBar = UIView()
  private let fill = UIView()
  private var hold: Task<Void, Never>?
  /// The press already did something, so its release does nothing more.
  private var spent = false

  private init(surface: Surface, content: UIView, labels: [UILabel], icon: UIImageView?, inset: CGFloat) {
    self.surface = surface
    self.content = content
    self.labels = labels
    self.icon = icon
    super.init(frame: .zero)
    fill.isUserInteractionEnabled = false
    fill.layer.cornerCurve = .continuous
    fill.translatesAutoresizingMaskIntoConstraints = false
    content.isUserInteractionEnabled = false
    content.translatesAutoresizingMaskIntoConstraints = false
    lockBar.isHidden = true
    lockBar.isUserInteractionEnabled = false
    lockBar.backgroundColor = Palette.onAccent
    lockBar.layer.cornerRadius = 1
    lockBar.translatesAutoresizingMaskIntoConstraints = false
    addSubview(fill)
    addSubview(content)
    addSubview(lockBar)
    fill.pin(to: self)
    NSLayoutConstraint.activate([
      content.centerXAnchor.constraint(equalTo: centerXAnchor),
      content.centerYAnchor.constraint(equalTo: centerYAnchor),
      content.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: inset),
      lockBar.centerXAnchor.constraint(equalTo: centerXAnchor),
      lockBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
      lockBar.widthAnchor.constraint(equalToConstant: 12),
      lockBar.heightAnchor.constraint(equalToConstant: 2),
      heightAnchor.constraint(equalToConstant: Self.height),
      widthAnchor.constraint(greaterThanOrEqualToConstant: Self.height),
    ])
    isAccessibilityElement = true
    accessibilityTraits = [.button, .keyboardKey]
    updateLook()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  convenience init(_ glyph: KeyboardBarKey.Glyph, surface: Surface = .bar) {
    switch glyph {
    case .text(let text):
      let label = Self.label(text, size: 15, mono: true)
      label.widthAnchor.constraint(lessThanOrEqualToConstant: Self.maxLabelWidth).isActive = true
      self.init(surface: surface, content: label, labels: [label], icon: nil, inset: 6)
    case .image(let image):
      let view = UIImageView(image: image)
      view.contentMode = .center
      self.init(surface: surface, content: view, labels: [], icon: view, inset: 6)
    case .picture(let image):
      let view = UIImageView(image: image)
      view.contentMode = .scaleAspectFill
      view.clipsToBounds = true
      view.layer.cornerRadius = 17
      view.widthAnchor.constraint(equalToConstant: 34).isActive = true
      view.heightAnchor.constraint(equalToConstant: 34).isActive = true
      self.init(surface: surface, content: view, labels: [], icon: nil, inset: 5)
    }
  }

  /// A word with what it sends: under it on the toolbar, beside it in the panel.
  convenience init(word: String, combo: String, surface: Surface = .bar) {
    let top = Self.label(word, size: surface == .bar ? 12 : 15, mono: false)
    let bottom = Self.label(combo, size: surface == .bar ? 10 : 13, mono: true)
    let stack = UIStackView(arrangedSubviews: [top, bottom])
    stack.axis = surface == .bar ? .vertical : .horizontal
    stack.alignment = .center
    stack.spacing = surface == .bar ? 0 : 8
    self.init(surface: surface, content: stack, labels: [top, bottom], icon: nil, inset: 8)
  }

  convenience init(icon: UIImage, word: String, surface: Surface = .cell) {
    let view = UIImageView(image: icon)
    view.contentMode = .center
    let label = Self.label(word, size: 15, mono: false)
    let stack = UIStackView(arrangedSubviews: [view, label])
    stack.alignment = .center
    stack.spacing = 8
    self.init(surface: surface, content: stack, labels: [label], icon: view, inset: 8)
  }

  private static func label(_ text: String, size: CGFloat, mono: Bool) -> UILabel {
    let label = UILabel()
    label.text = text
    label.font = mono ? .monospacedSystemFont(ofSize: size, weight: .regular) : .systemFont(ofSize: size, weight: .medium)
    label.lineBreakMode = .byTruncatingTail
    return label
  }

  func setIcon(_ image: UIImage) { icon?.image = image }

  private func updateLook() {
    let armed = latch != .off
    fill.backgroundColor =
      armed ? Palette.accentBlue : isPrimary ? Palette.accentBlue : isOpen || surface == .cell ? Palette.translucentFill : .clear
    let tint = armed || isPrimary ? Palette.onAccent : Palette.textPrimary
    for (index, label) in labels.enumerated() {
      label.textColor = index == 0 || armed || isPrimary ? tint : Palette.textSecondary
    }
    icon?.tintColor = tint
    lockBar.isHidden = latch != .locked
    accessibilityValue =
      switch latch {
      case .off: nil
      case .once: String(localized: "session.accessoryKeys.latchOnce", defaultValue: "For the next key")
      case .locked: String(localized: "session.accessoryKeys.latchLocked", defaultValue: "Locked")
      }
    updateTraits()
  }

  private func updateTraits() {
    accessibilityTraits = [.button, .keyboardKey]
    if latch != .off || isOpen { accessibilityTraits.insert(.selected) }
    if !isEnabled { accessibilityTraits.insert(.notEnabled) }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    fill.layer.cornerRadius = surface == .bar ? bounds.height / 2 : Radius.control
  }

  override var isEnabled: Bool {
    didSet {
      if !isEnabled { release() }
      updateAlpha()
      updateTraits()
    }
  }

  override var isHighlighted: Bool { didSet { updateAlpha() } }

  private func updateAlpha() {
    alpha = isEnabled ? (isHighlighted ? Feedback.pressedOpacity : 1) : Feedback.disabledOpacity
  }

  override func willMove(toWindow newWindow: UIWindow?) {
    super.willMove(toWindow: newWindow)
    if newWindow == nil { release() }
  }

  private func release() {
    hold?.cancel()
    hold = nil
  }

  override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
    spent = false
    if repeats || onHold != nil {
      hold = Task { [weak self] in
        guard (try? await Task.sleep(for: Self.holdDelay)) != nil, let self, self.isTracking else { return }
        self.spent = true
        guard self.repeats else {
          UIImpactFeedbackGenerator(style: .medium).impactOccurred()
          self.onHold?()
          return
        }
        while !Task.isCancelled, self.isTracking {
          self.onPress?()
          guard (try? await Task.sleep(for: Self.repeatInterval)) != nil else { return }
        }
      }
    }
    return true
  }

  override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
    release()
    guard let touch, !spent, bounds.insetBy(dx: -12, dy: -12).contains(touch.location(in: self)) else { return }
    UIDevice.current.playInputClick()
    onPress?()
  }

  override func cancelTracking(with event: UIEvent?) { release() }

  override func accessibilityActivate() -> Bool {
    guard isEnabled else { return false }
    onPress?()
    return true
  }
}

/// A row of keys that scrolls from a drag that began on one of them.
final class TerminalKeyScrollView: UIScrollView {
  override func touchesShouldCancel(in view: UIView) -> Bool { true }
}

/// What covers the toolbar's keys while something is under way: dictation, or a picture on its way to the host.
struct TerminalToolbarStatus: Equatable {
  var text: String
  var busy = false
  var cancels = false
}

/// The terminal's keys (MobileTerminalToolbar.tsx): the reader's own, in their order, with the microphone and
/// the keyboard's key held at the end. It stays while the keyboard is down.
final class TerminalToolbar: UIView, UIInputViewAudioFeedback {
  var onKey: ((KeyboardBarKey) -> Void)?
  /// A long press on Ctrl or Alt.
  var onHoldModifier: (() -> Void)?
  var onSmartKey: ((TerminalAgent.Key) -> Void)?
  var onMicrophone: (() -> Void)?
  var onKeyboard: (() -> Void)?
  var onCancelStatus: (() -> Void)?
  var latch: ((KeyboardBarKey) -> TerminalKeyControl.Latch)?

  static let height: CGFloat = 54

  var enableInputClicksWhenVisible: Bool { true }

  private let pill = GlassSurface(interactive: true)
  private let scroll = TerminalKeyScrollView()
  private let row = UIStackView()
  private let microphone = TerminalKeyControl(.image(Lucide.mic.image(size: 20)))
  private let keyboard = TerminalKeyControl(.image(Lucide.keyboard.image(size: 20)))
  private let status = UIView()
  private let statusLabel = UILabel()
  private let statusSpinner = UIActivityIndicatorView(style: .medium)
  private let statusCancel = TerminalKeyControl(.image(Lucide.x.image(size: 18)))

  private var items: [KeyboardBarKey] = []
  private var controls: [(key: KeyboardBarKey, control: TerminalKeyControl)] = []
  private var ownWidth: CGFloat = 0
  private var extras = Extras.none
  private var agent: TerminalAgent?

  private enum Extras: Equatable {
    case none
    case agent(TerminalAgent)
    case fill([KeyboardBarKey])
  }

  /// Keys that take spare room on a wide phone, most useful first; each only if it fits whole.
  private static let fillKeys: [KeyboardBarKey] = [.combo(TerminalKeyBytes(.tab, .shift)), .arrowUp, .arrowDown]

  init() {
    super.init(frame: .zero)
    pill.cornerConfiguration = .capsule()
    pill.translatesAutoresizingMaskIntoConstraints = false
    addSubview(pill)
    scroll.showsHorizontalScrollIndicator = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    row.spacing = 2
    row.alignment = .center
    row.distribution = .equalSpacing
    row.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(row)
    let trailing = UIStackView(arrangedSubviews: [microphone, keyboard])
    trailing.translatesAutoresizingMaskIntoConstraints = false
    buildStatus()
    let content = pill.contentView
    content.clipsToBounds = true
    content.addSubview(scroll)
    content.addSubview(status)
    content.addSubview(trailing)
    let safe = safeAreaLayoutGuide
    func narrow(_ key: UIView) -> NSLayoutConstraint {
      let width = key.widthAnchor.constraint(equalToConstant: 0)
      width.priority = .defaultLow
      return width
    }
    NSLayoutConstraint.activate([
      pill.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: Spacing.md),
      pill.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -Spacing.md),
      pill.topAnchor.constraint(equalTo: topAnchor),
      pill.bottomAnchor.constraint(equalTo: bottomAnchor),
      pill.heightAnchor.constraint(equalToConstant: Self.height),
      scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 5),
      scroll.topAnchor.constraint(equalTo: content.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
      scroll.trailingAnchor.constraint(equalTo: trailing.leadingAnchor),
      status.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
      status.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
      status.topAnchor.constraint(equalTo: scroll.topAnchor),
      status.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
      trailing.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -5),
      trailing.centerYAnchor.constraint(equalTo: content.centerYAnchor),
      // As narrow as they go: the spare width is the scrolling keys'.
      narrow(microphone), narrow(keyboard),
      row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
      row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
      row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
      // Keys that fit spread across the pill, so no hole opens before the microphone.
      row.widthAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.widthAnchor),
    ])
    microphone.onPress = { [weak self] in self?.onMicrophone?() }
    keyboard.onPress = { [weak self] in self?.onKeyboard?() }
    setMicrophone(listening: false)
    setKeyboard(shown: false)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func buildStatus() {
    status.isHidden = true
    status.translatesAutoresizingMaskIntoConstraints = false
    statusLabel.font = .systemFont(ofSize: 15)
    statusLabel.textColor = Palette.textPrimary
    // The latest words are the ones being checked.
    statusLabel.lineBreakMode = .byTruncatingHead
    statusCancel.accessibilityLabel = String(localized: "dictation.controls.cancel", defaultValue: "Cancel dictation")
    statusCancel.onPress = { [weak self] in self?.onCancelStatus?() }
    statusSpinner.keepWidth()
    let line = UIStackView(arrangedSubviews: [statusCancel, statusSpinner, statusLabel])
    line.spacing = Spacing.sm
    line.alignment = .center
    line.translatesAutoresizingMaskIntoConstraints = false
    status.addSubview(line)
    NSLayoutConstraint.activate([
      line.leadingAnchor.constraint(equalTo: status.leadingAnchor),
      line.trailingAnchor.constraint(lessThanOrEqualTo: status.trailingAnchor, constant: -Spacing.sm),
      line.centerYAnchor.constraint(equalTo: status.centerYAnchor),
    ])
  }

  // MARK: Contents

  func show(items: [KeyboardBarKey]) {
    guard items != self.items else { return }
    self.items = items
    rebuild()
  }

  func show(agent: TerminalAgent?) {
    guard agent != self.agent else { return }
    self.agent = agent
    setNeedsLayout()
  }

  func show(status next: TerminalToolbarStatus?) {
    status.isHidden = next == nil
    scroll.isHidden = next != nil
    guard let next else { return }
    statusLabel.text = next.text
    statusCancel.isHidden = !next.cancels
    next.busy ? statusSpinner.startAnimating() : statusSpinner.stopAnimating()
  }

  func setMicrophone(listening: Bool) {
    microphone.setIcon((listening ? Lucide.check : Lucide.mic).image(size: 20))
    microphone.isOpen = listening
    microphone.accessibilityLabel = listening
      ? String(localized: "dictation.controls.stop", defaultValue: "Stop and insert")
      : String(localized: "dictation.controls.start", defaultValue: "Dictate")
  }

  func setKeyboard(shown: Bool) {
    keyboard.setIcon((shown ? Lucide.keyboardOff : Lucide.keyboard).image(size: 20))
    keyboard.accessibilityLabel = shown
      ? String(localized: "session.accessoryKeys.dismissKeyboard", defaultValue: "Dismiss keyboard")
      : String(localized: "session.terminalToolbar.showKeyboard", defaultValue: "Show keyboard")
  }

  private var sends = false
  private var pastes = false
  private var open: Set<KeyboardBarKey.Action> = []

  /// Whether keys reach the terminal, whether there is anything to paste, and which panels are open.
  func update(sends: Bool, pastes: Bool, open: Set<KeyboardBarKey.Action>) {
    self.sends = sends
    self.pastes = pastes
    self.open = open
    microphone.isEnabled = sends || microphone.isOpen
    refresh()
  }

  /// The held modifiers, and what can be pressed.
  func refresh() {
    for (key, control) in controls {
      control.isEnabled = sends && (key != .paste || pastes)
      control.latch = latch?(key) ?? .off
      if case .action(let action) = key { control.isOpen = open.contains(action) }
    }
    for case let group as TerminalSmartKeysView in row.arrangedSubviews { group.isEnabled = sends }
  }

  /// Where a key sits, in this view, for what opens above it.
  func center(of action: KeyboardBarKey.Action) -> CGFloat? {
    controls.first { $0.key == .action(action) }.map { convert($0.control.bounds, from: $0.control).midX }
  }

  private func rebuild() {
    let width = scroll.bounds.width
    extras = .none
    fill(with: items)
    ownWidth = row.arrangedSubviews.reduce(0) { $0 + $1.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width + row.spacing }
    if width > 0 { addExtras(in: width) }
    refresh()
  }

  private func fill(with keys: [KeyboardBarKey]) {
    for view in row.arrangedSubviews { view.removeFromSuperview() }
    controls = []
    for key in keys { add(key) }
  }

  private func add(_ key: KeyboardBarKey) {
    if key == .divider {
      row.addArrangedSubview(Self.divider())
      return
    }
    let control = TerminalKeyControl(key.glyph)
    control.accessibilityLabel = key.spokenName
    control.repeats = key.bytes?.repeats ?? false
    control.onPress = { [weak self] in self?.onKey?(key) }
    if key == .ctrl || key == .alt {
      control.accessibilityHint = String(
        localized: "session.terminalToolbar.modifierHint", defaultValue: "Double tap to lock. Long press for shortcuts.")
      control.onHold = { [weak self] in self?.onHoldModifier?() }
    }
    controls.append((key, control))
    row.addArrangedSubview(control)
  }

  private static func divider() -> UIView {
    let line = UIView()
    line.backgroundColor = Palette.textMuted.withAlphaComponent(0.4)
    line.widthAnchor.constraint(equalToConstant: 1).isActive = true
    line.heightAnchor.constraint(equalToConstant: 20).isActive = true
    return line
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    pill.layoutIfNeeded()
    if scroll.bounds.width > 0 { addExtras(in: scroll.bounds.width) }
  }

  /// Spare room takes the agent's keys when they fit whole, else a few more keys.
  private func addExtras(in width: CGFloat) {
    let room = width - ownWidth
    var next = Extras.none
    if let agent, KeyboardBarStore.showsAgentKeys, !agent.smartKeys.isEmpty,
      TerminalSmartKeysView.width(of: agent) <= room
    {
      next = .agent(agent)
    } else {
      var left = room
      var keys: [KeyboardBarKey] = []
      for key in Self.fillKeys where !items.contains(key) {
        let size = TerminalKeyControl(key.glyph).systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width + row.spacing
        if size <= left {
          keys.append(key)
          left -= size
        }
      }
      if !keys.isEmpty { next = .fill(keys) }
    }
    guard next != extras else { return }
    extras = next
    fill(with: items)
    switch next {
    case .none: break
    case .fill(let keys): for key in keys { add(key) }
    case .agent(let agent):
      row.addArrangedSubview(Self.divider())
      let group = TerminalSmartKeysView(agent: agent, surface: .bar)
      group.onKey = { [weak self] in self?.onSmartKey?($0) }
      row.addArrangedSubview(group)
    }
    refresh()
  }
}

/// The agent's mark and its keys for what it is doing (MobileSessionSmartKeys.tsx).
final class TerminalSmartKeysView: UIView {
  var onKey: ((TerminalAgent.Key) -> Void)?
  var isEnabled = true { didSet { for control in controls { control.isEnabled = isEnabled } } }

  private var controls: [TerminalKeyControl] = []

  init(agent: TerminalAgent, surface: TerminalKeyControl.Surface) {
    super.init(frame: .zero)
    let mark = UIImageView(image: AgentMark.menuImage(for: agent.id, size: 13))
    mark.contentMode = .center
    mark.tintColor = Palette.textPrimary
    mark.setContentHuggingPriority(.required, for: .horizontal)
    controls = agent.smartKeys.map { key in
      let control = key.name.map { TerminalKeyControl(word: $0.word, combo: key.combo) } ?? TerminalKeyControl(.text(key.combo))
      control.isPrimary = key.isPrimary
      control.accessibilityLabel = key.name.map {
        String(localized: "session.smartKeys.keyLabel", defaultValue: "\($0.word), sends \(key.combo)")
      } ?? String(localized: "session.accessoryKeys.sendKey", defaultValue: "Send \(key.combo)")
      control.onPress = { [weak self] in self?.onKey?(key) }
      return control
    }
    let row = UIStackView(arrangedSubviews: controls)
    row.spacing = 2
    row.alignment = .center
    let all = UIStackView(arrangedSubviews: [mark, row])
    all.spacing = 4
    all.alignment = .center
    all.translatesAutoresizingMaskIntoConstraints = false
    guard surface == .cell else {
      addSubview(all)
      all.pin(to: self)
      return
    }
    // Digits for a question can be wider than a narrow panel.
    let scroll = TerminalKeyScrollView()
    scroll.showsHorizontalScrollIndicator = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(all)
    addSubview(scroll)
    scroll.pin(to: self)
    NSLayoutConstraint.activate([
      all.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
      all.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
      all.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      all.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      all.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
      heightAnchor.constraint(equalToConstant: TerminalKeyControl.height),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  static func width(of agent: TerminalAgent) -> CGFloat {
    TerminalSmartKeysView(agent: agent, surface: .bar).systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width + 5
  }
}

extension TerminalAgent.Key.Name {
  var word: String {
    switch self {
    case .stop: String(localized: "session.smartKeys.stop", defaultValue: "Stop")
    case .sendNow: String(localized: "session.smartKeys.sendNow", defaultValue: "Send now")
    case .background: String(localized: "session.smartKeys.background", defaultValue: "Background")
    case .mode: String(localized: "session.smartKeys.mode", defaultValue: "Mode")
    case .yes: String(localized: "session.smartKeys.yes", defaultValue: "Yes")
    case .always: String(localized: "session.smartKeys.always", defaultValue: "Always")
    case .no: String(localized: "session.smartKeys.no", defaultValue: "No")
    case .cancel: String(localized: "session.smartKeys.cancel", defaultValue: "Cancel")
    case .history: String(localized: "session.smartKeys.history", defaultValue: "History")
    case .rewind: String(localized: "session.smartKeys.rewind", defaultValue: "Rewind")
    case .queue: String(localized: "session.smartKeys.queue", defaultValue: "Queue")
    case .edit: String(localized: "session.smartKeys.edit", defaultValue: "Edit")
    case .answer: String(localized: "session.smartKeys.answer", defaultValue: "Answer")
    case .skip: String(localized: "session.smartKeys.skip", defaultValue: "Skip")
    case .confirm: String(localized: "session.smartKeys.confirm", defaultValue: "Confirm")
    case .reject: String(localized: "session.smartKeys.reject", defaultValue: "Reject")
    }
  }
}

extension TerminalKeyBytes {
  var repeats: Bool {
    if case .named(let name) = key, modifiers.isEmpty { return name.repeats }
    return false
  }
}

extension KeyboardBarKey {
  /// What VoiceOver says the key does.
  @MainActor
  var spokenName: String {
    switch self {
    case .paste: String(localized: "session.accessoryKeys.pasteFromClipboard", defaultValue: "Paste from clipboard")
    case .ctrl: String(localized: "session.accessoryKeys.control", defaultValue: "Control")
    case .alt: String(localized: "session.accessoryKeys.alt", defaultValue: "Alt")
    case .combo(let key): String(localized: "session.accessoryKeys.sendKey", defaultValue: "Send \(key.label)")
    case .symbol(let text), .custom(_, .label(let text)):
      String(localized: "session.accessoryKeys.sendKey", defaultValue: "Send \(text)")
    default: displayName
    }
  }
}
