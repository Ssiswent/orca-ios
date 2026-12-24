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
    /// Only the count, while a request takes the room.
    var isFolded = false

    enum SendAll: Equatable { case ready, blocked(String) }
  }

  enum RowAction { case send, edit, delete, moveUp, moveDown }
  enum QueueAction { case resume, sendAll, deleteAll }
  var onRow: ((String, RowAction) -> Void)?
  var onQueue: ((QueueAction) -> Void)?

  private var shown = Content()
  private let title = TextLabel(size: 13, weight: .semibold, color: Palette.textSecondary)
  private let resume = UIButton(configuration: .plain())
  private let more = UIButton(configuration: .plain())
  private let header = UIStackView()
  private let scroll = UIScrollView()
  private let list = UIStackView()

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
    [title, resume, more].forEach(header.addArrangedSubview)
    header.alignment = .center
    header.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
    list.axis = .vertical
    list.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(list)
    let fits = scroll.heightAnchor.constraint(equalTo: list.heightAnchor)
    fits.priority = .defaultHigh
    NSLayoutConstraint.activate([
      list.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      list.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      list.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
      list.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
      scroll.heightAnchor.constraint(lessThanOrEqualToConstant: 180),
      fits,
    ])
    content.addArrangedSubview(header)
    content.addArrangedSubview(scroll)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ next: Content) {
    guard next != shown else { return }
    let old = shown
    shown = next
    isHidden = next.rows.isEmpty
    let count = String.localizedStringWithFormat(
      String(localized: "chat.queuedMessages.queuedCount", defaultValue: "%lld queued messages"), next.rows.count)
    title.text = next.isPaused ? count + " · " + String(localized: "chat.queuedMessages.pausedState", defaultValue: "Paused") : count
    resume.isHidden = !next.resumes
    more.isHidden = next.sendsAll == nil && !next.deletesAll
    more.menu = queueMenu()
    header.isHidden = next.rows.count < 2 && !next.isPaused && !next.isFolded
    scroll.isHidden = next.isFolded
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
    line.directionalLayoutMargins = .init(top: 5, leading: 0, bottom: 5, trailing: 0)
    line.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    let id = row.id
    if row.isSending {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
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
