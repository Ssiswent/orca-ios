import OrcaCore
import UIKit

/// Repos: every checkout of a multi-repo workspace with its changes, each opening its patch in place
/// (source-control/MobileTaskFolderReview.tsx). The workspace's own checkout leads to its full Source Control.
final class TaskFolderReviewViewController: UITableViewController {
  private struct Opened: Equatable {
    var checkout: String
    var path: String
  }

  private enum Row {
    case checkout, error(String), change(TaskFolderReview.Change), patch
  }

  private let session: HostSession
  private let worktreeId: String
  private var review: TaskFolderReview?
  private var failure: String?
  private var opened: Opened?
  private var patch: Result<String, Error>?
  private var patchToken: String?
  private var patchTask: Task<Void, Never>?
  private var eventsTask: Task<Void, Never>?
  private var loading = false
  private var wasConnected = true

  init(session: HostSession, worktreeId: String, review: TaskFolderReview) {
    self.session = session
    self.worktreeId = worktreeId
    self.review = review
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit {
    patchTask?.cancel()
    eventsTask?.cancel()
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "sourceControl.header.title", defaultValue: "Source Control")
    navigationItem.largeTitleDisplayMode = .never
    navigationItem.backButtonTitle = String(localized: "taskReview.repos", defaultValue: "Repos")
    let refresh = UIAction(
      title: String(localized: "sourceControl.actions.refresh", defaultValue: "Refresh"), image: Lucide.refreshCw.image(size: 18)
    ) { [weak self] _ in self?.reload(wake: true) }
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      image: Lucide.ellipsis.image(size: 20), menu: UIMenu(children: [refresh]))
    navigationItem.rightBarButtonItem?.accessibilityLabel = String(
      localized: "hostScreen.hostScreenHeader.moreActions", defaultValue: "More actions")
    tableView.backgroundColor = Palette.bgBase
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    tableView.register(PatchCell.self, forCellReuseIdentifier: "patch")
    tableView.refreshControl = UIRefreshControl(
      frame: .zero, primaryAction: UIAction { [weak self] _ in self?.reload(wake: true) })
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    navigationController?.setToolbarHidden(true, animated: animated)
    reload()
    let events = session.hostEvents()
    eventsTask?.cancel()
    eventsTask = Task { [weak self] in
      for await event in events {
        guard event["type"]?.stringValue == "gitStatusChanged", let repoId = event["repoId"]?.stringValue,
          self?.review?.repoIds.contains(repoId) == true
        else { continue }
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled else { return }
        self?.reload()
      }
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    eventsTask?.cancel()
  }

  override func updateProperties() {
    super.updateProperties()
    navigationItem.subtitle = session.worktree(id: worktreeId)?.displayName
    let connected = session.connectionState == .connected
    if connected, !wasConnected { reload() }
    if connected != wasConnected {
      wasConnected = connected
      tableView.reloadData()
    }
  }

  // MARK: Reads

  private func reload(wake: Bool = false) {
    guard !loading, session.connectionState == .connected else {
      refreshControl?.endRefreshing()
      return
    }
    loading = true
    Task { [weak self, session, worktreeId] in
      let read = await PullRequestController.capture { try await session.api.taskFolderReview(worktreeId: worktreeId, wake: wake) }
      guard let self else { return }
      loading = false
      refreshControl?.endRefreshing()
      switch read {
      case .success(let next):
        failure = nil
        // Down to one checkout: the workspace is an ordinary one now.
        guard let next else {
          replace(with: SourceControlViewController(session: session, worktreeId: worktreeId, showsCheckout: true))
          return
        }
        let moved = next != review
        review = next
        if let opened, change(opened) == nil {
          self.opened = nil
        } else if opened != nil, moved || wake {
          readPatch(wake: wake)
        }
      case .failure(let error): failure = PullRequestController.message(error)
      }
      var empty: UIContentUnavailableConfiguration?
      if review?.checkouts.isEmpty != false {
        empty = .empty()
        empty?.text = String(localized: "taskReview.unavailable", defaultValue: "No checkouts available")
        empty?.secondaryText = failure
      }
      contentUnavailableConfiguration = empty
      tableView.reloadData()
    }
  }

  private func replace(with page: UIViewController) {
    guard let navigation = navigationController, let index = navigation.viewControllers.firstIndex(of: self) else { return }
    var pages = navigation.viewControllers
    pages[index] = page
    navigation.setViewControllers(pages, animated: false)
  }

  private func change(_ opened: Opened) -> TaskFolderReview.Change? {
    review?.checkouts.first { $0.id == opened.checkout }?.changes.first { $0.path == opened.path }
  }

  /// A checkout that says it hasn't moved keeps the patch on show.
  private func readPatch(wake: Bool) {
    guard let opened, let change = change(opened) else { return }
    let token = review?.checkouts.first { $0.id == opened.checkout }?.token
    if case .success = patch, let token, token == patchToken { return }
    patchTask?.cancel()
    patchTask = Task { [weak self, session, worktreeId] in
      let read = await PullRequestController.capture {
        try await session.api.taskFolderDiff(worktreeId: worktreeId, checkout: opened.checkout, change: change, wake: wake)
      }
      guard !Task.isCancelled, let self, self.opened == opened else { return }
      patch = read
      patchToken = token
      tableView.reloadData()
    }
  }

  // MARK: Rows

  private func rows(_ checkout: TaskFolderReview.Checkout) -> [Row] {
    var rows = [Row.checkout]
    if let error = checkout.error { rows.append(.error(error)) }
    for change in checkout.changes {
      rows.append(.change(change))
      if opened == Opened(checkout: checkout.id, path: change.path) { rows.append(.patch) }
    }
    return rows
  }

  override func numberOfSections(in tableView: UITableView) -> Int { review?.checkouts.count ?? 0 }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    review.map { rows($0.checkouts[section]).count } ?? 0
  }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    guard section == 0, let review else { return nil }
    let summary = String(
      format: String(localized: "taskReview.summary", defaultValue: "Repos %1$@ · Changes %2$@"), "\(review.checkouts.count)",
      "\(review.changeCount)")
    return session.connectionState == .connected
      ? summary : String(localized: "common.waitingForHost", defaultValue: "Waiting for host…")
  }

  override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
    section == (review?.checkouts.count ?? 0) - 1 ? failure : nil
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    guard let review else { return UITableViewCell() }
    let checkout = review.checkouts[indexPath.section]
    let row = rows(checkout)[indexPath.row]
    if case .patch = row {
      let cell = tableView.dequeueReusableCell(withIdentifier: "patch", for: indexPath) as! PatchCell
      cell.show(patch)
      return cell
    }
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    cell.accessoryType = .none
    cell.selectionStyle = .none
    var content = UIListContentConfiguration.valueCell()
    content.prefersSideBySideTextAndSecondaryText = true
    content.textProperties.numberOfLines = 2
    content.imageProperties.tintColor = Palette.textSecondary
    switch row {
    case .checkout:
      let clean = String(localized: "taskReview.clean", defaultValue: "Clean")
      let detail = checkout.branch ?? checkout.relativePath
      let value = checkout.error != nil ? nil : checkout.changes.isEmpty ? clean : "\(checkout.changes.count)"
      content = .subtitleCell()
      content.text = checkout.name
      content.textProperties.font = .preferredFont(forTextStyle: .headline)
      content.secondaryText = [detail, value].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
      content.secondaryTextProperties.color = Palette.textSecondary
      content.image = Lucide.gitBranch.image(size: 20)
      content.imageProperties.tintColor = Palette.textSecondary
      if checkout.id == review.anchor {
        cell.accessoryType = .disclosureIndicator
        cell.selectionStyle = .default
      }
    case .error(let message):
      content.text = message
      content.textProperties.color = Palette.statusRed
      content.textProperties.numberOfLines = 0
    case .change(let change):
      content.text = [change.oldPath, change.path].compactMap { $0 }.joined(separator: " → ")
      content.textProperties.font = .systemFont(ofSize: Typography.bodySize)
      content.textProperties.lineBreakMode = .byTruncatingMiddle
      content.image = Lucide.fileText.image(size: 18)
      let (label, color) = Self.status(change.status)
      content.secondaryText = label
      content.secondaryTextProperties.color = color
      content.secondaryTextProperties.font = .systemFont(ofSize: Typography.metaSize)
      cell.selectionStyle = .default
    case .patch: break
    }
    cell.contentConfiguration = content
    return cell
  }

  private static func status(_ status: TaskFolderReview.Change.Status) -> (String, UIColor) {
    switch status {
    case .conflict: (String(localized: "taskReview.conflict", defaultValue: "Conflict"), Palette.statusRed)
    case .untracked: (String(localized: "taskReview.new", defaultValue: "Untracked"), Palette.statusAmber)
    case .stagedAndUnstaged: (String(localized: "taskReview.both", defaultValue: "Staged + unstaged"), Palette.statusGreen)
    case .staged: (String(localized: "taskReview.staged", defaultValue: "Staged"), Palette.statusGreen)
    case .unstaged: (String(localized: "taskReview.modified", defaultValue: "Unstaged"), Palette.statusAmber)
    }
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard let checkout = review?.checkouts[indexPath.section] else { return }
    switch rows(checkout)[indexPath.row] {
    case .checkout where checkout.id == review?.anchor:
      Haptics.select()
      navigationController?.pushViewController(
        SourceControlViewController(session: session, worktreeId: worktreeId, showsCheckout: true), animated: true)
    case .change(let change):
      Haptics.select()
      let next = Opened(checkout: checkout.id, path: change.path)
      patchTask?.cancel()
      patch = nil
      opened = opened == next ? nil : next
      readPatch(wake: true)
      tableView.reloadData()
    default: break
    }
  }
}

/// A unified patch that scrolls sideways; while it's read, a spinner.
private final class PatchCell: UITableViewCell {
  private let scroll = UIScrollView()
  private let text = UITextView()
  private let note = UILabel()
  private let spinner = UIActivityIndicatorView(style: .medium)

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    text.isEditable = false
    text.isScrollEnabled = false
    text.backgroundColor = .clear
    text.textContainerInset = .zero
    text.textContainer.lineFragmentPadding = 0
    text.textContainer.lineBreakMode = .byClipping
    note.numberOfLines = 0
    note.font = .systemFont(ofSize: Typography.metaSize)
    let stack = UIStackView(arrangedSubviews: [spinner, note, scroll])
    stack.axis = .vertical
    stack.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(stack)
    text.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(text)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Spacing.md),
      stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -Spacing.md),
      stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Spacing.lg),
      stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -Spacing.lg),
      text.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      text.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      text.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
      text.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
      scroll.heightAnchor.constraint(equalTo: text.heightAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ patch: Result<String, Error>?) {
    spinner.isHidden = patch != nil
    if patch == nil { spinner.startAnimating() }
    scroll.isHidden = true
    note.isHidden = true
    switch patch {
    case nil: break
    case .failure(let error):
      note.isHidden = false
      note.text = PullRequestController.message(error)
      note.textColor = Palette.statusRed
    case .success(let diff) where diff.isEmpty:
      note.isHidden = false
      note.text = String(localized: "taskReview.noDiff", defaultValue: "No text preview available")
      note.textColor = Palette.textSecondary
    case .success(let diff):
      scroll.isHidden = false
      text.attributedText = Self.colored(diff)
    }
  }

  private static func colored(_ diff: String) -> NSAttributedString {
    let font = UIFont(name: "Menlo", size: Typography.metaSize) ?? .monospacedSystemFont(ofSize: Typography.metaSize, weight: .regular)
    let result = NSMutableAttributedString()
    let headings = ["+++ ", "--- ", "diff ", "index ", "@@"]
    for line in diff.trimmingCharacters(in: .newlines).split(separator: "\n", omittingEmptySubsequences: false) {
      let color =
        headings.contains(where: line.hasPrefix)
        ? Palette.textSecondary
        : line.hasPrefix("+") ? Palette.statusGreen : line.hasPrefix("-") ? Palette.statusRed : Palette.textPrimary
      if result.length > 0 { result.append(NSAttributedString(string: "\n")) }
      result.append(NSAttributedString(string: String(line), attributes: [.font: font, .foregroundColor: color]))
    }
    return result
  }
}
