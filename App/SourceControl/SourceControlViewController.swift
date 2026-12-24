import OrcaCore
import UIKit

/// Source Control for one workspace (source-control/MobileSourceControlPanel.tsx): Changes and Pull request
/// under the title. Changes holds the branch line (tap to switch branch) with how it stands against its
/// upstream, a paused merge or rebase, the branch's commits, the changed files under Conflicts, Uncommitted
/// and Staged. Pull request holds the branch's PR, its gates toward merge and its description. At the foot sits
/// the one next step: the commit box, push or pull, Create PR, Fix or Resolve with an agent, or Merge. The ⋯
/// menu holds the rarer git actions, then Refresh, then Force Push; on the PR segment, the PR's own actions.
final class SourceControlViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextViewDelegate, CreaseLister {
  private enum Tab: Int { case changes, pr }

  private struct FileSection {
    let id: String
    let title: String
    var entries: [GitStatusEntry] = []
    /// The branch section's files, already committed: read-only.
    var branchFiles: [GitChangedFile] = []
    /// Beside the title ("vs main"), and a line under it when the files can't be shown.
    var meta: String?
    var message: String?
    var count: Int { entries.count + branchFiles.count }
    /// What each row is, whatever else about it changes.
    var rowIds: [String] { entries.map { "\($0.area):\($0.path):\($0.oldPath ?? "")" } + branchFiles.map(\.path) }
  }

  /// The commit area's decision (source-control-primary-action-decision.ts), for the bar and its label.
  private enum Primary: Equatable {
    case commit(enabled: Bool), stageAll, push(Int), pull(Int), sync, publish, forcePush, none
  }

  private let session: HostSession
  private let worktreeId: String
  private var status: GitStatus?
  private var sections: [FileSection] = []
  private var loadError: String?
  /// The git action running now ("commit", "push", a row's path …); one at a time, as the official screen.
  private var busyAction: String?
  /// A commit went through and its status hasn't shown yet.
  private var justCommitted = false
  /// A failed action, shown over the list (over the bar on the PR tab) until the next one.
  private var notice: String?
  /// The commit that failed last, kept until another action or a commit made elsewhere.
  private var commitFailure: CommitFailure?
  private var showsCommitDetails = false
  private var settings = SourceControlSettings()
  /// The project's or the desktop's switch for writing messages with AI.
  private var writesWithAI = true
  /// The PR pushes to a branch this app can't aim a force push at, so only the desktop may.
  private var forcePushBlocked = false
  private var commitMessage = ""
  private var hubTab = Tab.changes
  private let mayHoldSeveral: Bool
  private var loadTask: Task<Void, Never>?
  private lazy var refreshLine = RefreshLine(over: view)
  private var foregroundObserver: NSObjectProtocol?
  private lazy var prController = PullRequestController(session: session, worktreeId: worktreeId)
  private var prObservation: PRObservation?
  private var expandedDescription = false
  /// The base PRs and rebases target, and the branch's commits over it: the commits row and the PR tab's empty state.
  private var baseRef: String?
  private var commitsAhead: Int?
  private var branchCompare: GitBranchCompareSummary?
  private var eventsTask: Task<Void, Never>?
  private var draftKey: String { "orca.commitDraft.\(session.host.id.uuidString).\(worktreeId)" }
  private var compareTask: Task<Void, Never>?
  /// The bases the compare on show was read for; nil while a newer status waits for its own.
  private var comparedBase: BranchBase?
  /// The PR the bases were last resolved with.
  private var comparedReview: ReviewBase?
  private var generatingMessage = false
  private weak var commitsPage: CommitsViewController?

  private let segments = UISegmentedControl()
  private let table = UITableView(frame: .zero, style: .plain)
  private let header = ChangesHeaderView()
  private let cleanState = UIStackView()
  private let prView = UIScrollView()
  private let prStack = UIStackView()
  private let bar = NextStepBar()
  private let stateView = UIView()
  private let feedback = SourceControlFeedbackView()

  /// `showsCheckout`: this checkout's own page even where the workspace holds several.
  init(session: HostSession, worktreeId: String, showsPullRequest: Bool = false, showsCheckout: Bool = false) {
    if showsPullRequest { hubTab = .pr }
    mayHoldSeveral = !showsPullRequest && !showsCheckout
    self.session = session
    self.worktreeId = worktreeId
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit {
    loadTask?.cancel()
    eventsTask?.cancel()
    if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
  }

  func another() -> UIViewController {
    SourceControlViewController(session: session, worktreeId: worktreeId, showsPullRequest: hubTab == .pr, showsCheckout: true)
  }

  private var api: HostAPI { session.api }
  private var busy: Bool { busyAction != nil }
  private var worktree: Worktree? { session.worktree(id: worktreeId) }

  override func viewDidLoad() {
    super.viewDidLoad()
    commitMessage = UserDefaults.standard.string(forKey: draftKey) ?? ""
    view.backgroundColor = Palette.bgBase
    title = String(localized: "sourceControl.header.title", defaultValue: "Source Control")
    navigationItem.subtitle = worktree?.displayName
    navigationItem.largeTitleDisplayMode = .never
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      image: Lucide.ellipsis.image(size: 20),
      menu: UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self] completion in completion(self?.actionsMenu() ?? []) }
      ]))
    navigationItem.rightBarButtonItem?.accessibilityLabel = String(
      localized: "sourceControl.header.moreActions", defaultValue: "More source control actions")

    // Changes / Pull request, under the title like the official NavBar accessory.
    segments.insertSegment(withTitle: String(localized: "sourceControl.hubTab.changes", defaultValue: "Changes"), at: 0, animated: false)
    segments.insertSegment(
      withTitle: String(localized: "sourceControl.hubTab.pullRequest", defaultValue: "Pull request"), at: 1, animated: false)
    segments.selectedSegmentIndex = hubTab.rawValue
    segments.addAction(
      UIAction { [weak self] _ in
        guard let self else { return }
        Haptics.select()
        self.hubTab = Tab(rawValue: self.segments.selectedSegmentIndex) ?? .changes
        self.rebuild()
      }, for: .valueChanged)
    let accessory = UIView()
    accessory.backgroundColor = Palette.bgBase
    segments.translatesAutoresizingMaskIntoConstraints = false
    let border = Hairline()
    accessory.addSubview(border)
    if navigationController is ShelfNavigationController {
      // Below a diff there is half the height: the tabs take the title's place.
      navigationItem.titleView = segments
      navigationItem.subtitle = nil
      segments.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
      border.topAnchor.constraint(equalTo: accessory.topAnchor).isActive = true
    } else {
      accessory.addSubview(segments)
      NSLayoutConstraint.activate([
        segments.topAnchor.constraint(equalTo: accessory.topAnchor, constant: Spacing.sm),
        segments.leadingAnchor.constraint(equalTo: accessory.leadingAnchor, constant: Spacing.md),
        segments.trailingAnchor.constraint(equalTo: accessory.trailingAnchor, constant: -Spacing.md),
        segments.bottomAnchor.constraint(equalTo: border.topAnchor, constant: -Spacing.sm),
      ])
    }
    NSLayoutConstraint.activate([
      border.leadingAnchor.constraint(equalTo: accessory.leadingAnchor),
      border.trailingAnchor.constraint(equalTo: accessory.trailingAnchor),
      border.bottomAnchor.constraint(equalTo: accessory.bottomAnchor),
    ])

    table.backgroundColor = Palette.bgBase
    table.separatorStyle = .none
    table.dataSource = self
    table.delegate = self
    table.keyboardDismissMode = .interactive
    table.sectionHeaderTopPadding = 0
    table.register(GitFileCell.self, forCellReuseIdentifier: GitFileCell.reuseIdentifier)
    table.register(FileSectionHeader.self, forHeaderFooterViewReuseIdentifier: FileSectionHeader.reuseIdentifier)
    let refresh = UIRefreshControl()
    refresh.addAction(UIAction { [weak self] _ in self?.reload(refresh: true) }, for: .valueChanged)
    table.refreshControl = refresh
    let prRefresh = UIRefreshControl()
    prRefresh.addAction(UIAction { [weak self] _ in self?.reload(refresh: true) }, for: .valueChanged)
    prView.refreshControl = prRefresh
    header.branchButton.addAction(UIAction { [weak self] _ in self?.pickBranch() }, for: .touchUpInside)
    header.onOpenCommits = { [weak self] in self?.openCommits() }
    prObservation = prController.observe { [weak self] in self?.prChanged() }

    // Clean: the branch line stays on top, and the clean state sits in the middle of what's left.
    cleanState.addArrangedSubview(LucideView(.circleCheck, size: 28, strokeWidth: 1.8, color: Palette.textMuted))
    cleanState.addArrangedSubview(
      TextLabel(
        String(localized: "sourceControl.content.noChanges", defaultValue: "No changes"), size: Typography.bodySize,
        color: Palette.textSecondary, alignment: .center))
    cleanState.axis = .vertical
    cleanState.alignment = .center
    cleanState.spacing = Spacing.sm
    cleanState.isUserInteractionEnabled = false
    cleanState.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(cleanState)

    prView.alwaysBounceVertical = true
    prStack.axis = .vertical
    prStack.spacing = Spacing.md
    prStack.translatesAutoresizingMaskIntoConstraints = false
    prView.addSubview(prStack)
    NSLayoutConstraint.activate([
      prStack.topAnchor.constraint(equalTo: prView.contentLayoutGuide.topAnchor, constant: Spacing.lg),
      prStack.bottomAnchor.constraint(equalTo: prView.contentLayoutGuide.bottomAnchor, constant: -Spacing.lg),
    ])

    stateView.isHidden = true
    for part in [accessory, feedback, table, prView, stateView, bar] as [UIView] {
      part.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(part)
    }
    view.bringSubviewToFront(cleanState)
    view.bringSubviewToFront(bar)
    NSLayoutConstraint.activate([
      accessory.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      accessory.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      accessory.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      feedback.topAnchor.constraint(equalTo: accessory.bottomAnchor),
      feedback.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      feedback.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      table.topAnchor.constraint(equalTo: feedback.bottomAnchor),
      table.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      table.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      prView.topAnchor.constraint(equalTo: feedback.bottomAnchor),
      prView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      prView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      prView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      prStack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: Spacing.lg),
      prStack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -Spacing.lg),
      stateView.topAnchor.constraint(equalTo: accessory.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      cleanState.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
      cleanState.centerYAnchor.constraint(equalTo: table.centerYAnchor),
      cleanState.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: Spacing.xl),
      bar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      bar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      // The bar rides the keyboard for its commit box.
      bar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
    ])
    view.keyboardLayoutGuide.usesBottomSafeArea = false
    showCheckouts()
    bar.messageView.delegate = self
    prController.onOpenAgent = { [weak self] place in
      guard let self else { return }
      navigationController?.pushViewController(
        SessionViewController(session: session, worktreeId: place.worktreeId, sessionId: place.sessionId, paneKey: place.paneKey),
        animated: true)
    }
    feedback.onFix = { [weak self] in
      guard let self, let failure = commitFailure else { return }
      prController.launchAgent(.fixCommitFailure) { SourceControlPrompts.fixCommit(failure: failure) }
    }
    feedback.onToggleDetails = { [weak self] in
      guard let self else { return }
      showsCommitDetails.toggle()
      updateFeedback()
    }

    foregroundObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.reload() }
    }
    rebuild()
    restore()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    watchGit()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    // The Commits page over this one follows the same reads.
    if commitsPage == nil { eventsTask?.cancel() }
  }

  override func updateProperties() {
    super.updateProperties()
    // Reading it here follows it: rows kept through a drop would otherwise look like they can be acted on.
    let connected = session.connectionState == .connected
    if connected, status == nil || showsKept, loadError != nil { reload() }
    updateFeedback()
  }

  /// A workspace of several repositories opens on the list of them instead.
  private func showCheckouts() {
    guard mayHoldSeveral, session.status?.supports(HostCapability.taskFolders) == true else { return }
    Task { [weak self, session, worktreeId] in
      guard let review = try? await session.api.taskFolderReview(worktreeId: worktreeId), let self,
        let navigation = navigationController, navigation.topViewController === self, presentedViewController == nil
      else { return }
      navigation.setViewControllers(
        navigation.viewControllers.dropLast() + [
          TaskFolderReviewViewController(session: session, worktreeId: worktreeId, review: review)
        ], animated: false)
    }
  }

  /// Commits, staging and checkouts made on the desktop show here as they happen, at most one read a second.
  private func watchGit() {
    eventsTask?.cancel()
    let events = session.hostEvents()
    let worktreeId = worktreeId
    let repoId = worktree?.repoId
    eventsTask = Task { [weak self] in
      for await event in events {
        if event["type"]?.stringValue == "settingsChanged" { self?.readBranchCompare() }
        guard event["type"]?.stringValue == "gitStatusChanged", event["repoId"]?.stringValue == repoId else { continue }
        if let ids = event["worktreeIds"]?.arrayValue, !ids.contains(.string(worktreeId)) { continue }
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled, let self else { return }
        if !busy { reload(background: true) }
      }
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    // A pushed diff shows its own toolbar; this screen has its bar instead.
    navigationController?.setToolbarHidden(true, animated: animated)
    // Coming back is a fresh look: what failed before leaving is over.
    if !busy { notice = nil }
    prController.setLive(hubTab == .pr, for: self)
    reload()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    prController.setLive(false, for: self)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    sizeHeader()
    // The list and the PR body scroll clear of the bar floating over them.
    let inset = bar.isHidden ? view.safeAreaInsets.bottom : bar.frame.height
    for scroll in [table, prView] as [UIScrollView] where scroll.contentInset.bottom != inset + Spacing.lg {
      scroll.contentInset.bottom = inset + Spacing.lg
      scroll.verticalScrollIndicatorInsets.bottom = inset
    }
  }

  private func sizeHeader() {
    let width = table.bounds.width
    guard width > 0 else { return }
    let size = header.systemLayoutSizeFitting(
      CGSize(width: width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
    if table.tableHeaderView !== header || header.frame.size != CGSize(width: width, height: size.height) {
      header.frame = CGRect(x: 0, y: 0, width: width, height: size.height)
      table.tableHeaderView = header
    }
  }

  // MARK: Loading

  /// The changes on screen are not this launch's own read.
  private var showsKept = false
  private var keptPage: String { "git-" + worktreeId }

  /// The changes as they were last read, until the computer answers or while it is away.
  private func restore() {
    guard status == nil, let kept = api.kept(keptPage) else { return }
    Task { [weak self, worktreeId] in
      guard let saved = try? await kept.gitStatus(worktreeId: worktreeId), let self, status == nil else { return }
      status = saved
      showsKept = true
      rebuild()
    }
  }

  /// Reads status, then the branch's PR and how far it is past its base. `refresh` asks the host past its caches.
  private func reload(refresh: Bool = false, background: Bool = false) {
    loadTask?.cancel()
    // The page's own polling is quiet.
    refreshLine.set(status != nil && !background)
    loadTask = Task { [weak self] in
      guard let self else { return }
      do {
        let status = try await api.keeping(keptPage).gitStatus(worktreeId: worktreeId, background: background)
        guard !Task.isCancelled else { return }
        let pushed = (self.status?.upstream?.ahead ?? 0) > 0 && status.upstream?.ahead == 0
        let moved = self.status?.head != status.head || self.status?.branch != status.branch
        // Whether the tree is clean, and how the branch stands with its upstream, decide if Create is offered.
        let standingChanged =
          self.status?.entries.isEmpty != status.entries.isEmpty || self.status?.upstream != status.upstream
        if self.status?.head != status.head { commitFailure = nil }
        self.status = status
        showsKept = false
        loadError = nil
        // A push moves the PR's checks to the pushed head, so the PR is read again then too.
        if refresh || moved || pushed || prController.state == .idle {
          prController.load(branch: status.branch, headSha: status.head, gitStatus: status, refresh: refresh)
        } else if standingChanged {
          prController.rereadEligibility(status)
        }
        readBranchCompare()
        commitsPage?.reload()
      } catch {
        guard !Task.isCancelled else { return }
        loadError =
          (error as? RPCError)?.isUnsupportedMethod == true
          ? String(localized: "sourceControl.loaders.needsNewerOrca", defaultValue: "Source control needs a newer version.")
          : Self.message(error)
        if loadError?.isEmpty == true {
          loadError = String(localized: "sourceControl.loaders.loadFailed", defaultValue: "Unable to load source control")
        }
      }
      refreshLine.set(false)
      table.refreshControl?.endRefreshing()
      prView.refreshControl?.endRefreshing()
      rebuild()
    }
  }

  /// The effective base and the branch's commits over it (`git.branchCompare`).
  private func readBranchCompare() {
    comparedBase = nil
    resolveBranchBase()
  }

  /// The PR names the base when the workspace has none of its own: a stacked PR is compared with the one below it.
  private func resolveBranchBase() {
    compareTask?.cancel()
    let review = reviewBase
    comparedReview = review
    let api = api
    let worktreeId = worktreeId
    let repoId = worktree?.repoId ?? ""
    let upstream = status?.upstream
    let known = settings
    compareTask = Task { [weak self] in
      let settings = await api.sourceControlSettings() ?? known
      let setup = await api.branchSetup(
        worktreeId: worktreeId, repoId: repoId, review: review,
        upstream: upstream?.hasUpstream == true ? upstream?.upstreamName : nil, comparesUpstream: settings.comparesUpstream)
      // A PR that moves no base compares nothing again.
      guard !Task.isCancelled, self?.comparedBase != setup.base else { return }
      let summary = try? await api.gitBranchCompare(worktreeId: worktreeId, base: setup.base)
      guard !Task.isCancelled, let self else { return }
      self.settings = settings
      writesWithAI = setup.writesWithAI ?? settings.writesWithAI
      forcePushBlocked = setup.hasPushTarget
      if comparedBase != nil, comparedBase?.base != setup.base.base { commitsPage?.reload() }
      comparedBase = setup.base
      baseRef = setup.base.base
      commitsAhead = summary?.status == "ready" ? summary?.commitsAhead : nil
      branchCompare = summary
      rebuild()
    }
  }

  private static func message(_ error: Error) -> String {
    PullRequestController.message(error)
  }

  private func rebuild() {
    let shown = sections
    sections = []
    if let status {
      let conflicts = status.entries.filter(\.isConflict).sorted { $0.path < $1.path }
      let rest = status.entries.filter { !$0.isConflict }
      let uncommitted = rest.filter { $0.area != .staged }.sorted { $0.path < $1.path }
      let staged = rest.filter { $0.area == .staged }.sorted { $0.path < $1.path }
      let merging = status.conflictOperation == "merge"
      var groups: [FileSection] = []
      if !conflicts.isEmpty {
        sections.append(
          FileSection(
            id: "conflicts", title: String(localized: "sourceControl.gitStatus.conflicts", defaultValue: "Conflicts"),
            entries: conflicts))
      }
      if !uncommitted.isEmpty {
        groups.append(
          FileSection(
            id: "unstaged", title: String(localized: "sourceControl.gitStatus.uncommitted", defaultValue: "Uncommitted"),
            entries: uncommitted))
      }
      if !staged.isEmpty {
        groups.append(
          FileSection(
            id: "staged",
            title: merging
              ? String(localized: "sourceControl.fileList.mergedCleanly", defaultValue: "Merged cleanly")
              : String(localized: "sourceControl.gitStatus.staged", defaultValue: "Staged"),
            entries: staged))
      }
      sections += settings.stagedFirst ? groups.reversed() : groups
      if let compare = branchCompare, !compare.files.isEmpty || compare.status != "ready" {
        sections.append(
          FileSection(
            id: "branch",
            title: String.localizedStringWithFormat(
              String(localized: "sourceControl.fileList.onThisBranch", defaultValue: "On this branch %1$lld"), compare.files.count),
            branchFiles: compare.files,
            meta: String(
              format: String(localized: "sourceControl.fileList.versusBase", defaultValue: "vs %1$@"), compare.baseName),
            message: compare.status == "ready"
              ? nil
              : compare.errorMessage
                ?? String(localized: "sourceControl.fileRows.committedUnavailable", defaultValue: "Committed changes unavailable.")))
      }
    }
    let ready = status != nil
    header.show(
      branch: status?.headLabel ?? String(localized: "sourceControl.remoteDropdown.statusNoBranch", defaultValue: "No branch"),
      meta: syncMeta, note: pausedNote, busy: busy, readError: status?.readError)
    header.show(commits: commitsAhead ?? 0)
    header.isHidden = !ready
    updateRows(from: shown)
    sizeHeader()
    table.isHidden = hubTab != .changes || !ready
    let isClean = hubTab == .changes && ready && !sections.contains { $0.count > 0 } && status?.isCapped != true
    let wasCommitted = isClean && cleanState.isHidden && justCommitted
    cleanState.isHidden = !isClean
    if isClean { justCommitted = false }
    if wasCommitted { fadeInCleanState() }
    segments.setTitle(
      prController.isGitLab
        ? String(localized: "sourceControl.hubTab.mergeRequest", defaultValue: "Merge request")
        : String(localized: "sourceControl.hubTab.pullRequest", defaultValue: "Pull request"), forSegmentAt: 1)
    prView.isHidden = hubTab != .pr || !ready
    if hubTab == .pr { buildPullRequest() }
    showGate()
    updateBar()
    // The Commits page's Push and Update branch follow what runs here.
    commitsPage?.tableView.reloadData()
    navigationItem.rightBarButtonItem?.isEnabled = ready
  }

  /// A row staged or unstaged fades out where it was and in where it goes (file-row-moves.tsx); many at once just change.
  private func updateRows(from old: [FileSection]) {
    let (was, now) = (old.map(\.id), sections.map(\.id))
    let kept = was.filter(now.contains)
    var (gone, new): ([IndexPath], [IndexPath]) = ([], [])
    var isOrdered = kept == now.filter(was.contains)
    for id in kept {
      let (from, to) = (was.firstIndex(of: id)!, now.firstIndex(of: id)!)
      let (before, after) = (old[from].rowIds, sections[to].rowIds)
      let (beforeSet, afterSet) = (Set(before), Set(after))
      isOrdered = isOrdered && beforeSet.count == before.count && afterSet.count == after.count
        && before.filter(afterSet.contains) == after.filter(beforeSet.contains)
      gone += before.indices.filter { !afterSet.contains(before[$0]) }.map { [from, $0] }
      new += after.indices.filter { !beforeSet.contains(after[$0]) }.map { [to, $0] }
    }
    let goneSections = IndexSet(was.indices.filter { !now.contains(was[$0]) })
    let newSections = IndexSet(now.indices.filter { !was.contains(now[$0]) })
    let moves = gone.count + new.count + goneSections.reduce(0) { $0 + old[$1].count } + newSections.reduce(0) { $0 + sections[$1].count }
    guard isOrdered, moves <= 20, !old.isEmpty, table.window != nil, !table.isHidden, table.numberOfSections == old.count else {
      return table.reloadData()
    }
    if moves > 0 || !goneSections.isEmpty || !newSections.isEmpty {
      table.performBatchUpdates {
        table.deleteRows(at: gone, with: .fade)
        table.deleteSections(goneSections, with: .fade)
        table.insertSections(newSections, with: .fade)
        table.insertRows(at: new, with: .fade)
      }
    }
    for path in table.indexPathsForVisibleRows ?? [] {
      if let cell = table.cellForRow(at: path) as? GitFileCell { configure(cell, at: path) }
    }
    for index in sections.indices { (table.headerView(forSection: index) as? FileSectionHeader).map { configure($0, for: index) } }
  }

  /// A commit that empties the list ends in the clean state coming in.
  private func fadeInCleanState() {
    let isStill = UIAccessibility.isReduceMotionEnabled
    cleanState.alpha = 0
    if !isStill { cleanState.transform = CGAffineTransform(scaleX: 0.96, y: 0.96) }
    UIView.animate(withDuration: isStill ? 0.15 : 0.24, delay: 0, options: .curveEaseOut) { [cleanState] in
      cleanState.alpha = 1
      cleanState.transform = .identity
    }
  }

  /// Loading, or why status can't be read, in place of both tabs.
  private func showGate() {
    stateView.subviews.forEach { $0.removeFromSuperview() }
    guard status == nil else {
      stateView.isHidden = true
      return
    }
    stateView.isHidden = false
    var config: UIContentUnavailableConfiguration
    if loadError != nil, session.connectionState != .connected {
      config = .loading()
      config.text = String(localized: "common.waitingForHost", defaultValue: "Waiting for host…")
      var reconnect = UIButton.Configuration.gray()
      reconnect.title = String(localized: "common.offline.reconnect", defaultValue: "Reconnect")
      config.button = reconnect
      config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.session.nudge(retryRelay: true) }
    } else if let loadError {
      config = .empty()
      config.image = Lucide.gitBranch.image(size: 32)
      config.text = String(localized: "sourceControl.panel.unavailableTitle", defaultValue: "Source Control Unavailable")
      config.secondaryText = loadError
      var retry = UIButton.Configuration.gray()
      retry.title = String(localized: "common.retry", defaultValue: "Retry")
      config.button = retry
      config.buttonProperties.primaryAction = UIAction { [weak self] _ in
        self?.loadError = nil
        self?.rebuild()
        self?.reload()
      }
    } else {
      config = .loading()
      config.text = String(localized: "sourceControl.panel.loading", defaultValue: "Loading changes…")
    }
    let content = UIContentUnavailableView(configuration: config)
    content.translatesAutoresizingMaskIntoConstraints = false
    stateView.addSubview(content)
    content.pin(to: stateView)
  }

  // MARK: Facts

  private var entries: [GitStatusEntry] { status?.entries ?? [] }
  private var stagedCount: Int { entries.filter { $0.area == .staged }.count }
  private var stageablePaths: [String] { entries.filter(\.canStage).map(\.path) }
  private var unstageablePaths: [String] { entries.filter(\.canUnstage).flatMap(\.unstagePaths) }
  private var hasUnresolvedConflicts: Bool { entries.contains { $0.conflictStatus == "unresolved" } }
  private var hasMessage: Bool { !commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  private var hasBranch: Bool { status?.branch != nil }
  private var needsForcePush: Bool { status?.upstream?.needsForcePush == true }
  /// Merged and its branch gone from the remote: publishing would bring it back.
  private var mergedAway: Bool { prController.pr?.state == "merged" && !published }
  private var published: Bool { status?.upstream?.hasUpstream == true }
  private var operation: String? {
    let operation = status?.conflictOperation
    return operation == "unknown" ? nil : operation
  }

  /// Desktop's commit-area decision, the local half; `nextStep` layers the review's steps on it.
  private var primary: Primary {
    guard let status else { return .none }
    if hasUnresolvedConflicts { return .commit(enabled: false) }
    if stagedCount > 0 { return .commit(enabled: hasMessage) }
    if !stageablePaths.isEmpty || status.isCapped { return .stageAll }
    guard let upstream = status.upstream else { return .none }
    guard upstream.hasUpstream else { return hasBranch && !mergedAway ? .publish : .none }
    if upstream.needsForcePush { return .forcePush }
    if upstream.ahead > 0, upstream.behind > 0 { return .sync }
    if upstream.ahead > 0 { return .push(upstream.ahead) }
    if upstream.behind > 0 { return .pull(upstream.behind) }
    return .none
  }

  /// The branch line's trailing note: how it stands against its upstream, or what is paused; `label` is read aloud.
  private var syncMeta: (text: String, label: String)? {
    let paused: String? =
      switch operation {
      case "merge": String(localized: "sourceControl.changesHeader.merging", defaultValue: "Merging")
      case "rebase": String(localized: "sourceControl.changesHeader.rebasing", defaultValue: "Rebasing")
      case "cherry-pick": String(localized: "sourceControl.changesHeader.cherryPicking", defaultValue: "Cherry-picking")
      default: nil
      }
    if let paused {
      let unresolved = entries.filter { $0.conflictStatus == "unresolved" }.count
      guard unresolved > 0 else { return (paused, paused) }
      let text = String(
        format: String(localized: "sourceControl.changesHeader.pausedToResolve", defaultValue: "%1$@ · %2$lld to resolve"),
        paused, unresolved)
      return (text, text)
    }
    guard let upstream = status?.upstream else { return nil }
    if !upstream.hasUpstream {
      let text = String(localized: "sourceControl.changesHeader.notPublished", defaultValue: "Not published")
      return (text, text)
    }
    if upstream.ahead > 0, upstream.behind > 0 {
      return (
        "↑\(upstream.ahead) ↓\(upstream.behind)",
        String(
          format: String(localized: "sourceControl.state.syncStatus", defaultValue: "%1$@ ahead, %2$@ behind"),
          "\(upstream.ahead)", "\(upstream.behind)")
      )
    }
    if upstream.ahead > 0 {
      return (
        "↑\(upstream.ahead)",
        String.localizedStringWithFormat(
          String(localized: "sourceControl.changesHeader.notPushed", defaultValue: "%1$lld not pushed"), upstream.ahead)
      )
    }
    if upstream.behind > 0 {
      return (
        "↓\(upstream.behind)",
        String.localizedStringWithFormat(
          String(localized: "sourceControl.changesHeader.behind", defaultValue: "%1$lld behind"), upstream.behind)
      )
    }
    let text = String(localized: "sourceControl.changesHeader.upToDate", defaultValue: "Up to date")
    return (text, text)
  }

  /// Under the branch line once nothing listed is unresolved: what is left to do elsewhere. A merge finishes from the bar.
  private var pausedNote: String? {
    guard let operation, !hasUnresolvedConflicts else { return nil }
    if status?.isCapped == true {
      return String(
        localized: "sourceControl.changesHeader.conflictsMayRemain",
        defaultValue: "Not every file is listed, so conflicts may remain. Check on your computer.")
    }
    return operation == "merge"
      ? nil
      : String(
        localized: "sourceControl.changesHeader.continueOnComputerShort", defaultValue: "Continue on your computer to finish.")
  }

  // MARK: Next step

  /// The commit area's decision as the next step reads it.
  private var localStep: SourceControlNextStep.Local {
    switch primary {
    case .commit: return .commit
    case .stageAll: return .stage
    case .push, .publish, .forcePush: return .remote(pushOrPublish: true, ready: !busy)
    case .pull, .sync: return .remote(pushOrPublish: false, ready: !busy)
    case .none: return .idle
    }
  }

  /// What Create offers for the branch, from the host's eligibility.
  private var reviewCreation: SourceControlNextStep.Creation {
    guard let eligibility = prController.eligibility, eligibility.isSupported else { return .unavailable }
    if eligibility.needsPush { return .pushAndCreate }
    if eligibility.canCreate { return .create }
    return eligibility.canPrepare(
      stagedCount: stagedCount, hasStageableChanges: !stageablePaths.isEmpty, hasUnresolvedConflicts: hasUnresolvedConflicts,
      upstream: status?.upstream, commitsAhead: commitsAhead) ? .create : .unavailable
  }

  private var reviewInput: SourceControlNextStep.Review {
    switch prController.state {
    case .idle, .loading: return hasBranch ? .loading : .none
    case .none, .error, .blocked: return .none
    case .ready(let pr):
      let checks = prController.checks
      return .github(pr, failedChecks: checks.filter(\.isBroken).count, pendingChecks: PullRequestCheck.summarize(checks).pending)
    }
  }

  /// The one next action (source-control-next-step-decision.ts): local conflicts, the commit box, push or pull,
  /// create a review, then the review's own steps toward merge.
  private var nextStep: SourceControlNextStep {
    SourceControlNextStep.resolve(
      local: localStep, conflictOperation: operation, hasUnresolvedConflicts: hasUnresolvedConflicts,
      hasChangesToCommit: stagedCount > 0 || !stageablePaths.isEmpty, creation: reviewCreation, review: reviewInput)
  }

  private func agentLabel(_ action: SourceControlAgentAction) -> String {
    prController.agentLabel(action) ?? String(localized: "sourceControl.nextStep.genericAgent", defaultValue: "AI")
  }

  /// The one next action at the foot (MobileSourceControlNextStepBar.tsx, mobile-source-control-next-step.ts).
  private func updateBar() {
    updateFeedback()
    guard status != nil else {
      bar.isHidden = true
      return
    }
    let step = nextStep
    let action: SourceControlAgentAction? =
      switch step {
      case .resolveConflicts: .resolveConflicts
      case .fixChecks: .fixChecks
      default: nil
      }
    if let action { prController.loadAgentLabel(action) }
    // Changes shows failures over its list; the PR tab has its own place for the PR's.
    let agentNotice =
      action.flatMap(prController.agentNotice) ?? (hubTab == .changes ? prController.agentNotice(.fixCommitFailure) : nil)
    bar.notice = hubTab == .pr ? notice.map { ($0, true) } ?? agentNotice : agentNotice
    switch step {
    case .commit:
      showComposer()
    case .remote:
      showRemoteStep()
    case .completeMerge:
      bar.showButton(
        label: busyAction == "complete-merge"
          ? String(localized: "sourceControl.branchCard.completingMerge", defaultValue: "Completing…")
          : String(localized: "sourceControl.branchCard.completeMerge", defaultValue: "Complete merge"),
        icon: .check, enabled: !busy, loading: busyAction == "complete-merge", reason: nil
      ) { [weak self] in self?.completeMerge() }
    case .resolveConflicts(let review):
      bar.showButton(
        label: String(format: String(localized: "sourceControl.nextStep.resolveWithAgent", defaultValue: "Resolve with %1$@"), agentLabel(.resolveConflicts)),
        icon: .sparkles, enabled: true, loading: prController.isBusy(.agent), reason: nil
      ) { [weak self] in self?.resolveConflicts(review: review) }
    case .createReview(let pushFirst):
      showCreateReview(pushFirst: pushFirst, enabled: true)
    case .fixChecks(let failed):
      bar.showButton(
        label: String(format: String(localized: "sourceControl.nextStep.fixWithAgent", defaultValue: "Fix with %1$@"), agentLabel(.fixChecks)),
        icon: .sparkles, enabled: true, loading: prController.isBusy(.agent),
        reason: (
          String(localized: "sourceControl.nextStep.cantMergeYet", defaultValue: "Can’t merge yet:"),
          String.localizedStringWithFormat(
            String(localized: "sourceControl.nextStep.checksFailing", defaultValue: "%lld checks failing"), failed)
        )
      ) { [weak self] in
        guard let self else { return }
        prController.launchAgent(.fixChecks, prompt: prController.fixChecksPrompt())
      }
    case .mergeWhenReady(let mergeState, let pending):
      bar.showButton(
        label: String(localized: "sourceControl.nextStep.mergeWhenReady", defaultValue: "Merge when ready"), icon: .gitMerge,
        tone: .secondary, enabled: true, loading: prController.isBusy(.autoMerge),
        reason: (nil, waitingReason(mergeState: mergeState, pending: pending))
      ) { [weak self] in self?.prController.setAutoMerge(true) }
    case .autoMergeOn:
      bar.showAutoMergeOn(loading: prController.isBusy(.autoMerge), enabled: true) { [weak self] in
        self?.prController.setAutoMerge(false)
      }
    case .merge:
      bar.showButton(
        label: prController.pr.flatMap(HostedReviewText.stackMergeLabel)
          ?? Self.mergeLabel(prController.pr?.mergeMethods.defaultMethod ?? "squash"), icon: .gitMerge, tone: .merge,
        enabled: true, loading: prController.isBusy(.merge), reason: nil
      ) { [weak self] in self?.openMergeSheet() }
    case .mergeBlocked("draft") where prController.pr.map(canMarkReady) == true:
      bar.showButton(
        label: String(localized: "pullRequest.prActionsSection.markReadyButton", defaultValue: "Ready for review"), icon: .eye,
        enabled: true, loading: prController.isBusy(.draft), reason: nil
      ) { [weak self] in self?.prController.setDraft(false) }
    case .mergeBlocked(let mergeState):
      bar.showButton(
        label: String(localized: "sourceControl.nextStep.merge", defaultValue: "Merge"), icon: .gitMerge, tone: .merge,
        enabled: false, loading: false,
        reason: (prController.pr.flatMap(HostedReviewText.stackHint)
          ?? Self.mergeStateHint(mergeState, gitLab: prController.isGitLab)).map { (nil, $0) }
      ) {}
    case .merged:
      bar.showMerged(base: prController.pr?.baseRefName)
    case .none:
      // No review and Create is blocked: say why instead of hiding the bar.
      if reviewInput == .none, let eligibility = prController.eligibility, eligibility.isSupported, !eligibility.canCreate {
        showCreateReview(pushFirst: false, enabled: false)
      } else {
        bar.showNothing()
      }
    }
    bar.isHidden = bar.isEmpty && bar.notice == nil
    view.setNeedsLayout()
  }

  /// Over the list, outside its scroll: the lost connection, a failed commit, or what else went wrong.
  private func updateFeedback() {
    let reconnecting = status != nil && session.connectionState != .connected
    let changes = hubTab == .changes && status != nil
    feedback.show(
      reconnecting: reconnecting, failure: changes ? commitFailure : nil, showsDetails: showsCommitDetails,
      fixing: prController.isBusy(.agent), error: changes ? notice ?? prController.error : nil)
  }

  private func showComposer() {
    let primary = primary
    let enabled: Bool = { if case .commit(let enabled) = primary { enabled } else { true } }() && !busy
    // As desktop, the AI button needs something staged; a running generation stays cancelable.
    let generate: (running: Bool, enabled: Bool, action: () -> Void)? =
      writesWithAI && stagedCount > 0 || generatingMessage
      ? (generatingMessage, generatingMessage || (!busy && !hasMessage), { [weak self] in self?.generateCommitMessage() })
      : nil
    bar.showComposer(
      message: stagedCount == 0 ? "" : commitMessage, editable: stagedCount > 0 && !busy && !generatingMessage,
      label: commitLabel, enabled: enabled && !generatingMessage, loading: busyAction == "commit" || busyAction == "stage-all",
      generate: generate
    ) { [weak self] in
      if self?.primary == .stageAll { self?.stageAll() } else { self?.commit() }
    }
  }

  /// The branch's push, pull, sync or publish; nil when it has none.
  private var remoteStep: (label: String, icon: Lucide, id: String, run: () -> Void)? {
    switch primary {
    case .push(let count):
      return (
        String.localizedStringWithFormat(
          String(localized: "sourceControl.primaryAction.pushCommits", defaultValue: "Push %lld commits"), count), .arrowUp, "push",
        { [weak self] in self?.run("push") { try await $0.gitPush(worktreeId: $1) } }
      )
    case .pull(let count):
      return (
        String.localizedStringWithFormat(
          String(localized: "sourceControl.primaryAction.pullCommits", defaultValue: "Pull %lld commits"), count), .arrowDown, "pull",
        { [weak self] in self?.run("pull") { try await $0.gitPull(worktreeId: $1) } }
      )
    case .sync:
      return (
        String(localized: "sourceControl.primaryAction.sync", defaultValue: "Sync"), .arrowDownUp, "sync",
        { [weak self] in self?.sync() }
      )
    case .publish:
      return (
        String(localized: "sourceControl.primaryAction.publishBranch", defaultValue: "Publish Branch"), .arrowUp, "publish",
        { [weak self] in self?.run("publish") { try await $0.gitPush(worktreeId: $1, publish: true) } }
      )
    case .forcePush:
      return (
        String(localized: "sourceControl.primaryAction.forcePush", defaultValue: "Force Push"), .arrowUp, "force-push",
        { [weak self] in self?.forcePush() }
      )
    default:
      return nil
    }
  }

  private var forcePushBlockedReason: String {
    String(
      localized: "sourceControl.primaryAction.forcePushFromDesktop",
      defaultValue: "Force push this pull request's branch from desktop")
  }

  private func forcePush() {
    guard !forcePushBlocked else {
      notice = forcePushBlockedReason
      return updateBar()
    }
    run("force-push") { try await $0.gitPush(worktreeId: $1, forceWithLease: true) }
  }

  private func showRemoteStep() {
    guard let step = remoteStep else { return bar.showNothing() }
    let blocked = primary == .forcePush && forcePushBlocked
    bar.showButton(
      label: step.label, icon: step.icon, enabled: !busy && !blocked, loading: busyAction == step.id,
      reason: blocked ? (nil, forcePushBlockedReason) : nil, action: step.run)
  }

  /// Create pull request, or Push & create when the branch needs a push first; disabled with why when it can't.
  private func showCreateReview(pushFirst: Bool, enabled: Bool) {
    let eligibility = prController.eligibility
    let review = HostedReviewText.review(eligibility?.provider)
    let label =
      pushFirst
      ? String(format: String(localized: "sourceControl.nextStep.pushAndCreateReview", defaultValue: "Push & create %1$@"), review)
      : String(format: String(localized: "sourceControl.nextStep.createReview", defaultValue: "Create %1$@"), review)
    let hint = enabled ? nil : HostedReviewText.block(eligibility?.block ?? .notReady, provider: eligibility?.provider)
    bar.showButton(
      label: label, icon: .gitPullRequest, enabled: enabled && !busy, loading: busyAction == "create-pr",
      reason: hint.map { (nil, $0) }
    ) { [weak self] in self?.createPullRequest() }
  }

  private func waitingReason(mergeState: String, pending: Int) -> String {
    if pending > 0 {
      return String.localizedStringWithFormat(
        String(localized: "sourceControl.nextStep.checksRunning", defaultValue: "%lld checks still running"), pending)
    }
    if mergeState == "review_required" {
      if let reviewer = prController.details?.reviewRequests.first?.login {
        return String(
          format: String(localized: "sourceControl.nextStep.waitingOnReviewer", defaultValue: "Waiting on review from %1$@"), reviewer)
      }
      return String(localized: "sourceControl.nextStep.waitingOnReview", defaultValue: "Waiting on review")
    }
    return Self.mergeStateHint(mergeState, gitLab: prController.isGitLab) ?? ""
  }

  /// Why a PR can't merge yet, in desktop's words (pr-actions-state.ts prMergeStateCopy).
  static func mergeStateHint(_ kind: String, gitLab: Bool) -> String? {
    if gitLab { return gitLabMergeStateHint(kind) }
    return switch kind {
    case "merged": String(localized: "pullRequest.prActionsState.mergedHint", defaultValue: "This pull request is already merged")
    case "closed": String(localized: "pullRequest.prActionsState.closedHint", defaultValue: "This pull request is closed")
    case "draft": String(localized: "pullRequest.prActionsState.draftHint", defaultValue: "This pull request is still a draft")
    case "review_required":
      String(
        localized: "pullRequest.prActionsState.reviewRequiredHint",
        defaultValue: "GitHub requires review approval before this pull request can merge")
    case "changes_requested":
      String(
        localized: "pullRequest.prActionsState.changesRequestedHint", defaultValue: "GitHub reports requested changes on this pull request")
    case "conflicts": String(localized: "pullRequest.prActionsState.conflictsHint", defaultValue: "GitHub reports merge conflicts")
    case "merge_queue", "merge_queue_auto_merge_on":
      String(localized: "pullRequest.prActionsState.mergeQueueHint", defaultValue: "This base branch uses GitHub merge queue")
    case "behind": String(localized: "pullRequest.prActionsState.behindHint", defaultValue: "Update the branch before merging")
    case "blocked":
      String(localized: "pullRequest.prActionsState.blockedHint", defaultValue: "GitHub reports this pull request is blocked")
    case "checking":
      String(
        localized: "pullRequest.prActionsState.checkingHint", defaultValue: "GitHub is still computing this pull request merge status")
    case "merge_status_unavailable":
      String(
        localized: "pullRequest.prActionsState.mergeStatusUnavailableHint", defaultValue: "Merge status is unavailable for this PR")
    default: nil
    }
  }

  private static func gitLabMergeStateHint(_ kind: String) -> String? {
    switch kind {
    case "merged": String(localized: "pullRequest.gitlabMergeState.mergedHint", defaultValue: "This merge request is already merged")
    case "closed": String(localized: "pullRequest.gitlabMergeState.closedHint", defaultValue: "This merge request is closed")
    case "draft": String(localized: "pullRequest.gitlabMergeState.draftHint", defaultValue: "This merge request is still a draft")
    case "conflicts": String(localized: "pullRequest.gitlabMergeState.conflictsHint", defaultValue: "GitLab reports merge conflicts")
    case "review_required":
      String(
        localized: "pullRequest.gitlabMergeState.approvalRequiredHint",
        defaultValue: "GitLab requires approval before this MR can merge")
    case "changes_requested":
      String(
        localized: "pullRequest.gitlabMergeState.changesRequestedHint",
        defaultValue: "A reviewer requested changes on this merge request")
    case "unresolved_threads":
      String(
        localized: "pullRequest.gitlabMergeState.unresolvedThreadsHint",
        defaultValue: "GitLab requires unresolved discussions to be resolved before merge")
    case "checks_must_pass":
      String(
        localized: "pullRequest.gitlabMergeState.checksMustPassHint",
        defaultValue: "GitLab requires the pipeline to succeed before this MR can merge")
    case "checks_running": String(localized: "pullRequest.gitlabMergeState.checksRunningHint", defaultValue: "The pipeline is still running")
    case "behind": String(localized: "pullRequest.prActionsState.behindHint", defaultValue: "Update the branch before merging")
    case "blocked":
      String(localized: "pullRequest.gitlabMergeState.blockedHint", defaultValue: "GitLab reports this merge request is blocked")
    case "checking":
      String(
        localized: "pullRequest.gitlabMergeState.checkingHint", defaultValue: "GitLab is still computing this merge request status")
    case "unreported":
      String(localized: "pullRequest.gitlabMergeState.unreportedHint", defaultValue: "GitLab has not reported a final merge status")
    default: nil
    }
  }

  static func mergeLabel(_ method: String) -> String {
    switch method {
    case "merge": String(localized: "pullRequest.prActionsState.methodMerge", defaultValue: "Create merge commit")
    case "rebase": String(localized: "pullRequest.prActionsState.methodRebase", defaultValue: "Rebase and merge")
    default: String(localized: "pullRequest.prActionsState.methodSquash", defaultValue: "Squash and merge")
    }
  }


  private var commitLabel: String {
    if primary == .stageAll { return String(localized: "sourceControl.primaryAction.stageAll", defaultValue: "Stage all") }
    return stagedCount > 0
      ? String.localizedStringWithFormat(
        String(localized: "sourceControl.primaryAction.commitFiles", defaultValue: "Commit %lld files"), stagedCount)
      : String(localized: "sourceControl.primaryAction.commit", defaultValue: "Commit")
  }

  // MARK: Menus

  /// The ⋯ menu (mobile-source-control-actions.ts): commit-and-send, the remote actions, Switch branch and commits, then
  /// Refresh, then Force Push and Abort in red. An action that can't run now is left out; they all grey while one runs.
  private func actionsMenu() -> [UIMenuElement] {
    if hubTab == .pr { return pullRequestMenu() }
    let upstream = status?.upstream
    let ahead = upstream?.ahead ?? 0
    let behind = upstream?.behind ?? 0
    let canCommit = stagedCount > 0 && hasMessage && !hasUnresolvedConflicts
    func action(
      _ title: String, _ icon: Lucide, status: String? = nil, attributes: UIMenuElement.Attributes = [],
      enabled: Bool = true, _ handler: @escaping () -> Void
    ) -> UIAction {
      UIAction(
        title: title, subtitle: status, image: icon.image(size: 18),
        attributes: attributes.union(busy || !enabled ? .disabled : [])
      ) { _ in handler() }
    }
    var commits: [UIMenuElement] = []
    if canCommit, hasBranch {
      if !needsForcePush {
        commits.append(
          action(String(localized: "sourceControl.commitDropdown.commitPush", defaultValue: "Commit & Push"), .arrowUp) {
            [weak self] in self?.commit(then: "push")
          })
      } else if !forcePushBlocked {
        commits.append(
          action(
            String(localized: "sourceControl.commitDropdown.commitForcePush", defaultValue: "Commit & force push"), .arrowUp
          ) { [weak self] in self?.commit(then: "force-push") })
      }
      if published, !needsForcePush {
        commits.append(
          action(String(localized: "sourceControl.commitDropdown.commitSync", defaultValue: "Commit & Sync"), .arrowDownUp) {
            [weak self] in self?.commit(then: "sync")
          })
      }
    }
    var remote: [UIMenuElement] = []
    if hasBranch, published, ahead > 0, !needsForcePush {
      remote.append(
        action(String(localized: "sourceControl.remoteDropdown.push", defaultValue: "Push"), .arrowUp, status: "↑\(ahead)") {
          [weak self] in self?.run("push") { try await $0.gitPush(worktreeId: $1) }
        })
    }
    if hasBranch, upstream != nil, !published, !mergedAway {
      remote.append(
        action(
          String(localized: "sourceControl.remoteDropdown.publishBranch", defaultValue: "Publish Branch"), .cloudUpload,
          status: String(localized: "sourceControl.remoteDropdown.statusSetsUpstream", defaultValue: "Sets upstream")
        ) { [weak self] in self?.run("publish") { try await $0.gitPush(worktreeId: $1, publish: true) } })
    }
    remote.append(
      action(
        String(localized: "sourceControl.remoteDropdown.fetch", defaultValue: "Fetch"), .download,
        status: String(localized: "sourceControl.remoteDropdown.fetchTitle", defaultValue: "Fetch from remote without merging")
      ) { [weak self] in self?.run("fetch") { try await $0.gitFetch(worktreeId: $1) } })
    if hasBranch, published, !needsForcePush {
      if behind > 0 {
        remote += [
          action(String(localized: "sourceControl.remoteDropdown.pull", defaultValue: "Pull"), .arrowDown, status: "↓\(behind)") {
            [weak self] in self?.run("pull") { try await $0.gitPull(worktreeId: $1) }
          },
          action(
            String(localized: "sourceControl.remoteDropdown.fastForward", defaultValue: "Fast-forward"), .arrowDown,
            status: ahead > 0
              ? String(localized: "sourceControl.remoteDropdown.statusMayFail", defaultValue: "May fail") : "↓\(behind)"
          ) { [weak self] in self?.run("fast-forward") { try await $0.gitFastForward(worktreeId: $1) } },
        ]
      }
      if ahead > 0 || behind > 0 {
        remote.append(
          action(
            String(localized: "sourceControl.remoteDropdown.sync", defaultValue: "Sync"), .arrowDownUp,
            status: "↓\(behind) ↑\(ahead)"
          ) { [weak self] in self?.sync() })
      }
    }
    // Only a remote base can be fetched and rebased onto.
    if hasBranch, operation == nil, let base = baseRef.map(Self.rebaseLabel), base.contains("/") {
      remote.append(
        action(
          String(
            format: String(localized: "sourceControl.remoteDropdown.rebaseFromNamedBase", defaultValue: "Rebase from %1$@"), base),
          .gitBranch,
          status: entries.isEmpty
            ? nil : String(localized: "sourceControl.remoteDropdown.statusStashFirst", defaultValue: "Stash first")
        ) { [weak self] in self?.rebase() })
    }
    let branch: [UIMenuElement] = [
      action(String(localized: "sourceControl.actions.switchBranch", defaultValue: "Switch branch"), .gitBranch) { [weak self] in
        self?.pickBranch()
      },
      action(String(localized: "sourceControl.actions.openCommits", defaultValue: "Open commits"), .history) { [weak self] in
        self?.openCommits()
      },
    ]
    let refresh = action(String(localized: "pullRequest.menu.refresh", defaultValue: "Refresh"), .refreshCw) { [weak self] in
      self?.reload(refresh: true)
    }
    let upToDate = String(localized: "sourceControl.remoteDropdown.statusUpToDate", defaultValue: "Up to date")
    var destructive: [UIMenuElement] = [
      action(
        String(localized: "sourceControl.remoteDropdown.forcePush", defaultValue: "Force Push"), .arrowUp,
        status: !hasBranch
          ? String(
            localized: "sourceControl.remoteDropdown.checkOutBranchToForcePush",
            defaultValue: "Check out a branch before force pushing commits")
          : forcePushBlocked
          ? forcePushBlockedReason
          : behind > 0
          ? String(format: String(localized: "sourceControl.remoteDropdown.statusReplaces", defaultValue: "Replaces ↓%1$@"), "\(behind)")
          : ahead > 0 ? "↑\(ahead)" : upToDate,
        attributes: .destructive, enabled: hasBranch && !forcePushBlocked
      ) { [weak self] in self?.forcePush() }
    ]
    if let operation, operation == "merge" || operation == "rebase" {
      let title =
        busyAction == "abort"
        ? String(localized: "sourceControl.conflictAbort.aborting", defaultValue: "Aborting…")
        : operation == "rebase"
        ? String(localized: "sourceControl.conflictAbort.abortRebase", defaultValue: "Abort rebase")
        : String(localized: "sourceControl.conflictAbort.abortMerge", defaultValue: "Abort merge")
      destructive.append(action(title, .circleX, attributes: .destructive) { [weak self] in self?.abort(operation) })
    }
    return [commits, remote, branch, [refresh], destructive].filter { !$0.isEmpty }
      .map { UIMenu(options: .displayInline, children: $0) }
  }

  /// `refs/remotes/origin/main` as the menu names it.
  private static func rebaseLabel(_ ref: String) -> String {
    ref.replacingOccurrences(of: "^refs/remotes/", with: "", options: .regularExpression)
      .replacingOccurrences(of: "^remotes/", with: "", options: .regularExpression)
  }

  /// The PR segment's ⋯ menu (use-pr-tab-menu.ts): the web, then edits that don't compete with Merge, then
  /// Refresh, Unlink and Close in red. Without a PR, only Refresh.
  private func pullRequestMenu() -> [UIMenuElement] {
    let refresh = UIAction(
      title: String(localized: "pullRequest.menu.refresh", defaultValue: "Refresh"), image: Lucide.refreshCw.image(size: 18)
    ) { [weak self] _ in self?.reload(refresh: true) }
    guard let pr = prController.pr else { return [refresh] }
    var web: [UIMenuElement] = []
    if let url = URL(string: pr.url), !pr.url.isEmpty {
      web.append(
        UIAction(
          title: pr.isGitLab
            ? String(localized: "pullRequest.menu.openOnGitLab", defaultValue: "Open on GitLab")
            : String(localized: "pullRequest.menu.openOnGitHub", defaultValue: "Open on GitHub"),
          image: Lucide.externalLink.image(size: 18)
        ) { _ in UIApplication.shared.open(url) })
      web.append(
        UIAction(title: String(localized: "pullRequest.menu.copyLink", defaultValue: "Copy link"), image: Lucide.link.image(size: 18)) { _ in
          UIPasteboard.general.url = url
          UINotificationFeedbackGenerator().notificationOccurred(.success)
        })
    }
    var edit: [UIMenuElement] = []
    if pr.isOpen {
      edit.append(
        UIAction(title: String(localized: "pullRequest.menu.editTitle", defaultValue: "Edit title"), image: Lucide.pencil.image(size: 18)) {
          [weak self] _ in self?.editTitle()
        })
    }
    if pr.stack == nil, PullRequestMergeState(pr).autoMergeAction != nil {
      let on = pr.autoMergeEnabled == true
      edit.append(
        UIAction(
          title: String(localized: "pullRequest.menu.autoMerge", defaultValue: "Auto-merge"), image: Lucide.gitMerge.image(size: 18),
          attributes: prController.isBusy(.autoMerge) ? .disabled : [], state: on ? .on : .off
        ) { [weak self] _ in self?.prController.setAutoMerge(!on) })
    }
    if pr.state == "draft", canMarkReady(pr) {
      edit.append(
        UIAction(
          title: String(localized: "pullRequest.prActionsSection.markReadyButton", defaultValue: "Ready for review"),
          image: Lucide.eye.image(size: 18)
        ) { [weak self] _ in self?.prController.setDraft(false) })
    } else if pr.state == "open", !pr.isGitLab, session.status?.supports(HostCapability.markPullRequestDraft) == true {
      edit.append(
        UIAction(
          title: String(localized: "pullRequest.menu.markDraft", defaultValue: "Mark as draft"),
          image: Lucide.gitPullRequestDraft.image(size: 18)
        ) { [weak self] _ in self?.prController.setDraft(true) })
    }
    var manage: [UIMenuElement] = [refresh]
    // GitLab has no way to keep branch discovery from finding it again, so only a link the user made comes off.
    if !pr.isGitLab || prController.linkedPR != nil {
      manage.append(
        UIAction(
          title: String(localized: "pullRequest.menu.unlink", defaultValue: "Unlink from workspace"),
          image: Lucide.unlink.image(size: 18), attributes: prController.isBusy(.unlink) ? .disabled : []
        ) { [weak self] _ in self?.confirmPullRequest(.unlink) })
    }
    if pr.isOpen {
      manage.append(
        UIAction(
          title: pr.isGitLab
            ? String(localized: "pullRequest.menu.closeMr", defaultValue: "Close merge request")
            : String(localized: "pullRequest.menu.close", defaultValue: "Close pull request"),
          image: Lucide.gitPullRequestClosed.image(size: 18), attributes: .destructive
        ) { [weak self] _ in self?.confirmPullRequest(.close) })
    } else if pr.state == "closed" {
      manage.append(
        UIAction(
          title: pr.isGitLab
            ? String(localized: "pullRequest.menu.reopenMr", defaultValue: "Reopen merge request")
            : String(localized: "pullRequest.prActionsSection.reopenAccessibilityLabel", defaultValue: "Reopen pull request"),
          image: Lucide.gitPullRequest.image(size: 18)
        ) { [weak self] _ in self?.confirmPullRequest(.reopen) })
    }
    return [web, edit, manage].filter { !$0.isEmpty }.map { UIMenu(options: .displayInline, children: $0) }
  }

  private func canMarkReady(_ pr: PullRequestInfo) -> Bool {
    session.status?.supports(pr.isGitLab ? HostCapability.markMergeRequestReady : HostCapability.markPullRequestReady) == true
  }

  /// Switch branch: the local branches with a search, over this screen.
  private func pickBranch() {
    guard !busy else { return }
    let picker = BranchPickerViewController(api: api, worktreeId: worktreeId) { [weak self] name in
      self?.run("checkout") { try await $0.gitCheckout(worktreeId: $1, branch: name) }
    }
    let navigation = UINavigationController(rootViewController: picker)
    navigation.sheetPresentationController?.detents = [.medium(), .large()]
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    present(navigation, animated: true)
  }

  // MARK: Actions

  /// Runs one git call as `id`, then reads status again; a failure shows over the bar.
  private func run(_ id: String, _ body: @escaping (HostAPI, String) async throws -> Void) {
    guard !busy else { return }
    guard session.connectionState == .connected else {
      notice = String(localized: "common.waitingForHost", defaultValue: "Waiting for host…")
      return updateBar()
    }
    busyAction = id
    notice = nil
    commitFailure = nil
    showsCommitDetails = false
    rebuild()
    let api = api
    let worktreeId = worktreeId
    Task { [weak self] in
      var failure: String?
      var refusedCommit: CommitFailure?
      do {
        try await body(api, worktreeId)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
      } catch {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        refusedCommit = error as? CommitFailure
        if error is StageAllNeedsNewerHost {
          failure = String(
            localized: "sourceControl.content.stageAllNeedsNewerOrca",
            defaultValue: "Staging all changes needs a newer version. Nothing was staged.")
        } else if refusedCommit == nil {
          failure = Self.message(error)
        }
      }
      guard let self else { return }
      justCommitted = busyAction?.hasPrefix("commit") == true && failure == nil && refusedCommit == nil
      busyAction = nil
      notice = failure
      commitFailure = refusedCommit
      rebuild()
      reload()
    }
  }

  private func stageAll() {
    if status?.isCapped == true {
      return run("stage-all") { try await $0.gitStageEverything(worktreeId: $1) }
    }
    let paths = stageablePaths
    guard !paths.isEmpty else { return }
    run("stage-all") { try await $0.gitStage(worktreeId: $1, paths: paths) }
  }

  private func unstageAll() {
    let paths = unstageablePaths
    guard !paths.isEmpty else { return }
    run("unstage-all") { try await $0.gitUnstage(worktreeId: $1, paths: paths) }
  }

  private func sync() {
    run("sync") { try await $0.gitSync(worktreeId: $1) }
  }

  private func completeMerge() {
    let failed = String(localized: "sourceControl.conflictActions.completeMergeFailed", defaultValue: "Complete merge failed")
    run("complete-merge") {
      do {
        try await $0.gitConflictOperation("git.completeMerge", worktreeId: $1)
      } catch let error as GitActionFailure {
        throw GitActionFailure(message: error.message ?? failed)
      }
    }
  }

  /// Settles one conflicted file; when the last one is settled, the bar offers to complete the merge.
  private func resolve(_ entry: GitStatusEntry, _ resolution: GitStatusEntry.ConflictResolution) {
    let needsNewerHost = String(
      localized: "sourceControl.conflictActions.needsNewerHost",
      defaultValue: "Update Orca on the computer running this workspace to resolve merge conflicts from your phone.")
    run("resolve:\(entry.path)") {
      do {
        try await $0.gitResolveConflict(worktreeId: $1, path: entry.path, resolution: resolution)
      } catch let error as RPCError where ["method_not_found", "forbidden"].contains(error.code) {
        throw GitActionFailure(message: needsNewerHost)
      }
    }
  }

  private func abort(_ operation: String) {
    let rebase = operation == "rebase"
    let alert = UIAlertController(
      title: rebase
        ? String(localized: "sourceControl.conflictAbort.confirmRebaseTitle", defaultValue: "Abort the rebase?")
        : String(localized: "sourceControl.conflictAbort.confirmMergeTitle", defaultValue: "Abort the merge?"),
      message: String(
        localized: "sourceControl.conflictAbort.confirmMessage",
        defaultValue: "The branch goes back to where it was, and the resolved files are lost."),
      preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    alert.addAction(
      UIAlertAction(
        title: rebase
          ? String(localized: "sourceControl.conflictAbort.abortRebase", defaultValue: "Abort rebase")
          : String(localized: "sourceControl.conflictAbort.abortMerge", defaultValue: "Abort merge"), style: .destructive
      ) { [weak self] _ in
        // The desktop may have finished it while this asked.
        guard let self, self.operation == operation else { return }
        run("abort") {
          try await $0.gitConflictOperation(rebase ? "git.abortRebase" : "git.abortMerge", worktreeId: $1)
        }
      })
    present(alert, animated: true)
  }

  /// Commits what's staged; `then` sends it on ("push" or "sync") once the commit landed.
  private func commit(then next: String? = nil) {
    let message = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !message.isEmpty, stagedCount > 0 else { return }
    view.endEditing(true)
    let staged = entries.filter { $0.area == .staged }
    run(next.map { "commit-\($0)" } ?? "commit") { [weak self] api, worktreeId in
      let outcome = try await api.gitCommit(worktreeId: worktreeId, message: message)
      guard outcome.success else { throw CommitFailure(error: outcome.error ?? "", message: message, staged: staged) }
      await MainActor.run { self?.clearCommitMessage(committed: message) }
      if next == "sync" { try await api.gitSync(worktreeId: worktreeId) }
      if next == "push" { try await api.gitPush(worktreeId: worktreeId) }
      if next == "force-push" { try await api.gitPush(worktreeId: worktreeId, forceWithLease: true) }
    }
  }

  /// The box empties only if it still holds what was committed: the next message may be started already.
  private func clearCommitMessage(committed: String) {
    guard commitMessage.trimmingCharacters(in: .whitespacesAndNewlines) == committed else { return }
    commitMessage = ""
    UserDefaults.standard.removeObject(forKey: draftKey)
  }

  private func stage(_ entry: GitStatusEntry) {
    run(entry.path) { try await $0.gitStage(worktreeId: $1, path: entry.path) }
  }

  private func unstage(_ entry: GitStatusEntry) {
    run(entry.path) { try await $0.gitUnstage(worktreeId: $1, paths: entry.unstagePaths) }
  }

  private func confirmDiscard(_ entry: GitStatusEntry) {
    let alert = UIAlertController(
      title: String(localized: "sourceControl.modals.discardTitle", defaultValue: "Discard Change"),
      message: String(
        format: String(
          localized: "sourceControl.modals.discardConfirmMessage",
          defaultValue: "Discard changes to \"%1$@\"? This cannot be undone."), entry.path),
      preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    alert.addAction(
      UIAlertAction(
        title: String(localized: "sourceControl.modals.discardButton", defaultValue: "Discard"), style: .destructive
      ) { [weak self] _ in self?.run(entry.path) { try await $0.gitDiscard(worktreeId: $1, path: entry.path) } })
    present(alert, animated: true)
  }

  private func open(_ entry: GitStatusEntry) {
    guard entry.canOpen, !busy else { return }
    let section = sections.first { $0.entries.contains(entry) }
    navigationController?.pushViewController(
      GitDiffViewController(
        session: session, worktreeId: worktreeId, items: (section?.entries ?? []).filter(\.canOpen).map(GitDiffItem.change),
        open: .change(entry), pullRequest: prController), animated: true)
  }

  private func open(_ file: GitChangedFile, line: Int? = nil) {
    guard let compare = branchCompare, compare.canOpenFiles else { return }
    navigationController?.pushViewController(
      GitDiffViewController(
        session: session, worktreeId: worktreeId, items: compare.files.map(GitDiffItem.branch), open: .branch(file),
        comparison: .branch(compare), pullRequest: prController, line: line), animated: true)
  }

  // MARK: Pull request

  private func openPullRequestComments() {
    push { controller in
      PullRequestCommentsViewController(controller: controller) { [weak self] path, line in
        guard let self else { return }
        guard let file = branchCompare?.files.first(where: { $0.path == path }), branchCompare?.canOpenFiles == true else {
          return Toast.shared.show(
            String(localized: "session.diffReviewLoaders.committedDiffUnavailable", defaultValue: "Committed diff is unavailable"),
            kind: .error)
        }
        open(file, line: line)
      }
    }
  }

  /// The PR segment (MobilePrTabBody): the branch's PR with its gates, changes and description, or the empty state.
  private func buildPullRequest() {
    let ahead: (count: Int, base: String)? =
      commitsAhead.flatMap { count in baseRef.map { (count, Self.rebaseLabel($0)) } }
    PullRequestTabContent(
      controller: prController, branch: status?.branch, commitsAhead: ahead,
      openChecks: { [weak self] in self?.push { PullRequestChecksViewController(controller: $0) } },
      openComments: { [weak self] in self?.openPullRequestComments() },
      openReviewers: { [weak self] in self?.push { PullRequestReviewersViewController(controller: $0) } },
      openChanges: { [weak self] in self?.selectTab(.changes) },
      editDescription: { [weak self] in self?.editDescription() },
      linkPullRequest: { [weak self] in self?.linkPullRequest() },
      retry: { [weak self] in self?.reload(refresh: true) }
    ).build(into: prStack, expandedDescription: expandedDescription) { [weak self] in
      guard let self else { return }
      expandedDescription.toggle()
      buildPullRequest()
    }
  }

  private func push(_ make: (PullRequestController) -> UIViewController) {
    Haptics.select()
    navigationController?.pushViewController(make(prController), animated: true)
  }

  private func selectTab(_ tab: Tab) {
    hubTab = tab
    segments.selectedSegmentIndex = tab.rawValue
    prController.setLive(tab == .pr, for: self)
    rebuild()
  }

  /// The PR read moved on: its tab, the bar, and the menu.
  private var reviewBase: ReviewBase? { prController.pr.map { ReviewBase(state: $0.state, baseRefName: $0.baseRefName) } }

  private func prChanged() {
    if status != nil, !showsKept, reviewBase != comparedReview { resolveBranchBase() }
    if hubTab == .pr { buildPullRequest() }
    updateBar()
  }

  /// Links a PR by number or GitHub URL (MobileLinkPrForm.tsx); an issue URL is not a PR link.
  private func linkPullRequest() {
    let gitLab = prController.isGitLab
    let alert = UIAlertController(
      title: gitLab
        ? String(localized: "pullRequest.linkMrForm.title", defaultValue: "Link existing merge request")
        : String(localized: "pullRequest.linkPrForm.title", defaultValue: "Link existing pull request"),
      message: gitLab
        ? String(localized: "pullRequest.linkMrForm.referenceLabel", defaultValue: "MR number or GitLab URL")
        : String(localized: "pullRequest.linkPrForm.referenceLabel", defaultValue: "PR number or GitHub URL"),
      preferredStyle: .alert)
    let link = UIAlertAction(
      title: gitLab
        ? String(localized: "pullRequest.linkMrForm.linkButton", defaultValue: "Link merge request")
        : String(localized: "pullRequest.linkPrForm.linkButton", defaultValue: "Link pull request"), style: .default
    ) { [weak self, weak alert] _ in
      guard let self, let number = Self.pullRequestNumber(alert?.textFields?.first?.text ?? "", gitLab: gitLab) else { return }
      Task {
        if !(await self.prController.link(number)) { self.updateBar() }
        self.reload(refresh: true)
      }
    }
    link.isEnabled = false
    alert.addTextField { field in
      field.placeholder =
        gitLab
        ? String(
          localized: "pullRequest.linkMrForm.referencePlaceholder",
          defaultValue: "!123 or https://gitlab.com/group/project/-/merge_requests/123")
        : String(
          localized: "pullRequest.linkPrForm.referencePlaceholder", defaultValue: "#123 or https://github.com/owner/repo/pull/123")
      field.autocapitalizationType = .none
      field.autocorrectionType = .no
      field.keyboardType = .URL
      field.addAction(
        UIAction { [weak field] _ in link.isEnabled = Self.pullRequestNumber(field?.text ?? "", gitLab: gitLab) != nil }, for: .editingChanged)
    }
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    alert.addAction(link)
    present(alert, animated: true)
  }

  /// `#123` (`!123` on GitLab), `123`, or the review's URL on any host; nil for anything else.
  static func pullRequestNumber(_ input: String, gitLab: Bool = false) -> Int? {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.range(of: gitLab ? "^!?\\d+$" : "^#?\\d+$", options: .regularExpression) != nil {
      return Int(text.trimmingCharacters(in: CharacterSet(charactersIn: "#!"))).flatMap { $0 > 0 ? $0 : nil }
    }
    guard let url = URL(string: text), url.scheme?.hasPrefix("http") == true else { return nil }
    let parts = url.path.split(separator: "/")
    guard let kind = parts.lastIndex(of: gitLab ? "merge_requests" : "pull"), kind >= 2, parts.count > kind + 1 else { return nil }
    return Int(parts[kind + 1]).flatMap { $0 > 0 ? $0 : nil }
  }

  private func editTitle() {
    guard let pr = prController.pr else { return }
    let sheet = PullRequestTextSheet(
      title: String(localized: "pullRequest.editSheet.title", defaultValue: "Edit title"), initial: pr.title,
      submitTitle: String(localized: "common.save", defaultValue: "Save"), singleLine: true
    ) { [weak self] title in
      guard let self else { return nil }
      return await prController.updateTitle(title) ? nil : prController.error
    }
    PullRequestDraftStore.attach(to: sheet, pr: pr, field: "title")
    present(sheet.presented(), animated: true)
  }

  private func editDescription() {
    guard prController.pr != nil else { return }
    let sheet = PullRequestTextSheet(
      title: String(localized: "pullRequest.editSheet.description", defaultValue: "Edit description"),
      initial: prController.details?.body ?? "", submitTitle: String(localized: "common.save", defaultValue: "Save"),
      allowsEmpty: true
    ) { [weak self] body in
      guard let self else { return nil }
      return await prController.updateBody(body) ? nil : prController.error
    }
    PullRequestDraftStore.attach(to: sheet, pr: prController.pr, field: "body")
    present(sheet.presented(), animated: true)
  }

  private enum PullRequestConfirm { case close, reopen, unlink }

  /// Close, Reopen and Unlink ask first (MobilePrTabSheets.tsx PrTabConfirm).
  private func confirmPullRequest(_ kind: PullRequestConfirm) {
    guard let pr = prController.pr else { return }
    let number = "\(pr.number)"
    let (title, message, button, style): (String, String, String, UIAlertAction.Style) =
      switch kind {
      case .close:
        (
          pr.isGitLab
            ? String(localized: "pullRequest.prActionsSection.closeMrConfirmTitle", defaultValue: "Close merge request?")
            : String(localized: "pullRequest.prActionsSection.closeConfirmTitle", defaultValue: "Close pull request?"),
          String(
            format: pr.isGitLab
              ? String(
                localized: "pullRequest.prActionsSection.closeMrConfirmMessage", defaultValue: "!%1$@ will be closed without merging.")
              : String(
                localized: "pullRequest.prActionsSection.closeConfirmMessage", defaultValue: "#%1$@ will be closed without merging."),
            number),
          String(localized: "common.close", defaultValue: "Close"), .destructive
        )
      case .reopen:
        (
          pr.isGitLab
            ? String(localized: "pullRequest.prActionsSection.reopenMrConfirmTitle", defaultValue: "Reopen merge request?")
            : String(localized: "pullRequest.prActionsSection.reopenConfirmTitle", defaultValue: "Reopen pull request?"),
          String(
            format: pr.isGitLab
              ? String(localized: "pullRequest.prActionsSection.reopenMrConfirmMessage", defaultValue: "!%1$@ will be reopened.")
              : String(localized: "pullRequest.prActionsSection.reopenConfirmMessage", defaultValue: "#%1$@ will be reopened."), number),
          String(localized: "pullRequest.prActionsSection.reopenButton", defaultValue: "Reopen"), .default
        )
      case .unlink:
        (
          pr.isGitLab
            ? String(localized: "pullRequest.tab.unlinkMrConfirmTitle", defaultValue: "Unlink merge request?")
            : String(localized: "pullRequest.tab.unlinkConfirmTitle", defaultValue: "Unlink pull request?"),
          String(
            format: pr.isGitLab
              ? String(
                localized: "pullRequest.tab.unlinkMrConfirmMessage",
                defaultValue: "!%1$@ stays open on GitLab; this workspace stops tracking it.")
              : String(
                localized: "pullRequest.tab.unlinkConfirmMessage",
                defaultValue: "#%1$@ stays open on GitHub; this workspace stops tracking it."),
            number),
          String(localized: "pullRequest.prActionsSection.unlinkButton", defaultValue: "Unlink"), .destructive
        )
      }
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    alert.addAction(
      UIAlertAction(title: button, style: style) { [weak self] _ in
        guard let self else { return }
        switch kind {
        case .close: prController.setOpen(false)
        case .reopen: prController.setOpen(true)
        case .unlink: prController.unlink()
        }
      })
    present(alert, animated: true)
  }

  /// The repo's merge methods, its default first (MobilePrTabSheets.tsx PrMergeSheet); a pick merges the head
  /// the sheet opened on.
  private func openMergeSheet() {
    guard let pr = prController.pr else { return }
    let sheet = PullRequestMergeSheet(controller: prController, pr: pr, label: Self.mergeLabel)
    let navigation = UINavigationController(rootViewController: sheet)
    navigation.sheetPresentationController?.detents = [.medium()]
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    present(navigation, animated: true)
  }

  /// Opens Create PR, which commits, publishes or syncs the branch on the way as it needs.
  private func createPullRequest() {
    guard let branch = status?.branch else { return }
    view.endEditing(true)
    let create = CreatePullRequestViewController(
      session: session, worktreeId: worktreeId, branch: branch, baseRef: baseRef, eligibility: prController.eligibility)
    create.commitMessage = { [weak self] in self?.commitMessage ?? "" }
    create.didCommit = { [weak self] in self?.clearCommitMessage(committed: $0) }
    create.onFixCommit = { [weak self] failure in
      guard let self else { return }
      selectTab(.changes)
      commitFailure = failure
      updateFeedback()
      prController.launchAgent(.fixCommitFailure) { SourceControlPrompts.fixCommit(failure: failure) }
    }
    create.onCreated = { [weak self] created in
      guard let self else { return }
      selectTab(.pr)
      reload(refresh: true)
      if let warning = HostedReviewText.warning(created) { Toast.shared.show(warning, lines: 4) }
    }
    // The steps it ran stay, whether or not the review was made.
    create.onClose = { [weak self] in self?.reload() }
    let navigation = UINavigationController(rootViewController: create)
    navigation.sheetPresentationController?.detents = [.large()]
    present(navigation, animated: true)
  }

  /// Hands the conflicts to an agent: the worktree's own, or the ones GitHub reports for the PR.
  private func resolveConflicts(review: Bool) {
    let path = worktree?.path
    if review, let pr = prController.pr {
      let prompt = SourceControlPrompts.resolvePullRequestConflicts(
        baseRef: pr.conflictBaseRef ?? pr.baseRefName, files: pr.conflictFiles, worktreePath: path)
      prController.launchAgent(.resolveConflicts) { prompt }
    } else {
      let prompt = SourceControlPrompts.resolveConflicts(
        operation: status?.conflictOperation ?? "unknown",
        entries: entries.filter { $0.conflictStatus == "unresolved" }.map { ($0.path, $0.conflictKind) }, worktreePath: path)
      prController.launchAgent(.resolveConflicts) { prompt }
    }
  }

  // MARK: Commits

  /// The branch's commits, pushed over the hub; its Not pushed header carries the branch's remote step.
  private func openCommits() {
    Haptics.select()
    let page = CommitsViewController(
      session: session, worktreeId: worktreeId, branchName: status?.branch,
      actions: CommitsPageActions(
        remoteStep: { [weak self] in
          guard let self, let step = remoteStep else { return nil }
          return (step.label, !busy, busyAction == step.id)
        },
        runRemoteStep: { [weak self] in self?.remoteStep?.run() },
        rebase: { [weak self] base in self?.rebase(onto: base) },
        review: { [weak self] in self?.reviewBase },
        isRebasing: { [weak self] in self?.busyAction == "rebase" },
        actionError: { [weak self] in self?.notice }))
    commitsPage = page
    navigationController?.pushViewController(page, animated: true)
  }

  /// `git.rebaseFromBase` onto the effective base (Update branch, Rebase from Base).
  private func rebase(onto base: String? = nil) {
    guard let base = base ?? baseRef else {
      notice = String(localized: "sourceControl.actionSheetRunners.noBaseBranch", defaultValue: "No base branch to rebase onto")
      return updateBar()
    }
    run("rebase") { try await $0.gitRebaseFromBase(worktreeId: $1, baseRef: base) }
  }

  // MARK: Commit message AI

  /// `git.generateCommitMessage` from what is staged; tapping again while it runs cancels. Text typed meanwhile wins.
  private func generateCommitMessage() {
    let api = api
    let worktreeId = worktreeId
    if generatingMessage {
      generatingMessage = false
      updateBar()
      Task { await api.cancelGenerateCommitMessage(worktreeId: worktreeId) }
      return
    }
    guard !busy, !hasMessage else { return }
    generatingMessage = true
    notice = nil
    updateBar()
    Task { [weak self] in
      do {
        let message = try await api.generateCommitMessage(worktreeId: worktreeId)
        guard let self, generatingMessage else { return }
        if let message, !hasMessage {
          commitMessage = message
          UserDefaults.standard.set(message, forKey: draftKey)
          UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
      } catch {
        guard let self, generatingMessage else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        notice = Self.message(error)
      }
      self?.generatingMessage = false
      self?.updateBar()
      self?.bar.updatePlaceholder()
    }
  }

  // MARK: Table

  func numberOfSections(in tableView: UITableView) -> Int { sections.count }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].count }

  func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    let header = tableView.dequeueReusableHeaderFooterView(withIdentifier: FileSectionHeader.reuseIdentifier) as? FileSectionHeader
    if let header { configure(header, for: section) }
    return header
  }

  private func configure(_ header: FileSectionHeader, for index: Int) {
    let section = sections[index]
    var actions: [UIAction] = []
    let merging = status?.conflictOperation == "merge"
    // A capped listing may hold changes it doesn't show, so Stage all stays even with nothing listed to stage.
    let carriesStageAll =
      section.id == "unstaged"
      || status?.isCapped == true && section.id != "branch" && !sections.contains { $0.id == "unstaged" }
        && section.id == sections.first?.id
    if carriesStageAll {
      actions.append(
        UIAction(
          title: String(localized: "sourceControl.fileList.stageAll", defaultValue: "Stage all"),
          attributes: stageablePaths.isEmpty && status?.isCapped != true || busy ? .disabled : []
        ) { [weak self] _ in self?.stageAll() })
    }
    if section.id == "staged", !merging {
      actions.append(
        UIAction(
          title: String(localized: "sourceControl.fileList.unstageAll", defaultValue: "Unstage all"),
          attributes: unstageablePaths.isEmpty || busy ? .disabled : []
        ) { [weak self] _ in self?.unstageAll() })
    }
    header.configure(
      title: section.id == "branch" ? section.title : "\(section.title) \(section.entries.count)", meta: section.meta,
      message: section.message, actions: actions)
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: GitFileCell.reuseIdentifier, for: indexPath) as! GitFileCell
    configure(cell, at: indexPath)
    return cell
  }

  private func configure(_ cell: GitFileCell, at indexPath: IndexPath) {
    guard let entry = entry(at: indexPath) else {
      return cell.configure(file: sections[indexPath.section].branchFiles[indexPath.row], enabled: branchCompare?.canOpenFiles == true)
    }
    cell.configure(
      entry: entry, rowBusy: busyAction == entry.path || busyAction == "resolve:\(entry.path)", busy: busy,
      onToggle: { [weak self] in
        if entry.canUnstage { self?.unstage(entry) } else { self?.stage(entry) }
      }, onResolve: { [weak self] in self?.resolve(entry, $0) })
  }

  /// The change at a row; nil for a file already committed on the branch.
  private func entry(at indexPath: IndexPath) -> GitStatusEntry? {
    let entries = sections[indexPath.section].entries
    return entries.indices.contains(indexPath.row) ? entries[indexPath.row] : nil
  }

  func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
    guard let entry = entry(at: indexPath) else { return branchCompare?.canOpenFiles == true }
    return entry.canOpen && !busy
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    Haptics.select()
    tableView.deselectRow(at: indexPath, animated: true)
    if let entry = entry(at: indexPath) { open(entry) } else { open(sections[indexPath.section].branchFiles[indexPath.row]) }
  }

  /// Discard sits behind a left swipe and still asks first.
  func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
    -> UISwipeActionsConfiguration?
  {
    guard let entry = entry(at: indexPath), entry.canDiscard, !busy else { return nil }
    let discard = UIContextualAction(
      style: .destructive, title: String(localized: "sourceControl.fileRows.discard", defaultValue: "Discard")
    ) { [weak self] _, _, done in
      self?.confirmDiscard(entry)
      done(false)
    }
    discard.image = Lucide.undo2.image(size: 18)
    discard.backgroundColor = Palette.statusRed
    let configuration = UISwipeActionsConfiguration(actions: [discard])
    configuration.performsFirstActionWithFullSwipe = false
    return configuration
  }

  func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint)
    -> UIContextMenuConfiguration?
  {
    guard let entry = entry(at: indexPath) else {
      let path = sections[indexPath.section].branchFiles[indexPath.row].path
      return UIContextMenuConfiguration(actionProvider: { _ in
        UIMenu(children: [
          UIAction(title: String(localized: "session.sheets.copyPath", defaultValue: "Copy Path"), image: Lucide.copy.image(size: 18)) { _ in
            UIPasteboard.general.string = path
          }
        ])
      })
    }
    return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
      guard let self else { return nil }
      var children: [UIMenuElement] = []
      if entry.canStage {
        children.append(
          UIAction(
            title: String(localized: "orcaios.sourceControl.stage", defaultValue: "Stage"),
            image: Lucide.plus.image(size: 18), attributes: busy ? .disabled : []
          ) { [weak self] _ in self?.stage(entry) })
      }
      if entry.canUnstage {
        children.append(
          UIAction(
            title: String(localized: "components.diffReviewDrawers.unstageFile", defaultValue: "Unstage"),
            image: Lucide.minus.image(size: 18), attributes: busy ? .disabled : []
          ) { [weak self] _ in self?.unstage(entry) })
      }
      children.append(
        UIAction(title: String(localized: "session.sheets.copyPath", defaultValue: "Copy Path"), image: Lucide.copy.image(size: 18)) { _ in
          UIPasteboard.general.string = entry.path
        })
      if entry.canDiscard {
        children.append(
          UIMenu(
            options: .displayInline,
            children: [
              UIAction(
                title: String(localized: "sourceControl.fileRows.discard", defaultValue: "Discard"),
                image: Lucide.undo2.image(size: 18), attributes: busy ? [.destructive, .disabled] : .destructive
              ) { [weak self] _ in self?.confirmDiscard(entry) }
            ]))
      }
      return UIMenu(children: children)
    })
  }

  // MARK: Commit message

  func textViewDidChange(_ textView: UITextView) {
    commitMessage = textView.text
    UserDefaults.standard.set(commitMessage.isEmpty ? nil : commitMessage, forKey: draftKey)
    bar.updatePlaceholder()
    updateBar()
  }
}

// MARK: - Feedback

/// Over the Changes list and outside its scroll (MobileSourceControlContent.tsx): Reconnecting…, then a failed commit
/// with Fix and Details, or the last action's error, whose useful line is often its last.
final class SourceControlFeedbackView: UIView {
  var onFix: (() -> Void)?
  var onToggleDetails: (() -> Void)?

  private let reconnecting = UIStackView()
  private let panel = UIStackView()
  private let summary = TextLabel(size: Typography.metaSize, color: Palette.statusRed, lines: 3)
  private let fix = UIButton(type: .system)
  private let details = UIButton(type: .system)
  private let output = UITextView()
  private var outputHeight: NSLayoutConstraint!

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = Palette.bgBase
    let spinner = UIActivityIndicatorView(style: .medium)
    spinner.startAnimating()
    spinner.keepWidth()
    reconnecting.addArrangedSubview(spinner)
    reconnecting.addArrangedSubview(
      TextLabel(
        String(localized: "sourceControl.content.reconnectingToComputer", defaultValue: "Reconnecting…"),
        size: Typography.metaSize, color: Palette.textSecondary))
    reconnecting.spacing = Spacing.sm
    reconnecting.alignment = .center

    var link = UIButton.Configuration.plain()
    link.contentInsets = .zero
    link.baseForegroundColor = Palette.textPrimary
    link.imagePadding = 4
    link.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
      var attributes = attributes
      attributes.font = Typography.font(Typography.metaSize, .semibold)
      return attributes
    }
    details.configuration = link
    link.title = String(localized: "sourceControl.commitFailurePanel.fix", defaultValue: "Fix")
    link.image = Lucide.sparkles.image(size: 14, strokeWidth: 2.2)
    fix.configuration = link
    fix.addAction(UIAction { [weak self] _ in self?.onFix?() }, for: .touchUpInside)
    details.addAction(UIAction { [weak self] _ in self?.onToggleDetails?() }, for: .touchUpInside)
    let links = UIStackView(arrangedSubviews: [fix, details, UIView()])
    links.spacing = Spacing.lg
    for button in [fix, details] { button.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true }
    panel.addArrangedSubview(summary)
    panel.addArrangedSubview(links)
    panel.axis = .vertical

    output.isEditable = false
    output.backgroundColor = .clear
    output.textContainerInset = .zero
    output.textContainer.lineFragmentPadding = 0
    outputHeight = output.heightAnchor.constraint(equalToConstant: 0)
    outputHeight.isActive = true

    let column = UIStackView(arrangedSubviews: [reconnecting, panel, output])
    column.axis = .vertical
    column.spacing = Spacing.sm
    column.translatesAutoresizingMaskIntoConstraints = false
    addSubview(column)
    top = column.topAnchor.constraint(equalTo: topAnchor)
    bottom = column.bottomAnchor.constraint(equalTo: bottomAnchor)
    NSLayoutConstraint.activate([
      top, bottom, column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
    ])
    show(reconnecting: false, failure: nil, showsDetails: false, fixing: false, error: nil)
  }

  private var top: NSLayoutConstraint!
  private var bottom: NSLayoutConstraint!

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard !output.isHidden, output.bounds.width > 0 else { return }
    // Long output scrolls inside the strip rather than pushing the list away.
    let fits = output.sizeThatFits(CGSize(width: output.bounds.width, height: .greatestFiniteMagnitude)).height
    let height = min(ceil(fits), 160)
    if outputHeight.constant != height { outputHeight.constant = height }
  }

  func show(reconnecting dropped: Bool, failure: CommitFailure?, showsDetails: Bool, fixing: Bool, error: String?) {
    reconnecting.isHidden = !dropped
    panel.isHidden = failure == nil
    if let failure {
      let title = String(localized: "sourceControl.commitFailurePanel.title", defaultValue: "Commit failed")
      summary.text =
        failure.error.isEmpty
        ? title
        : failure.summary.localizedCaseInsensitiveContains("commit")
        ? failure.summary
        : String(
          format: String(localized: "sourceControl.commitFailurePanel.failedWith", defaultValue: "Commit failed: %1$@"),
          failure.summary)
      details.isHidden = !failure.hasDetails
      details.configuration?.title =
        showsDetails
        ? String(localized: "sourceControl.commitFailurePanel.hideDetails", defaultValue: "Hide details")
        : String(localized: "sourceControl.commitFailurePanel.details", defaultValue: "Details")
      fix.configuration?.showsActivityIndicator = fixing
      fix.isEnabled = !fixing
    }
    let text = failure.map { showsDetails ? $0.details : nil } ?? error
    output.isHidden = text == nil
    if output.text != text ?? "" { output.text = text }
    output.font = failure == nil ? Typography.font(Typography.metaSize) : Typography.mono(Typography.metaSize)
    output.textColor = failure == nil ? Palette.statusRed : Palette.textSecondary
    let empty = reconnecting.isHidden && panel.isHidden && output.isHidden
    top.constant = empty ? 0 : Spacing.md
    bottom.constant = empty ? 0 : -Spacing.xs
    isHidden = empty
    setNeedsLayout()
  }
}

// MARK: - Header

/// Above the Changes list: the branch (a button that switches it) with its sync state or the paused operation, a note
/// when that can't be finished here, and the branch's commits (MobileSourceControlChangesHeader.tsx).
private final class ChangesHeaderView: UIView {
  let branchButton = UIButton(type: .system)
  private let meta = TextLabel(size: Typography.metaSize, color: Palette.textSecondary)
  private let note = TextLabel(size: Typography.metaSize, color: Palette.textSecondary, lines: 0)
  private let readError = TextLabel(size: Typography.metaSize, color: Palette.statusRed, lines: 0)
  private let commitsRow = PressableControl()
  private let commitsText = TextLabel(size: Typography.bodySize)
  var onOpenCommits: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = Palette.bgBase
    var configuration = UIButton.Configuration.plain()
    configuration.contentInsets = .zero
    configuration.image = Lucide.gitBranch.image(size: 15, strokeWidth: 2.1).withTintColor(
      Palette.textSecondary, renderingMode: .alwaysOriginal)
    configuration.imagePadding = 6
    configuration.titleLineBreakMode = .byTruncatingTail
    branchButton.configuration = configuration
    let chevron = LucideView(.chevronDown, size: 14, strokeWidth: 2.2, color: Palette.textMuted)
    let branchRow = UIStackView(arrangedSubviews: [branchButton, chevron])
    branchRow.spacing = 6
    branchRow.alignment = .center
    // The whole branch line opens the picker, chevron included.
    chevron.isUserInteractionEnabled = false
    meta.setContentCompressionResistancePriority(.required, for: .horizontal)
    meta.setContentHuggingPriority(.required, for: .horizontal)
    let statusLine = UIStackView(arrangedSubviews: [branchRow, UIView(), meta])
    statusLine.alignment = .center
    statusLine.spacing = Spacing.sm
    statusLine.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true

    // The branch's commits over its base, a row that opens the Commits page.
    let commitsIcon = LucideView(.gitCommitHorizontal, size: 16, strokeWidth: 2.1, color: Palette.textSecondary)
    let commitsChevron = LucideView(.chevronRight, size: 16, strokeWidth: 2.2, color: Palette.textMuted)
    commitsText.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let commitsLine = UIStackView(arrangedSubviews: [commitsIcon, commitsText, commitsChevron])
    commitsLine.spacing = Spacing.sm
    commitsLine.alignment = .center
    commitsLine.isUserInteractionEnabled = false
    commitsRow.addSubview(commitsLine)
    commitsLine.translatesAutoresizingMaskIntoConstraints = false
    let commitsBorder = Hairline()
    commitsRow.addSubview(commitsBorder)
    NSLayoutConstraint.activate([
      commitsLine.leadingAnchor.constraint(equalTo: commitsRow.leadingAnchor),
      commitsLine.trailingAnchor.constraint(equalTo: commitsRow.trailingAnchor),
      commitsLine.centerYAnchor.constraint(equalTo: commitsRow.centerYAnchor),
      commitsRow.heightAnchor.constraint(equalToConstant: 48),
      commitsBorder.leadingAnchor.constraint(equalTo: commitsRow.leadingAnchor),
      commitsBorder.trailingAnchor.constraint(equalTo: commitsRow.trailingAnchor),
      commitsBorder.bottomAnchor.constraint(equalTo: commitsRow.bottomAnchor),
    ])
    commitsRow.onPressedChange = { [weak self] pressed in self?.commitsRow.alpha = pressed ? Feedback.pressedOpacity : 1 }
    commitsRow.onPress = { [weak self] in self?.onOpenCommits?() }
    commitsRow.isAccessibilityElement = true
    commitsRow.accessibilityTraits = .button
    commitsRow.isHidden = true

    let column = UIStackView(arrangedSubviews: [statusLine, note, readError, commitsRow])
    column.axis = .vertical
    column.spacing = Spacing.sm
    column.setCustomSpacing(Spacing.xs, after: statusLine)
    column.isLayoutMarginsRelativeArrangement = true
    column.directionalLayoutMargins = NSDirectionalEdgeInsets(top: Spacing.md + Spacing.xs, leading: Spacing.lg, bottom: Spacing.xs, trailing: Spacing.lg)
    column.translatesAutoresizingMaskIntoConstraints = false
    addSubview(column)
    column.pin(to: self)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(branch: String, meta text: (text: String, label: String)?, note detail: String?, busy: Bool, readError error: String?) {
    branchButton.configuration?.attributedTitle = AttributedString(
      branch,
      attributes: AttributeContainer([.font: Typography.font(Typography.bodySize, .semibold), .foregroundColor: Palette.textPrimary]))
    branchButton.isEnabled = !busy
    branchButton.accessibilityLabel = String(
      format: String(localized: "sourceControl.changesHeader.switchBranch", defaultValue: "Switch branch from %1$@"), branch)
    meta.text = text?.text
    meta.accessibilityLabel = text?.label
    meta.isHidden = text == nil
    note.text = detail
    note.isHidden = detail == nil
    readError.text = error
    readError.isHidden = error == nil
  }

  /// The "N commits" row, shown while the branch has commits over its base.
  func show(commits: Int) {
    commitsRow.isHidden = commits <= 0
    commitsText.text = String.localizedStringWithFormat(
      String(localized: "sourceControl.changesHeader.commits", defaultValue: "%lld commits"), commits)
    commitsRow.accessibilityLabel = commitsText.text
  }
}

/// A section's title with its count, then its action (Stage all, Unstage all) at the trailing edge.
private final class FileSectionHeader: UITableViewHeaderFooterView {
  static let reuseIdentifier = "fileSection"

  private let title = TextLabel(size: 13, weight: .medium, color: Palette.textSecondary)
  private let meta = TextLabel(size: 13, color: Palette.textMuted)
  private let message = TextLabel(size: Typography.metaSize, color: Palette.textSecondary, lines: 0)
  private let actions = UIStackView()

  override init(reuseIdentifier: String?) {
    super.init(reuseIdentifier: reuseIdentifier)
    var background = UIBackgroundConfiguration.clear()
    background.backgroundColor = Palette.bgBase
    backgroundConfiguration = background
    actions.spacing = Spacing.lg
    let line = UIStackView(arrangedSubviews: [title, UIView(), meta, actions])
    line.alignment = .center
    line.spacing = 6
    let row = UIStackView(arrangedSubviews: [line, message])
    row.axis = .vertical
    row.spacing = Spacing.xs
    row.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Spacing.lg),
      row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -Spacing.lg),
      row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Spacing.lg),
      row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(title text: String, meta detail: String? = nil, message note: String? = nil, actions items: [UIAction]) {
    title.text = text
    meta.text = detail ?? ""
    meta.isHidden = detail == nil
    message.text = note ?? ""
    message.isHidden = note == nil
    actions.isHidden = items.isEmpty
    actions.arrangedSubviews.forEach { $0.removeFromSuperview() }
    for item in items {
      var configuration = UIButton.Configuration.plain()
      configuration.contentInsets = .zero
      configuration.attributedTitle = AttributedString(
        item.title,
        attributes: AttributeContainer([.font: Typography.font(13, .semibold), .foregroundColor: Palette.textPrimary]))
      let button = UIButton(configuration: configuration)
      // As a primary action it would replace the title's font and colour with its own.
      button.addAction(item, for: .touchUpInside)
      button.isEnabled = !item.attributes.contains(.disabled)
      button.alpha = button.isEnabled ? 1 : 0.45
      actions.addArrangedSubview(button)
    }
  }
}

// MARK: - Rows

/// A changed file (MobileSourceControlFileRows.tsx): status letter, name over its folder, +/- line counts,
/// then Stage or Unstage.
final class GitFileCell: UITableViewCell {
  static let reuseIdentifier = "gitFile"

  private let statusLabel = UILabel()
  private let nameLabel = UILabel()
  private let folderLabel = UILabel()
  private let statsLabel = UILabel()
  private let toggle = UIButton(type: .system)
  private let spinner = UIActivityIndicatorView(style: .medium)
  /// "Mark as resolved" and the like under an unresolved conflict.
  private let resolutions = UIStackView()
  private var onToggle: (() -> Void)?

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    backgroundColor = Palette.bgBase
    var selected = UIBackgroundConfiguration.clear()
    selected.backgroundColor = Palette.bgPanel
    selectedBackgroundView = UIView()
    selectedBackgroundView?.backgroundColor = Palette.bgPanel
    statusLabel.font = UIFont(name: "Menlo-Bold", size: Typography.metaSize) ?? .monospacedSystemFont(ofSize: Typography.metaSize, weight: .bold)
    nameLabel.font = Typography.font(Typography.bodySize)
    nameLabel.textColor = Palette.textPrimary
    nameLabel.lineBreakMode = .byTruncatingTail
    folderLabel.font = Typography.font(Typography.metaSize)
    folderLabel.textColor = Palette.textMuted
    folderLabel.lineBreakMode = .byTruncatingTail
    statsLabel.font = Typography.mono(Typography.metaSize)
    for view in [statsLabel, toggle] as [UIView] {
      view.setContentCompressionResistancePriority(.required, for: .horizontal)
      view.setContentHuggingPriority(.required, for: .horizontal)
    }
    var configuration = UIButton.Configuration.plain()
    configuration.contentInsets = .zero
    configuration.background.cornerRadius = Radius.control
    toggle.configuration = configuration
    toggle.tintColor = Palette.textSecondary
    toggle.addAction(UIAction { [weak self] _ in self?.onToggle?() }, for: .touchUpInside)
    spinner.color = Palette.textSecondary
    resolutions.spacing = Spacing.lg
    let text = UIStackView(arrangedSubviews: [nameLabel, folderLabel, resolutions])
    text.axis = .vertical
    text.alignment = .leading
    text.spacing = 2
    spinner.keepWidth()
    let row = UIStackView(arrangedSubviews: [statusLabel, text, statsLabel, toggle, spinner])
    row.alignment = .center
    row.spacing = Spacing.sm
    row.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(row)
    let separator = Hairline()
    contentView.addSubview(separator)
    NSLayoutConstraint.activate([
      statusLabel.widthAnchor.constraint(equalToConstant: 24),
      toggle.widthAnchor.constraint(equalToConstant: 32),
      toggle.heightAnchor.constraint(equalToConstant: 32),
      row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Spacing.lg),
      row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -Spacing.lg),
      row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Spacing.sm),
      row.bottomAnchor.constraint(equalTo: separator.topAnchor, constant: -Spacing.sm),
      contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 50),
      separator.leadingAnchor.constraint(equalTo: row.leadingAnchor),
      separator.trailingAnchor.constraint(equalTo: row.trailingAnchor),
      separator.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// A file committed on the branch: its counts and nothing to stage.
  func configure(file: GitChangedFile, enabled: Bool) {
    onToggle = nil
    showFile(path: file.path, status: file.status, oldPath: file.oldPath, conflict: nil, added: file.added, removed: file.removed)
    showResolutions([], path: file.path, busy: false, onResolve: { _ in })
    toggle.isHidden = true
    spinner.isHidden = true
    contentView.alpha = enabled ? 1 : 0.72
  }

  private func showResolutions(
    _ choices: [GitStatusEntry.ConflictResolution], path: String, busy: Bool,
    onResolve: @escaping (GitStatusEntry.ConflictResolution) -> Void
  ) {
    resolutions.arrangedSubviews.forEach { $0.removeFromSuperview() }
    resolutions.isHidden = choices.isEmpty
    // VoiceOver reaches the buttons, not the row around them.
    isAccessibilityElement = choices.isEmpty
    for choice in choices {
      let title: String =
        switch choice {
        case .markResolved: String(localized: "sourceControl.conflictActions.markResolved", defaultValue: "Mark as resolved")
        case .keepFile: String(localized: "sourceControl.conflictActions.keepFile", defaultValue: "Keep file")
        case .keepDeletion: String(localized: "sourceControl.conflictActions.keepDeletion", defaultValue: "Keep deletion")
        }
      var configuration = UIButton.Configuration.plain()
      configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 2, trailing: 0)
      configuration.attributedTitle = AttributedString(
        title, attributes: AttributeContainer([.font: Typography.font(13, .semibold), .foregroundColor: Palette.textPrimary]))
      let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in onResolve(choice) })
      button.isEnabled = !busy
      button.alpha = busy ? 0.45 : 1
      button.accessibilityLabel = "\(title): \(path)"
      resolutions.addArrangedSubview(button)
    }
  }

  private func showFile(path: String, status: String, oldPath: String?, conflict: String?, added: Int?, removed: Int?) {
    let slash = path.lastIndex(of: "/")
    let name = slash.map { String(path[path.index(after: $0)...]) } ?? path
    let folder = slash.map { String(path[..<$0]) } ?? ""
    statusLabel.text = Self.letter(status)
    statusLabel.textColor = Self.color(status)
    let gone = status == "deleted"
    nameLabel.attributedText = NSAttributedString(
      string: name,
      attributes: gone ? [.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: Palette.textSecondary] : [:])
    var detail: String?
    if let oldPath {
      detail = String(format: String(localized: "sourceControl.fileRows.renamedFrom", defaultValue: "from %1$@"), oldPath)
    } else {
      detail = conflict
    }
    let subtitle = [detail, folder.isEmpty ? nil : folder].compactMap { $0 }.joined(separator: " · ")
    folderLabel.text = subtitle
    folderLabel.isHidden = subtitle.isEmpty
    let stats = NSMutableAttributedString()
    if let added, added > 0 {
      stats.append(NSAttributedString(string: "+\(added)", attributes: [.foregroundColor: Palette.diffAddedSign]))
    }
    if let removed, removed > 0 {
      if stats.length > 0 { stats.append(NSAttributedString(string: " ")) }
      stats.append(NSAttributedString(string: "−\(removed)", attributes: [.foregroundColor: Palette.diffDeletedSign]))
    }
    statsLabel.attributedText = stats
    statsLabel.isHidden = stats.length == 0
    accessibilityLabel = String(
      format: String(localized: "sourceControl.fileRows.openChangedFile", defaultValue: "Open changed file %1$@"), path)
  }

  func configure(
    entry: GitStatusEntry, rowBusy: Bool, busy: Bool, onToggle: @escaping () -> Void,
    onResolve: @escaping (GitStatusEntry.ConflictResolution) -> Void
  ) {
    self.onToggle = onToggle
    let unresolved = entry.conflictStatus == "unresolved"
    showFile(
      path: entry.path, status: entry.status, oldPath: entry.oldPath,
      conflict: unresolved ? Self.conflictLabel(entry.conflictKind) : nil, added: entry.added, removed: entry.removed)
    showResolutions(rowBusy ? [] : entry.conflictResolutions, path: entry.path, busy: busy, onResolve: onResolve)
    let canToggle = (entry.canStage || entry.canUnstage) && !unresolved
    toggle.isHidden = rowBusy || !canToggle
    toggle.configuration?.image = (entry.canUnstage ? Lucide.minus : Lucide.plus).image(size: 18, strokeWidth: 2.2)
    toggle.isEnabled = !busy
    toggle.alpha = busy ? 0.45 : 1
    toggle.accessibilityLabel = String(
      format: entry.canUnstage
        ? String(localized: "sourceControl.fileRows.unstageFile", defaultValue: "Unstage %1$@")
        : String(localized: "sourceControl.fileRows.stageFile", defaultValue: "Stage %1$@"), entry.path)
    spinner.isHidden = !rowBusy
    if rowBusy { spinner.startAnimating() } else { spinner.stopAnimating() }
    contentView.alpha = !entry.canOpen && !unresolved ? 0.72 : 1
  }

  /// git-status-labels.ts.
  static func letter(_ status: String) -> String {
    switch status {
    case "added": return "A"
    case "deleted": return "D"
    case "renamed": return "R"
    case "untracked": return "U"
    case "copied": return "C"
    default: return "M"
    }
  }

  static func color(_ status: String) -> UIColor {
    switch status {
    case "added", "copied": return Palette.statusGreen
    case "deleted": return Palette.statusRed
    case "renamed": return Palette.accentBlue
    case "untracked": return Palette.statusAmber
    default: return Palette.textSecondary
    }
  }

  static func conflictLabel(_ kind: String?) -> String {
    switch kind {
    case "both_modified": return String(localized: "sourceControl.fileRows.bothModified", defaultValue: "Both modified")
    case "both_added": return String(localized: "sourceControl.fileRows.bothAdded", defaultValue: "Both added")
    case "deleted_by_us": return String(localized: "sourceControl.fileRows.deletedByUs", defaultValue: "Deleted by us")
    case "deleted_by_them":
      return String(localized: "sourceControl.fileRows.deletedByThem", defaultValue: "Deleted by them")
    case "added_by_us": return String(localized: "sourceControl.fileRows.addedByUs", defaultValue: "Added by us")
    case "added_by_them": return String(localized: "sourceControl.fileRows.addedByThem", defaultValue: "Added by them")
    case "both_deleted": return String(localized: "sourceControl.fileRows.bothDeleted", defaultValue: "Both deleted")
    default:
      return String(localized: "sourceControl.fileRows.unresolvedConflict", defaultValue: "Unresolved conflict")
    }
  }
}

// MARK: - Next step bar

/// The foot of the screen (MobileSourceControlNextStepBar.tsx): a full-width action with its icon (merge in
/// green, waiting steps in grey), or the commit box with its capsule and the AI button; auto-merge's Cancel and
/// a merged PR's note; why a step can't run, and a failed action's message, above either.
private final class NextStepBar: UIView {
  enum Tone { case primary, secondary, merge }

  let messageView = UITextView()
  private let noticeLabel = TextLabel(size: Typography.metaSize, color: Palette.statusRed, alignment: .center, lines: 3)
  private let reasonLabel = TextLabel(size: Typography.metaSize, color: Palette.textSecondary, alignment: .center, lines: 2)
  private let button = UIButton(type: .system)
  private let secondaryButton = UIButton(type: .system)
  private let statusLabel = TextLabel(size: Typography.bodySize, color: Palette.textSecondary, alignment: .center)
  private let buttonRow = UIStackView()
  private let composer = UIView()
  private let placeholder = UILabel()
  private let generateButton = UIButton(type: .system)
  private let commitButton = UIButton(type: .system)
  private let column = UIStackView()
  private var buttonAction: (() -> Void)?
  private var secondaryAction: (() -> Void)?
  private var commitAction: (() -> Void)?
  private var generateAction: (() -> Void)?
  private(set) var isEmpty = true

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = Palette.bgBase

    var configuration = UIButton.Configuration.filled()
    configuration.baseBackgroundColor = Palette.surfaceBright
    configuration.baseForegroundColor = Palette.bgBase
    configuration.cornerStyle = .fixed
    configuration.background.cornerRadius = Radius.control
    configuration.imagePadding = Spacing.sm
    configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: Spacing.lg, bottom: 0, trailing: Spacing.lg)
    button.configuration = configuration
    button.addAction(UIAction { [weak self] _ in self?.buttonAction?() }, for: .touchUpInside)
    secondaryButton.configuration = configuration
    secondaryButton.addAction(UIAction { [weak self] _ in self?.secondaryAction?() }, for: .touchUpInside)
    secondaryButton.setContentHuggingPriority(.required, for: .horizontal)
    statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
    buttonRow.addArrangedSubview(statusLabel)
    buttonRow.addArrangedSubview(button)
    buttonRow.addArrangedSubview(secondaryButton)
    buttonRow.spacing = Spacing.sm
    buttonRow.alignment = .center
    buttonRow.heightAnchor.constraint(equalToConstant: 48).isActive = true
    button.heightAnchor.constraint(equalToConstant: 48).isActive = true
    secondaryButton.heightAnchor.constraint(equalToConstant: 48).isActive = true

    // The commit box: the message over a row with the AI button and the action's capsule.
    composer.backgroundColor = Palette.composerSurface
    composer.layer.cornerRadius = Radius.floating
    composer.layer.borderWidth = 1
    composer.layer.borderColor = Palette.composerBorder.cgColor
    messageView.font = Typography.font(16)
    messageView.textColor = Palette.textPrimary
    messageView.backgroundColor = .clear
    messageView.isScrollEnabled = false
    messageView.textContainerInset = UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)
    messageView.textContainer.lineFragmentPadding = 0
    placeholder.font = messageView.font
    placeholder.textColor = Palette.textMuted
    placeholder.text = String(localized: "sourceControl.content.commitMessagePlaceholder", defaultValue: "Commit message")
    var commit = UIButton.Configuration.filled()
    commit.cornerStyle = .capsule
    commit.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: Spacing.lg, bottom: 0, trailing: Spacing.lg)
    commitButton.configuration = commit
    commitButton.addAction(UIAction { [weak self] _ in self?.commitAction?() }, for: .touchUpInside)
    var generate = UIButton.Configuration.filled()
    generate.cornerStyle = .capsule
    generate.baseBackgroundColor = Palette.composerControl
    generate.baseForegroundColor = Palette.textSecondary
    generate.image = Lucide.sparkles.image(size: 17, strokeWidth: 2)
    generate.contentInsets = .zero
    generateButton.configuration = generate
    generateButton.addAction(UIAction { [weak self] _ in self?.generateAction?() }, for: .touchUpInside)
    for part in [messageView, placeholder, generateButton, commitButton] as [UIView] {
      part.translatesAutoresizingMaskIntoConstraints = false
      composer.addSubview(part)
    }
    NSLayoutConstraint.activate([
      messageView.topAnchor.constraint(equalTo: composer.topAnchor, constant: Spacing.md),
      messageView.leadingAnchor.constraint(equalTo: composer.leadingAnchor, constant: Spacing.md),
      messageView.trailingAnchor.constraint(equalTo: composer.trailingAnchor, constant: -Spacing.md),
      messageView.heightAnchor.constraint(greaterThanOrEqualToConstant: 26),
      messageView.heightAnchor.constraint(lessThanOrEqualToConstant: 7 * 22 + 4),
      placeholder.leadingAnchor.constraint(equalTo: messageView.leadingAnchor),
      placeholder.topAnchor.constraint(equalTo: messageView.topAnchor, constant: 2),
      generateButton.leadingAnchor.constraint(equalTo: composer.leadingAnchor, constant: Spacing.md),
      generateButton.centerYAnchor.constraint(equalTo: commitButton.centerYAnchor),
      generateButton.widthAnchor.constraint(equalToConstant: 38),
      generateButton.heightAnchor.constraint(equalToConstant: 38),
      commitButton.topAnchor.constraint(equalTo: messageView.bottomAnchor, constant: Spacing.sm),
      commitButton.trailingAnchor.constraint(equalTo: composer.trailingAnchor, constant: -Spacing.md),
      commitButton.bottomAnchor.constraint(equalTo: composer.bottomAnchor, constant: -Spacing.md),
      commitButton.heightAnchor.constraint(equalToConstant: 38),
    ])

    column.addArrangedSubview(noticeLabel)
    column.addArrangedSubview(reasonLabel)
    column.addArrangedSubview(buttonRow)
    column.addArrangedSubview(composer)
    column.axis = .vertical
    column.spacing = Spacing.sm
    column.translatesAutoresizingMaskIntoConstraints = false
    addSubview(column)
    NSLayoutConstraint.activate([
      column.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.sm),
      column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.md),
      column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.md),
      column.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -Spacing.md),
    ])
    reasonLabel.isHidden = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// A failed action, or an agent launch's word, over the bar.
  var notice: (text: String, failed: Bool)? {
    didSet {
      noticeLabel.text = notice?.text
      noticeLabel.textColor = notice?.failed == false ? Palette.textSecondary : Palette.statusRed
      noticeLabel.isHidden = notice == nil
    }
  }

  private func reason(_ reason: (lead: String?, text: String)?) {
    reasonLabel.isHidden = reason == nil
    guard let reason else { return }
    reasonLabel.runs = (reason.lead.map { [($0 + " ", Palette.textPrimary)] } ?? []) + [(reason.text, Palette.textSecondary)]
  }

  func showNothing() {
    isEmpty = true
    buttonRow.isHidden = true
    composer.isHidden = true
    reason(nil)
  }

  private func style(_ target: UIButton, label: String, icon: Lucide?, tone: Tone, enabled: Bool, loading: Bool) {
    let off = !enabled && !loading
    let foreground: UIColor =
      off ? Palette.textMuted : tone == .merge ? Palette.onMergeGreen : tone == .secondary ? Palette.textPrimary : Palette.bgBase
    target.configuration?.baseBackgroundColor =
      off || tone == .secondary ? Palette.bgRaised : tone == .merge ? Palette.mergeGreen : Palette.surfaceBright
    target.configuration?.attributedTitle = AttributedString(
      label, attributes: AttributeContainer([.font: Typography.font(Typography.bodySize, .semibold), .foregroundColor: foreground]))
    target.configuration?.image = icon?.image(size: 17, strokeWidth: 2.2).withTintColor(foreground, renderingMode: .alwaysOriginal)
    target.configuration?.showsActivityIndicator = loading
    target.configuration?.activityIndicatorColorTransformer = UIConfigurationColorTransformer { _ in foreground }
    target.isEnabled = enabled && !loading
  }

  func showButton(
    label: String, icon: Lucide, tone: Tone = .primary, enabled: Bool, loading: Bool, reason why: (lead: String?, text: String)?,
    action: @escaping () -> Void
  ) {
    isEmpty = false
    composer.isHidden = true
    buttonRow.isHidden = false
    statusLabel.isHidden = true
    secondaryButton.isHidden = true
    button.isHidden = false
    buttonAction = action
    style(button, label: label, icon: icon, tone: tone, enabled: enabled, loading: loading)
    reason(why)
  }

  /// Auto-merge is on: the note, and Cancel to turn it off.
  func showAutoMergeOn(loading: Bool, enabled: Bool, onCancel: @escaping () -> Void) {
    isEmpty = false
    composer.isHidden = true
    buttonRow.isHidden = false
    button.isHidden = true
    statusLabel.isHidden = false
    statusLabel.runs = nil
    statusLabel.text = String(localized: "sourceControl.nextStep.willMergeWhenReady", defaultValue: "Will merge when ready")
    statusLabel.textAlignment = .natural
    secondaryButton.isHidden = false
    secondaryAction = onCancel
    style(
      secondaryButton, label: String(localized: "sourceControl.nextStep.cancelAutoMerge", defaultValue: "Cancel"), icon: nil,
      tone: .secondary, enabled: enabled, loading: loading)
    secondaryButton.accessibilityLabel = String(
      localized: "sourceControl.nextStep.cancelAutoMergeLabel", defaultValue: "Cancel auto-merge")
    reason(nil)
  }

  /// The PR is merged: a quiet note, no action.
  func showMerged(base: String?) {
    isEmpty = false
    composer.isHidden = true
    buttonRow.isHidden = false
    button.isHidden = true
    secondaryButton.isHidden = true
    statusLabel.isHidden = false
    statusLabel.textAlignment = .center
    statusLabel.text =
      base.map { String(format: String(localized: "sourceControl.nextStep.mergedInto", defaultValue: "Merged into %1$@"), $0) }
      ?? String(localized: "sourceControl.nextStep.merged", defaultValue: "Merged")
    reason(nil)
  }

  /// The commit box. `generate` shows the AI button: nil hides it, `running` turns it into a spinner that cancels.
  func showComposer(
    message: String, editable: Bool, label: String, enabled: Bool, loading: Bool,
    generate: (running: Bool, enabled: Bool, action: () -> Void)? = nil, action: (() -> Void)? = nil
  ) {
    isEmpty = false
    buttonRow.isHidden = true
    composer.isHidden = false
    reason(nil)
    commitAction = action
    if messageView.text != message { messageView.text = message }
    messageView.isEditable = editable
    if !editable, messageView.isFirstResponder { messageView.resignFirstResponder() }
    messageView.accessibilityLabel =
      editable
      ? nil
      : String(localized: "sourceControl.content.commitMessageDisabled", defaultValue: "Commit message disabled. No staged files.")
    updatePlaceholder()
    let foreground = enabled ? Palette.bgBase : Palette.textMuted
    commitButton.configuration?.baseBackgroundColor = enabled ? Palette.surfaceBright : Palette.composerControl
    commitButton.configuration?.attributedTitle = AttributedString(
      label, attributes: AttributeContainer([.font: Typography.font(Typography.bodySize, .semibold), .foregroundColor: foreground]))
    commitButton.configuration?.showsActivityIndicator = loading
    commitButton.isEnabled = enabled && !loading
    commitButton.accessibilityLabel = label
    generateButton.isHidden = generate == nil
    generateAction = generate?.action
    if let generate {
      generateButton.configuration?.showsActivityIndicator = generate.running
      generateButton.configuration?.image = generate.running ? nil : Lucide.sparkles.image(size: 17, strokeWidth: 2)
      generateButton.isEnabled = generate.enabled
      generateButton.accessibilityLabel =
        generate.running
        ? String(localized: "sourceControl.content.cancelGeneration", defaultValue: "Cancel commit message generation")
        : String(localized: "sourceControl.content.generateMessage", defaultValue: "Generate commit message with AI")
      generateButton.accessibilityHint =
        !generate.running && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? String(localized: "sourceControl.content.regenerateHint", defaultValue: "Clear the message to regenerate.") : nil
    }
  }

  func updatePlaceholder() {
    placeholder.isHidden = !messageView.text.isEmpty
    // Past seven lines the box scrolls instead of growing.
    let fits = messageView.sizeThatFits(CGSize(width: messageView.bounds.width, height: .greatestFiniteMagnitude)).height <= 7 * 22 + 4
    messageView.isScrollEnabled = !fits
  }
}
