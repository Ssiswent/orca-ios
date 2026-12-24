import OrcaCore
import UIKit

/// One file to review and what it is compared with.
enum GitDiffItem: Hashable {
  /// A working-tree or staged change.
  case change(GitStatusEntry)
  /// Changed on this branch since it left its base.
  case branch(GitChangedFile)
  /// Changed by one commit.
  case commit(GitChangedFile)

  var path: String {
    switch self {
    case .change(let entry): entry.path
    case .branch(let file), .commit(let file): file.path
    }
  }

  var entry: GitStatusEntry? {
    if case .change(let entry) = self { return entry }
    return nil
  }

  var status: String {
    switch self {
    case .change(let entry): entry.status
    case .branch(let file), .commit(let file): file.status
    }
  }

  var counts: (added: Int, removed: Int) {
    switch self {
    case .change(let entry): (entry.added ?? 0, entry.removed ?? 0)
    case .branch(let file), .commit(let file): (file.added ?? 0, file.removed ?? 0)
    }
  }

  var areaLabel: String {
    switch self {
    case .change(let entry):
      switch entry.area {
      case .staged: String(localized: "session.diffReviewScreenModel.staged", defaultValue: "Staged")
      case .unstaged: String(localized: "session.diffReviewScreenModel.unstaged", defaultValue: "Unstaged")
      case .untracked: String(localized: "components.diffReviewFileSummary.untracked", defaultValue: "Untracked")
      }
    case .branch: String(localized: "session.diffReviewScreenModel.branch", defaultValue: "Branch")
    case .commit: String(localized: "sourceControl.commitDetail.title", defaultValue: "Commit")
    }
  }

  /// Lock files, build output and generated code are read last (mobile-diff-review-queue.ts).
  var isGenerated: Bool {
    let parts = path.lowercased().split(separator: "/").map(String.init)
    let name = parts.last ?? ""
    return ["package-lock.json", "pnpm-lock.yaml", "yarn.lock", "bun.lockb"].contains(name) || name.hasSuffix(".lock")
      || name.hasSuffix(".generated.ts") || name.hasSuffix(".generated.tsx") || parts.dropLast().contains("dist")
      || parts.dropLast().contains("coverage") || parts.dropFirst().dropLast().contains("build")
  }

  static func reviewOrder(_ items: [GitDiffItem]) -> [GitDiffItem] {
    items.filter { !$0.isGenerated } + items.filter(\.isGenerated)
  }
}

/// The files of one section, one diff at a time (source-control/review): lines with additions and removals
/// coloured, three lines of context around each change and the rest folded until tapped. Tapping lines selects them
/// for a note; the toolbar steps through the files, staging or marking them viewed on the way.
final class GitDiffViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, CreaseReader {
  /// How a file that isn't a working-tree change is read.
  enum Comparison {
    case workingTree
    case branch(GitBranchCompareSummary)
    case commit(id: String, parentId: String?)
  }

  private enum Row {
    case note(ReviewNote)
    case hint(String)
    case line(LineDiff.Line)
    case fold([LineDiff.Line], scope: String?)
    case thread(PullRequestCommentGroup)
    case image(UIImage)
    case notice(title: String, message: String?, retry: Bool)
  }

  private enum Content {
    case loading, image(UIImage)
    case lines([LineDiff.Line])
    case notice(title: String, message: String?, retry: Bool)
  }

  private static let lineLimit = 20_000

  var shelf = CreaseShelf()
  let tableView = UITableView(frame: .zero, style: .plain)

  let session: HostSession
  let worktreeId: String
  let review: WorkspaceReview
  let pullRequest: PullRequestController
  private let comparison: Comparison
  private(set) var items: [GitDiffItem]
  private(set) var index: Int
  private var item: GitDiffItem { items[index] }
  private var loadTask: Task<Void, Never>?
  private var prefetchTask: Task<Void, Never>?
  private var eventsTask: Task<Void, Never>?
  /// The sections this review steps through; empty for one file opened on its own, which gains no others.
  private let areas: Set<GitStatusEntry.Area>
  /// The tree moved while lines were selected; they are read again once the selection is done with.
  private var isStale = false
  private var wasConnected = true
  private var cache: [GitDiffItem: GitFileDiff] = [:]
  private var content = Content.loading
  /// The diff `content` was drawn from.
  private var shown: GitFileDiff?
  private var colours: DiffColours?
  /// The unstaged text on show, which a note remembers so a later edit marks it stale.
  private var contentId: String?
  private var rows: [Row] = []
  /// Lines whose fold was opened by hand.
  private var unfolded = Set<Int>()
  private var selection: ClosedRange<Int>?
  private var dragStart: Int?
  private var targetLine: Int?
  private var numberWidth = 1
  private var showsWhitespace: Bool?
  private var notesUnread = false
  private var busy = false
  var sending = false
  /// GitHub's viewed state as last set here; the PR isn't reread for it.
  private var viewedOnGitHub: [String: Bool] = [:]
  private var prObservation: PRObservation?
  private let actionsItem = UIBarButtonItem()
  private weak var primaryItem: UIBarButtonItem?

  /// `pullRequest`: the branch's PR where the caller has it, for its threads and viewed marks. `line`: the new-side
  /// line to scroll to once the file is read.
  init(
    session: HostSession, worktreeId: String, items: [GitDiffItem], open item: GitDiffItem, comparison: Comparison = .workingTree,
    pullRequest: PullRequestController? = nil, line: Int? = nil
  ) {
    self.session = session
    self.worktreeId = worktreeId
    self.comparison = comparison
    self.pullRequest = pullRequest ?? PullRequestController(session: session, worktreeId: worktreeId)
    review = WorkspaceReview(api: session.api, worktreeId: worktreeId)
    let ordered = GitDiffItem.reviewOrder(items)
    self.items = ordered.contains(item) ? ordered : [item]
    index = self.items.firstIndex(of: item) ?? 0
    targetLine = line
    areas = items.count > 1 ? Set(items.compactMap(\.entry?.area)) : []
    super.init(nibName: nil, bundle: nil)
  }

  deinit {
    loadTask?.cancel()
    prefetchTask?.cancel()
    eventsTask?.cancel()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.largeTitleDisplayMode = .never
    view.backgroundColor = Palette.editorSurface
    shelf.install(in: self)
    tableView.dataSource = self
    tableView.delegate = self
    tableView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(tableView)
    NSLayoutConstraint.activate([
      tableView.topAnchor.constraint(equalTo: view.topAnchor),
      tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      tableView.bottomAnchor.constraint(equalTo: shelf.end.topAnchor),
    ])
    tableView.backgroundColor = Palette.editorSurface
    tableView.separatorStyle = .none
    tableView.register(DiffLineCell.self, forCellReuseIdentifier: DiffLineCell.reuseIdentifier)
    tableView.register(DiffFoldCell.self, forCellReuseIdentifier: DiffFoldCell.reuseIdentifier)
    tableView.register(DiffRemarkCell.self, forCellReuseIdentifier: DiffRemarkCell.reuseIdentifier)
    tableView.register(DiffImageCell.self, forCellReuseIdentifier: DiffImageCell.reuseIdentifier)
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "notice")
    tableView.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(dragLines)))
    tableView.refreshControl = UIRefreshControl(
      frame: .zero,
      primaryAction: UIAction { [weak self] _ in
        guard let self else { return }
        cache[item] = nil
        load()
        readNotes()
      })
    actionsItem.image = Lucide.ellipsis.image(size: 20)
    actionsItem.accessibilityLabel = String(
      localized: "components.diffReviewHeader.openReviewActions", defaultValue: "Open review actions")
    actionsItem.menu = UIMenu(children: [
      UIDeferredMenuElement.uncached { [weak self] completion in completion(self?.menu() ?? []) }
    ])
    navigationItem.rightBarButtonItems = [actionsItem]
    if items.count > 1 {
      let files = UIBarButtonItem(
        image: Lucide.folderTree.image(size: 20), primaryAction: UIAction { [weak self] _ in self?.openFiles() })
      files.accessibilityLabel = String(localized: "components.diffReviewFilesSheet.search", defaultValue: "Jump to file")
      navigationItem.rightBarButtonItems?.append(files)
    }
    prObservation = pullRequest.observe { [weak self] in self?.rebuild() }
    readNotes()
    showItem()
    if case .workingTree = comparison { watchTree() }
  }

  override func viewWillLayoutSubviews() {
    super.viewWillLayoutSubviews()
    shelf.follow(self)
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    showToolbar(animated: animated)
  }

  override func updateProperties() {
    super.updateProperties()
    _ = (review.notes, review.progress)
    let connected = session.connectionState == .connected
    if connected, !wasConnected {
      if case .notice(_, _, true) = content { showItem() } else { treeMoved() }
      if notesUnread { readNotes() }
    }
    wasConnected = connected
    rebuild()
  }

  // MARK: What is on show

  func reviewFile(_ item: GitDiffItem) -> ReviewFile? {
    switch (item, comparison) {
    case (.change(let entry), _): ReviewFile(entry)
    case (.branch(let file), .branch(let compare)): ReviewFile(file, compare: compare)
    default: nil
    }
  }

  /// The branch is at the PR's head, so its lines and files are GitHub's too.
  private var matchesPullRequest: Bool {
    guard case .branch(let compare) = comparison, let head = pullRequest.details?.headSha else { return false }
    return head == compare.headOid
  }

  private func gitHubFile(_ item: GitDiffItem) -> PullRequestFile? {
    guard matchesPullRequest, pullRequest.pr != nil else { return nil }
    return pullRequest.details?.files?.first { $0.path == item.path }
  }

  /// The PR's threads on this file that sit under a line of the current diff.
  private var threads: [PullRequestCommentGroup] {
    guard case .branch = item, pullRequest.pr != nil, let comments = pullRequest.details?.comments else { return [] }
    return PullRequestCommentGroup.group(comments).filter {
      $0.isThread && $0.root.path == item.path && $0.root.line != nil && $0.root.isOutdated != true
    }
  }

  private func canMarkViewed(_ item: GitDiffItem) -> Bool { reviewFile(item)?.canMarkViewed == true }

  func isViewed(_ item: GitDiffItem) -> Bool {
    if let file = gitHubFile(item), file.hasViewedState, pullRequest.details?.pullRequestId != nil {
      return viewedOnGitHub[file.path] ?? file.viewed
    }
    return reviewFile(item).map(review.progress.isViewed) ?? false
  }

  func notes(on item: GitDiffItem) -> [ReviewNote] {
    guard let file = reviewFile(item) else { return [] }
    return review.notes.filter { $0.belongs(to: file) }
  }

  private func readNotes() {
    Task { [weak self] in
      guard let self else { return }
      do {
        try await review.load()
        notesUnread = false
      } catch {
        notesUnread = !review.isLoaded
      }
      rebuild()
    }
  }

  // MARK: Files

  /// Puts the file at `index` on show.
  private func showItem() {
    unfolded = []
    selection = nil
    content = .loading
    shown = nil
    rebuild()
    load()
  }

  private func show(_ next: Int) {
    index = next
    showItem()
    tableView.setContentOffset(CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
  }

  /// An agent goes on editing while its work is read: the list and the open file follow the tree, at most one read a
  /// second, with the old lines up meanwhile.
  private func watchTree() {
    let events = session.hostEvents()
    let worktreeId = worktreeId
    let repoId = session.worktree(id: worktreeId)?.repoId
    eventsTask = Task { [weak self] in
      for await event in events {
        guard event["type"]?.stringValue == "gitStatusChanged", event["repoId"]?.stringValue == repoId else { continue }
        if let ids = event["worktreeIds"]?.arrayValue, !ids.contains(.string(worktreeId)) { continue }
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled, let self else { return }
        await self.readTree()
      }
    }
  }

  private func treeMoved() {
    guard case .workingTree = comparison else { return }
    Task { await readTree() }
  }

  private func readTree() async {
    guard !busy else { return }
    guard selection == nil else {
      isStale = true
      return
    }
    guard let status = try? await session.api.gitStatus(worktreeId: worktreeId, background: true), !busy, let open = item.entry
    else { return }
    let entries = status.entries.filter(\.canOpen)
    let same = { (entry: GitStatusEntry) in entry.path == open.path && entry.area == open.area }
    var next = GitDiffItem.reviewOrder(
      areas.isEmpty ? entries.filter(same).map(GitDiffItem.change) : entries.filter { areas.contains($0.area) }.map(GitDiffItem.change))
    guard let place = next.firstIndex(where: { $0.entry.map(same) == true }) else {
      // The open file left the list; it stays up until the user moves on.
      next.insert(item, at: min(index, next.count))
      index = min(index, next.count - 1)
      items = next
      return rebuild()
    }
    if next[place] != item { cache[next[place]] = cache.removeValue(forKey: item) }
    for other in items where other != item { cache[other] = nil }
    items = next
    index = place
    load()
  }

  /// Next and previous wrap around, as the official review does.
  private func step(_ offset: Int) {
    guard !busy, items.count > 1 else { return }
    Haptics.select()
    show((index + offset + items.count) % items.count)
  }

  private func reader(_ item: GitDiffItem) -> (() async throws -> GitFileDiff)? {
    let api = session.api
    let worktreeId = worktreeId
    switch (item, comparison) {
    case (.change(let entry), _):
      return { try await api.gitDiff(worktreeId: worktreeId, entry: entry) }
    case (.branch(let file), .branch(let compare)):
      return { try await api.gitBranchDiff(worktreeId: worktreeId, file: file, compare: compare) }
    case (.commit(let file), .commit(let id, let parentId)):
      return { try await api.gitCommitDiff(worktreeId: worktreeId, file: file, commitId: id, parentId: parentId) }
    default:
      return nil
    }
  }

  private func load() {
    let item = item
    let known = cache[item]
    loadTask?.cancel()
    prefetchTask?.cancel()
    loadTask = Task { [weak self] in
      if self?.showsWhitespace == nil {
        let settings = await self?.session.api.sourceControlSettings()
        self?.showsWhitespace = settings?.showsWhitespace
      }
      do {
        if let known, known != self?.shown { await self?.show(known) }
        // Only the working tree moves under a diff already read.
        if known == nil || item.entry != nil, let read = self?.reader(item) {
          let diff = try await read()
          guard !Task.isCancelled else { return }
          self?.cache[item] = diff
          if diff != self?.shown { await self?.show(diff) }
        }
      } catch {
        guard !Task.isCancelled, let self else { return }
        if known == nil, session.connectionState != .connected {
          content = .notice(
            title: String(
              format: String(localized: "common.offline.waitingFor", defaultValue: "Waiting for %1$@"), session.name),
            message: String(localized: "common.offline.message", defaultValue: "Check that the host is awake and Orca is running."),
            retry: true)
          rebuild()
        } else if known == nil {
          content = .notice(
            title: String(localized: "components.diffReviewBody.diffUnavailable", defaultValue: "Diff Unavailable"),
            message: PullRequestController.message(error), retry: true)
          rebuild()
        }
      }
      guard !Task.isCancelled else { return }
      self?.tableView.refreshControl?.endRefreshing()
      self?.prefetchNext()
    }
  }

  /// Reads the file after this one, so stepping to it is instant.
  private func prefetchNext() {
    guard items.count > 1 else { return }
    let next = items[(index + 1) % items.count]
    guard cache[next] == nil, !next.isGenerated, next.counts.added + next.counts.removed < 2000, let read = reader(next) else {
      return
    }
    if cache.count > 40 { cache = cache.filter { $0.key == item } }
    prefetchTask = Task { [weak self] in
      guard let diff = try? await read(), !Task.isCancelled else { return }
      self?.cache[next] = diff
    }
  }

  private func show(_ diff: GitFileDiff) async {
    contentId = nil
    colours = nil
    switch diff {
    case .text(let original, let modified):
      let ignoring = showsWhitespace == false
      let unstaged = item.entry.map { $0.area != .staged } == true
      let (lines, id) = await Task.detached(priority: .userInitiated) {
        (
          LineDiff.diff(original: original, modified: modified, ignoringWhitespace: ignoring),
          unstaged ? ReviewFile.identity([original, modified]) : nil
        )
      }.value
      guard !Task.isCancelled else { return }
      contentId = id
      content = .lines(lines)
    case .image(let data):
      if let image = UIImage(data: data) {
        content = .image(image)
      } else {
        content = Self.binaryNotice
      }
    case .binary:
      content = Self.binaryNotice
    case .tooLarge:
      content = .notice(
        title: String(localized: "components.diffReviewBody.diffTooLarge", defaultValue: "Diff Too Large"),
        message: String(
          localized: "components.diffReviewBody.tooLargeMessage",
          defaultValue: "This diff is too large for the mobile preview."), retry: false)
    case .deleted:
      content = .notice(
        title: String(localized: "components.diffReviewBody.deletedFile", defaultValue: "Deleted File"),
        message: String(
          localized: "components.diffReviewBody.deletedMessage",
          defaultValue: "This file was deleted. Add a file note or mark it reviewed."), retry: false)
    }
    shown = diff
    rebuild()
    scrollToTarget()
    guard case .text(let original, let modified) = diff else { return }
    // The lines are up before their colours, which hold the main thread for a moment.
    await Task.yield()
    guard !Task.isCancelled, let drawn = DiffColours(original: original, modified: modified, path: item.path) else { return }
    colours = drawn
    let lines = (tableView.indexPathsForVisibleRows ?? []).filter { if case .line = rows[$0.row] { true } else { false } }
    tableView.reconfigureRows(at: lines)
  }

  private static var binaryNotice: Content {
    .notice(
      title: String(localized: "components.diffReviewBody.binaryDiff", defaultValue: "Binary Diff"),
      message: String(
        localized: "components.diffReviewBody.binaryMessage", defaultValue: "This file cannot be rendered as text on mobile."),
      retry: false)
  }

  /// Puts the line a PR thread pointed at a third of the way down, once.
  private func scrollToTarget() {
    guard let line = targetLine, case .lines = content else { return }
    targetLine = nil
    unfolded.insert(line)
    rebuild()
    let row = rows.firstIndex { if case .line(let shown) = $0 { shown.newNumber == line } else { false } }
    guard let row else { return }
    tableView.layoutIfNeeded()
    let frame = tableView.rectForRow(at: IndexPath(row: row, section: 0))
    let top = -tableView.adjustedContentInset.top
    tableView.contentOffset.y = max(top, frame.minY - tableView.bounds.height * 0.3)
  }

  /// Everything around the lines: titles, notes, threads and the toolbar.
  private func rebuild() {
    guard isViewLoaded, items.indices.contains(index) else { return }
    let path = item.path as NSString
    title = path.lastPathComponent
    let position = String(
      format: String(localized: "chat.ask.previewPosition", defaultValue: "%1$@ of %2$@"), "\(index + 1)", "\(items.count)")
    navigationItem.subtitle = [
      item.areaLabel, items.count > 1 ? position : "",
      isViewed(item) ? String(localized: "components.diffReviewFileSummary.viewed", defaultValue: "Viewed") : "",
    ].filter { !$0.isEmpty }.joined(separator: " · ")

    let notes = notes(on: item)
    let threads = threads
    let inline = matchesPullRequest ? threads : []
    var rows: [Row] = []
    if notesUnread {
      rows.append(
        .hint(String(localized: "session.diffReviewLoaders.reviewNotesLoadFailed", defaultValue: "Unable to load review notes")))
    }
    if !threads.isEmpty, inline.isEmpty {
      rows.append(
        .hint(
          String.localizedStringWithFormat(
            String(
              localized: "components.diffReviewFileSummary.threadsWhenInSync",
              defaultValue: "Its %lld GitHub comments show here once this branch matches the pull request."), threads.count)))
    }
    if let oldPath = reviewFile(item)?.oldPath, item.status == "renamed" {
      rows.append(
        .hint(
          String(
            format: String(localized: "components.diffReviewFileSummary.renamedFrom", defaultValue: "Renamed from %1$@"), oldPath)))
    }
    rows += notes.filter { $0.line == nil }.map(Row.note)
    var empty = false
    contentUnavailableConfiguration = nil
    switch content {
    case .loading:
      if rows.isEmpty { contentUnavailableConfiguration = UIContentUnavailableConfiguration.loading() }
    case .image(let image):
      rows.append(.image(image))
    case .notice(let title, let message, let retry):
      rows.append(.notice(title: title, message: message, retry: retry))
    case .lines(let lines):
      let showing = unfolded.union(notes.compactMap(\.line)).union(inline.compactMap(\.root.line))
      let byLine = Dictionary(grouping: inline) { $0.root.line ?? 0 }
      let present = Set(lines.compactMap(\.newNumber))
      // A note whose line is gone still has to be readable.
      rows += notes.filter { note in note.line.map { !present.contains($0) } ?? false }.map(Row.note)
      let diff = LineDiff.rows(lines, showing: showing)
      empty = diff.isEmpty
      for row in diff.prefix(Self.lineLimit) {
        switch row {
        case .line(let line):
          rows.append(.line(line))
          if let number = line.newNumber { rows += (byLine[number] ?? []).map(Row.thread) }
        case .fold(let hidden, let scope):
          rows.append(.fold(hidden, scope: scope))
        }
      }
      if diff.count > Self.lineLimit {
        rows.append(
          .hint(String(localized: "components.diffReviewBody.diffTruncated", defaultValue: "Diff truncated for mobile preview.")))
      }
      numberWidth = max(2, String(lines.reduce(0) { max($0, $1.oldNumber ?? 0, $1.newNumber ?? 0) }).count)
    }
    if empty {
      rows.append(
        .notice(
          title: String(localized: "sourceControl.content.emptyTitle", defaultValue: "No local changes"), message: nil, retry: false))
    }
    self.rows = rows
    tableView.reloadData()
    updateToolbar()
  }

  // MARK: Actions

  /// As a session's tab the page around it is what the toolbar belongs to, and the file's menu joins it.
  private func showToolbar(animated: Bool) {
    if let parent, !(parent is UINavigationController) {
      parent.toolbarItems = (toolbarItems ?? []) + [.flexibleSpace(), actionsItem]
      navigationController?.setToolbarHidden(false, animated: animated)
    } else {
      navigationController?.setToolbarHidden(toolbarItems?.isEmpty ?? true, animated: animated)
    }
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    if let parent, !(parent is UINavigationController) { navigationController?.setToolbarHidden(true, animated: animated) }
  }

  override func willMove(toParent parent: UIViewController?) {
    super.willMove(toParent: parent)
    guard parent == nil, let session = self.parent, !(session is UINavigationController) else { return }
    session.toolbarItems = nil
    session.navigationController?.setToolbarHidden(true, animated: false)
  }

  private func updateToolbar() {
    defer { showToolbar(animated: false) }
    if let selection {
      let clear = UIBarButtonItem(
        image: Lucide.x.image(size: 20), primaryAction: UIAction { [weak self] _ in self?.select(nil) })
      clear.accessibilityLabel = String(localized: "components.diffReviewFooter.clearSelection", defaultValue: "Clear selection")
      let comment = Self.primary(
        selection.count == 1
          ? String(
            format: String(localized: "components.diffReviewFooter.commentOnLine", defaultValue: "Comment on line %1$@"),
            "\(selection.upperBound)")
          : String(
            format: String(localized: "components.diffReviewFooter.commentOnLines", defaultValue: "Comment on lines %1$@–%2$@"),
            "\(selection.lowerBound)", "\(selection.upperBound)")
      ) { [weak self] in self?.commentOnSelection() }
      toolbarItems = [clear, .flexibleSpace(), comment]
      return
    }
    var bar: [UIBarButtonItem] = []
    let several = items.count > 1
    if several {
      let previous = UIBarButtonItem(
        image: Lucide.chevronLeft.image(size: 20), primaryAction: UIAction { [weak self] _ in self?.step(-1) })
      previous.accessibilityLabel = String(localized: "components.diffReviewFooter.previousFile", defaultValue: "Previous file")
      previous.isEnabled = !busy
      bar.append(previous)
    }
    bar.append(.flexibleSpace())
    if busy {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      bar.append(UIBarButtonItem(customView: spinner))
    } else if item.entry?.canStage == true {
      bar.append(
        Self.primary(
          several
            ? String(localized: "components.diffReviewFooter.stageNext", defaultValue: "Stage · next file")
            : String(localized: "orcaios.sourceControl.stage", defaultValue: "Stage")
        ) { [weak self] in self?.run { try await $0.gitStage(worktreeId: $1, path: $2.path) } })
    } else if canMarkViewed(item), !isViewed(item) {
      let viewed = Self.primary(
        several
          ? String(localized: "components.diffReviewFooter.viewedNext", defaultValue: "Viewed · next file")
          : String(localized: "components.diffReviewFileSummary.viewed", defaultValue: "Viewed")
      ) { [weak self] in self?.viewedNext() }
      primaryItem = viewed
      bar.append(viewed)
    }
    if several {
      let next = UIBarButtonItem(
        image: Lucide.chevronRight.image(size: 20), primaryAction: UIAction { [weak self] _ in self?.step(1) })
      next.accessibilityLabel = String(localized: "components.diffReviewFooter.nextFile", defaultValue: "Next file")
      next.isEnabled = !busy
      bar += [.flexibleSpace(), next]
    }
    // The flexible space alone means this file has nothing to act on.
    toolbarItems = bar.count > 1 ? bar : []
  }

  private static func primary(_ title: String, _ action: @escaping () -> Void) -> UIBarButtonItem {
    let item = UIBarButtonItem(title: title, style: .prominent, target: nil, action: nil)
    item.primaryAction = UIAction(title: title) { _ in action() }
    return item
  }

  /// A commit's review isn't the branch's.
  private var offersPullRequest: Bool {
    if case .commit = comparison { return false }
    return pullRequest.pr != nil
  }

  private func menu() -> [UIMenuElement] {
    let connected = session.connectionState == .connected
    var file: [UIMenuElement] = []
    if item.entry?.canUnstage == true {
      file.append(
        UIAction(
          title: String(localized: "components.diffReviewDrawers.unstageFile", defaultValue: "Unstage"),
          image: Lucide.undo2.image(size: 18), attributes: busy || !connected ? .disabled : []
        ) { [weak self] _ in self?.run { try await $0.gitUnstage(worktreeId: $1, paths: $2.unstagePaths) } })
    }
    if reviewFile(item) != nil {
      file.append(
        UIAction(
          title: String(localized: "components.diffReviewDrawers.addFileNote", defaultValue: "Add File Note"),
          image: Lucide.messageSquarePlus.image(size: 18), attributes: review.isLoaded ? [] : .disabled
        ) { [weak self] _ in self?.composeFileNote() })
    }
    if item.entry != nil {
      file.append(
        UIAction(
          title: String(localized: "components.diffReviewDrawers.openInSession", defaultValue: "Open in Session"),
          image: Lucide.externalLink.image(size: 18), attributes: connected ? [] : .disabled
        ) { [weak self] _ in self?.openInSession() })
    }
    file.append(
      UIAction(
        title: String(localized: "session.sheets.copyPath", defaultValue: "Copy Path"), image: Lucide.copy.image(size: 18)
      ) { [weak self] _ in UIPasteboard.general.string = self?.item.path })

    var sections: [UIMenuElement] = [UIMenu(options: .displayInline, children: file)]
    if offersPullRequest {
      sections.append(
        UIMenu(
          options: .displayInline,
          children: [
            UIAction(
              title: String(localized: "sourceControl.hubTab.pullRequest", defaultValue: "Pull request"),
              image: Lucide.gitPullRequest.image(size: 18)
            ) { [weak self] _ in
              guard let self else { return }
              navigationController?.pushViewController(
                SourceControlViewController(session: session, worktreeId: worktreeId, showsPullRequest: true), animated: true)
            }
          ]))
    }
    if !review.notes.isEmpty {
      let unsent = review.unsent
      sections.append(
        UIMenu(
          options: .displayInline,
          children: [
            UIAction(
              title: String(localized: "components.diffReviewDrawers.copyNotes", defaultValue: "Copy notes"),
              image: Lucide.copy.image(size: 18)
            ) { [weak self] _ in self.map { $0.copyNotes($0.review.notes) } },
            UIAction(
              title: String(localized: "components.diffReviewDrawers.sendUnsentNotes", defaultValue: "Send Unsent Notes"),
              image: Lucide.send.image(size: 18), attributes: unsent.isEmpty || sending || !connected ? .disabled : []
            ) { [weak self] _ in self.map { $0.sendNotes($0.review.unsent) } },
            UIAction(
              title: String(localized: "components.diffReviewDrawers.clearSentNotes", defaultValue: "Clear Sent Notes"),
              image: Lucide.trash2.image(size: 18),
              attributes: unsent.count == review.notes.count || !connected ? .disabled : []
            ) { [weak self] _ in self?.saveNotes { try await $0.clearSent() } },
          ]))
    }
    if item.entry?.canDiscard == true {
      sections.append(
        UIMenu(
          options: .displayInline,
          children: [
            UIAction(
              title: String(localized: "components.diffReviewDrawers.discardChanges", defaultValue: "Discard changes"),
              image: Lucide.trash2.image(size: 18), attributes: busy || !connected ? [.destructive, .disabled] : .destructive
            ) { [weak self] _ in self?.confirmDiscard() }
          ]))
    }
    return sections
  }

  /// Runs the change and opens the file after it; the last one goes back to the list, which reads status again.
  private func run(_ body: @escaping (HostAPI, String, GitStatusEntry) async throws -> Void) {
    guard !busy, let entry = item.entry else { return }
    busy = true
    updateToolbar()
    let api = session.api
    let worktreeId = worktreeId
    Task { [weak self] in
      do {
        try await body(api, worktreeId, entry)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        guard let self else { return }
        busy = false
        // The user may have closed the page or stepped on while the host worked.
        let acted = items.firstIndex(of: .change(entry)) ?? index
        items.remove(at: acted)
        if items.isEmpty {
          navigationController?.popViewController(animated: true)
        } else {
          show((acted < index ? index - 1 : index) % items.count)
        }
      } catch {
        guard let self else { return }
        busy = false
        updateToolbar()
        Toast.shared.show(PullRequestController.message(error), kind: .error, lines: 4)
      }
    }
  }

  private func confirmDiscard() {
    let alert = UIAlertController(
      title: String(localized: "components.diffReviewDrawers.discardTitle", defaultValue: "Discard File"),
      message: String(
        format: String(
          localized: "sourceControl.modals.discardConfirmMessage",
          defaultValue: "Discard changes to \"%1$@\"? This cannot be undone."), item.path),
      preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    alert.addAction(
      UIAlertAction(
        title: String(localized: "sourceControl.modals.discardButton", defaultValue: "Discard"), style: .destructive
      ) { [weak self] _ in self?.run { try await $0.gitDiscard(worktreeId: $1, path: $2.path) } })
    present(alert, animated: true)
  }

  // MARK: Viewed

  /// Marks a file viewed or not: on GitHub for a PR's file at the PR's head, else in the workspace's own review.
  func setViewed(_ item: GitDiffItem, _ viewed: Bool) {
    let api = session.api
    let worktreeId = worktreeId
    if let file = gitHubFile(item), file.hasViewedState, let pr = pullRequest.pr, let id = pullRequest.details?.pullRequestId {
      viewedOnGitHub[file.path] = viewed
      rebuild()
      Task { [weak self] in
        do {
          try await api.setPullRequestFileViewed(
            worktreeId: worktreeId, pr: pr, pullRequestId: id, path: file.path, viewed: viewed)
        } catch {
          self?.viewedOnGitHub[file.path] = !viewed
          self?.rebuild()
          Toast.shared.show(PullRequestController.message(error), kind: .error)
        }
      }
      return
    }
    guard let file = reviewFile(item) else { return }
    let all = items.compactMap(reviewFile)
    saveNotes { try await $0.setViewed(file, viewed, among: all) }
  }

  private func viewedNext() {
    Haptics.select()
    let viewed = item
    let rest = (1..<items.count).map { (index + $0) % items.count }.first { !isViewed(items[$0]) }
    setViewed(viewed, true)
    if let rest {
      show(rest)
    } else {
      reviewFinished()
    }
  }

  private func reviewFinished() {
    let unsent = review.unsent
    var message = String.localizedStringWithFormat(
      String(localized: "components.diffReviewDrawers.viewedFiles", defaultValue: "%lld files viewed"), items.count)
    if !unsent.isEmpty {
      message +=
        " · "
        + String.localizedStringWithFormat(
          String(localized: "components.diffReviewDrawers.unsentNotes", defaultValue: "%lld unsent notes"), unsent.count)
    }
    let sheet = UIAlertController(
      title: String(localized: "components.diffReviewDrawers.allViewedTitle", defaultValue: "All files viewed"), message: message,
      preferredStyle: .actionSheet)
    if !unsent.isEmpty {
      sheet.addAction(
        UIAlertAction(title: String(localized: "components.diffReviewDrawers.sendNotes", defaultValue: "Send Notes"), style: .default) {
          [weak self] _ in self?.sendNotes(unsent)
        })
    }
    sheet.addAction(UIAlertAction(title: String(localized: "common.done", defaultValue: "Done"), style: .cancel))
    sheet.popoverPresentationController?.sourceItem = primaryItem ?? actionsItem
    present(sheet, animated: true)
  }

  private func openFiles() {
    let sheet = ReviewFilesSheet(
      items: items, current: index,
      state: { [weak self] item in
        guard let self else { return .init(viewed: nil, hasNotes: false) }
        return .init(viewed: canMarkViewed(item) ? isViewed(item) : nil, hasNotes: !notes(on: item).isEmpty)
      },
      setViewed: { [weak self] in self?.setViewed($0, $1) },
      open: { [weak self] item in
        guard let self, let next = items.firstIndex(of: item), next != index, !busy else { return }
        show(next)
      })
    present(sheet.presented(), animated: true)
  }

  // MARK: Selecting lines

  private func select(_ lines: ClosedRange<Int>?) {
    selection = lines
    if lines == nil, isStale {
      isStale = false
      treeMoved()
    }
    tableView.reconfigureRows(at: tableView.indexPathsForVisibleRows ?? [])
    updateToolbar()
  }

  private func line(at indexPath: IndexPath?) -> Int? {
    guard let indexPath, rows.indices.contains(indexPath.row), case .line(let line) = rows[indexPath.row] else { return nil }
    return line.newNumber
  }

  /// Press and drag over lines for a range.
  @objc private func dragLines(_ gesture: UILongPressGestureRecognizer) {
    guard reviewFile(item) != nil else { return }
    let touched = line(at: tableView.indexPathForRow(at: gesture.location(in: tableView)))
    switch gesture.state {
    case .began:
      guard let touched else { return }
      UIImpactFeedbackGenerator(style: .medium).impactOccurred()
      dragStart = touched
      select(touched...touched)
    case .changed:
      guard let dragStart, let touched else { return }
      let range = min(dragStart, touched)...max(dragStart, touched)
      guard range != selection else { return }
      Haptics.select()
      select(range)
    default:
      dragStart = nil
    }
  }

  private func commentOnSelection() {
    guard let lines = selection, let file = reviewFile(item), case .lines(let diff) = content else { return }
    let code = diff.filter { $0.newNumber.map(lines.contains) == true }.map(\.text)
    let gitHub = gitHubFile(item).map { file in lines.allSatisfy(file.commentableLines.contains) } == true
    composeRange(lines, code: code, file: file, contentId: contentId, gitHub: gitHub) { [weak self] in self?.select(nil) }
  }

  private func composeFileNote() {
    guard let file = reviewFile(item) else { return }
    if let existing = notes(on: item).first(where: { $0.line == nil && !$0.isSent }) { return editNote(existing) }
    composeNote(on: file, contentId: contentId)
  }

  // MARK: Table

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let file = reviewFile(item)
    func stale(_ note: ReviewNote) -> Bool { file.map { note.isStale(for: $0, contentId: contentId) } ?? false }
    func remark() -> DiffRemarkCell {
      tableView.dequeueReusableCell(withIdentifier: DiffRemarkCell.reuseIdentifier, for: indexPath) as! DiffRemarkCell
    }
    switch rows[indexPath.row] {
    case .line(let line):
      let cell =
        tableView.dequeueReusableCell(withIdentifier: DiffLineCell.reuseIdentifier, for: indexPath) as! DiffLineCell
      let notes = line.newNumber.map { number in notes(on: item).filter { $0.line == number } } ?? []
      cell.configure(
        line, code: colours?.text(of: line), numberWidth: numberWidth, note: notes.isEmpty ? nil : notes.contains(where: stale) ? .stale : .current,
        selected: line.newNumber.map { selection?.contains($0) == true } ?? false
      ) { [weak self] in notes.last.map { self?.editNote($0) } }
      return cell
    case .fold(let lines, let scope):
      let cell =
        tableView.dequeueReusableCell(withIdentifier: DiffFoldCell.reuseIdentifier, for: indexPath) as! DiffFoldCell
      cell.configure(count: lines.count, scope: scope)
      return cell
    case .note(let note):
      let cell = remark()
      let old = stale(note)
      let place =
        note.line.map {
          String(format: String(localized: "components.diffReviewDrawers.rangeLine", defaultValue: "Line %1$@"), "\($0)")
        } ?? String(localized: "components.diffReviewDrawers.fileNote", defaultValue: "File note")
      cell.configure(
        title: old ? place + " · " + String(localized: "components.diffReviewFileSummary.stale", defaultValue: "Stale") : place,
        text: note.body, icon: .messageSquare, tint: old ? Palette.statusAmber : Palette.accentBlue, opens: true)
      return cell
    case .hint(let text):
      let cell = remark()
      cell.configure(title: text, text: nil, icon: nil, tint: Palette.textSecondary, opens: false)
      return cell
    case .thread(let group):
      let cell = remark()
      let author = group.root.author
      let count = if case .thread(_, _, let replies) = group { replies.count + 1 } else { 1 }
      if group.isResolved {
        let title =
          count > 1
          ? String(
            format: String(
              localized: "pullRequest.commentsSection.resolvedThreadCount", defaultValue: "Resolved thread by %1$@ (%2$lld)"),
            author, count)
          : String(
            format: String(localized: "pullRequest.commentsSection.resolvedThreadSingle", defaultValue: "Resolved thread by %1$@"),
            author)
        cell.configure(title: title, text: nil, icon: .check, tint: Palette.textSecondary, opens: true)
      } else {
        cell.configure(
          title: count > 1 ? "\(author) · \(count)" : author, text: MarkdownPreview.plain(group.root.body), icon: .messageSquareText,
          tint: Palette.textSecondary, opens: true)
      }
      return cell
    case .image(let image):
      let cell =
        tableView.dequeueReusableCell(withIdentifier: DiffImageCell.reuseIdentifier, for: indexPath) as! DiffImageCell
      cell.configure(image)
      return cell
    case .notice(let title, let message, let retry):
      let cell = tableView.dequeueReusableCell(withIdentifier: "notice", for: indexPath)
      cell.backgroundColor = Palette.editorSurface
      cell.selectionStyle = .none
      var config = UIContentUnavailableConfiguration.empty()
      config.image = Lucide.fileText.image(size: 32)
      config.text = title
      config.secondaryText = message
      if retry {
        var button = UIButton.Configuration.gray()
        let connected = session.connectionState == .connected
        button.title =
          connected
          ? String(localized: "common.retry", defaultValue: "Retry")
          : String(localized: "common.offline.reconnect", defaultValue: "Reconnect")
        config.button = button
        config.buttonProperties.primaryAction = UIAction { [weak self] _ in
          guard let self else { return }
          if connected { showItem() } else { HostActions.connect(session) }
        }
      }
      cell.contentConfiguration = config
      return cell
    }
  }

  func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
    switch rows[indexPath.row] {
    case .fold, .note, .thread, .image: true
    case .line(let line): line.newNumber != nil && reviewFile(item) != nil
    case .hint, .notice: false
    }
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    Haptics.select()
    switch rows[indexPath.row] {
    case .fold(let lines, _):
      unfolded.formUnion(lines.compactMap(\.newNumber))
      rows.replaceSubrange(indexPath.row...indexPath.row, with: lines.map(Row.line))
      let inserted = (indexPath.row..<(indexPath.row + lines.count)).map { IndexPath(row: $0, section: 0) }
      tableView.performBatchUpdates {
        tableView.deleteRows(at: [indexPath], with: .fade)
        tableView.insertRows(at: inserted, with: .fade)
      }
    case .line(let line):
      guard let number = line.newNumber else { return }
      select(selection == number...number ? nil : number...number)
    case .note(let note):
      editNote(note)
    case .thread(let group):
      navigationController?.pushViewController(
        PullRequestThreadViewController(controller: pullRequest, groupId: group.id), animated: true)
    case .image(let image):
      present(ImageViewerController(sources: [.image(image)], index: 0), animated: true)
    case .hint, .notice:
      break
    }
  }
}
