import OrcaCore
import UIKit

/// Plan mode and goal mode while they are on, each a capsule over the composer that a tap leaves.
final class ChatModeBar: UIView {
  enum Mode: Equatable { case goal, plan }

  var onExit: ((Mode) -> Void)?
  private let row = UIStackView()
  private var modes: [Mode] = []

  init() {
    super.init(frame: .zero)
    row.spacing = Spacing.sm
    addSubview(row)
    row.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      row.topAnchor.constraint(equalTo: topAnchor),
      row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.sm),
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Spacing.lg),
      row.heightAnchor.constraint(equalToConstant: 36),
    ])
    isHidden = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ modes: [Mode]) {
    guard modes != self.modes else { return }
    self.modes = modes
    row.arrangedSubviews.forEach { $0.removeFromSuperview() }
    for mode in modes { row.addArrangedSubview(chip(mode)) }
    isHidden = modes.isEmpty
  }

  private func chip(_ mode: Mode) -> UIButton {
    let (icon, label, exit) =
      switch mode {
      case .goal:
        (Lucide.goal, String(localized: "chat.goal.chip", defaultValue: "Goal"),
          String(localized: "chat.goal.exitMode", defaultValue: "Exit goal mode"))
      case .plan:
        (Lucide.pencilRuler, String(localized: "components.native-chat.composer.planMode", defaultValue: "Plan"),
          String(localized: "components.native-chat.composer.exitPlanMode", defaultValue: "Exit plan mode"))
      }
    var configuration = UIButton.Configuration.glass()
    configuration.cornerStyle = .capsule
    configuration.baseForegroundColor = Palette.textPrimary
    configuration.contentInsets = .init(top: 8, leading: 12, bottom: 8, trailing: 12)
    var title = AttributedString(label, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 14, weight: .medium)]))
    title += AttributedString("  ✕", attributes: AttributeContainer([
      .font: UIFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: Palette.textMuted,
    ]))
    configuration.attributedTitle = title
    configuration.image = icon.image(size: 15, strokeWidth: 2)
    configuration.imagePadding = 6
    let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
      Haptics.select()
      self?.onExit?(mode)
    })
    button.accessibilityLabel = exit
    return button
  }
}

/// One line over the composer with something to do about it: a window nearly full, characters taken out of a paste.
final class ChatLineBar: ChatTrayCard {
  private let label = TextLabel(size: Typography.bodySize, lines: 0)
  private let action = UIButton(configuration: .plain())
  private let close: UIButton
  var onAction: (() -> Void)?
  var onClose: (() -> Void)?

  init(closes: Bool = false, closeLabel: String = String(localized: "chat.sendError.dismiss", defaultValue: "Dismiss")) {
    var closing: (() -> Void)?
    close = Self.iconButton(.x, label: closeLabel) { closing?() }
    super.init(insets: .init(top: 6, left: Spacing.lg, bottom: 6, right: 6))
    closing = { [weak self] in self?.onClose?() }
    close.isHidden = !closes
    action.setContentCompressionResistancePriority(.required, for: .horizontal)
    // The words take the spare width, not the button: its title belongs at the edge.
    action.setContentHuggingPriority(.required, for: .horizontal)
    action.addAction(UIAction { [weak self] _ in self?.onAction?() }, for: .primaryActionTriggered)
    let row = UIStackView(arrangedSubviews: [label, action, close])
    row.alignment = .center
    row.spacing = Spacing.sm
    row.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
    content.addArrangedSubview(row)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Nil hides it.
  func show(_ text: String?, color: UIColor = Palette.textSecondary, action title: String? = nil, enabled: Bool = true, lines: Int = 0) {
    label.numberOfLines = lines
    label.text = text
    label.textColor = color
    action.isHidden = title == nil
    action.isEnabled = enabled
    if let title {
      action.configuration?.attributedTitle = AttributedString(
        title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: Typography.bodySize, weight: .semibold)]))
    }
    isHidden = text == nil
  }
}

/// The agent's plan, docked while it lasts: how far it is and the step under way; a tap opens the whole list.
final class ChatPlanCard: ChatTrayCard {
  private let count = TextLabel(size: 13, color: Palette.textMuted, tabular: true)
  private let step = TextLabel(size: 14, color: Palette.textSecondary, lines: 1)
  private let chevron = LucideView(.chevronDown, size: 15, strokeWidth: 2, color: Palette.textMuted)
  private let list = TaskListView(inset: 0)
  private let scroll = UIScrollView()
  private var height: NSLayoutConstraint!
  private var tasks: ChatTasks?
  private var isOpen = false
  var onChange: (() -> Void)?
  var maxListHeight: CGFloat = 240

  init() {
    super.init(insets: .init(top: 0, left: Spacing.lg, bottom: 0, right: Spacing.lg))
    let icon = LucideView(.listChecks, size: 15, strokeWidth: 2, color: Palette.textSecondary)
    step.lineBreakMode = .byTruncatingTail
    step.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    step.setContentHuggingPriority(.defaultLow, for: .horizontal)
    count.setContentCompressionResistancePriority(.required, for: .horizontal)
    let header = UIStackView(arrangedSubviews: [icon, count, step, chevron])
    header.spacing = Spacing.sm
    header.alignment = .center
    header.isUserInteractionEnabled = false
    let button = UIButton(primaryAction: UIAction { [weak self] _ in self?.toggle() })
    button.translatesAutoresizingMaskIntoConstraints = false
    button.heightAnchor.constraint(equalToConstant: 40).isActive = true
    button.addSubview(header)
    header.pin(to: button)
    button.accessibilityLabel = String(localized: "chat.taskList.title", defaultValue: "Tasks")
    self.button = button
    scroll.translatesAutoresizingMaskIntoConstraints = false
    list.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(list)
    height = scroll.heightAnchor.constraint(equalToConstant: 0)
    NSLayoutConstraint.activate([
      list.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      list.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      list.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor),
      height,
    ])
    scroll.isHidden = true
    content.spacing = 0
    content.addArrangedSubview(button)
    content.addArrangedSubview(scroll)
  }

  private var button: UIButton!

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ tasks: ChatTasks?) {
    isHidden = tasks == nil
    guard tasks != self.tasks else { return }
    self.tasks = tasks
    guard let tasks else { return }
    count.text = "\(tasks.completed)/\(tasks.entries.count)"
    let now = tasks.entries.first { $0.status == .inProgress } ?? tasks.entries.first { $0.status == .pending }
    step.text = now?.label ?? String(localized: "chat.taskList.title", defaultValue: "Tasks")
    button.accessibilityValue = [
      String(
        format: String(localized: "chat.taskList.progress", defaultValue: "%1$@ of %2$@ tasks completed"), "\(tasks.completed)",
        "\(tasks.entries.count)"), now?.label,
    ].compactMap { $0 }.joined(separator: ", ")
    list.show(tasks, header: false)
    if isOpen { fit() }
  }

  private func toggle() {
    Haptics.select()
    isOpen.toggle()
    scroll.isHidden = !isOpen
    chevron.transform = isOpen ? CGAffineTransform(rotationAngle: .pi) : .identity
    button.accessibilityTraits = isOpen ? [.button, .selected] : .button
    fit()
    onChange?()
  }

  private func fit() {
    let width = max(content.bounds.width, 200)
    let fitting = list.systemLayoutSizeFitting(
      CGSize(width: width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
    height.constant = min(fitting.height, maxListHeight)
  }
}
