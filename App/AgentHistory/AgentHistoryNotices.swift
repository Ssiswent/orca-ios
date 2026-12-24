import OrcaCore
import UIKit

/// The strip above Agent Session History (AgentHistoryNotices.tsx): one notice at a time, with its action, a
/// close button and, for skipped transcripts, their paths and reasons.
final class AgentHistoryNoticeView: UIView {
  enum Leading { case none, spinner, warning }

  struct Line {
    var message: String
    var isError = false
    var leading = Leading.none
    var action: (title: String, run: () -> Void)?
    var close: () -> Void
  }

  /// Many notices or skipped transcripts scroll in here, so the sessions stay on screen.
  private static let maxListHeight: CGFloat = 160

  private let stack = UIStackView()
  private let scroll = UIScrollView()
  private let list = UIStackView()

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = Palette.bgPanel
    layer.cornerRadius = Radius.surface
    layer.cornerCurve = .continuous
    stack.axis = .vertical
    list.axis = .vertical
    list.spacing = Spacing.sm
    list.isLayoutMarginsRelativeArrangement = true
    scroll.addSubview(list)
    stack.translatesAutoresizingMaskIntoConstraints = false
    list.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    let fit = scroll.heightAnchor.constraint(equalTo: list.heightAnchor)
    fit.priority = .defaultHigh
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.xs),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.xs),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.xs),
      list.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      list.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      list.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
      list.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
      scroll.heightAnchor.constraint(lessThanOrEqualToConstant: Self.maxListHeight),
      fit,
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// One line stands alone, more of them scroll; `details` sits under the first.
  func show(_ lines: [Line], details: [AgentHistoryIssue] = []) {
    stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    list.arrangedSubviews.forEach { $0.removeFromSuperview() }
    if lines.count == 1 {
      stack.addArrangedSubview(row(lines[0]))
    } else {
      lines.forEach { list.addArrangedSubview(row($0)) }
    }
    list.directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: 0, leading: 0, bottom: details.isEmpty ? 0 : Spacing.sm, trailing: details.isEmpty ? 0 : Spacing.md)
    for issue in details {
      let path = TextLabel(issue.path, size: 12, color: Palette.textPrimary, lines: 2)
      path.font = Typography.mono(12)
      let reason = TextLabel(issue.message, size: 12, color: Palette.textSecondary, lines: 0)
      let item = UIStackView(arrangedSubviews: issue.path.isEmpty ? [reason] : [path, reason])
      item.axis = .vertical
      item.spacing = Spacing.xxs
      item.isAccessibilityElement = true
      item.accessibilityLabel = [issue.path, issue.message].filter { !$0.isEmpty }.joined(separator: ", ")
      list.addArrangedSubview(item)
    }
    if !list.arrangedSubviews.isEmpty { stack.addArrangedSubview(scroll) }
    stack.setCustomSpacing(Spacing.xs, after: stack.arrangedSubviews[0])
  }

  private func row(_ line: Line) -> UIView {
    let message = TextLabel(
      line.message, size: 13, color: line.isError ? Palette.statusRed : Palette.textSecondary, lines: 0)
    message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    message.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let row = UIStackView()
    row.alignment = .center
    row.spacing = Spacing.sm
    switch line.leading {
    case .none: break
    case .spinner:
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      spinner.keepWidth()
      row.addArrangedSubview(spinner)
    case .warning:
      row.addArrangedSubview(LucideView(.triangleAlert, size: 14, strokeWidth: 2.2, color: Palette.statusAmber))
    }
    row.addArrangedSubview(message)
    if let action = line.action {
      var config = UIButton.Configuration.plain()
      config.attributedTitle = AttributedString(
        action.title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 13, weight: .semibold)]))
      config.baseForegroundColor = Palette.textPrimary
      config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: Spacing.xs, bottom: 0, trailing: Spacing.xs)
      let button = UIButton(configuration: config, primaryAction: UIAction { _ in action.run() })
      button.setContentCompressionResistancePriority(.required, for: .horizontal)
      button.setContentHuggingPriority(.required, for: .horizontal)
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
      row.addArrangedSubview(button)
    }
    var config = UIButton.Configuration.plain()
    config.image = Lucide.x.image(size: 16)
    config.baseForegroundColor = line.isError ? Palette.statusRed : Palette.textMuted
    config.contentInsets = .zero
    let close = UIButton(configuration: config, primaryAction: UIAction { _ in line.close() })
    close.accessibilityLabel = String(
      localized: "components.hostRouteNoticeBanner.dismissNotice", defaultValue: "Dismiss notice")
    NSLayoutConstraint.activate([
      close.widthAnchor.constraint(equalToConstant: 44), close.heightAnchor.constraint(equalToConstant: 44),
    ])
    row.addArrangedSubview(close)
    row.setCustomSpacing(0, after: row.arrangedSubviews[row.arrangedSubviews.count - 2])
    return row
  }
}
