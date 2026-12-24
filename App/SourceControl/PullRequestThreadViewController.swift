import OrcaCore
import UIKit

/// A commenter's initials on a tint picked by login, so one person looks the same in every thread (PrCommentAvatar.tsx).
final class PullRequestAvatar: UIView {
  init(login: String, size: CGFloat) {
    super.init(frame: .zero)
    let name = login.replacingOccurrences(of: "[bot]", with: "", options: [.caseInsensitive, .backwards])
    let tones = [Palette.accentBlue, Palette.statusPurple, Palette.statusAmber, Palette.statusGreen, Palette.statusRed]
    let hash = name.unicodeScalars.reduce(Int32(0)) { ($0 &* 31) &+ Int32(truncatingIfNeeded: $1.value) }
    let tone = tones[Int(hash.magnitude) % tones.count]
    backgroundColor = tone.withAlphaComponent(0.2)
    layer.cornerRadius = size / 2
    let label = TextLabel(String(name.prefix(2)).uppercased(), size: (size * 0.36).rounded(), weight: .semibold, color: tone)
    label.translatesAutoresizingMaskIntoConstraints = false
    translatesAutoresizingMaskIntoConstraints = false
    addSubview(label)
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: size), heightAnchor.constraint(equalToConstant: size),
      label.centerXAnchor.constraint(equalTo: centerXAnchor), label.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    isAccessibilityElement = false
    accessibilityElementsHidden = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// One comment or thread in the list (PrThreadRow.tsx): who and when, how serious a bot called it, the file, the
/// first words, the last reply, and its actions as text links. Tapping the rest opens it.
final class PullRequestCommentRow: UIView {
  struct Link {
    var title: String
    var busy = false
    var action: () -> Void
  }

  static let avatarSize: CGFloat = 32

  init(
    group: PullRequestCommentGroup, links: [Link], menu: UIMenu?, openFile: (() -> Void)?, onPress: @escaping () -> Void
  ) {
    super.init(frame: .zero)
    let root = group.root
    let severity = root.isBotAuthored ? ReviewCommentSeverity(body: root.body) : nil
    let press = PressableControl()
    press.onPress = {
      Haptics.select()
      onPress()
    }
    press.onPressedChange = { [weak press] pressed in press?.backgroundColor = pressed ? Palette.translucentFill : .clear }
    addSubview(press)
    press.pin(to: self)

    var runs: [(String, UIColor)] = [(root.author, Palette.textPrimary)]
    if let time = PRRelativeTime.string(root.createdAt) { runs.append((" · " + time, Palette.textSecondary)) }
    if let severity { runs.append((" · " + Self.name(severity), Self.color(severity))) }
    let byline = TextLabel(size: 13, weight: .semibold)
    byline.runs = runs
    byline.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    byline.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let top = UIStackView(arrangedSubviews: [byline])
    top.alignment = .center
    if let menu {
      var configuration = UIButton.Configuration.plain()
      configuration.image = Lucide.ellipsis.image(size: 16)
      configuration.baseForegroundColor = Palette.textMuted
      configuration.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 0)
      let more = UIButton(configuration: configuration)
      more.menu = menu
      more.showsMenuAsPrimaryAction = true
      more.accessibilityLabel = String(localized: "pullRequest.screens.commentActions", defaultValue: "More for this comment")
      top.addArrangedSubview(more)
    }
    let column = UIStackView(arrangedSubviews: [top])
    column.axis = .vertical
    column.alignment = .fill
    column.spacing = Spacing.xs
    if let path = root.path {
      let place = (path as NSString).lastPathComponent + (root.line.map { ":\($0)" } ?? "")
      column.addArrangedSubview(Self.fileView(place, open: openFile))
    }
    let preview: String =
      switch ReviewCommentPreview(body: root.body, hidingSeverity: severity != nil) {
      case .text(let text): text
      case .suggestion: String(localized: "pullRequest.screens.previewSuggestion", defaultValue: "Suggested change")
      case .wordless: String(localized: "pullRequest.screens.previewNoText", defaultValue: "Code or images only")
      }
    let text = TextLabel(preview, size: Typography.bodySize, lines: 3)
    text.isUserInteractionEnabled = false
    column.addArrangedSubview(text)
    if case .thread(_, _, let replies) = group, let last = replies.last {
      let words = if case .text(let text) = ReviewCommentPreview(body: last.body, hidingSeverity: false) { text } else { "" }
      let reply = TextLabel(size: 13, color: Palette.textSecondary, lines: 1)
      reply.runs = [
        (last.author + " ", Palette.textPrimary),
        (
          replies.count > 1
            ? String(
              format: String(localized: "pullRequest.screens.replyAndMore", defaultValue: "%1$@ (+%2$lld more)"), words,
              replies.count - 1) : words, Palette.textSecondary
        ),
      ]
      reply.isUserInteractionEnabled = false
      column.addArrangedSubview(reply)
    }
    if !links.isEmpty {
      let row = UIStackView()
      row.spacing = Spacing.lg
      for link in links {
        var configuration = UIButton.Configuration.plain()
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 2, trailing: 0)
        configuration.showsActivityIndicator = link.busy
        configuration.imagePadding = Spacing.xs
        configuration.baseForegroundColor = Palette.textSecondary
        configuration.attributedTitle = AttributedString(
          link.title, attributes: AttributeContainer([.font: Typography.font(13, .semibold)]))
        let button = UIButton(
          configuration: configuration,
          primaryAction: UIAction { _ in
            Haptics.select()
            link.action()
          })
        button.isEnabled = !link.busy
        row.addArrangedSubview(button)
      }
      row.addArrangedSubview(UIView())
      column.addArrangedSubview(row)
    }
    let avatar = PullRequestAvatar(login: root.author, size: Self.avatarSize)
    let row = PassthroughStack(arrangedSubviews: [avatar, column])
    row.alignment = .top
    row.spacing = Spacing.md
    addSubview(row)
    row.pin(to: self, insets: UIEdgeInsets(top: Spacing.md, left: Spacing.lg, bottom: Spacing.md, right: Spacing.lg))
    press.isAccessibilityElement = true
    press.accessibilityTraits = .button
    press.accessibilityLabel = [root.author, severity.map(Self.name), preview].compactMap { $0 }.joined(separator: ", ")
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Lets touches between its buttons through to the row under it.
  private final class PassthroughStack: UIStackView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      var hit = super.hitTest(point, with: event)
      while let view = hit, view !== self {
        if view is UIControl { return view }
        hit = view.superview
      }
      return nil
    }
  }

  static func fileView(_ title: String, open: (() -> Void)?) -> UIView {
    guard let open else {
      let label = TextLabel(title, size: Typography.metaSize, color: Palette.textSecondary)
      label.font = Typography.mono(Typography.metaSize)
      label.lineBreakMode = .byTruncatingHead
      label.isUserInteractionEnabled = false
      return label
    }
    var configuration = UIButton.Configuration.plain()
    configuration.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0)
    configuration.baseForegroundColor = Palette.accentBlue
    configuration.titleLineBreakMode = .byTruncatingHead
    configuration.attributedTitle = AttributedString(
      title, attributes: AttributeContainer([.font: Typography.mono(Typography.metaSize)]))
    let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in open() })
    button.contentHorizontalAlignment = .leading
    return button
  }

  private static func name(_ severity: ReviewCommentSeverity) -> String {
    switch severity {
    case .critical: String(localized: "pullRequest.screens.severityCritical", defaultValue: "Critical")
    case .major: String(localized: "pullRequest.screens.severityMajor", defaultValue: "Major")
    case .minor: String(localized: "pullRequest.screens.severityMinor", defaultValue: "Minor")
    case .trivial: String(localized: "pullRequest.screens.severityTrivial", defaultValue: "Trivial")
    }
  }

  private static func color(_ severity: ReviewCommentSeverity) -> UIColor {
    switch severity {
    case .critical: Palette.statusRed
    case .major: Palette.statusAmber
    case .minor, .trivial: Palette.textMuted
    }
  }
}

/// One thread or comment in full (PrThreadScreen.tsx): the lines it is about, every message, and a reply box.
final class PullRequestThreadViewController: UIViewController {
  private let controller: PullRequestController
  private let groupId: String
  private let openInDiff: ((String, Int?) -> Void)?
  private var replying: Bool
  private let scroll = UIScrollView()
  private let stack = UIStackView()
  private let replyBar = UIView()
  private var observation: PRObservation?

  /// `replying`: the reply sheet opens with the page. `openInDiff` is nil when the diff is what pushed this.
  init(controller: PullRequestController, groupId: String, replying: Bool = false, openInDiff: ((String, Int?) -> Void)? = nil) {
    self.controller = controller
    self.groupId = groupId
    self.replying = replying
    self.openInDiff = openInDiff
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    navigationItem.largeTitleDisplayMode = .never
    scroll.alwaysBounceVertical = true
    stack.axis = .vertical
    stack.spacing = Spacing.lg
    replyBar.backgroundColor = Palette.bgBase
    for part in [scroll, replyBar] as [UIView] {
      part.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(part)
    }
    scroll.addSubview(stack)
    stack.translatesAutoresizingMaskIntoConstraints = false
    let emptyBar = replyBar.heightAnchor.constraint(equalToConstant: 0)
    emptyBar.priority = .defaultLow
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: view.topAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: replyBar.topAnchor),
      replyBar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      replyBar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      replyBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
      emptyBar,
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: Spacing.sm),
      stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: Spacing.lg),
      stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -Spacing.lg),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Spacing.xl),
    ])
    let refresh = UIRefreshControl()
    refresh.addAction(UIAction { [weak self] _ in self?.controller.reread() }, for: .valueChanged)
    scroll.refreshControl = refresh
    observation = controller.observe { [weak self] in self?.rebuild() }
    rebuild()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard replying, let group else { return }
    replying = false
    reply(to: group.root)
  }

  private var group: PullRequestCommentGroup? {
    controller.details.flatMap { PullRequestCommentGroup.group($0.comments).first { $0.id == groupId } }
  }

  private func rebuild() {
    scroll.refreshControl?.endRefreshing()
    stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    replyBar.subviews.forEach { $0.removeFromSuperview() }
    navigationItem.rightBarButtonItem = nil
    guard let pr = controller.pr, let group else {
      title = String(localized: "pullRequest.screens.thread", defaultValue: "Thread")
      stack.addArrangedSubview(
        TextLabel(
          String(
            localized: "pullRequest.screens.threadGone", defaultValue: "This thread is no longer on the pull request."),
          size: Typography.bodySize, color: Palette.textSecondary, lines: 0))
      return
    }
    let root = group.root
    let messages: [PullRequestComment] =
      switch group {
      case .standalone(let comment): [comment]
      case .thread(_, let root, let replies): [root] + replies
      }
    title =
      group.isThread
      ? String(localized: "pullRequest.screens.thread", defaultValue: "Thread")
      : String(localized: "pullRequest.screens.comment", defaultValue: "Comment")
    navigationItem.subtitle = String.localizedStringWithFormat(
      String(localized: "pullRequest.screens.threadSubtitle", defaultValue: "%1$@ · %2$lld messages"), root.author, messages.count)
    if case .thread(let threadId, _, _) = group, pr.isOpen { showResolve(threadId, resolved: group.isResolved) }

    if let path = root.path {
      let place = path + (root.line.map { ":\($0)" } ?? "")
      let action = root.isOutdated == true ? nil : openInDiff.map { open in { open(path, root.line) } }
      stack.addArrangedSubview(PullRequestCommentRow.fileView(place, open: action))
      stack.setCustomSpacing(Spacing.sm, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 1])
    }
    let code = ReviewHunkLine.lines(of: root)
    if !code.isEmpty { stack.addArrangedSubview(codeView(code)) }
    for message in messages { stack.addArrangedSubview(messageView(message)) }
    if let error = controller.error {
      stack.addArrangedSubview(TextLabel(error, size: 13, color: Palette.statusRed, lines: 0))
    }
    if group.isThread, pr.isOpen, !pr.isGitLab { buildReplyBar(root) }
  }

  private func showResolve(_ threadId: String, resolved: Bool) {
    if controller.isBusy(.resolve(threadId)) {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      navigationItem.rightBarButtonItem = UIBarButtonItem(customView: spinner)
      return
    }
    let item = UIBarButtonItem(
      image: Lucide.circleCheck.image(size: 20),
      primaryAction: UIAction { [weak self] _ in
        Haptics.select()
        self?.controller.resolveThread(threadId, resolve: !resolved)
      })
    item.tintColor = resolved ? Palette.statusGreen : nil
    item.accessibilityLabel =
      resolved
      ? String(localized: "pullRequest.commentCard.unresolve", defaultValue: "Unresolve")
      : String(localized: "pullRequest.commentCard.resolve", defaultValue: "Resolve")
    navigationItem.rightBarButtonItem = item
  }

  private func codeView(_ lines: [ReviewHunkLine]) -> UIView {
    let column = UIStackView(
      arrangedSubviews: lines.map { line in
        let label = TextLabel(size: Typography.metaSize)
        label.font = Typography.mono(Typography.metaSize)
        let sign = switch line.sign { case .added: "+"; case .removed: "−"; case .context: " " }
        label.runs = [
          ("\(line.number.map(String.init) ?? " ") \(sign) ", Palette.textMuted),
          (line.text.replacingOccurrences(of: "\t", with: "  "), Palette.textPrimary),
        ]
        let row = UIView()
        row.backgroundColor =
          switch line.sign {
          case .added: Palette.diffAddedBg
          case .removed: Palette.diffDeletedBg
          case .context: Palette.bgPanel
          }
        row.addSubview(label)
        label.pin(to: row, insets: UIEdgeInsets(top: 2, left: Spacing.sm, bottom: 2, right: Spacing.sm))
        return row
      })
    column.axis = .vertical
    column.layer.cornerRadius = Radius.mark
    column.clipsToBounds = true
    return column
  }

  private func messageView(_ comment: PullRequestComment) -> UIView {
    var runs: [(String, UIColor)] = [(comment.author, Palette.textPrimary)]
    if comment.isBotAuthored {
      runs.append((" · " + String(localized: "pullRequest.screens.bot", defaultValue: "bot"), Palette.textMuted))
    }
    if let time = PRRelativeTime.string(comment.createdAt) { runs.append((" · " + time, Palette.textSecondary)) }
    let byline = TextLabel(size: 13, weight: .semibold)
    byline.runs = runs
    let body = TextLabel(size: Typography.bodySize, lines: 0)
    body.styledText = PullRequestMarkdown.render(comment.body)
    let column = UIStackView(arrangedSubviews: [byline, body])
    column.axis = .vertical
    column.spacing = Spacing.xs
    let row = UIStackView(arrangedSubviews: [PullRequestAvatar(login: comment.author, size: 28), column])
    row.alignment = .top
    row.spacing = Spacing.md
    return row
  }

  private func buildReplyBar(_ root: PullRequestComment) {
    let field = PressableControl()
    field.backgroundColor = Palette.composerSurface
    field.layer.cornerRadius = Radius.floating
    field.layer.borderWidth = 1
    field.layer.borderColor = Palette.composerBorder.cgColor
    let placeholder = String(localized: "pullRequest.screens.replyPlaceholder", defaultValue: "Reply…")
    let label = TextLabel(placeholder, size: 16, color: Palette.textMuted)
    label.isUserInteractionEnabled = false
    field.addSubview(label)
    label.pin(to: field, insets: UIEdgeInsets(top: Spacing.md, left: Spacing.lg, bottom: Spacing.md, right: Spacing.lg))
    field.isAccessibilityElement = true
    field.accessibilityLabel = placeholder
    field.accessibilityTraits = .button
    field.onPress = { [weak self] in self?.reply(to: root) }
    replyBar.addSubview(field)
    field.pin(to: replyBar, insets: UIEdgeInsets(top: Spacing.sm, left: Spacing.lg, bottom: Spacing.sm, right: Spacing.lg))
  }

  private func reply(to root: PullRequestComment) {
    let sheet = PullRequestTextSheet(
      title: String(localized: "pullRequest.commentCard.reply", defaultValue: "Reply"),
      placeholder: String(localized: "pullRequest.screens.replyPlaceholder", defaultValue: "Reply…"),
      submitTitle: String(localized: "pullRequest.commentCard.reply", defaultValue: "Reply")
    ) { [weak self] body in
      guard let self else { return nil }
      return await controller.reply(to: root, body: body) ? nil : controller.error
    }
    PullRequestDraftStore.attach(to: sheet, pr: controller.pr, field: "reply-\(root.id)")
    present(sheet.presented(), animated: true)
  }
}
