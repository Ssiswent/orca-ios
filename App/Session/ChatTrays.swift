import OrcaCore
import UIKit

/// What sits on the composer, one glass card over another: errors, the request waiting for an answer, messages
/// still to go. The transcript ends above the topmost one.
final class ChatTrays: UIStackView {
  init() {
    super.init(frame: .zero)
    axis = .vertical
    translatesAutoresizingMaskIntoConstraints = false
    // With nothing to show the stack has no height of its own.
    let empty = heightAnchor.constraint(equalToConstant: 0)
    empty.priority = .fittingSizeLevel
    empty.isActive = true
  }

  required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Touches between the cards belong to the transcript under them.
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let hit = super.hitTest(point, with: event)
    return hit === self || arrangedSubviews.contains { $0 === hit } ? nil : hit
  }
}

/// The small notices over the composer, side by side.
final class ChatPillRow: UIView {
  private let row: UIStackView

  init(_ pills: [ChatPill]) {
    row = UIStackView(arrangedSubviews: pills)
    super.init(frame: .zero)
    row.spacing = Spacing.sm
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.topAnchor.constraint(equalTo: topAnchor),
      row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.sm),
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Spacing.lg),
    ])
    isHidden = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Where the pills end, for what follows them on the same line.
  var end: NSLayoutXAxisAnchor { row.trailingAnchor }

  /// Call once the pills are up to date.
  func update() {
    let empty = row.arrangedSubviews.allSatisfy(\.isHidden)
    if isHidden != empty { isHidden = empty }
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let hit = super.hitTest(point, with: event)
    return hit === self || hit === row ? nil : hit
  }
}

/// A few words in glass no wider than they are, with a button after them or opening something itself.
final class ChatPill: UIView {
  private let label = TextLabel(size: 13, weight: .semibold, color: Palette.textSecondary, lines: 1)
  private let chevron = LucideView(.chevronUp, size: 14, strokeWidth: 2, color: Palette.textMuted)
  private let action = UIButton(configuration: .plain())
  var onTap: (() -> Void)?
  var onAction: (() -> Void)?

  init(opens: Bool = false) {
    super.init(frame: .zero)
    let effect = UIGlassEffect(style: .regular)
    effect.isInteractive = opens
    let glass = UIVisualEffectView(effect: effect)
    glass.cornerConfiguration = .capsule()
    addSubview(glass)
    glass.pin(to: self)
    label.lineBreakMode = .byTruncatingTail
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    chevron.isHidden = !opens
    action.isHidden = true
    action.configuration?.contentInsets = .init(top: 6, leading: 4, bottom: 6, trailing: 0)
    action.setContentCompressionResistancePriority(.required, for: .horizontal)
    action.addAction(UIAction { [weak self] _ in self?.onAction?() }, for: .primaryActionTriggered)
    let row = UIStackView(arrangedSubviews: [label, chevron, action])
    row.alignment = .center
    row.spacing = 6
    glass.contentView.addSubview(row)
    row.pin(to: glass.contentView, insets: .init(top: 0, left: 14, bottom: 0, right: 14))
    heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
    isHidden = true
    if opens {
      addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
      label.isAccessibilityElement = true
      label.accessibilityTraits = .button
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  @objc private func tapped() { onTap?() }

  /// Nil hides it.
  func show(_ text: String?, color: UIColor = Palette.textSecondary, action title: String? = nil, enabled: Bool = true) {
    if let text { label.text = text }
    label.textColor = color
    action.isEnabled = enabled
    if action.isHidden != (title == nil) { action.isHidden = title == nil }
    if let title {
      action.configuration?.attributedTitle = AttributedString(
        title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 13, weight: .semibold)]))
    }
    if isHidden != (text == nil) { isHidden = text == nil }
  }
}

/// A glass card across the composer's width, `content` inside it.
class ChatTrayCard: UIView {
  let content = UIStackView()

  init(insets: UIEdgeInsets = .init(top: Spacing.md, left: Spacing.lg, bottom: Spacing.md, right: Spacing.lg)) {
    super.init(frame: .zero)
    let glass = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    glass.cornerConfiguration = .uniformCorners(radius: .fixed(Radius.floating))
    addSubview(glass)
    glass.pin(to: self, insets: UIEdgeInsets(top: 0, left: Spacing.md, bottom: Spacing.sm, right: Spacing.md))
    content.axis = .vertical
    content.spacing = Spacing.sm
    glass.contentView.addSubview(content)
    content.pin(to: glass.contentView, insets: insets)
    isHidden = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  static func iconButton(_ icon: Lucide, label: String, color: UIColor = Palette.textSecondary, action: @escaping () -> Void) -> UIButton {
    var configuration = UIButton.Configuration.plain()
    configuration.image = icon.image(size: 17, strokeWidth: 2)
    configuration.baseForegroundColor = color
    configuration.contentInsets = .zero
    let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
    button.accessibilityLabel = label
    button.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      button.widthAnchor.constraint(equalToConstant: 36), button.heightAnchor.constraint(equalToConstant: 36),
    ])
    return button
  }
}

/// Why something didn't go, beside the composer for four seconds.
final class ChatErrorBar: ChatTrayCard {
  private let label = TextLabel(size: Typography.bodySize, color: Palette.statusRed, lines: 0)
  private var hiding: Task<Void, Never>?
  var onChange: (() -> Void)?

  init() {
    super.init(insets: .init(top: 6, left: Spacing.lg, bottom: 6, right: 6))
    label.setContentCompressionResistancePriority(.required, for: .vertical)
    let row = UIStackView(arrangedSubviews: [
      label,
      Self.iconButton(.x, label: String(localized: "chat.sendError.dismiss", defaultValue: "Dismiss")) { [weak self] in self?.hide() },
    ])
    row.spacing = Spacing.sm
    row.alignment = .center
    content.addArrangedSubview(row)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ message: String) {
    UINotificationFeedbackGenerator().notificationOccurred(.error)
    UIAccessibility.post(notification: .announcement, argument: message)
    label.text = message
    isHidden = false
    onChange?()
    hiding?.cancel()
    hiding = Task { [weak self] in
      guard (try? await Task.sleep(for: .seconds(4))) != nil else { return }
      self?.hide()
    }
  }

  private func hide() {
    hiding?.cancel()
    guard !isHidden else { return }
    isHidden = true
    onChange?()
  }
}

/// Messages still to go: the ones the host holds until the turn ends, then the ones waiting for the computer.
final class ChatQueueView: ChatTrayCard {
  struct Row: Equatable, Identifiable {
    var id: String
    var text: String
    var images = 0
    var caption: String?
    var needsAttention = false
    /// Nil where it can't be sent on its own now.
    var send: String?
    var sendHint: String?
    var edits = false
    var deletes = true
    var movesUp = false
    var movesDown = false
    var isSending = false
  }

  struct Content: Equatable {
    var rows: [Row] = []
    var isPaused = false
    var resumes = false
    /// Sending them all as one message; the reason when it can't be done now.
    var sendsAll: SendAll?
    var deletesAll = false
    /// A request takes the room, so it can't be opened now.
    var isFolded = false

    enum SendAll: Equatable { case ready, blocked(String) }
  }

  enum RowAction: Equatable {
    case send, edit, delete, moveUp, moveDown
    /// Dropped ahead of another message; nil puts it last.
    case move(before: String?)
  }
  enum QueueAction { case resume, sendAll, deleteAll }
  var onRow: ((String, RowAction) -> Void)?
  var onQueue: ((QueueAction) -> Void)?

  private var shown = Content()
  var rowCount: Int { shown.rows.count }
  var lastRow: UIView? { list.arrangedSubviews.last }
  private let title = TextLabel(size: 13, weight: .semibold, color: Palette.textSecondary)
  private let chevron = LucideView(.chevronDown, size: 15, strokeWidth: 2, color: Palette.textMuted)
  /// Stands in for the card until it is opened; how it was left holds for every chat.
  let pill = ChatPill(opens: true)
  private var isOpen = UserDefaults.standard.bool(forKey: openKey)
  private static let openKey = "chat.queueOpen"
  /// Opened or folded by a tap.
  var onFold: (() -> Void)?
  private let resume = UIButton(configuration: .plain())
  private let more = UIButton(configuration: .plain())
  private let header = UIStackView()
  private let scroll = UIScrollView()
  private let list = UIStackView()
  private var drag: Drag?
  /// What arrived while a row was held; drawn once it is let go.
  private var waiting: Content?

  init() {
    super.init(insets: .init(top: Spacing.sm, left: Spacing.lg, bottom: Spacing.sm, right: Spacing.sm))
    content.spacing = Spacing.xs
    let resumeTitle = String(localized: "chat.queuedMessages.resume", defaultValue: "Resume")
    resume.configuration?.attributedTitle = AttributedString(
      resumeTitle, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 14, weight: .semibold)]))
    resume.configuration?.baseForegroundColor = Palette.accentBlue
    resume.configuration?.contentInsets = .init(top: 6, leading: 8, bottom: 6, trailing: 8)
    resume.accessibilityLabel = String(localized: "chat.queuedMessages.resumeSending", defaultValue: "Resume sending the queued messages")
    resume.addAction(UIAction { [weak self] _ in self?.onQueue?(.resume) }, for: .primaryActionTriggered)
    more.configuration?.image = Lucide.ellipsis.image(size: 17, strokeWidth: 2)
    more.configuration?.baseForegroundColor = Palette.textSecondary
    more.configuration?.contentInsets = .init(top: 6, leading: 9, bottom: 6, trailing: 10)
    more.accessibilityLabel = String(localized: "session.queuedMessageCardRow.moreActions", defaultValue: "More actions")
    more.showsMenuAsPrimaryAction = true
    more.preferredMenuElementOrder = .fixed
    title.setContentHuggingPriority(.defaultLow, for: .horizontal)
    [chevron, resume, more].forEach { $0.setContentHuggingPriority(.required, for: .horizontal) }
    [chevron, title, resume, more].forEach(header.addArrangedSubview)
    header.alignment = .center
    header.spacing = Spacing.sm
    header.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggle)))
    title.isAccessibilityElement = true
    title.accessibilityTraits = .button
    pill.onTap = { [weak self] in self?.toggle() }
    header.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
    list.axis = .vertical
    list.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(list)
    scroll.contentInsetAdjustmentBehavior = .never
    // Gives way before the cards would reach under the top bar (`ChatViewController`).
    let fits = scroll.heightAnchor.constraint(equalTo: list.heightAnchor)
    fits.priority = .init(700)
    NSLayoutConstraint.activate([
      list.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      list.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      list.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
      list.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
      scroll.heightAnchor.constraint(lessThanOrEqualToConstant: 180),
      {
        let least = scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        // Its heading stays in reach under the top bar before its messages do.
        least.priority = .init(705)
        return least
      }(),
      fits,
    ])
    content.addArrangedSubview(header)
    content.addArrangedSubview(scroll)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Open, with next to no room for the messages.
  var isCramped: Bool { !isHidden && scroll.bounds.height < min(88, list.bounds.height) }

  @objc private func toggle() {
    guard !shown.isFolded else { return }
    Haptics.select()
    isOpen.toggle()
    UserDefaults.standard.set(isOpen, forKey: Self.openKey)
    fold()
    onFold?()
  }

  private func fold() {
    let open = isOpen && !shown.isFolded
    isHidden = shown.rows.isEmpty || !open
    let count = String.localizedStringWithFormat(
      String(localized: "chat.queuedMessages.queuedCount", defaultValue: "%lld queued messages"), shown.rows.count)
    let state = shown.isPaused ? count + " · " + String(localized: "chat.queuedMessages.pausedState", defaultValue: "Paused") : count
    title.text = state
    let stuck = shown.rows.contains(where: \.needsAttention)
    pill.show(shown.rows.isEmpty || open ? nil : state, color: stuck ? Palette.statusRed : Palette.textSecondary)
  }

  func show(_ next: Content) {
    if let drag {
      // The held message left the queue, or a request took the room: nothing to drop.
      if next.isFolded || !next.rows.contains(where: { $0.id == drag.id }) { endDrag(drops: false) } else {
        waiting = next
        return
      }
    }
    guard next != shown else { return }
    let old = shown
    shown = next
    resume.isHidden = !next.resumes
    more.isHidden = next.sendsAll == nil && !next.deletesAll
    more.menu = queueMenu()
    fold()
    guard next.rows != old.rows else { return }
    list.arrangedSubviews.forEach { $0.removeFromSuperview() }
    next.rows.forEach { list.addArrangedSubview(view(for: $0)) }
  }

  private func queueMenu() -> UIMenu {
    var children: [UIMenuElement] = []
    if let all = shown.sendsAll {
      let title = String(localized: "chat.queuedMessages.sendAll", defaultValue: "Send all")
      switch all {
      case .ready:
        children.append(UIAction(title: title, image: Lucide.send.image(size: 18)) { [weak self] _ in self?.onQueue?(.sendAll) })
      case .blocked(let why):
        children.append(UIAction(title: title, subtitle: why, image: Lucide.send.image(size: 18), attributes: .disabled) { _ in })
      }
    }
    if shown.deletesAll {
      let title = String(localized: "chat.queuedMessages.deleteAll", defaultValue: "Delete all")
      children.append(
        UIMenu(
          title: title, image: Lucide.trash2.image(size: 18), options: .destructive,
          children: [UIAction(title: title, attributes: .destructive) { [weak self] _ in self?.onQueue?(.deleteAll) }]))
    }
    return UIMenu(children: children)
  }

  private func view(for row: Row) -> UIView {
    let words = row.text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
    let pictures = String.localizedStringWithFormat(
      String(localized: "session.queuedMessageCardRow.images", defaultValue: "%lld images"), row.images)
    let text = TextLabel(words.isEmpty ? pictures : words, size: 15, lines: 2)
    text.lineBreakMode = .byTruncatingTail
    let facts = [row.caption, words.isEmpty || row.images == 0 ? nil : pictures].compactMap { $0 }.joined(separator: " · ")
    let caption = TextLabel(facts, size: 12, color: row.needsAttention ? Palette.statusRed : Palette.textMuted, lines: 2)
    caption.isHidden = facts.isEmpty
    let column = UIStackView(arrangedSubviews: [text, caption])
    column.axis = .vertical
    column.spacing = 2
    column.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let line = UIStackView(arrangedSubviews: [column])
    line.alignment = .center
    line.isLayoutMarginsRelativeArrangement = true
    // Under the top bar its margins would take in the safe area: taller, it goes further under, without end.
    line.insetsLayoutMarginsFromSafeArea = false
    line.directionalLayoutMargins = .init(top: 5, leading: 0, bottom: 5, trailing: 0)
    line.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    let id = row.id
    line.accessibilityIdentifier = id
    if row.movesUp || row.movesDown {
      let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
      hold.minimumPressDuration = 0.25
      line.addGestureRecognizer(hold)
    }
    if row.isSending {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      spinner.keepWidth()
      line.addArrangedSubview(spinner)
      line.setCustomSpacing(Spacing.sm, after: column)
      return line
    }
    if let send = row.send {
      let button = Self.iconButton(.send, label: send) { [weak self] in
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        self?.onRow?(id, .send)
      }
      button.accessibilityHint = row.sendHint
      line.addArrangedSubview(button)
    }
    let actions = menu(for: row)
    if !actions.isEmpty {
      let button = Self.iconButton(
        .ellipsis, label: String(localized: "session.queuedMessageCardRow.moreActions", defaultValue: "More actions")) {}
      button.menu = UIMenu(children: actions)
      button.showsMenuAsPrimaryAction = true
      button.preferredMenuElementOrder = .fixed
      line.addArrangedSubview(button)
    }
    return line
  }

  private func menu(for row: Row) -> [UIMenuElement] {
    func action(_ title: String, _ icon: Lucide, subtitle: String? = nil, _ what: RowAction) -> UIAction {
      UIAction(title: title, subtitle: subtitle, image: icon.image(size: 18)) { [weak self] _ in self?.onRow?(row.id, what) }
    }
    var actions: [UIMenuElement] = []
    if let send = row.send { actions.append(action(send, .send, subtitle: row.sendHint, .send)) }
    if row.edits { actions.append(action(String(localized: "chat.queuedMessages.editMessage", defaultValue: "Edit message"), .pencil, .edit)) }
    if row.movesUp { actions.append(action(String(localized: "components.dragReorderRow.moveUp", defaultValue: "Move up"), .arrowUp, .moveUp)) }
    if row.movesDown {
      actions.append(action(String(localized: "components.dragReorderRow.moveDown", defaultValue: "Move down"), .arrowDown, .moveDown))
    }
    if row.deletes {
      let title = String(localized: "chat.queuedMessages.deleteMessage", defaultValue: "Delete message")
      actions.append(
        UIMenu(
          title: title, image: Lucide.trash2.image(size: 18), options: .destructive,
          children: [UIAction(title: title, attributes: .destructive) { [weak self] _ in self?.onRow?(row.id, .delete) }]))
    }
    return actions
  }

  // MARK: Dragging a message to another place

  private final class Drag {
    let id: String
    let gesture: UILongPressGestureRecognizer
    /// The rows that change places, as they stood when the drag began.
    let lines: [UIView]
    let from: Int
    let grip: CGFloat
    var to: Int
    var ticker: CADisplayLink?

    init(id: String, gesture: UILongPressGestureRecognizer, lines: [UIView], from: Int, grip: CGFloat) {
      (self.id, self.gesture, self.lines, self.from, self.grip, to) = (id, gesture, lines, from, grip, from)
    }
  }

  @objc private func held(_ gesture: UILongPressGestureRecognizer) {
    switch gesture.state {
    case .began: beginDrag(gesture)
    case .changed: moveDrag()
    case .ended: endDrag(drops: true)
    default: endDrag(drops: false)
    }
  }

  private func beginDrag(_ gesture: UILongPressGestureRecognizer) {
    guard drag == nil, let line = gesture.view, let id = line.accessibilityIdentifier else { return }
    let movable = Set(shown.rows.filter { $0.movesUp || $0.movesDown }.map(\.id))
    let lines = list.arrangedSubviews.filter { $0.accessibilityIdentifier.map(movable.contains) == true }
    guard lines.count > 1, let from = lines.firstIndex(of: line) else { return }
    let drag = Drag(id: id, gesture: gesture, lines: lines, from: from, grip: gesture.location(in: list).y - line.center.y)
    self.drag = drag
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    list.bringSubviewToFront(line)
    scroll.isScrollEnabled = false
    line.layer.cornerRadius = Radius.tile
    UIView.animate(withDuration: 0.16) { line.backgroundColor = Palette.bgRaised }
    // The list is short; held near an edge, it scrolls.
    let ticker = CADisplayLink(target: self, selector: #selector(scrollDrag))
    ticker.add(to: .main, forMode: .common)
    drag.ticker = ticker
  }

  private func moveDrag() {
    guard let drag else { return }
    let line = drag.lines[drag.from]
    let first = drag.lines[0], last = drag.lines[drag.lines.count - 1]
    let low = first.center.y - first.bounds.height / 2 + line.bounds.height / 2
    let high = last.center.y + last.bounds.height / 2 - line.bounds.height / 2
    let middle = min(max(drag.gesture.location(in: list).y - drag.grip, low), high)
    line.transform = CGAffineTransform(translationX: 0, y: middle - line.center.y)
    let top = middle - line.bounds.height / 2, bottom = middle + line.bounds.height / 2
    var to = drag.from
    for (index, other) in drag.lines.enumerated() where index != drag.from {
      if index < drag.from, top < other.center.y { to = min(to, index) }
      if index > drag.from, bottom > other.center.y { to = max(to, index) }
    }
    guard to != drag.to else { return }
    drag.to = to
    Haptics.select()
    UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {
      for (index, other) in drag.lines.enumerated() where index != drag.from {
        let shift: CGFloat =
          index >= to && index < drag.from ? line.bounds.height : index <= to && index > drag.from ? -line.bounds.height : 0
        other.transform = CGAffineTransform(translationX: 0, y: shift)
      }
    }
  }

  @objc private func scrollDrag() {
    guard let drag else { return }
    let y = drag.gesture.location(in: scroll).y - scroll.contentOffset.y
    let step: CGFloat = y < 24 ? -4 : y > scroll.bounds.height - 24 ? 4 : 0
    let end = max(0, scroll.contentSize.height - scroll.bounds.height)
    let next = min(max(scroll.contentOffset.y + step, 0), end)
    guard step != 0, next != scroll.contentOffset.y else { return }
    scroll.contentOffset.y = next
    moveDrag()
  }

  private func endDrag(drops: Bool) {
    guard let drag else { return }
    self.drag = nil
    drag.ticker?.invalidate()
    drag.gesture.isEnabled = false
    drag.gesture.isEnabled = true
    scroll.isScrollEnabled = true
    let moved = drops && drag.to != drag.from
    if moved {
      // Kept in its new place until the host answers with the queue as it now is.
      let line = drag.lines[drag.from]
      let start = list.arrangedSubviews.firstIndex(of: drag.lines[0]) ?? 0
      list.insertArrangedSubview(line, at: start + drag.to)
      var ids = drag.lines.compactMap(\.accessibilityIdentifier)
      ids.insert(ids.remove(at: drag.from), at: drag.to)
      drag.lines.forEach { $0.transform = .identity }
      onRow?(drag.id, .move(before: drag.to + 1 < ids.count ? ids[drag.to + 1] : nil))
    }
    UIView.animate(withDuration: 0.2) {
      drag.lines.forEach { $0.transform = .identity }
      drag.lines[drag.from].backgroundColor = nil
      self.list.layoutIfNeeded()
    }
    if let waiting {
      self.waiting = nil
      show(waiting)
    }
  }

  /// Puts the rows back as the queue has them, after a move the host refused.
  func redraw() {
    guard drag == nil else { return }
    list.arrangedSubviews.forEach { $0.removeFromSuperview() }
    shown.rows.forEach { list.addArrangedSubview(view(for: $0)) }
  }
}

/// "Editing message", over the composer while a queued message is open in it.
final class ChatEditingBar: ChatTrayCard {
  var onCancel: (() -> Void)?

  init() {
    super.init(insets: .init(top: 2, left: Spacing.lg, bottom: 2, right: 6))
    let icon = LucideView(.pencil, size: 15, strokeWidth: 2, color: Palette.accentBlue)
    let label = TextLabel(
      String(localized: "session.queuedMessageComposer.editing", defaultValue: "Editing message"), size: 14, weight: .medium)
    label.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let cancel = Self.iconButton(.x, label: String(localized: "chat.composer.cancelEditing", defaultValue: "Cancel editing")) {
      [weak self] in self?.onCancel?()
    }
    let row = UIStackView(arrangedSubviews: [icon, label, cancel])
    row.spacing = Spacing.sm
    row.alignment = .center
    content.addArrangedSubview(row)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
