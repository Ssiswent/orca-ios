import OrcaCore
import UIKit

/// The PR's comments (PrCommentsScreen.tsx): Unresolved or All, unresolved threads first, resolved ones folded
/// at the end; each a row of its first lines that opens the whole thread, and a box at the foot for a new comment.
final class PullRequestCommentsViewController: UIViewController {
  private enum Filter: Int { case unresolved, all }

  private let controller: PullRequestController
  private let scroll = UIScrollView()
  private let stack = UIStackView()
  private let segments = UISegmentedControl()
  private let composeBar = UIView()
  private var observation: PRObservation?
  private var filter: Filter?
  private var hideBots = false
  private var showResolved = false
  /// How many of each list are out; bots can leave hundreds.
  private var openLimit = PullRequestCommentsViewController.page
  private var resolvedLimit = PullRequestCommentsViewController.page
  private static let page = 12
  private let openInDiff: ((String, Int?) -> Void)?

  init(controller: PullRequestController, openInDiff: ((String, Int?) -> Void)? = nil) {
    self.controller = controller
    self.openInDiff = openInDiff
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    title = String(localized: "pullRequest.commentsSection.title", defaultValue: "Comments")
    navigationItem.largeTitleDisplayMode = .never
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      image: Lucide.listFilter.image(size: 20),
      menu: UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self] completion in
          guard let self else { return completion([]) }
          completion([
            UIAction(
              title: String(localized: "pullRequest.screens.hideBots", defaultValue: "Hide bots"), image: Lucide.bot.image(size: 18),
              state: hideBots ? .on : .off
            ) { [weak self] _ in
              self?.hideBots.toggle()
              self?.rebuild()
            }
          ])
        }
      ]))
    navigationItem.rightBarButtonItem?.accessibilityLabel = String(
      localized: "pullRequest.screens.filterComments", defaultValue: "Filter comments")
    controller.loadAgentLabel(.resolveComments)

    segments.addAction(
      UIAction { [weak self] _ in
        guard let self else { return }
        Haptics.select()
        filter = Filter(rawValue: segments.selectedSegmentIndex)
        rebuild()
      }, for: .valueChanged)

    scroll.alwaysBounceVertical = true
    scroll.keyboardDismissMode = .interactive
    stack.axis = .vertical
    stack.spacing = Spacing.md
    composeBar.backgroundColor = Palette.bgBase
    for part in [scroll, composeBar] as [UIView] {
      part.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(part)
    }
    scroll.addSubview(stack)
    stack.translatesAutoresizingMaskIntoConstraints = false
    // A merged PR takes no comments: with nothing in it the bar gives the page all the room.
    let closed = composeBar.heightAnchor.constraint(equalToConstant: 0)
    closed.priority = .fittingSizeLevel
    closed.isActive = true
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: view.topAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: composeBar.topAnchor),
      composeBar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      composeBar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      composeBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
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

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    controller.setLive(true, for: self)
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    controller.setLive(false, for: self)
  }

  private func rebuild() {
    scroll.refreshControl?.endRefreshing()
    stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    composeBar.subviews.forEach { $0.removeFromSuperview() }
    guard let pr = controller.pr else { return }
    navigationItem.subtitle = pr.label
    if pr.isOpen { buildComposeBar(pr) }
    guard let details = controller.details else {
      if controller.detailsFailed {
        stack.addArrangedSubview(
          TextLabel(
            String(localized: "pullRequest.commentsSection.commentsLoadFailedRetry", defaultValue: "Could not load comments."),
            size: Typography.bodySize, color: Palette.statusRed, lines: 0))
      } else {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        stack.addArrangedSubview(spinner)
      }
      return
    }
    let groups = PullRequestCommentGroup.group(details.comments)
    let unresolved = groups.filter(\.isUnresolvedThread)
    let filter = filter ?? (unresolved.isEmpty ? .all : .unresolved)
    segments.removeAllSegments()
    segments.insertSegment(
      withTitle: String.localizedStringWithFormat(
        String(localized: "pullRequest.screens.unresolvedCount", defaultValue: "Unresolved %lld"), unresolved.count),
      at: 0, animated: false)
    segments.insertSegment(
      withTitle: String.localizedStringWithFormat(
        String(localized: "pullRequest.screens.allCount", defaultValue: "All %lld"), groups.count),
      at: 1, animated: false)
    segments.selectedSegmentIndex = filter.rawValue
    stack.addArrangedSubview(segments)

    let shown = { (group: PullRequestCommentGroup) in !self.hideBots || !group.root.isBotAuthored }
    let open = (filter == .unresolved ? unresolved : groups.filter { !$0.isResolved }).filter(shown)
      // Unresolved threads lead; conversation comments follow in timeline order.
      .enumerated().sorted { ($0.element.isUnresolvedThread ? 0 : 1, $0.offset) < ($1.element.isUnresolvedThread ? 0 : 1, $1.offset) }
      .map(\.element)
    let resolved = filter == .all ? groups.filter(\.isResolved).filter(shown) : []
    if open.isEmpty && resolved.isEmpty {
      stack.addArrangedSubview(
        TextLabel(
          filter == .unresolved
            ? String(localized: "pullRequest.screens.noUnresolved", defaultValue: "No unresolved threads.")
            : String(localized: "pullRequest.commentsSection.noComments", defaultValue: "No comments yet."),
          size: Typography.bodySize, color: Palette.textSecondary, lines: 0))
      if filter == .unresolved, !groups.isEmpty {
        stack.addArrangedSubview(
          linkButton(String(localized: "pullRequest.screens.showAll", defaultValue: "Show all")) { [weak self] in
            self?.filter = .all
            self?.rebuild()
          })
      }
    }
    addRows(open, limit: openLimit, pr: pr) { [weak self] in self?.openLimit += Self.page }
    if !resolved.isEmpty {
      let header = ListRowView(
        title: String.localizedStringWithFormat(
          String(localized: "pullRequest.screens.resolvedCount", defaultValue: "Resolved %lld"), resolved.count),
        accessory: LucideView(showResolved ? .chevronUp : .chevronDown, size: 16, strokeWidth: 2.2, color: Palette.textMuted)
      ) { [weak self] in
        guard let self else { return }
        Haptics.select()
        showResolved.toggle()
        rebuild()
      }
      stack.addArrangedSubview(ListGroupView(rows: [header]))
      if showResolved { addRows(resolved, limit: resolvedLimit, pr: pr) { [weak self] in self?.resolvedLimit += Self.page } }
    }
    if let notice = controller.agentNotice(.resolveComments) {
      stack.addArrangedSubview(
        TextLabel(notice.text, size: 13, color: notice.failed ? Palette.statusRed : Palette.textSecondary, lines: 0))
    }
    if let error = controller.error {
      stack.addArrangedSubview(TextLabel(error, size: 13, color: Palette.statusRed, lines: 0))
    }
  }

  private func addRows(_ groups: [PullRequestCommentGroup], limit: Int, pr: PullRequestInfo, more: @escaping () -> Void) {
    guard !groups.isEmpty else { return }
    let list = ListGroupView(
      rows: groups.prefix(limit).map { row($0, pr: pr) },
      separatorInset: Spacing.lg + PullRequestCommentRow.avatarSize + Spacing.md)
    stack.addArrangedSubview(list)
    let hidden = groups.count - limit
    guard hidden > 0 else { return }
    stack.addArrangedSubview(
      linkButton(
        String(
          format: String(localized: "pullRequest.commentsSection.showMore", defaultValue: "Show %1$lld more"), min(hidden, Self.page))
      ) { [weak self] in
        more()
        self?.rebuild()
      })
  }

  private func linkButton(_ title: String, action: @escaping () -> Void) -> UIButton {
    var configuration = UIButton.Configuration.plain()
    configuration.attributedTitle = AttributedString(
      title, attributes: AttributeContainer([.font: Typography.font(Typography.bodySize, .semibold)]))
    configuration.baseForegroundColor = Palette.textPrimary
    return UIButton(
      configuration: configuration,
      primaryAction: UIAction { _ in
        Haptics.select()
        action()
      })
  }

  private func row(_ group: PullRequestCommentGroup, pr: PullRequestInfo) -> UIView {
    let root = group.root
    let open = { [weak self] (replying: Bool) in
      guard let self else { return }
      navigationController?.pushViewController(
        PullRequestThreadViewController(controller: controller, groupId: group.id, replying: replying, openInDiff: openInDiff),
        animated: true)
    }
    var links: [PullRequestCommentRow.Link] = []
    if group.isThread, pr.isOpen, !pr.isGitLab {
      links.append(.init(title: String(localized: "pullRequest.commentCard.reply", defaultValue: "Reply")) { open(true) })
    }
    if case .thread(let threadId, _, _) = group, pr.isOpen {
      let resolved = group.isResolved
      links.append(
        .init(
          title: resolved
            ? String(localized: "pullRequest.commentCard.unresolve", defaultValue: "Unresolve")
            : String(localized: "pullRequest.commentCard.resolve", defaultValue: "Resolve"),
          busy: controller.isBusy(.resolve(threadId))
        ) { [weak self] in self?.controller.resolveThread(threadId, resolve: !resolved) })
    }
    if group.isUnresolvedThread, root.isBotAuthored, pr.isOpen,
      controller.session.status?.supports(HostCapability.agentLaunch) == true
    {
      links.append(
        .init(
          title: controller.agentLabel(.resolveComments).map {
            String(format: String(localized: "pullRequest.screens.askToFix", defaultValue: "Ask %1$@ to fix"), $0)
          } ?? String(localized: "pullRequest.screens.askAiToFix", defaultValue: "Ask AI to fix"),
          busy: controller.isBusy(.agent)
        ) { [weak self] in
          guard let self else { return }
          controller.launchAgent(.resolveComments, prompt: controller.resolveCommentsPrompt(group))
        })
    }
    let row = PullRequestCommentRow(
      group: group, links: links, menu: menu(for: root, pr: pr), openFile: fileAction(root), onPress: { open(false) })
    return row
  }

  private func fileAction(_ comment: PullRequestComment) -> (() -> Void)? {
    guard let openInDiff, let path = comment.path, comment.isOutdated != true else { return nil }
    return { openInDiff(path, comment.line) }
  }

  /// The web for any comment; edit and delete for a conversation comment on GitHub, which refuses other people's.
  private func menu(for comment: PullRequestComment, pr: PullRequestInfo) -> UIMenu? {
    var items: [UIMenuElement] = []
    if let url = URL(string: comment.url), !comment.url.isEmpty {
      items.append(
        UIAction(
          title: pr.isGitLab
            ? String(localized: "pullRequest.menu.openOnGitLab", defaultValue: "Open on GitLab")
            : String(localized: "pullRequest.screens.openOnGitHub", defaultValue: "Open on GitHub"),
          image: Lucide.externalLink.image(size: 18)
        ) { _ in UIApplication.shared.open(url) })
    }
    if comment.isEditable, !pr.isGitLab, pr.prRepo != nil {
      items.append(
        UIAction(title: String(localized: "common.edit", defaultValue: "Edit"), image: Lucide.pencil.image(size: 18)) {
          [weak self] _ in self?.edit(comment)
        })
      items.append(
        UIAction(
          title: String(localized: "common.delete", defaultValue: "Delete"), image: Lucide.trash2.image(size: 18),
          attributes: .destructive
        ) { [weak self] _ in self?.confirmDelete(comment) })
    }
    return items.isEmpty ? nil : UIMenu(children: items)
  }

  private func edit(_ comment: PullRequestComment) {
    let sheet = PullRequestTextSheet(
      title: String(localized: "pullRequest.commentsSection.comment", defaultValue: "Comment"), initial: comment.body,
      placeholder: String(localized: "pullRequest.commentCard.editPlaceholder", defaultValue: "Edit comment…"),
      submitTitle: String(localized: "common.save", defaultValue: "Save")
    ) { [weak self] body in
      guard let self else { return nil }
      return await controller.editComment(comment.id, body: body) ? nil : controller.error
    }
    PullRequestDraftStore.attach(to: sheet, pr: controller.pr, field: "comment-\(comment.id)")
    present(sheet.presented(), animated: true)
  }

  private func confirmDelete(_ comment: PullRequestComment) {
    let alert = UIAlertController(
      title: nil,
      message: String(
        localized: "pullRequest.commentCard.deleteConfirmMessage", defaultValue: "This permanently deletes the comment on GitHub."),
      preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    alert.addAction(
      UIAlertAction(title: String(localized: "common.delete", defaultValue: "Delete"), style: .destructive) { [weak self] _ in
        Task { await self?.controller.deleteComment(comment.id) }
      })
    present(alert, animated: true)
  }

  /// The box at the foot; it opens the comment sheet.
  private func buildComposeBar(_ pr: PullRequestInfo) {
    let field = PressableControl()
    field.backgroundColor = Palette.composerSurface
    field.layer.cornerRadius = Radius.floating
    field.layer.borderWidth = 1
    field.layer.borderColor = Palette.composerBorder.cgColor
    let placeholder = String(
      format: pr.isGitLab
        ? String(localized: "pullRequest.screens.commentOnMr", defaultValue: "Comment on !%1$@…")
        : String(localized: "pullRequest.screens.commentOnPr", defaultValue: "Comment on #%1$@…"), "\(pr.number)")
    let label = TextLabel(placeholder, size: 16, color: Palette.textMuted)
    label.isUserInteractionEnabled = false
    field.addSubview(label)
    label.pin(to: field, insets: UIEdgeInsets(top: Spacing.md, left: Spacing.lg, bottom: Spacing.md, right: Spacing.lg))
    field.accessibilityLabel = placeholder
    field.accessibilityTraits = .button
    field.isAccessibilityElement = true
    field.onPress = { [weak self] in
      guard let self else { return }
      let sheet = PullRequestTextSheet(
        title: String(localized: "pullRequest.commentsSection.comment", defaultValue: "Comment"), placeholder: placeholder,
        submitTitle: String(localized: "pullRequest.commentsSection.comment", defaultValue: "Comment")
      ) { [weak self] body in
        guard let self else { return nil }
        return await controller.addComment(body) ? nil : controller.error
      }
      PullRequestDraftStore.attach(to: sheet, pr: controller.pr, field: "comment")
      present(sheet.presented(), animated: true)
    }
    composeBar.addSubview(field)
    field.pin(to: composeBar, insets: UIEdgeInsets(top: Spacing.sm, left: Spacing.lg, bottom: Spacing.sm, right: Spacing.lg))
  }
}
