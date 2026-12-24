import OrcaCore
import UIKit

/// What the pages of one workspace's explorer share: git's marks, the old whole-tree listing, and whether a
/// change made on one page leaves another stale.
@MainActor
private final class ExplorerState {
  let session: HostSession
  let worktreeId: String
  let uploads: FileUploads
  /// Set when the host answered with the old whole-tree listing; child folders read from it.
  var legacy: FileListing?
  private(set) var marks = FileDecorations()
  private(set) var ignored = Set<String>()
  private var hasRepository = false
  private var marksReadAt: Date?
  private var ignoredReadAt: [String: Date] = [:]
  /// Settings › Appearance › Compact folders: a folder opened here, and the one at the end of its single-folder run.
  var runs: [String: String] = [:]
  /// Goes up with every change to the workspace's files; a page that read an earlier one reads again.
  private(set) var revision = 0

  init(session: HostSession, worktreeId: String) {
    self.session = session
    self.worktreeId = worktreeId
    uploads = WorkspaceUploads.queue(for: session)
  }

  /// Creating, renaming and the rest need a host that pages folders and names who a write is for.
  var canEdit: Bool {
    guard let status = session.status, legacy == nil else { return false }
    return status.supports(HostCapability.explorerMutations) && status.supports(HostCapability.mutationOwnership)
  }

  var canUpload: Bool { canEdit && session.status?.supports(HostCapability.stagedUpload) == true }

  func changed() {
    revision += 1
    marksReadAt = nil
    runs = [:]
  }

  /// Git's status, and which of a folder's rows it ignores. True when something may look different.
  func readMarks(folder: String, names: [String]) async -> Bool {
    guard !worktreeId.hasPrefix("folder:"), legacy == nil else { return false }
    let api = session.api
    if marksReadAt.map({ $0.timeIntervalSinceNow < -30 }) ?? true {
      marksReadAt = Date()
      guard let status = try? await api.gitStatus(worktreeId: worktreeId, background: true) else {
        marksReadAt = nil
        return false
      }
      hasRepository = status.readError == nil
      marks = FileDecorations(status.entries)
    }
    if hasRepository, !names.isEmpty, ignoredReadAt[folder].map({ $0.timeIntervalSinceNow < -30 }) ?? true {
      ignoredReadAt[folder] = Date()
      let paths = names.map { FilePaths.child(folder, $0) }
      if let found = try? await api.checkIgnored(worktreeId: worktreeId, paths: paths) {
        ignored.subtract(paths)
        ignored.formUnion(found)
      }
    }
    return true
  }

  func isIgnored(_ path: String) -> Bool {
    guard !ignored.isEmpty else { return false }
    var candidate = path
    while !candidate.isEmpty {
      if ignored.contains(candidate) || ignored.contains(candidate.precomposedStringWithCanonicalMapping) { return true }
      candidate = FilePaths.parent(candidate)
    }
    return false
  }
}

/// One upload queue per computer, so leaving the files and coming back finds it going.
@MainActor
enum WorkspaceUploads {
  private static var queues: [UUID: FileUploads] = [:]

  static func queue(for session: HostSession) -> FileUploads {
    if let queue = queues[session.host.id] { return queue }
    let queue = FileUploads(api: session.api, isOnline: session.connectionState == .connected)
    queue.onFinished = { done in
      Toast.shared.show(
        String.localizedStringWithFormat(
          String(localized: "files.fileExplorerUpload.uploaded", defaultValue: "Uploaded %1$lld files to %2$@"), done.count,
          folderName(done.folder)))
    }
    queues[session.host.id] = queue
    follow(session, queue)
    return queue
  }

  static func folderName(_ folder: String) -> String {
    folder.isEmpty
      ? String(localized: "files.fileExplorerUpload.workspaceRoot", defaultValue: "the workspace root") : FilePaths.name(folder)
  }

  private static func follow(_ session: HostSession, _ queue: FileUploads) {
    withObservationTracking {
      queue.setOnline(session.connectionState == .connected)
    } onChange: { [weak session] in
      Task { @MainActor in if let session { follow(session, queue) } }
    }
  }
}

/// The workspace's files (files/explorer/MobileFileExplorerPanel.tsx): one folder per page, folders first, read a
/// page at a time with Show more for the rest. Folders drill in, files open their preview; a long press renames,
/// copies, shares or deletes. The search field looks through the whole workspace, by name and inside files.
/// Hosts older than `files.readDir` list the whole tree once with `files.list`.
final class FileExplorerViewController: UITableViewController, UISearchResultsUpdating, UIDocumentPickerDelegate {
  private enum Row {
    case upload(FileUploads.Row)
    case entry(FileDirEntry)
    case more
    case found(path: String, isDirectory: Bool)
    case line(path: String, FileContentMatch)
  }

  private struct Section {
    var title: String?
    var footer: String?
    var rows: [Row]
  }

  private let state: ExplorerState
  private var session: HostSession { state.session }
  private var worktreeId: String { state.worktreeId }
  /// The folder listed; past `first` when compact folders follow a run.
  private var path: String
  private let first: String
  private var entries: [FileDirEntry] = []
  private var total = 0
  private var hasMore = false
  private var loadingMore = false
  private var isLoaded = false
  private var isLoading = false
  private var loadError: Error?
  private var seenRevision = 0
  private var seenUploads: (rows: [FileUploads.Row], landed: Int) = ([], 0)
  private var sections: [Section] = []
  private var marksTask: Task<Void, Never>?
  private lazy var refreshLine = RefreshLine(over: view)

  private var query = ""
  private var names: (query: String, paths: [String])?
  private var hits: (query: String, found: FileContentHits)?
  private var searching: Set<Int> = []
  private var searchTask: Task<Void, Never>?
  /// The clash whose question is up or was closed without an answer; its row asks again.
  private var askedClashes: Set<Int> = []

  convenience init(session: HostSession, worktreeId: String, path: String = "") {
    self.init(state: ExplorerState(session: session, worktreeId: worktreeId), path: path)
  }

  private init(state: ExplorerState, path: String) {
    self.state = state
    self.path = path
    first = path
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private static let pageSize = 500
  private static let hiddenNames = FilePaths.hiddenNames

  override func viewDidLoad() {
    super.viewDidLoad()
    if path.isEmpty {
      title = String(localized: "files.fileExplorerPanel.title", defaultValue: "Files")
      navigationItem.subtitle = session.worktree(id: worktreeId)?.displayName
    } else {
      showPlace()
    }
    navigationItem.largeTitleDisplayMode = .never
    navigationItem.backButtonDisplayMode = .minimal
    let search = UISearchController(searchResultsController: nil)
    search.searchResultsUpdater = self
    search.obscuresBackgroundDuringPresentation = false
    search.searchBar.autocapitalizationType = .none
    search.searchBar.autocorrectionType = .no
    search.searchBar.placeholder = String(localized: "files.fileExplorerPanel.searchPlaceholder", defaultValue: "Search files")
    navigationItem.searchController = search
    navigationItem.hidesSearchBarWhenScrolling = false
    tableView.register(FileRowCell.self, forCellReuseIdentifier: "row")
    let refresh = UIRefreshControl()
    refresh.addAction(
      UIAction { [weak self] _ in
        self?.state.changed()
        self?.reload()
      }, for: .valueChanged)
    refreshControl = refresh
    reload()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    if isLoaded, seenRevision != state.revision {
      reload()
    } else {
      if !state.runs.isEmpty { tableView.reloadData() }
      readMarks()
    }
  }

  private func showPlace() {
    let parent = FilePaths.parent(first)
    title = parent.isEmpty ? path : String(path.dropFirst(parent.count + 1))
    navigationItem.subtitle = parent.isEmpty ? nil : parent
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    askAboutClash()
  }

  override func updateProperties() {
    super.updateProperties()
    let connected = session.connectionState == .connected
    if connected, !isLoading, loadError != nil { reload() }
    navigationItem.rightBarButtonItem = state.canEdit ? addItem : nil
    let rows = state.uploads.rows(in: path, worktreeId: worktreeId)
    let landed = state.uploads.landed
    if landed != seenUploads.landed, isLoaded {
      seenUploads.landed = landed
      state.changed()
      reload()
    }
    let moved = rows.map(\.id) != seenUploads.rows.map(\.id)
    let old = seenUploads.rows
    seenUploads.rows = rows
    if moved {
      rebuild()
    } else {
      // Progress redraws only its own row.
      for (index, row) in rows.enumerated() where row != old[index] {
        guard case .upload? = sections.first?.rows.first else { break }
        sections[0].rows[index] = .upload(row)
        if let cell = tableView.cellForRow(at: IndexPath(row: index, section: 0)) as? FileRowCell { show(row, in: cell) }
      }
    }
    updateEmptyState()
    askAboutClash()
  }

  // MARK: Loading

  private func reload() {
    seenRevision = state.revision
    if let legacy = state.legacy, !path.isEmpty {
      show(legacy.entries(in: path), total: nil, hasMore: false)
      refreshControl?.endRefreshing()
      return
    }
    let api = session.api
    let worktreeId = worktreeId
    let path = path
    // A refresh reads as many rows as were shown, so pages already opened stay.
    let limit = min(5000, max(Self.pageSize, entries.count))
    isLoading = true
    loadError = nil
    updateEmptyState()
    Task { [weak self] in
      do {
        let page = try await api.readDirectory(worktreeId: worktreeId, path: path, limit: limit)
        self?.state.legacy = nil
        self?.show(page.entries, total: page.total, hasMore: page.hasMore)
      } catch let error as RPCError where path.isEmpty && FileShare.isMethodUnavailable(error) {
        do {
          let listing = try await api.listFiles(worktreeId: worktreeId)
          self?.state.legacy = listing
          self?.show(listing.entries(in: ""), total: nil, hasMore: false)
        } catch {
          self?.failed(error)
        }
      } catch {
        self?.failed(error)
      }
      self?.refreshControl?.endRefreshing()
    }
  }

  private func failed(_ error: Error) {
    isLoading = false
    // Rows already read stay; a refresh that failed says so.
    if isLoaded {
      Toast.shared.show(Self.reason(error), kind: .error)
    } else {
      loadError = error
    }
    updateEmptyState()
  }

  private func loadMore() {
    guard hasMore, !loadingMore, let last = entries.last else { return }
    loadingMore = true
    tableView.reloadData()
    let api = session.api
    let worktreeId = worktreeId
    let path = path
    Task { [weak self] in
      do {
        let page = try await api.readDirectory(worktreeId: worktreeId, path: path, after: last, limit: Self.pageSize)
        guard let self else { return }
        loadingMore = false
        show(entries + page.entries, total: page.total, hasMore: page.hasMore)
      } catch {
        guard let self else { return }
        loadingMore = false
        tableView.reloadData()
        Toast.shared.show(Self.reason(error), kind: .error)
      }
    }
  }

  private func show(_ entries: [FileDirEntry], total: Int?, hasMore: Bool) {
    if CompactFolders.isOn, !path.isEmpty, query.isEmpty, state.uploads.rows(in: path, worktreeId: worktreeId).isEmpty,
      let only = FilePaths.onlyFolder(in: entries, hasMore: hasMore)
    {
      path = FilePaths.child(path, only)
      state.runs[first] = path
      self.entries = []
      showPlace()
      reload()
      return
    }
    if path != first { state.runs[first] = path }
    self.entries = entries
    self.total = total ?? entries.count
    self.hasMore = hasMore
    isLoading = false
    isLoaded = true
    loadError = nil
    setNeedsUpdateProperties()
    rebuild()
    readMarks()
  }

  private func readMarks() {
    guard isLoaded, session.connectionState == .connected else { return }
    marksTask?.cancel()
    marksTask = Task { [weak self, state, path, names = visible.map(\.name)] in
      guard await state.readMarks(folder: path, names: names), !Task.isCancelled, let self else { return }
      for index in tableView.indexPathsForVisibleRows ?? [] {
        if let cell = tableView.cellForRow(at: index) as? FileRowCell { configure(cell, row: sections[index.section].rows[index.row]) }
      }
    }
  }

  static func reason(_ error: Error) -> String {
    switch error {
    case FileEditError.ownerChanged:
      return String(
        localized: "files.fileMutationOwnership.sshOwnerChanged",
        defaultValue: "Couldn't verify the SSH connection. Reconnect the host and try again.")
    case FileEditError.copyIncomplete:
      return String(
        localized: "files.fileExplorerRowActions.duplicateUnconfirmed",
        defaultValue: "The copy may not be complete. Check it and try again.")
    case FileEditError.stillThere:
      return String(
        localized: "files.fileExplorerRowActions.deleteUnconfirmed",
        defaultValue: "It's still there. Check the folder and try again.")
    case let error as RPCError: return error.message.isEmpty ? error.code : error.message
    default: return error.localizedDescription
    }
  }

  // MARK: Search

  func updateSearchResults(for searchController: UISearchController) {
    let next = searchController.searchBar.text?.trimmingCharacters(in: .whitespaces) ?? ""
    guard next != query else { return }
    query = next
    searchTask?.cancel()
    searching = []
    // The last answer stays under a narrower search until its own arrives.
    if let shown = names, next.isEmpty || !next.lowercased().hasPrefix(shown.query.lowercased()) { names = nil }
    if let shown = hits, next.count < 2 || !next.lowercased().hasPrefix(shown.query.lowercased()) { hits = nil }
    guard !next.isEmpty else {
      rebuild()
      return
    }
    let readsContents = next.count >= 2 && session.status?.supports(HostCapability.contentSearch) == true
    searching = readsContents ? [0, 1] : [0]
    rebuild()
    let api = session.api
    let worktreeId = worktreeId
    searchTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled else { return }
      let paths = try? await api.searchPaths(worktreeId: worktreeId, query: next, limit: 32)
      guard !Task.isCancelled, let self else { return }
      names = (next, paths ?? [])
      searching.remove(0)
      rebuild()
      guard readsContents else { return }
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled else { return }
      let found = try? await api.searchFileContents(worktreeId: worktreeId, query: next)
      guard !Task.isCancelled else { return }
      hits = (next, found ?? FileContentHits())
      searching.remove(1)
      rebuild()
    }
  }

  /// The host's matches, then those among the rows already here, which the host can't search over SSH.
  private var foundPaths: [String] {
    let listed: [String]
    if let legacy = state.legacy {
      listed = legacy.paths.filter { FilePaths.name($0).localizedCaseInsensitiveContains(query) }
    } else {
      listed = entries.filter { $0.name.localizedCaseInsensitiveContains(query) }
        .map { FilePaths.child(path, $0.name) + ($0.isDirectory ? "/" : "") }
    }
    let host = names?.paths ?? []
    return (host + listed.filter { !host.contains($0) }.prefix(32)).filter { !Self.isHidden($0) }
  }

  private static func isHidden(_ path: String) -> Bool {
    path.split(separator: "/").contains { hiddenNames.contains(String($0)) }
  }

  // MARK: Rows

  private var visible: [FileDirEntry] { entries.filter { !Self.hiddenNames.contains($0.name) } }

  private func rebuild() {
    var next: [Section] = []
    if query.isEmpty {
      let uploads = state.uploads.rows(in: path, worktreeId: worktreeId)
      if !uploads.isEmpty { next.append(Section(rows: uploads.map(Row.upload))) }
      var footer: String?
      if let legacy = state.legacy, legacy.truncated, path.isEmpty {
        footer = String(
          format: String(localized: "files.fileExplorerPanel.truncatedList", defaultValue: "%1$@ - Showing first 5000"),
          session.worktree(id: worktreeId)?.displayName ?? "")
      }
      if !visible.isEmpty { next.append(Section(footer: footer, rows: visible.map(Row.entry))) }
      if hasMore { next.append(Section(rows: [.more])) }
    } else {
      let found = foundPaths
      if !found.isEmpty {
        next.append(
          Section(
            rows: found.map { path in
              path.hasSuffix("/") ? .found(path: String(path.dropLast()), isDirectory: true) : .found(path: path, isDirectory: false)
            }))
      }
      if let hits = hits?.found {
        let files = hits.files.filter { !Self.isHidden($0.path) }
        for (index, file) in files.enumerated() {
          next.append(
            Section(
              title: index == 0 ? String(localized: "files.fileExplorerPanel.inFiles", defaultValue: "In files") : nil,
              rows: [.found(path: file.path, isDirectory: false)] + file.matches.map { .line(path: file.path, $0) }))
        }
        if hits.truncated, !files.isEmpty {
          next[next.count - 1].footer = String(
            localized: "files.fileExplorerPanel.contentSearchIncomplete", defaultValue: "Some matches inside files may be missing.")
        }
      }
    }
    sections = next
    tableView.reloadData()
    updateEmptyState()
  }

  private func updateEmptyState() {
    refreshLine.set(isLoading && isLoaded && refreshControl?.isRefreshing != true)
    guard sections.isEmpty else {
      contentUnavailableConfiguration = nil
      return
    }
    var config = UIContentUnavailableConfiguration.empty()
    config.image = Lucide.folder.image(size: 32)
    let connected = session.connectionState == .connected
    if !query.isEmpty {
      if !searching.isEmpty {
        config = .loading()
        config.text = String(localized: "files.fileExplorerPanel.searching", defaultValue: "Searching…")
      } else {
        config.image = Lucide.search.image(size: 32)
        config.text = String(localized: "files.fileExplorerPanel.emptyState", defaultValue: "No files found")
        config.button = .glass()
        config.button.title = String(localized: "common.noMatch.clearSearch", defaultValue: "Clear search")
        config.buttonProperties.primaryAction = UIAction { [weak self] _ in
          self?.navigationItem.searchController?.searchBar.text = ""
        }
      }
    } else if !isLoaded, !connected {
      config = FileState.offline(session)
    } else if let loadError {
      config.text =
        path.isEmpty
        ? String(localized: "files.fileExplorerPanel.loadFailed", defaultValue: "Unable to load files")
        : String(localized: "files.fileExplorerRow.loadFolderFailed", defaultValue: "Unable to load folder")
      config.secondaryText = Self.reason(loadError)
      config.button = .glass()
      config.button.title = String(localized: "common.retry", defaultValue: "Retry")
      config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.reload() }
    } else if !isLoaded {
      config = .loading()
      config.text = String(localized: "files.fileExplorerPanel.loading", defaultValue: "Loading files…")
    } else {
      config.text = String(localized: "files.fileExplorerPanel.emptyState", defaultValue: "No files found")
      if state.canEdit {
        config.button = .glass()
        config.button.title = String(localized: "files.fileExplorerPanel.newEntry", defaultValue: "New")
        config.buttonProperties.menu = addMenu(folder: path)
      }
    }
    contentUnavailableConfiguration = config
  }

  override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].title }

  override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { sections[section].footer }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath) as! FileRowCell
    configure(cell, row: sections[indexPath.section].rows[indexPath.row])
    return cell
  }

  private func configure(_ cell: FileRowCell, row: Row) {
    cell.reset()
    switch row {
    case .upload(let upload): show(upload, in: cell)
    case .more: showMore(in: cell)
    case .entry(let entry):
      let child = FilePaths.child(path, entry.name)
      let end = state.runs[child] ?? child
      show(
        name: path.isEmpty ? end : String(end.dropFirst(path.count + 1)), path: child, isDirectory: entry.isDirectory, isSymlink: entry.isSymlink,
        folder: nil, in: cell)
    case .found(let path, let isDirectory):
      show(
        name: FilePaths.name(path), path: path, isDirectory: isDirectory, isSymlink: false, folder: FilePaths.parent(path), in: cell)
    case .line(let path, let match): show(match, path: path, in: cell)
    }
  }

  private func showMore(in cell: FileRowCell) {
    var content = UIListContentConfiguration.cell()
    let remaining = max(0, total - entries.count)
    content.text = String(
      format: String(localized: "files.fileExplorerRow.showMore", defaultValue: "Show %1$@ more"),
      "\(min(Self.pageSize, remaining))")
    content.secondaryText = String(
      format: String(localized: "files.fileExplorerRow.loadedOfTotal", defaultValue: "%1$@ of %2$@"), "\(entries.count)", "\(total)")
    content.textProperties.color = Palette.accentBlue
    content.secondaryTextProperties.color = Palette.textSecondary
    content.prefersSideBySideTextAndSecondaryText = true
    cell.contentConfiguration = content
    if loadingMore {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      cell.accessoryView = spinner
    }
  }

  private func show(name: String, path: String, isDirectory: Bool, isSymlink: Bool, folder: String?, in cell: FileRowCell) {
    let status = state.marks.status(path, isDirectory: isDirectory)
    let ignored = status == nil && state.isIgnored(path)
    var content = UIListContentConfiguration.cell()
    content.text = name
    content.textProperties.lineBreakMode = .byTruncatingMiddle
    content.textProperties.numberOfLines = 1
    content.textProperties.color = ignored ? Palette.textMuted : status.map(Self.color) ?? Palette.textPrimary
    if let folder, !folder.isEmpty {
      content.secondaryText = folder
      content.secondaryTextProperties.color = Palette.textSecondary
      content.secondaryTextProperties.numberOfLines = 1
      content.secondaryTextProperties.lineBreakMode = .byTruncatingHead
    }
    content.image = (isSymlink ? Lucide.link : Self.icon(name: name, isDirectory: isDirectory)).image(size: 20)
    content.imageProperties.tintColor =
      ignored ? Palette.textMuted : isDirectory ? Palette.accentBlue : Palette.textSecondary
    content.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
    cell.contentConfiguration = content
    cell.setTrailing(status.map(GitFileCell.letter), color: status.map(Self.color), chevron: isDirectory)
    var label =
      isDirectory
      ? String(format: String(localized: "files.fileExplorerRow.openFolder", defaultValue: "Open folder %1$@"), name)
      : String(format: String(localized: "files.fileExplorerRow.previewFile", defaultValue: "Preview file %1$@"), name)
    if ignored { label += ", " + String(localized: "files.fileExplorerRow.ignored", defaultValue: "Ignored by .gitignore") }
    cell.accessibilityLabel = label
  }

  private func show(_ match: FileContentMatch, path: String, in cell: FileRowCell) {
    var content = UIListContentConfiguration.cell()
    // What leads up to the match gives way first, so the match itself is on screen.
    let line = match.text as NSString
    let lead = max(0, match.range.location - 24)
    let start = lead == 0 ? 0 : line.rangeOfComposedCharacterSequence(at: min(lead, max(0, line.length - 1))).location
    let shown = NSMutableAttributedString(
      string: (start > 0 ? "…" : "") + line.substring(from: start),
      attributes: [.font: Typography.mono(12), .foregroundColor: Palette.textSecondary])
    let offset = start > 0 ? 1 - start : 0
    shown.addAttributes(
      [.font: UIFont(name: "Menlo-Bold", size: 12) ?? .monospacedSystemFont(ofSize: 12, weight: .bold), .foregroundColor: Palette.textPrimary],
      range: NSRange(location: match.range.location + offset, length: match.range.length))
    shown.insert(
      NSAttributedString(string: "\(match.line)  ", attributes: [.font: Typography.mono(12), .foregroundColor: Palette.textMuted]), at: 0)
    content.attributedText = shown
    content.textProperties.numberOfLines = 1
    content.textProperties.lineBreakMode = .byTruncatingTail
    cell.contentConfiguration = content
    cell.accessibilityLabel = String(
      format: String(localized: "files.fileExplorerRow.openAtLine", defaultValue: "Open %1$@ at line %2$@"),
      FilePaths.name(path), "\(match.line)")
  }

  private func show(_ upload: FileUploads.Row, in cell: FileRowCell) {
    var content = UIListContentConfiguration.subtitleCell()
    content.text = upload.name
    content.textProperties.numberOfLines = 1
    content.textProperties.lineBreakMode = .byTruncatingMiddle
    content.image = Self.icon(name: upload.name, isDirectory: false).image(size: 20)
    content.imageProperties.tintColor = Palette.textMuted
    content.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
    content.secondaryTextProperties.color = Palette.textSecondary
    switch upload.status {
    case .waiting: content.secondaryText = String(localized: "files.fileExplorerUpload.waiting", defaultValue: "Waiting")
    case .offline:
      content.secondaryText = String(localized: "files.fileExplorerUpload.waitingForConnection", defaultValue: "Waiting for connection")
    case .uploading:
      let share = upload.size > 0 ? Double(upload.sent) / Double(upload.size) : 0
      content.secondaryText = share.formatted(.percent.precision(.fractionLength(0)))
    case .clash:
      content.secondaryText = String(localized: "files.fileExplorerUpload.nameTaken", defaultValue: "Name taken · Tap to choose")
      content.secondaryTextProperties.color = Palette.statusAmber
    case .failed(let failure):
      content.secondaryText = String(
        format: String(localized: "files.fileExplorerUpload.failed", defaultValue: "%1$@ · Tap to retry"), Self.reason(failure))
      content.secondaryTextProperties.color = Palette.statusRed
      content.secondaryTextProperties.numberOfLines = 2
    case .unconfirmed:
      content.secondaryText = String(
        localized: "files.fileExplorerUpload.unconfirmed", defaultValue: "Couldn't confirm the upload. Check the folder.")
      content.secondaryTextProperties.color = Palette.statusAmber
      content.secondaryTextProperties.numberOfLines = 2
    }
    cell.contentConfiguration = content
    cell.accessibilityLabel = [upload.name, content.secondaryText].compactMap { $0 }.joined(separator: ", ")
    if upload.status == .uploading {
      cell.showProgress(upload.size > 0 ? Float(upload.sent) / Float(upload.size) : 0)
      cell.accessoryView = nil
      return
    }
    cell.showProgress(nil)
    let remove = UIButton(configuration: .plain(), primaryAction: UIAction { [weak self] _ in self?.state.uploads.dismiss(upload.id) })
    remove.configuration?.image = Lucide.x.image(size: 16)
    remove.configuration?.baseForegroundColor = Palette.textSecondary
    remove.accessibilityLabel = String(
      format: String(localized: "files.fileExplorerUpload.dismiss", defaultValue: "Don't upload %1$@"), upload.name)
    remove.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
    cell.accessoryView = remove
  }

  private static func reason(_ failure: FileUploadFailure) -> String {
    switch failure {
    case .host(let message): return message
    case .ownerChanged: return reason(FileEditError.ownerChanged)
    case .unreadable, .unconfirmed: return String(localized: "files.fileExplorerUpload.failedReason", defaultValue: "Upload failed")
    }
  }

  private static func color(_ status: String) -> UIColor {
    switch status {
    case "added", "untracked", "copied", "renamed": return Palette.gitDecorationAdded
    case "deleted": return Palette.gitDecorationDeleted
    default: return Palette.gitDecorationModified
    }
  }

  static func icon(name: String, isDirectory: Bool) -> Lucide {
    if isDirectory { return .folder }
    switch FilePreviewViewController.Kind(path: name) {
    case .image: return .image
    case .text: return .fileText
    case .media: return .file
    }
  }

  // MARK: Opening

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    Haptics.select()
    tableView.deselectRow(at: indexPath, animated: true)
    switch sections[indexPath.section].rows[indexPath.row] {
    case .more: loadMore()
    case .upload(let upload):
      switch upload.status {
      case .clash: ask(about: upload, from: tableView.cellForRow(at: indexPath))
      case .failed: state.uploads.retry(upload.id)
      default: break
      }
    case .entry(let entry): open(FilePaths.child(path, entry.name), isDirectory: entry.isDirectory, isSymlink: entry.isSymlink)
    case .found(let path, let isDirectory): open(path, isDirectory: isDirectory, isSymlink: false)
    case .line(let path, let match):
      push(FilePreviewViewController(session: session, worktreeId: worktreeId, path: path, line: match.line, column: match.column))
    }
  }

  private func push(_ controller: UIViewController) { navigationController?.pushViewController(controller, animated: true) }

  private func open(_ path: String, isDirectory: Bool, isSymlink: Bool) {
    if isDirectory {
      push(FileExplorerViewController(state: state, path: path))
      return
    }
    guard isSymlink else {
      push(FilePreviewViewController(session: session, worktreeId: worktreeId, path: path))
      return
    }
    // A link says only that it is one; the host knows whether a folder is behind it.
    Task { [weak self, api = session.api, worktreeId] in
      do {
        let stat = try await api.statFile(worktreeId: worktreeId, path: path)
        self?.open(path, isDirectory: stat.isDirectory, isSymlink: false)
      } catch is RPCError {
        self?.open(path, isDirectory: false, isSymlink: false)
      } catch {
        Toast.shared.show(Self.reason(error), kind: .error)
      }
    }
  }

  // MARK: Changing files

  private lazy var addItem: UIBarButtonItem = {
    let item = UIBarButtonItem(
      image: Lucide.plus.image(size: 20),
      menu: UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self] completion in
          completion(self.map { $0.addMenu(folder: $0.path).children } ?? [])
        }
      ]))
    item.accessibilityLabel = String(localized: "files.fileExplorerPanel.add", defaultValue: "Add")
    return item
  }()

  private func addMenu(folder: String) -> UIMenu {
    var children: [UIMenuElement] = []
    if state.canUpload {
      children.append(
        UIAction(
          title: String(localized: "files.fileExplorerRowActions.uploadFiles", defaultValue: "Upload files"),
          image: Lucide.fileUp.image(size: 18)
        ) { [weak self] _ in self?.pickFiles(into: folder) })
    }
    return UIMenu(children: children + createActions(in: folder))
  }

  private func createActions(in folder: String) -> [UIAction] {
    [
      UIAction(
        title: String(localized: "files.fileExplorerRowActions.newFile", defaultValue: "New file"),
        image: Lucide.fileText.image(size: 18)
      ) { [weak self] _ in self?.create(in: folder, isDirectory: false) },
      UIAction(
        title: String(localized: "files.fileExplorerRowActions.newFolder", defaultValue: "New folder"),
        image: Lucide.folderPlus.image(size: 18)
      ) { [weak self] _ in self?.create(in: folder, isDirectory: true) },
    ]
  }

  override func tableView(
    _ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint
  ) -> UIContextMenuConfiguration? {
    let target: String
    let isDirectory: Bool
    switch sections[indexPath.section].rows[indexPath.row] {
    case .entry(let entry):
      let child = FilePaths.child(path, entry.name)
      (target, isDirectory) = (state.runs[child] ?? child, entry.isDirectory)
    case .found(let path, let directory): (target, isDirectory) = (path, directory)
    case .upload, .more, .line: return nil
    }
    let cell = tableView.cellForRow(at: indexPath)
    return UIContextMenuConfiguration(actionProvider: { [weak self, weak cell] _ in
      self.map { UIMenu(children: $0.actions(target, isDirectory: isDirectory, cell: cell)) }
    })
  }

  private func actions(_ target: String, isDirectory: Bool, cell: UIView?) -> [UIMenuElement] {
    let name = FilePaths.name(target)
    let connected = session.connectionState == .connected
    var groups: [[UIAction]] = []
    if isDirectory, state.canUpload {
      groups.append([
        UIAction(
          title: String(localized: "files.fileExplorerRowActions.uploadHere", defaultValue: "Upload here"),
          image: Lucide.fileUp.image(size: 18)
        ) { [weak self] _ in self?.pickFiles(into: target) }
      ])
    }
    if !isDirectory {
      groups.append([
        UIAction(
          title: String(localized: "files.fileExplorerRowActions.share", defaultValue: "Share"), image: Lucide.share.image(size: 18)
        ) { [weak self, weak cell] _ in
          guard let self else { return }
          FileShare.share(session: session, worktreeId: worktreeId, path: target, from: self, source: cell)
        }
      ])
    }
    if state.canEdit {
      if isDirectory { groups.append(createActions(in: target)) }
      var change = [
        UIAction(
          title: String(localized: "files.fileExplorerRowActions.rename", defaultValue: "Rename"), image: Lucide.pencil.image(size: 18)
        ) { [weak self] _ in self?.rename(target, isDirectory: isDirectory) }
      ]
      if !isDirectory {
        change.append(
          UIAction(
            title: String(localized: "files.fileExplorerRowActions.duplicate", defaultValue: "Duplicate"),
            image: Lucide.copy.image(size: 18), attributes: connected ? [] : .disabled
          ) { [weak self] _ in self?.duplicate(target) })
      }
      groups.append(change)
    }
    groups.append([
      UIAction(
        title: String(localized: "files.fileExplorerRowActions.copyName", defaultValue: "Copy name"), image: Lucide.copy.image(size: 18)
      ) { _ in UIPasteboard.general.string = name },
      UIAction(
        title: String(localized: "files.fileExplorerRowActions.copyRelativePath", defaultValue: "Copy path"),
        image: Lucide.link.image(size: 18)
      ) { _ in UIPasteboard.general.string = target },
    ])
    if state.canEdit {
      groups.append([
        UIAction(
          title: String(localized: "common.delete", defaultValue: "Delete"), image: Lucide.trash2.image(size: 18),
          attributes: connected ? .destructive : [.destructive, .disabled]
        ) { [weak self, weak cell] _ in self?.confirmDelete(target, isDirectory: isDirectory, from: cell) }
      ])
    }
    return groups.map { UIMenu(options: .displayInline, children: $0) }
  }

  /// Sends a change, then shows the folder as it is; a failure is said over the page.
  private func change(
    _ work: @escaping (HostAPI) async throws -> Void, failure: @escaping (Error) -> String, then: (() -> Void)? = nil
  ) {
    Task { [weak self, api = session.api] in
      do {
        try await work(api)
        Haptics.select()
        then?()
      } catch FileEditError.noFreeName {
        Toast.shared.show(failure(FileEditError.noFreeName), kind: .error, lines: 4)
      } catch {
        Toast.shared.show(failure(error), kind: .error, lines: 4)
      }
      guard let self else { return }
      state.changed()
      reload()
      if !query.isEmpty { rebuild() }
    }
  }

  private func create(in folder: String, isDirectory: Bool) {
    askName(
      title: isDirectory
        ? String(localized: "files.fileExplorerRowActions.newFolder", defaultValue: "New folder")
        : String(localized: "files.fileExplorerRowActions.newFile", defaultValue: "New file"),
      message: folder, isDirectory: isDirectory, initial: "",
      submit: String(localized: "files.fileExplorerRowActions.create", defaultValue: "Create")
    ) { [weak self] name in
      guard let self else { return }
      let target = FilePaths.child(folder, name)
      change({ [worktreeId] in try await $0.createEntry(worktreeId: worktreeId, path: target, isDirectory: isDirectory) }) {
        String(
          format: isDirectory
            ? String(localized: "files.fileExplorerRowActions.newFolderFailed", defaultValue: "Couldn't create the folder. %1$@")
            : String(localized: "files.fileExplorerRowActions.newFileFailed", defaultValue: "Couldn't create the file. %1$@"),
          Self.reason($0))
      } then: { [weak self] in
        guard let self, !isDirectory else { return }
        push(FilePreviewViewController(session: session, worktreeId: worktreeId, path: target, startsEditing: true))
      }
    }
  }

  private func rename(_ target: String, isDirectory: Bool) {
    let name = FilePaths.name(target)
    askName(
      title: String(localized: "files.fileExplorerRowActions.rename", defaultValue: "Rename"), message: target,
      isDirectory: isDirectory, initial: name, submit: String(localized: "files.fileExplorerRowActions.rename", defaultValue: "Rename")
    ) { [weak self] next in
      guard let self, next != name else { return }
      let destination = FilePaths.child(FilePaths.parent(target), next)
      change({ [worktreeId] in try await $0.renameEntry(worktreeId: worktreeId, from: target, to: destination) }) {
        String(
          format: String(localized: "files.fileExplorerRowActions.renameFailed", defaultValue: "Couldn't rename %1$@. %2$@"), name,
          Self.reason($0))
      }
    }
  }

  private func duplicate(_ target: String) {
    let name = FilePaths.name(target)
    change({ [worktreeId] in try await $0.duplicateFile(worktreeId: worktreeId, path: target) }) { error in
      if error as? FileEditError == .noFreeName {
        return String(
          format: String(localized: "files.fileExplorerRowActions.noFreeCopyName", defaultValue: "No free name for a copy of %1$@"), name)
      }
      return String(
        format: String(localized: "files.fileExplorerRowActions.duplicateFailed", defaultValue: "Couldn't duplicate %1$@. %2$@"),
        name, Self.reason(error))
    }
  }

  private func confirmDelete(_ target: String, isDirectory: Bool, from cell: UIView?) {
    let name = FilePaths.name(target)
    let sheet = UIAlertController(
      title: String(format: String(localized: "files.fileExplorerRowActions.deleteTitle", defaultValue: "Delete %1$@?"), name),
      message: isDirectory
        ? String(
          localized: "files.fileExplorerRowActions.deleteFolderDetail",
          defaultValue: "This permanently deletes the folder and its contents. This cannot be undone.")
        : String(
          localized: "files.fileExplorerRowActions.deleteFileDetail",
          defaultValue: "This permanently deletes the file. This cannot be undone."),
      preferredStyle: .actionSheet)
    sheet.addAction(
      UIAlertAction(title: String(localized: "common.delete", defaultValue: "Delete"), style: .destructive) { [weak self] _ in
        guard let self else { return }
        change({ [worktreeId] in try await $0.deleteEntry(worktreeId: worktreeId, path: target, isDirectory: isDirectory) }) {
          String(
            format: String(localized: "files.fileExplorerRowActions.deleteFailed", defaultValue: "Couldn't delete %1$@. %2$@"), name,
            Self.reason($0))
        }
      })
    sheet.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    sheet.popoverPresentationController?.sourceItem = cell ?? tableView
    present(sheet, animated: true)
  }

  private func askName(
    title: String, message: String, isDirectory: Bool, initial: String, submit: String, _ done: @escaping (String) -> Void
  ) {
    let alert = UIAlertController(title: title, message: message.isEmpty ? nil : message, preferredStyle: .alert)
    let send = UIAlertAction(title: submit, style: .default) { [weak alert] _ in
      let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let parts = name.split(separator: "/", omittingEmptySubsequences: false)
      guard !name.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return }
      done(name)
    }
    send.isEnabled = !initial.isEmpty
    alert.addTextField { field in
      field.placeholder =
        isDirectory
        ? String(localized: "files.fileExplorerRowActions.folderName", defaultValue: "Folder name")
        : String(localized: "files.fileExplorerRowActions.fileName", defaultValue: "File name")
      field.text = initial
      field.autocapitalizationType = .none
      field.autocorrectionType = .no
      field.smartDashesType = .no
      field.smartQuotesType = .no
      field.addAction(
        UIAction { [weak field, weak send] _ in
          send?.isEnabled = field?.text?.contains { !$0.isWhitespace } ?? false
        }, for: .editingChanged)
    }
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    alert.addAction(send)
    alert.preferredAction = send
    present(alert, animated: true) { [weak alert] in
      // The name without its extension, ready to type over.
      guard let field = alert?.textFields?.first, !initial.isEmpty else { return }
      let stem = isDirectory ? "" : (initial as NSString).deletingPathExtension
      let length = stem.isEmpty || initial.hasPrefix(".") && !initial.dropFirst().contains(".") ? initial.utf16.count : stem.utf16.count
      if let end = field.position(from: field.beginningOfDocument, offset: length) {
        field.selectedTextRange = field.textRange(from: field.beginningOfDocument, to: end)
      }
    }
  }

  // MARK: Uploads

  private var uploadFolder = ""

  private func pickFiles(into folder: String) {
    uploadFolder = folder
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
    picker.allowsMultipleSelection = true
    picker.delegate = self
    present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    let fits = urls.filter { ((try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) <= FileUploads.maxBytes }
    if fits.count < urls.count {
      Toast.shared.show(
        String(
          format: String(
            localized: "files.fileExplorerUpload.tooLarge", defaultValue: "Files over %1$@ MB can't be uploaded from the phone yet."),
          "\(FileUploads.maxBytes / (1024 * 1024))"), kind: .error, lines: 3)
    }
    guard !fits.isEmpty else { return }
    state.uploads.add(fits, worktreeId: worktreeId, folder: uploadFolder)
    // The rows are in the folder they go to.
    if uploadFolder != path { push(FileExplorerViewController(state: state, path: uploadFolder)) }
  }

  private func askAboutClash() {
    guard viewIfLoaded?.window != nil, presentedViewController == nil, query.isEmpty,
      let index = seenUploads.rows.firstIndex(where: {
        if case .clash = $0.status { return !askedClashes.contains($0.id) }
        return false
      })
    else { return }
    let row = seenUploads.rows[index]
    askedClashes.insert(row.id)
    ask(about: row, from: tableView.cellForRow(at: IndexPath(row: index, section: 0)))
  }

  private func ask(about row: FileUploads.Row, from cell: UIView?) {
    guard case .clash(let copyName) = row.status else { return }
    // Files of the pick not sent yet follow the same answer.
    let others = state.uploads.rows.filter { $0.batch == row.batch }.count > 1
    let sheet = UIAlertController(
      title: row.name,
      message: [
        String(
          format: String(localized: "files.fileExplorerUpload.clashMessage", defaultValue: "Already in %1$@"),
          WorkspaceUploads.folderName(row.folder)),
        others
          ? String(localized: "files.fileExplorerUpload.keepBothCopies", defaultValue: "Saves each as a copy")
          : copyName.map {
            String(format: String(localized: "files.fileExplorerUpload.keepBothAs", defaultValue: "Saves as %1$@"), $0)
          },
      ].compactMap { $0 }.joined(separator: "\n"), preferredStyle: .actionSheet)
    sheet.addAction(
      UIAlertAction(title: String(localized: "files.fileExplorerUpload.keepBoth", defaultValue: "Keep Both"), style: .default) {
        [weak self] _ in self?.state.uploads.resolve(row.id, .keepBoth, all: others)
      })
    sheet.addAction(
      UIAlertAction(
        title: others
          ? String(localized: "files.fileExplorerUpload.skipAll", defaultValue: "Skip All")
          : String(localized: "files.fileExplorerUpload.skip", defaultValue: "Skip"), style: .default
      ) { [weak self] _ in self?.state.uploads.resolve(row.id, .skip, all: others) })
    sheet.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    sheet.popoverPresentationController?.sourceItem = cell ?? tableView
    present(sheet, animated: true)
  }
}

/// A row of the explorer: its name, git's letter and a chevron, or an upload's progress.
private final class FileRowCell: UITableViewCell {
  private let letter = TextLabel("", size: Typography.metaSize, weight: .semibold)
  private let chevron = LucideView(.chevronRight, size: 16, color: Palette.textMuted)
  private lazy var trailing = UIStackView(arrangedSubviews: [letter, chevron])
  private let progress = UIProgressView(progressViewStyle: .bar)

  func reset() {
    accessoryView = nil
    showProgress(nil)
    accessibilityLabel = nil
  }

  func setTrailing(_ text: String?, color: UIColor?, chevron showsChevron: Bool) {
    guard text != nil || showsChevron else {
      accessoryView = nil
      return
    }
    letter.text = text ?? ""
    letter.textColor = color ?? Palette.textSecondary
    letter.isHidden = text == nil
    chevron.isHidden = !showsChevron
    trailing.spacing = Spacing.sm
    trailing.alignment = .center
    // An accessory view is laid out by its frame.
    trailing.frame.size = trailing.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    accessoryView = trailing
  }

  func showProgress(_ share: Float?) {
    guard let share else {
      progress.removeFromSuperview()
      return
    }
    if progress.superview == nil {
      progress.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(progress)
      NSLayoutConstraint.activate([
        progress.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
        progress.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
        progress.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      ])
    }
    progress.setProgress(share, animated: window != nil)
  }
}

/// The states a file page shares.
@MainActor
enum FileState {
  /// Waiting for the computer, with a way to try now.
  static func offline(_ session: HostSession) -> UIContentUnavailableConfiguration {
    var config = UIContentUnavailableConfiguration.empty()
    config.image = Lucide.wifiOff.image(size: 32)
    config.text = String(format: String(localized: "common.offline.waitingFor", defaultValue: "Waiting for %@"), session.name)
    config.secondaryText = String(
      localized: "common.offline.message", defaultValue: "Check that the host is awake and Orca is running.")
    config.button = .glass()
    config.button.title = String(localized: "common.offline.reconnect", defaultValue: "Reconnect")
    config.buttonProperties.primaryAction = UIAction { [weak session] _ in session?.nudge(retryRelay: true) }
    return config
  }
}

/// Whether a folder holding only another folder shares its row (file-explorer-compact-folders-preference.ts).
enum CompactFolders {
  private static let key = "orca.fileExplorerCompactFolders"
  static var isOn: Bool {
    get { UserDefaults.standard.bool(forKey: key) }
    set { UserDefaults.standard.set(newValue, forKey: key) }
  }
}
