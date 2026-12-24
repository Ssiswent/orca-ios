import OrcaCore
import UIKit

/// One task from any source (item-detail/mobile-tasks-item-detail-page.tsx): its facts, description and discussion,
/// a place to comment, and Start workspace, or Open workspace once one is on it, at the foot. The menu closes,
/// merges or moves it.
final class TaskDetailViewController: UIViewController {
  var onOpenWorkspace: ((HostSession, String) -> Void)?
  /// The task changed here: the list drops one that was closed, and shows the rest as they are now.
  var onChanged: ((TaskItem, _ left: Bool) -> Void)?

  private let session: HostSession
  private var item: TaskItem
  /// A project was added to take this item.
  var onAddedRepository: (() -> Void)?
  private var details: TaskDetails?
  private var loading = false
  private var loadError: String?
  private var actionError: String?
  private var busy = false
  /// A comment whose reply never came: kept to send again until a read shows it arrived.
  private var unconfirmed: (text: String, sent: Date, known: Set<String>)?
  private var expandedThreads: Set<String> = []

  private let scroll = UIScrollView()
  private let stack = UIStackView()
  private let bar = UIView()
  private let startButton = UIButton(configuration: .prominentGlass())
  private var menuItem: UIBarButtonItem!

  init(session: HostSession, item: TaskItem) {
    self.session = session
    self.item = item
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    navigationItem.largeTitleDisplayMode = .never
    switch item {
    case .github(let work), .gitlab(let work):
      title = "\(item.provider == .gitlab && work.kind == .pr ? "!" : "#")\(work.number)"
      navigationItem.subtitle = work.repoName
    case .linear(let issue):
      title = issue.identifier
      navigationItem.subtitle = issue.teamName ?? "Linear"
    case .jira(let issue):
      title = issue.identifier
      navigationItem.subtitle = issue.projectName ?? "Jira"
    case .todo: break
    }
    menuItem = UIBarButtonItem(image: Lucide.ellipsis.image(size: 20), menu: nil)
    menuItem.accessibilityLabel = String(localized: "tasks.itemActions.moreActions", defaultValue: "More actions")
    navigationItem.rightBarButtonItem = menuItem

    scroll.alwaysBounceVertical = true
    scroll.refreshControl = UIRefreshControl(
      frame: .zero, primaryAction: UIAction { [weak self] _ in self?.load(refresh: true) })
    stack.axis = .vertical
    stack.spacing = Spacing.sm
    for part in [scroll, bar] as [UIView] {
      part.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(part)
    }
    scroll.addSubview(stack)
    stack.translatesAutoresizingMaskIntoConstraints = false
    startButton.configuration?.buttonSize = .large
    startButton.configuration?.image = Lucide.gitBranch.image(size: 18, strokeWidth: 2.1)
    startButton.configuration?.imagePadding = Spacing.sm
    startButton.tintColor = Palette.createActionFill
    startButton.addAction(UIAction { [weak self] _ in self?.startOrOpen() }, for: .touchUpInside)
    bar.addSubview(startButton)
    startButton.pin(to: bar, insets: UIEdgeInsets(top: Spacing.sm, left: Spacing.lg, bottom: Spacing.sm, right: Spacing.lg))
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: view.topAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      bar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      bar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      bar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: Spacing.md),
      stack.leadingAnchor.constraint(equalTo: scroll.safeAreaLayoutGuide.leadingAnchor, constant: Spacing.lg),
      stack.trailingAnchor.constraint(equalTo: scroll.safeAreaLayoutGuide.trailingAnchor, constant: -Spacing.lg),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Spacing.xl),
    ])
    let edge = UIScrollEdgeElementContainerInteraction()
    edge.scrollView = scroll
    edge.edge = .bottom
    bar.addInteraction(edge)
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (page: TaskDetailViewController, _: UITraitCollection) in
      page.rebuild()
    }
    load()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    if scroll.contentInset.bottom != bar.bounds.height {
      scroll.contentInset.bottom = bar.bounds.height
      scroll.verticalScrollIndicatorInsets.bottom = bar.bounds.height
    }
  }

  override func updateProperties() {
    super.updateProperties()
    let workspace = workspace
    startButton.configuration?.title =
      workspace == nil
      ? String(localized: "tasks.itemActions.startWorkspace", defaultValue: "Start workspace")
      : String(localized: "tasks.itemActions.openWorkspace", defaultValue: "Open workspace")
    // Until the workspaces are read, one may already be on it.
    startButton.isEnabled = workspace != nil || session.hasLiveWorktrees
  }

  private var workspace: Worktree? { item.workspace(in: session.worktrees) }
  private var capabilities: Set<String> { session.status?.capabilities ?? [] }

  // MARK: Loading

  private func load(refresh: Bool = false) {
    Task { await read(refresh: refresh) }
  }

  private func read(refresh: Bool) async {
    loading = true
    rebuild()
    let api = session.api
    let item = item
    let capabilities = capabilities
    do {
      let read = try await api.taskDetails(item, capabilities: capabilities, refresh: refresh)
      details = read
      loadError = nil
      if let issue = read.issue {
        self.item = item.provider == .linear ? .linear(issue) : .jira(issue)
        onChanged?(self.item, false)
      }
      if let sent = unconfirmed, read.comments.contains(where: { $0.confirms(sent.text, sent: sent.sent, known: sent.known) }) {
        unconfirmed = nil
        commentDraft = nil
      }
    } catch {
      loadError = TaskActions.message(
        error, fallback: String(localized: "tasks.itemDetail.loadFailed", defaultValue: "Failed to load details"))
    }
    loading = false
    scroll.refreshControl?.endRefreshing()
    rebuild()
  }

  // MARK: Content

  private func rebuild() {
    menuItem.menu = menu()
    stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    if let actionError {
      add(TextLabel(actionError, size: Typography.metaSize, color: Palette.statusRed, lines: 0), after: Spacing.md)
    }
    add(TextLabel(item.title, size: Typography.titleSize, weight: .semibold, lines: 0), after: Spacing.xs)
    let glyph = TaskGlyph(item)
    var meta: [(String, UIColor)] = [(glyph.label, glyph.color)]
    if let author = item.workItem?.author, !author.isEmpty { meta.append((" · \(author)", Palette.textSecondary)) }
    let updated = item.workItem?.updatedDate ?? item.issue?.updatedDate
    if let updated, let age = RelativeTime.short(updated.timeIntervalSince1970 * 1000) {
      meta.append((" · \(age)", Palette.textSecondary))
    }
    let status = TextLabel(size: 13, weight: .medium)
    status.runs = meta
    let line = UIStackView(arrangedSubviews: [LucideView(glyph.icon, size: 15, strokeWidth: 2.2, color: glyph.color), status, UIView()])
    line.spacing = 6
    line.alignment = .center
    add(line, after: Spacing.lg)

    let facts = facts()
    if !facts.isEmpty { add(ListGroupView(rows: facts), after: Spacing.lg) }
    guard let details else {
      if loading {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        add(spinner)
      } else if let loadError {
        addLoadError(loadError)
      }
      return
    }
    add(SectionLabelView(String(localized: "tasks.itemDetailContent.description", defaultValue: "Description")))
    if details.bodyUnavailable {
      add(
        muted(
          String(
            localized: "pullRequest.commentsSection.descriptionLoadFailed",
            defaultValue: "Could not load description. Tap refresh to try again.")), after: Spacing.lg)
    } else {
      let body = PullRequestMarkdown.render(details.body)
      if body.length == 0 {
        add(muted(String(localized: "tasks.itemReviewSections.noDescription", defaultValue: "No description.")), after: Spacing.lg)
      } else {
        add(TaskBodyView(body, copying: details.body), after: Spacing.lg)
      }
    }
    // A refresh that failed says so over what was read before.
    if let loadError { addLoadError(loadError) }

    let discussion = String(localized: "tasks.itemDetailContent.discussion", defaultValue: "Discussion")
    add(SectionLabelView(details.comments.isEmpty ? discussion : "\(discussion) \(details.comments.count)"))
    let sharesFailedRead = details.bodyUnavailable && item.workItem?.kind == .issue
    if details.comments.isEmpty, !sharesFailedRead {
      add(muted(String(localized: "tasks.itemComments.noComments", defaultValue: "No comments yet")), after: Spacing.md)
    }
    for thread in TaskComment.threads(details.comments) { addThread(thread) }
    if item.provider != .jira {
      if unconfirmed != nil {
        add(
          TextLabel(
            String(
              localized: "tasks.commentSend.unconfirmed", defaultValue: "Not confirmed. Check the thread before sending again."),
            size: 13, color: Palette.statusAmber, lines: 0))
      }
      add(composer())
    }
  }

  private func add(_ view: UIView, after spacing: CGFloat? = nil) {
    stack.addArrangedSubview(view)
    if let spacing { stack.setCustomSpacing(spacing, after: view) }
  }

  private func muted(_ text: String) -> TextLabel { TextLabel(text, size: 15, color: Palette.textSecondary, lines: 0) }

  private func addLoadError(_ message: String) {
    add(muted(message))
    var configuration = UIButton.Configuration.gray()
    configuration.title = String(localized: "common.retry", defaultValue: "Retry")
    configuration.buttonSize = .small
    let retry = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.load(refresh: true) })
    let row = UIStackView(arrangedSubviews: [retry, UIView()])
    add(row, after: Spacing.lg)
  }

  private func facts() -> [UIView] {
    var rows: [UIView] = []
    func fact(_ title: String, _ value: String?) {
      if let value, !value.isEmpty { rows.append(ListRowView(title: title, value: value)) }
    }
    let assignees = details?.assignees ?? item.issue?.assignee.map { [$0] } ?? []
    fact(String(localized: "tasks.itemDetailContent.assignees", defaultValue: "Assignees"), assignees.joined(separator: ", "))
    let labels = details?.labels ?? item.workItem?.labels ?? item.issue?.labels ?? []
    fact(String(localized: "tasks.itemDetailContent.labels", defaultValue: "Labels"), labels.joined(separator: ", "))
    if case .jira(let issue) = item {
      fact(String(localized: "tasks.itemDetailContent.priority", defaultValue: "Priority"), issue.priorityName)
    }
    fact(String(localized: "tasks.itemDetailContent.project", defaultValue: "Project"), item.issue?.projectName)
    if let checks = details?.checks, !checks.isEmpty {
      let verdict = TaskChecksViewController.verdict(checks)
      let value = TextLabel(verdict.text, size: 15, color: verdict.color)
      value.setContentCompressionResistancePriority(.required, for: .horizontal)
      let trailing = UIStackView(arrangedSubviews: [value, LucideView(.chevronRight, size: 16, strokeWidth: 2.2, color: Palette.textMuted)])
      trailing.spacing = Spacing.sm
      trailing.alignment = .center
      let row = ListRowView(
        title: String(localized: "tasks.itemDetailContent.checks", defaultValue: "Checks"), accessory: trailing
      ) { [weak self] in
        guard let self else { return }
        Haptics.select()
        navigationController?.pushViewController(TaskChecksViewController(checks: checks, subtitle: title ?? ""), animated: true)
      }
      row.accessibilityValue = verdict.text
      rows.append(row)
    }
    if let children = item.issue?.children, !children.isEmpty {
      rows.append(
        ListRowView(
          title: String(localized: "tasks.itemDetailContent.subIssues", defaultValue: "Sub-issues"), value: "\(children.count)",
          navigates: true
        ) { [weak self] in self?.showSubIssues() })
    }
    return rows
  }

  private func showSubIssues() {
    guard let issue = item.issue else { return }
    Haptics.select()
    let session = session
    let onOpenWorkspace = onOpenWorkspace
    let list = TaskSubIssuesViewController(issue: issue) { [weak self] child in
      let detail = TaskDetailViewController(session: session, item: .linear(child))
      detail.onOpenWorkspace = onOpenWorkspace
      self?.navigationController?.pushViewController(detail, animated: true)
    }
    navigationController?.pushViewController(list, animated: true)
  }

  // MARK: Discussion

  private func addThread(_ thread: [TaskComment]) {
    guard let root = thread.first else { return }
    let unknown = String(localized: "common.unknown", defaultValue: "Unknown")
    if root.isResolved, !expandedThreads.contains(root.id) {
      let author = root.author.isEmpty ? unknown : root.author
      let title = String(
        format: root.threadId != nil
          ? String(localized: "tasks.detailCommentRenderers.resolvedThreadBy", defaultValue: "Resolved thread by %1$@")
          : String(localized: "tasks.detailCommentRenderers.resolvedCommentBy", defaultValue: "Resolved comment by %1$@"), author)
      let value =
        thread.count > 1
        ? String.localizedStringWithFormat(
          String(localized: "tasks.detailCommentRenderers.comments", defaultValue: "%lld comments"), thread.count)
        : String(localized: "tasks.detailCommentRenderers.show", defaultValue: "Show")
      add(
        ListGroupView(rows: [
          ListRowView(title: title, value: value) { [weak self] in
            Haptics.select()
            self?.expandedThreads.insert(root.id)
            self?.rebuild()
          }
        ]), after: Spacing.md)
      return
    }
    for (index, comment) in thread.enumerated() {
      let author = comment.author.isEmpty ? unknown : comment.author
      var runs: [(String, UIColor)] = [(author, Palette.textPrimary)]
      if let created = comment.createdDate, let age = RelativeTime.short(created.timeIntervalSince1970 * 1000) {
        runs.append((" · \(age)", Palette.textSecondary))
      }
      let byline = TextLabel(size: 13, weight: .semibold)
      byline.runs = runs
      let column = UIStackView()
      column.axis = .vertical
      column.spacing = Spacing.xs
      if let place = comment.place {
        let kind =
          comment.isResolved
          ? String(localized: "tasks.itemComments.resolvedReview", defaultValue: "Resolved review")
          : String(localized: "tasks.itemComments.review", defaultValue: "Review")
        let source = TextLabel("\(kind) · \(place)", size: Typography.metaSize, color: Palette.textMuted)
        source.lineBreakMode = .byTruncatingMiddle
        column.addArrangedSubview(source)
      }
      column.addArrangedSubview(byline)
      column.addArrangedSubview(TaskBodyView(PullRequestMarkdown.render(comment.body), copying: comment.body))
      if !comment.reactions.isEmpty {
        column.addArrangedSubview(
          TextLabel(
            comment.reactions.map { "\($0.emoji) \($0.count)" }.joined(separator: "   "), size: 13, color: Palette.textSecondary))
      }
      let row = UIStackView(arrangedSubviews: [PullRequestAvatar(login: author, size: index == 0 ? 28 : 24), column])
      row.alignment = .top
      row.spacing = Spacing.md
      if index > 0 {
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 28 + Spacing.md, bottom: 0, trailing: 0)
      }
      add(row, after: Spacing.lg)
    }
  }

  private func composer() -> UIView {
    let field = PressableControl()
    field.backgroundColor = Palette.composerSurface
    field.layer.cornerRadius = Radius.floating
    field.layer.borderWidth = 1
    field.layer.borderColor = Palette.composerBorder.cgColor
    let draft = commentDraft
    let placeholder = String(localized: "tasks.detailCommentRenderers.commentPlaceholder", defaultValue: "Add a comment")
    let label = TextLabel(draft ?? placeholder, size: 16, color: draft == nil ? Palette.textMuted : Palette.textPrimary)
    label.isUserInteractionEnabled = false
    field.addSubview(label)
    label.pin(to: field, insets: UIEdgeInsets(top: Spacing.md, left: Spacing.lg, bottom: Spacing.md, right: Spacing.lg))
    field.isAccessibilityElement = true
    field.accessibilityLabel = placeholder
    field.accessibilityValue = draft
    field.accessibilityTraits = .button
    field.isEnabled = !busy
    field.onPress = { [weak self] in self?.writeComment() }
    return field
  }

  private var draftKey: String { "orca.taskComment.\(session.host.id.uuidString).\(item.id)" }

  private var commentDraft: String? {
    get { UserDefaults.standard.string(forKey: draftKey) }
    set {
      if let newValue, !newValue.isEmpty {
        UserDefaults.standard.set(newValue, forKey: draftKey)
      } else {
        UserDefaults.standard.removeObject(forKey: draftKey)
      }
    }
  }

  private func writeComment() {
    guard !busy else { return }
    Haptics.select()
    let placeholder = String(localized: "tasks.detailCommentRenderers.commentPlaceholder", defaultValue: "Add a comment")
    let sheet = PullRequestTextSheet(
      title: String(localized: "pullRequest.commentsSection.comment", defaultValue: "Comment"), placeholder: placeholder,
      submitTitle: String(localized: "tasks.detailCommentRenderers.sendComment", defaultValue: "Send comment")
    ) { [weak self] body in
      guard let self else { return nil }
      return await send(body)
    }
    sheet.navigationItem.subtitle = title
    sheet.draft = commentDraft
    sheet.keepDraft = { [weak self] in self?.commentDraft = $0 }
    let navigation = sheet.presented()
    navigation.presentationController?.delegate = self
    present(navigation, animated: true)
  }

  /// Nil once it was posted, else what to say. A send whose reply was lost is checked against the thread.
  private func send(_ body: String) async -> String? {
    let known = Set((details?.comments ?? []).map(\.id))
    let sent = Date()
    do {
      var comment = try await session.api.addTaskComment(item, body: body)
      if comment.author.isEmpty { comment.author = String(localized: "bots.groups.you", defaultValue: "You") }
      details?.comments.append(comment)
      unconfirmed = nil
      rebuild()
      return nil
    } catch let error as ConnectionError where error.leavesOutcomeUnknown {
      unconfirmed = (body, sent, known)
      await read(refresh: true)
      if unconfirmed == nil { return nil }
      return String(
        localized: "tasks.commentSend.unconfirmed", defaultValue: "Not confirmed. Check the thread before sending again.")
    } catch {
      return TaskActions.message(
        error,
        fallback: item.provider == .linear
          ? String(localized: "tasks.itemActions.addLinearCommentFailed", defaultValue: "Failed to add Linear comment")
          : String(localized: "tasks.itemActions.addCommentFailed", defaultValue: "Failed to add comment"))
    }
  }

  // MARK: Menu

  private func menu() -> UIMenu {
    var link: [UIMenuElement] = []
    if let url = URL(string: item.url), !item.url.isEmpty {
      link.append(
        UIAction(title: String(localized: "tasks.itemActions.copyLink", defaultValue: "Copy link"), image: Lucide.copy.image(size: 18)) {
          [item] _ in
          UIPasteboard.general.string = item.url
          Toast.shared.show(String(localized: "common.copied", defaultValue: "Copied"))
        })
      link.append(
        UIAction(title: TaskActions.openTitle(item.provider), image: Lucide.externalLink.image(size: 18)) { _ in
          UIApplication.shared.open(url)
        })
    }
    link.append(
      UIAction(
        title: String(localized: "common.refresh", defaultValue: "Refresh"), image: Lucide.refreshCw.image(size: 18),
        attributes: loading ? .disabled : []
      ) { [weak self] _ in self?.load(refresh: true) })
    let actions = stateActions()
    let groups = [UIMenu(options: .displayInline, children: link)]
    return UIMenu(children: actions.isEmpty ? groups : groups + [UIMenu(options: .displayInline, children: actions)])
  }

  private func stateActions() -> [UIMenuElement] {
    switch item {
    case .github(let work), .gitlab(let work):
      if work.state == "merged" || work.state == "locked" { return [] }
      let open = work.state != "closed"
      var actions: [UIMenuElement] = [
        UIAction(
          title: TaskActions.stateTitle(item, closing: open), image: (open ? Lucide.x : .refreshCw).image(size: 18),
          attributes: busy ? .disabled : open ? .destructive : []
        ) { [weak self] _ in self?.confirmState(open: !open) }
      ]
      if work.kind == .pr, work.state == "open" {
        let conflicting = (details?.mergeable ?? work.review?.mergeable) == "CONFLICTING"
        // A project item of a repository Orca doesn't have can't be merged from here.
        let elsewhere = !work.isInOrca
        let action = UIAction(
          title: item.provider == .gitlab
            ? String(localized: "tasks.itemActions.mergeMergeRequest", defaultValue: "Merge merge request")
            : String(localized: "tasks.itemActions.mergePullRequest", defaultValue: "Merge pull request"),
          image: Lucide.gitMerge.image(size: 18), attributes: busy || conflicting || elsewhere ? .disabled : []
        ) { [weak self] _ in self?.pickMergeMethod() }
        if elsewhere {
          action.subtitle = String(
            localized: "tasks.projectDetailDrawer.mergeRepositoryRequirement", defaultValue: "Merge requires this repository in Orca.")
        } else if conflicting {
          action.subtitle = String(localized: "tasks.itemActions.mergeConflicts", defaultValue: "GitHub reports merge conflicts.")
        }
        actions.append(action)
      }
      return actions
    case .linear(let issue):
      guard issue.teamId != nil else { return [] }
      return [
        UIAction(
          title: String(localized: "tasks.itemActions.changeStatus", defaultValue: "Change status"),
          image: Lucide.circleDot.image(size: 18), attributes: busy ? .disabled : []
        ) { [weak self] _ in self?.pickLinearState() }
      ]
    case .jira, .todo: return []
    }
  }

  private func confirmState(open: Bool) {
    guard let copy = TaskActions.stateConfirm(item, closing: !open) else { return }
    let sheet = UIAlertController(title: copy.title, message: copy.message, preferredStyle: .actionSheet)
    sheet.addAction(
      UIAlertAction(title: copy.confirm, style: open ? .default : .destructive) { [weak self] _ in self?.setOpen(open) })
    sheet.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    sheet.popoverPresentationController?.sourceItem = menuItem
    present(sheet, animated: true)
  }

  private func setOpen(_ open: Bool) {
    let capabilities = capabilities
    run(fallback: TaskActions.updateFailed(item)) { api, item in
      try await api.setTaskOpen(item, open, capabilities: capabilities)
    } done: { [weak self] in self?.leave(item: open ? "open" : "closed", left: true) }
  }

  private func pickMergeMethod() {
    let gitLab = item.provider == .gitlab
    let sheet = UIAlertController(
      title: String(localized: "tasks.legacySurface.mergeMethodTitle", defaultValue: "Merge method"),
      message: gitLab
        ? String(
          localized: "tasks.legacySurface.mergeRequestMergeMessage", defaultValue: "Choose how this merge request should be merged.")
        : String(
          localized: "tasks.legacySurface.pullRequestMergeMessage", defaultValue: "Choose how this pull request should be merged."),
      preferredStyle: .actionSheet)
    for method in gitLab ? ["merge", "squash", "rebase"] : ["squash", "merge", "rebase"] {
      sheet.addAction(
        UIAlertAction(title: SourceControlViewController.mergeLabel(method), style: .default) { [weak self] _ in
          self?.confirmMerge(method)
        })
    }
    sheet.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    sheet.popoverPresentationController?.sourceItem = menuItem
    present(sheet, animated: true)
  }

  private func confirmMerge(_ method: String) {
    guard let work = item.workItem else { return }
    let gitLab = item.provider == .gitlab
    let sheet = UIAlertController(
      title: gitLab
        ? String(localized: "tasks.legacySurface.mergeRequestTitle", defaultValue: "Merge Request")
        : String(localized: "tasks.legacySurface.mergePullRequestTitle", defaultValue: "Merge Pull Request"),
      message: TaskActions.mergeConfirm(method, gitLab: gitLab, number: work.number), preferredStyle: .actionSheet)
    let headSha = details?.headSha ?? work.review?.headSha
    sheet.addAction(
      UIAlertAction(title: SourceControlViewController.mergeLabel(method), style: .default) { [weak self] _ in
        self?.merge(method, headSha: headSha)
      })
    sheet.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    sheet.popoverPresentationController?.sourceItem = menuItem
    present(sheet, animated: true)
  }

  private func merge(_ method: String, headSha: String?) {
    var queued = false
    run(fallback: String(localized: "tasks.itemActions.mergeFailed", defaultValue: "Failed to merge")) { api, item in
      let joined = try await api.mergeTask(item, method: method, headSha: headSha)
      await MainActor.run { queued = joined }
    } done: { [weak self] in
      // A merge queue leaves it open until its turn.
      self?.leave(item: queued ? "open" : "merged", left: !queued)
    }
  }

  private func pickLinearState() {
    guard let issue = item.issue else { return }
    TaskActions.pickLinearState(issue, api: session.api, from: self) { [weak self] in self?.setLinearState($0) }
  }

  private func setLinearState(_ state: LinearState) {
    guard var issue = item.issue, state.name != issue.state || state.type != issue.stateType else { return }
    let (id, workspaceId) = (issue.id, issue.workspaceId)
    run(fallback: TaskActions.updateFailed(item)) { api, _ in
      try await api.setLinearState(issueId: id, stateId: state.id, workspaceId: workspaceId)
    } done: { [weak self] in
      guard let self else { return }
      (issue.state, issue.stateType, issue.stateColor) = (state.name, state.type, state.color)
      item = .linear(issue)
      onChanged?(item, false)
      rebuild()
    }
  }

  /// One change at a time; a refusal stays on the page.
  private func run(
    fallback: String, _ work: @escaping (HostAPI, TaskItem) async throws -> Void, done: @escaping () -> Void
  ) {
    guard !busy else { return }
    busy = true
    actionError = nil
    rebuild()
    let api = session.api
    let item = item
    Task {
      do {
        try await work(api, item)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        busy = false
        done()
      } catch {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        busy = false
        actionError = TaskActions.message(error, fallback: fallback)
        rebuild()
        scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: true)
      }
    }
  }

  private func leave(item state: String, left: Bool) {
    if case .github(var work) = item {
      work.state = state
      item = .github(work)
    } else if case .gitlab(var work) = item {
      work.state = state
      item = .gitlab(work)
    }
    onChanged?(item, left)
    navigationController?.popViewController(animated: true)
  }

  // MARK: Workspace

  /// A project item's repository has to be a project on the computer before a workspace can start from it: cloned
  /// there or picked from its folders, or added at the desktop when the host takes no project from a phone.
  private func explainMissing(_ work: GitHubWorkItem) {
    let offersAdd = AddProjectViewController.isOffered(by: session)
    let sheet = UIAlertController(
      title: offersAdd
        ? String(localized: "tasks.projectDetailDrawer.notInOrca", defaultValue: "Not in Orca")
        : String(localized: "tasks.projectDetailDrawer.repositoryNotInOrca", defaultValue: "Repository not in Orca"),
      message: offersAdd
        ? work.repoName
        : String(
          format: String(
            localized: "tasks.projectDetailDrawer.addRepositoryFromDesktop",
            defaultValue: "%1$@ is not added to Orca. Add this repository from the desktop app, then refresh mobile Tasks."),
          work.repoName),
      preferredStyle: .actionSheet)
    if offersAdd {
      if let url = work.cloneURL {
        sheet.addAction(
          UIAlertAction(
            title: String(
              format: String(localized: "tasks.projectDetailDrawer.cloneTo", defaultValue: "Clone to %1$@"), session.name),
            style: .default
          ) { [weak self] _ in self?.addRepository(.clone, cloneURL: url, for: work) })
      }
      sheet.addAction(
        UIAlertAction(
          title: String(localized: "tasks.projectDetailDrawer.chooseItsFolder", defaultValue: "Choose its folder…"),
          style: .default
        ) { [weak self] _ in self?.addRepository(.folder, for: work) })
    }
    if let url = URL(string: work.url), !work.url.isEmpty {
      sheet.addAction(UIAlertAction(title: TaskActions.openTitle(.github), style: .default) { _ in UIApplication.shared.open(url) })
    }
    sheet.addAction(
      UIAlertAction(
        title: String(localized: "tasks.projectDetailDrawer.copyRepository", defaultValue: "Copy repository"), style: .default
      ) { _ in
        UIPasteboard.general.string = work.repoName
        Toast.shared.show(String(localized: "common.copied", defaultValue: "Copied"))
      })
    sheet.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    sheet.popoverPresentationController?.sourceItem = startButton
    present(sheet, animated: true)
  }

  private func addRepository(_ choice: AddProjectViewController.Choice, cloneURL: String = "", for work: GitHubWorkItem) {
    let page = choice.page(session: session, cloneURL: cloneURL) { [weak self] repo in
      self?.dismiss(animated: true) { self?.added(repo, for: work) }
    }
    page.navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    let navigation = UINavigationController(rootViewController: page)
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    present(navigation, animated: true)
  }

  /// Goes on to the workspace only if the added project is the item's repository; otherwise it asks again.
  private func added(_ repo: Repo, for work: GitHubWorkItem) {
    onAddedRepository?()
    let api = session.api
    Task {
      let slug = try? await api.githubRepoSlug(repoId: repo.id)
      guard let slug, slug.slug.caseInsensitiveCompare(work.repoName) == .orderedSame else {
        explainMissing(work)
        return
      }
      item = .github(work.placed(inRepo: repo.id, named: repo.displayName))
      load()
      startOrOpen()
    }
  }

  private func startOrOpen() {
    Haptics.select()
    if let workspace {
      onOpenWorkspace?(session, workspace.id)
      return
    }
    if let work = item.workItem, !work.isInOrca {
      explainMissing(work)
      return
    }
    TaskActions.startWorkspace(item, session: session, from: self) { [weak self] id in
      guard let self else { return }
      onOpenWorkspace?(session, id)
    }
  }
}

extension TaskDetailViewController: UIAdaptivePresentationControllerDelegate {
  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { rebuild() }
}

/// Rendered Markdown that can be selected, with its links live and Copy for the source.
final class TaskBodyView: UITextView {
  private var source = ""

  convenience init(_ text: NSAttributedString, copying source: String) {
    self.init(frame: .zero, textContainer: nil)
    self.source = source
    isEditable = false
    isScrollEnabled = false
    backgroundColor = .clear
    textContainerInset = .zero
    textContainer.lineFragmentPadding = 0
    attributedText = text
    setContentHuggingPriority(.required, for: .vertical)
  }

  override func editMenu(for textRange: UITextRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
    let all = UIAction(title: String(localized: "common.copy", defaultValue: "Copy") + " Markdown") { [source] _ in
      UIPasteboard.general.string = source
    }
    return UIMenu(children: suggestedActions + [all])
  }
}
