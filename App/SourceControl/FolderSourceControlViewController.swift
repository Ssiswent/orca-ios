import OrcaCore
import UIKit

/// Source Control of a folder workspace (source-control/folder/MobileFolderSourceControlPanel.tsx): the worktrees
/// attached to it, each leading to its own, or a way to make the first.
final class FolderSourceControlViewController: UITableViewController {
  private enum Read {
    case status(GitStatus)
    case failed
  }

  private let session: HostSession
  private let folderId: String
  private let creator = FolderWorktreeCreator.shared
  private var members: [Worktree] = []
  private var reads: [String: Read] = [:]
  private var repos: [Repo]?
  private var reposFailed = false
  private var loadingRepos = false
  private var wasConnected = false
  private var eventsTask: Task<Void, Never>?
  private lazy var emptyHeader = EmptyHeader()

  /// Source Control for whichever kind of workspace it is.
  static func page(session: HostSession, worktreeId: String) -> UIViewController {
    session.worktree(id: worktreeId)?.isFolderWorkspace == true
      ? FolderSourceControlViewController(session: session, folderId: worktreeId)
      : SourceControlViewController(session: session, worktreeId: worktreeId)
  }

  private init(session: HostSession, folderId: String) {
    self.session = session
    self.folderId = folderId
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var folder: Worktree? { session.worktree(id: folderId) }
  private var canCreate: Bool {
    session.connectionState == .connected && session.status?.supports(HostCapability.createExactName) == true
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "sourceControl.header.title", defaultValue: "Source Control")
    navigationItem.largeTitleDisplayMode = .never
    navigationItem.backButtonTitle = String(localized: "sourceControl.folder.backToFolder", defaultValue: "Back to folder")
    let refresh = UIAction(
      title: String(localized: "sourceControl.header.refresh", defaultValue: "Refresh"), image: Lucide.refreshCw.image(size: 18)
    ) { [weak self] _ in self?.reload() }
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      image: Lucide.ellipsis.image(size: 20, strokeWidth: 2), menu: UIMenu(children: [refresh]))
    navigationItem.rightBarButtonItem?.accessibilityLabel = String(
      localized: "hostScreen.hostScreenHeader.moreActions", defaultValue: "More actions")
    tableView.backgroundColor = Palette.bgBase
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    tableView.refreshControl = UIRefreshControl(
      frame: .zero,
      primaryAction: UIAction { [weak self] _ in
        Task {
          await self?.session.refresh()
          self?.reload()
          self?.refreshControl?.endRefreshing()
        }
      })
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    navigationController?.setToolbarHidden(true, animated: animated)
    reload()
    let events = session.hostEvents()
    eventsTask = Task { [weak self] in
      for await event in events {
        switch event["type"]?.stringValue {
        case "gitStatusChanged":
          let ids = event["worktreeIds"]?.arrayValue?.compactMap(\.stringValue)
          guard let self else { return }
          let moved = members.filter { $0.repoId == event["repoId"]?.stringValue && ids?.contains($0.id) != false }
          try? await Task.sleep(for: .seconds(1))
          moved.forEach { self.read($0) }
        case "reposChanged": self?.loadRepos()
        default: break
        }
      }
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    eventsTask?.cancel()
  }

  override func updateProperties() {
    super.updateProperties()
    navigationItem.subtitle = folder?.displayName
    let connected = session.connectionState == .connected
    if connected, !wasConnected { reload() }
    wasConnected = connected
    let listed = folder.map { Worktree.attached(to: $0, in: session.worktrees) } ?? []
    let known = Set(members.map(\.id))
    members = listed
    if let folder { creator.settle(session, folder: folder, members: members) }
    for member in listed where !known.contains(member.id) { read(member) }
    if listed.isEmpty, repos == nil, !reposFailed { loadRepos() }
    for repo in repos ?? [] { if let folder { _ = creator.isSending(session, folder: folder, repoId: repo.id) } }
    showState()
    tableView.reloadData()
  }

  // MARK: Reads

  private func reload() {
    members.forEach(read)
    if members.isEmpty {
      reposFailed = false
      loadRepos()
    }
  }

  private func read(_ worktree: Worktree) {
    guard session.connectionState == .connected else { return }
    Task { [weak self, session] in
      let read: Read
      do {
        let status = try await session.api.gitStatusSummary(worktreeId: worktree.id)
        read = status.readError == nil ? .status(status) : .failed
      } catch { read = .failed }
      self?.reads[worktree.id] = read
      self?.setNeedsUpdateProperties()
    }
  }

  private func loadRepos() {
    guard canCreate, !loadingRepos, let folder else { return }
    loadingRepos = true
    Task { [weak self, session] in
      let found = try? await session.api.folderRepositories(of: folder)
      guard let self else { return }
      loadingRepos = false
      reposFailed = found == nil
      if let found { repos = found }
      setNeedsUpdateProperties()
    }
  }

  // MARK: States

  private func showState() {
    var page: UIContentUnavailableConfiguration?
    let connected = session.connectionState == .connected
    if folder == nil {
      if !session.hasLiveWorktrees, connected || HomeListState.isReaching(session) {
        page = .loading()
        page?.text = String(localized: "sourceControl.panel.loading", defaultValue: "Loading changes…")
      } else if connected {
        page = .empty()
        page?.image = Lucide.gitBranch.image(size: 32)
        page?.text = String(localized: "sourceControl.panel.unavailableTitle", defaultValue: "Source Control Unavailable")
      }
    }
    if page == nil, members.isEmpty, !connected {
      page = .empty()
      page?.image = Lucide.wifiOff.image(size: 32)
      page?.text = HostConnectionPresentation(session).label
      page?.button = .gray()
      page?.button.title = String(localized: "common.offline.reconnect", defaultValue: "Reconnect")
      page?.buttonProperties.primaryAction = UIAction { [session] _ in session.nudge(retryRelay: true) }
    }
    page?.imageProperties.tintColor = Palette.textMuted
    contentUnavailableConfiguration = page
    let showsEmpty = page == nil && members.isEmpty
    guard showsEmpty != (tableView.tableHeaderView === emptyHeader) || showsEmpty else { return }
    guard showsEmpty else { return tableView.tableHeaderView = nil }
    emptyHeader.onRetry = reposFailed && repos == nil ? { [weak self] in self?.loadRepos() } : nil
    let size = emptyHeader.systemLayoutSizeFitting(
      CGSize(width: tableView.bounds.width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
    emptyHeader.frame = CGRect(x: 0, y: 0, width: tableView.bounds.width, height: size.height)
    tableView.tableHeaderView = emptyHeader
  }

  // MARK: Table

  private var offered: [Repo] { members.isEmpty && canCreate && contentUnavailableConfiguration == nil ? repos ?? [] : [] }

  override func numberOfSections(in tableView: UITableView) -> Int { members.isEmpty && offered.isEmpty ? 0 : 1 }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    members.isEmpty ? offered.count : members.count
  }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    members.isEmpty ? String(localized: "sourceControl.folder.createSection", defaultValue: "Create a worktree") : nil
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    cell.accessoryView = nil
    cell.accessoryType = .none
    cell.accessibilityLabel = nil
    var background = UIBackgroundConfiguration.listCell()
    background.backgroundColor = Palette.bgPanel
    cell.backgroundConfiguration = background
    if members.isEmpty { fill(cell, with: offered[indexPath.row]) } else { fill(cell, with: members[indexPath.row]) }
    return cell
  }

  private func fill(_ cell: UITableViewCell, with worktree: Worktree) {
    var status: GitStatus?
    var failed = false
    switch reads[worktree.id] {
    case .status(let read): status = read
    case .failed: failed = true
    case nil: break
    }
    let sent = worktree.branch.hasPrefix("refs/heads/") ? String(worktree.branch.dropFirst(11)) : worktree.branch
    let branch = status?.headLabel ?? sent
    let ahead = status?.upstream?.ahead ?? 0
    let behind = status?.upstream?.behind ?? 0
    let words = [
      worktree.displayName == branch ? "" : worktree.displayName, branch, ahead > 0 ? "↑\(ahead)" : "", behind > 0 ? "↓\(behind)" : "",
    ]
    var content = UIListContentConfiguration.subtitleCell()
    content.text = session.repo(id: worktree.repoId)?.displayName ?? worktree.repo
    content.secondaryText = words.filter { !$0.isEmpty }.joined(separator: " · ")
    content.secondaryTextProperties.color = Palette.textSecondary
    content.secondaryTextProperties.numberOfLines = 1
    cell.contentConfiguration = content
    let changes = status?.entries.count ?? 0
    let value = failed
      ? String(localized: "sourceControl.folder.statusUnavailable", defaultValue: "Unavailable") : changes > 0 ? "\(changes)" : nil
    if let value {
      let label = TextLabel(value, size: 15, color: Palette.textSecondary)
      let chevron = LucideView(.chevronRight, size: 16, strokeWidth: 2, color: Palette.textMuted)
      let line = UIStackView(arrangedSubviews: [label, chevron])
      line.spacing = Spacing.xs
      line.alignment = .center
      line.frame.size = line.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
      cell.accessoryView = line
    } else {
      cell.accessoryType = .disclosureIndicator
    }
    cell.accessibilityLabel = [content.text, content.secondaryText, value].compactMap { $0 }.joined(separator: ", ")
  }

  private func fill(_ cell: UITableViewCell, with repo: Repo) {
    var content = UIListContentConfiguration.cell()
    content.text = repo.displayName
    content.image = Lucide.folderGit2.image(size: 18, strokeWidth: 1.9)
    content.imageProperties.tintColor = Palette.textSecondary
    cell.contentConfiguration = content
    if let folder, creator.isSending(session, folder: folder, repoId: repo.id) {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      cell.accessoryView = spinner
    } else {
      cell.accessoryView = LucideView(.plus, size: 18, strokeWidth: 2.2, color: Palette.textSecondary)
      cell.accessoryView?.frame.size = CGSize(width: 18, height: 18)
    }
    cell.accessibilityLabel = String(localized: "sourceControl.folder.createIn", defaultValue: "Create a worktree in \(repo.displayName)")
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    Haptics.select()
    tableView.deselectRow(at: indexPath, animated: true)
    guard members.isEmpty else {
      navigationController?.pushViewController(
        SourceControlViewController(session: session, worktreeId: members[indexPath.row].id), animated: true)
      return
    }
    create(in: offered[indexPath.row])
  }

  // MARK: Create

  private func create(in repo: Repo, skippingSetup: Bool = false) {
    guard let folder else { return }
    Task {
      guard let outcome = await creator.create(in: repo.id, of: folder, on: session, skippingSetup: skippingSetup) else { return }
      setNeedsUpdateProperties()
      switch outcome {
      case .created(let name, let warning):
        await session.refresh()
        Toast.shared.show(
          warning
            ?? String(localized: "sourceControl.folder.created", defaultValue: "Created worktree \(name) in \(repo.displayName)"))
      case .maybeCreated:
        Toast.shared.show(
          String(
            localized: "sourceControl.folder.checking",
            defaultValue: "A worktree from \(repo.displayName) may already have been created. Checking the folder…"))
        await session.refresh()
      case .needsForm: if viewIfLoaded?.window != nil { openForm(repo, folder) }
      case .needsSetupChoice: if viewIfLoaded?.window != nil { askAboutSetup(repo) }
      case .failed(let message):
        Toast.shared.show(
          message.isEmpty
            ? String(localized: "sourceControl.folder.createFailed", defaultValue: "Could not create a worktree in \(repo.displayName).")
            : message, kind: .error)
      }
    }
  }

  private func openForm(_ repo: Repo, _ folder: Worktree) {
    let sheet = NewWorkspaceViewController.sheet(
      session: session, projects: [repo], parent: .init(workspaceId: folder.id, name: folder.displayName)
    ) { [weak self] _ in Task { await self?.session.refresh() } }
    present(sheet, animated: true)
  }

  private func askAboutSetup(_ repo: Repo) {
    let alert = UIAlertController(
      title: String(localized: "sourceControl.folder.setupChoiceTitle", defaultValue: "Retry without setup?"),
      message: String(
        localized: "sourceControl.folder.setupChoiceMessage",
        defaultValue:
          "Orca couldn't confirm the last create in \(repo.displayName). Retrying it needs a setup choice; it will be created without running the repository's setup."
      ), preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    alert.addAction(
      UIAlertAction(title: String(localized: "sourceControl.folder.setupChoiceSkip", defaultValue: "Retry without setup"), style: .default) {
        [weak self] _ in self?.create(in: repo, skippingSetup: true)
      })
    present(alert, animated: true)
  }
}

/// "No attached worktrees yet", above the repositories one can be made in.
private final class EmptyHeader: UIView {
  private let retry = UIButton(configuration: .gray())
  var onRetry: (() -> Void)? { didSet { retry.isHidden = onRetry == nil } }

  init() {
    super.init(frame: .zero)
    let icon = LucideView(.gitBranch, size: 32, strokeWidth: 1.8, color: Palette.textMuted)
    let title = TextLabel(
      String(localized: "sourceControl.folder.emptyTitle", defaultValue: "No attached worktrees yet"), size: 17, weight: .semibold)
    let words = TextLabel(
      String(localized: "sourceControl.folder.emptyCopy", defaultValue: "Worktrees created from this workspace will show up here."),
      size: 14, color: Palette.textSecondary, alignment: .center, lines: 0)
    retry.configuration?.title = String(localized: "sourceControl.folder.loadReposRetry", defaultValue: "Load repositories")
    retry.addAction(UIAction { [weak self] _ in self?.onRetry?() }, for: .primaryActionTriggered)
    retry.isHidden = true
    let stack = UIStackView(arrangedSubviews: [icon, title, words, retry])
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = Spacing.sm
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    stack.pin(to: self, insets: UIEdgeInsets(top: 40, left: Spacing.xl, bottom: Spacing.lg, right: Spacing.xl))
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
