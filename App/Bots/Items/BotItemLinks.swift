import OrcaCore
import UIKit

/// An item's links as rows and what a tap or a long press on one does (items/MobileBotItemLinkRow.tsx).
@MainActor
struct BotItemLinkRows {
  let session: HostSession
  let botName: String
  /// The workspace its files are under.
  let home: String?
  let links: ChatLinkHandler
  weak var presenter: UIViewController?

  // MARK: Words

  static func waitLabel(name: String?, on: [BotItemWait.Trigger], title: Bool) -> String {
    if let name, let number = BotItemWait.watchedPullRequest(name: name, on: on) {
      return title
        ? String(localized: "bots.items.link.watchingPr", defaultValue: "Watching PR #\(number)")
        : String(localized: "bots.items.activity.onPr", defaultValue: "on PR #\(number)")
    }
    return name ?? String(localized: "bots.items.link.automation", defaultValue: "Automation")
  }

  private static func state(_ row: BotItemLinkRow.GitHub) -> String {
    switch row.state {
    case "merged": String(localized: "bots.items.link.merged", defaultValue: "Merged")
    case "draft": String(localized: "bots.items.link.draft", defaultValue: "Draft")
    case "closed": String(localized: "bots.items.link.closed", defaultValue: "Closed")
    case "open": String(localized: "bots.items.link.open", defaultValue: "Open")
    default: String(localized: "bots.items.link.notRead", defaultValue: "Not read yet")
    }
  }

  private static func checks(_ checks: String?) -> String? {
    switch checks {
    case "success": String(localized: "bots.items.link.checksPassing", defaultValue: "Checks passing")
    case "failure": String(localized: "bots.items.link.checksFailing", defaultValue: "Checks failing")
    case "pending": String(localized: "bots.items.link.checksPending", defaultValue: "Checks pending")
    default: nil
    }
  }

  static func title(_ row: BotItemLinkRow) -> String {
    switch row {
    case .worker(let link):
      return link.title.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "bots.chats.untitledWorker", defaultValue: "Worker")
    case .github(let link):
      let number = String(link.number)
      return link.title
        ?? (link.isPullRequest
          ? String(localized: "bots.items.link.pr", defaultValue: "PR #\(number)")
          : String(localized: "bots.items.link.issue", defaultValue: "Issue #\(number)"))
    case .serverPullRequest: return String(localized: "bots.items.link.serverPr", defaultValue: "PR not shown for server work yet")
    case .web(_, let title, _): return title
    case .file(let path): return BotItemLinkName.file(path)
    case .automation(let link): return waitLabel(name: link.title, on: link.on, title: true)
    }
  }

  private static func subtitle(_ row: BotItemLinkRow) -> String? {
    switch row {
    case .github(let link):
      let live = link.state == "open" || link.state == "draft"
      return [link.title != nil || link.showsRepo ? link.reference : nil, live ? checks(link.checks) ?? state(link) : state(link)]
        .compactMap { $0 }.joined(separator: " · ")
    case .automation: return String(localized: "bots.items.link.automationOn", defaultValue: "Will wake the agent for this item")
    default: return nil
    }
  }

  /// Everything a row says, for the search on the full list.
  static func searchWords(_ row: BotItemLinkRow) -> String {
    var words = [title(row), subtitle(row)]
    switch row {
    case .github(let link): words += [link.url, "\(link.repo)#\(link.number)"]
    case .web(let url, _, _): words.append(url)
    case .file(let path): words.append(path)
    case .worker(let link): words += [link.ref, link.hostName, link.agent]
    default: break
    }
    return words.compactMap { $0 }.joined(separator: "\n")
  }

  // MARK: Cells

  func fill(_ cell: UITableViewCell, _ row: BotItemLinkRow) {
    cell.accessoryView = nil
    cell.selectionStyle = opens(row) ? .default : .none
    if case .worker(let link) = row {
      let mark: BotChatLineConfiguration.Mark = switch link.workerState {
      case .running: .dot("working")
      case .unreachable: .dot("unverifiable")
      case .done: .dot("done")
      case .failed: .failed
      }
      var content = BotChatLineConfiguration(mark: mark, title: Self.title(row))
      content.titleLines = 2
      content.line = link.hostName
      let now = Date().timeIntervalSince1970 * 1000
      content.trailing = switch link.workerState {
      case .unreachable: String(localized: "bots.chats.statusUnknown", defaultValue: "Status unknown")
      case .running: link.startedAt.map { ToolStepWords.duration(max(0, Int((now - $0) / 1000))) }
      default:
        link.startedAt.flatMap { from in link.settledAt.map { ToolStepWords.duration(max(0, Int(($0 - from) / 1000))) } }
      }
      cell.contentConfiguration = content
      return
    }
    var content = UIListContentConfiguration.subtitleCell()
    content.text = Self.title(row)
    content.textProperties.font = .systemFont(ofSize: 15)
    content.textProperties.color = Palette.textPrimary
    content.textProperties.numberOfLines = 3
    content.secondaryText = Self.subtitle(row)
    content.secondaryTextProperties.font = .systemFont(ofSize: 13)
    content.secondaryTextProperties.color = Palette.textSecondary
    content.imageProperties.reservedLayoutSize = CGSize(width: 18, height: 18)
    content.imageToTextPadding = 10
    content.imageProperties.tintColor = Palette.textMuted
    switch row {
    case .github(let link):
      if link.isPullRequest {
        content.image = PullRequestBadge.icon(link.state ?? "").image(size: 15)
        if let state = link.state { content.imageProperties.tintColor = PullRequestBadge.color(state) }
        if link.state == "open" || link.state == "draft", link.checks == "success" || link.checks == "failure" {
          let passed = link.checks == "success"
          let mark = UIImageView(image: (passed ? Lucide.check : Lucide.x).image(size: 14, strokeWidth: 2.5))
          mark.tintColor = passed ? Palette.statusGreen : Palette.statusRed
          cell.accessoryView = mark
        }
      } else {
        content.image = (link.state == "closed" ? Lucide.circleCheck : .circleDot).image(size: 15)
        if let state = link.state { content.imageProperties.tintColor = PullRequestBadge.color(state == "closed" ? "merged" : "open") }
      }
      cell.accessibilityLabel = [Self.title(row), Self.state(link), Self.checks(link.checks), "\(link.repo)#\(link.number)"]
        .compactMap { $0 }.joined(separator: ", ")
    case .serverPullRequest:
      content.image = Lucide.gitPullRequest.image(size: 15)
      content.textProperties.color = Palette.textMuted
    case .web(let url, let title, let brand):
      content.image = brand.map { ConnectorMark.logo($0, size: 16) } ?? Lucide.link2.image(size: 15)
      cell.accessibilityLabel = "\(title), \(url)"
    case .file(let path):
      content.image = Lucide.fileText.image(size: 15)
      cell.accessibilityLabel = "\(BotItemLinkName.file(path)), \(path)"
    case .automation: content.image = Lucide.hourglass.image(size: 15)
    case .worker: break
    }
    cell.contentConfiguration = content
  }

  // MARK: Opening

  func opens(_ row: BotItemLinkRow) -> Bool {
    switch row {
    case .worker(let link): !link.neverStarted
    case .serverPullRequest, .automation: false
    default: true
    }
  }

  func open(_ row: BotItemLinkRow, from cell: UIView?) {
    guard let presenter, opens(row) else { return }
    switch row {
    case .worker(let link): openWorker(link)
    case .github(let link): if let url = URL(string: link.url) { links.open(url, from: presenter, anchor: cell) }
    case .web(let url, _, _): if let url = URL(string: url) { links.open(url, from: presenter, anchor: cell) }
    case .file(let path): openFile(path, anywhere: false)
    case .serverPullRequest, .automation: break
    }
  }

  func menu(_ row: BotItemLinkRow) -> UIContextMenuConfiguration? {
    let url: String?
    let copy: String
    switch row {
    case .github(let link): (url, copy) = (link.url, link.url)
    case .web(let link, _, _): (url, copy) = (link, link)
    case .file(let path): (url, copy) = (nil, path)
    default: return nil
    }
    return UIContextMenuConfiguration(actionProvider: { _ in
      var actions: [UIMenuElement] = []
      if let url = url.flatMap(URL.init) {
        actions.append(
          UIAction(
            title: String(localized: "bots.items.link.openInBrowser", defaultValue: "Open in browser"),
            image: Lucide.externalLink.image(size: 18)
          ) { _ in UIApplication.shared.open(url) })
      }
      actions.append(
        UIAction(
          title: url == nil
            ? String(localized: "bots.items.link.copyPath", defaultValue: "Copy path")
            : String(localized: "bots.items.link.copyLink", defaultValue: "Copy link"),
          image: Lucide.copy.image(size: 18)
        ) { _ in UIPasteboard.general.string = copy })
      return UIMenu(children: actions)
    })
  }

  /// Where the worker is, by its Dispatch: the bot's own chats know most; the host finds the rest.
  private func openWorker(_ link: BotItem.Link) {
    let dispatch = link.latest ?? link.ref
    let session = session
    let bot = session.bots.bots.first { $0.homeWorktreeId == home }?.id
    Task { [weak presenter] in
      if let bot, let tree = try? await session.api.botChatTree(botId: bot),
        let worker = tree.workers.first(where: { $0.dispatchId == dispatch }), worker.worktreeId != nil
      {
        guard presenter?.viewIfLoaded?.window != nil else { return }
        return BotChatOpener.open(worker, near: session, from: presenter?.navigationController)
      }
      let found = try? await session.api.openWorker(dispatch: dispatch)
      guard let presenter, presenter.viewIfLoaded?.window != nil else { return }
      guard let found else { return ChatLinkHandler.showUnavailable(from: presenter) }
      Haptics.select()
      presenter.navigationController?.pushViewController(
        SessionViewController(session: session, worktreeId: found.worktreeId, paneKey: ChatPane.key(found.sessionId)), animated: true)
    }
  }

  /// A file by the path an item or a comment names. A link's stays in the bot's folder; a comment's may be anywhere.
  func openFile(_ path: String, anywhere: Bool) {
    guard let presenter, let home else { return ChatLinkHandler.showUnavailable(from: presenter) }
    let session = session
    // A teammate's reach ends at the bot's folder.
    let anywhere = anywhere && session.bots.bots.first { $0.homeWorktreeId == home }?.viewer == nil
    Task { [weak presenter] in
      let found = try? await session.api.resolvePath(worktreeId: home, pathText: path)
      guard let presenter, presenter.viewIfLoaded?.window != nil else { return }
      let navigation = presenter.navigationController
      switch found {
      case let .worktree(id, relative, isDirectory) where anywhere || id == home:
        navigation?.pushViewController(
          isDirectory
            ? FileExplorerViewController(session: session, worktreeId: id)
            : FilePreviewViewController(session: session, worktreeId: id, path: relative), animated: true)
      case .worktree:
        Toast.shared.show(
          String(
            localized: "bots.items.link.fileInOtherWorkspace",
            defaultValue: "\(path) isn't in this bot's folder. Open it from its workspace's Files."), kind: .error)
      case .absolute(let grant) where anywhere:
        navigation?.pushViewController(
          FilePreviewViewController(session: session, worktreeId: home, path: grant.absolutePath, artifact: grant), animated: true)
      case .absolute:
        Toast.shared.show(
          String(localized: "bots.items.link.fileOutside", defaultValue: "\(path) isn't in this bot's folder"), kind: .error)
      case nil: ChatLinkHandler.showUnavailable(from: presenter)
      }
    }
  }
}

/// Every link of an item, with a search and one kind at a time (items/MobileBotItemLinksPage.tsx).
final class BotItemLinksViewController: UITableViewController, UISearchResultsUpdating {
  private enum Kind: CaseIterable {
    case all, workers, pullRequests, files

    var title: String {
      switch self {
      case .all: String(localized: "bots.share.all", defaultValue: "All")
      case .workers: String(localized: "agents.filterSheet.workers", defaultValue: "Workers")
      case .pullRequests: String(localized: "tasks.providerViewProjection.pullRequests", defaultValue: "PRs")
      case .files: String(localized: "bots.panel.files", defaultValue: "Files")
      }
    }

    func has(_ row: BotItemLinkRow) -> Bool {
      switch (self, row) {
      case (.all, _), (.workers, .worker), (.files, .file), (.pullRequests, .serverPullRequest): true
      case (.pullRequests, .github(let link)): link.isPullRequest
      default: false
      }
    }
  }

  private let model: BotItemPageModel
  private var links: BotItemLinkRows
  private var kind = Kind.all
  private var kinds: [Kind] = []
  private var rows: [BotItemLinkRow] = []
  private let search = UISearchController(searchResultsController: nil)
  private let filter = UISegmentedControl()

  init(model: BotItemPageModel, links: BotItemLinkRows) {
    self.model = model
    self.links = links
    super.init(style: .insetGrouped)
    self.links.presenter = self
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.items.view.links", defaultValue: "Links")
    navigationItem.largeTitleDisplayMode = .never
    tableView.backgroundColor = Palette.bgBase
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    search.searchResultsUpdater = self
    search.obscuresBackgroundDuringPresentation = false
    search.searchBar.placeholder = String(localized: "hostScreen.hostBottomBar.search", defaultValue: "Search")
    navigationItem.searchController = search
    filter.addAction(
      UIAction { [weak self] _ in
        guard let self, kinds.indices.contains(filter.selectedSegmentIndex) else { return }
        kind = kinds[filter.selectedSegmentIndex]
        reload()
      }, for: .valueChanged)
  }

  override func updateProperties() {
    super.updateProperties()
    reload()
  }

  func updateSearchResults(for searchController: UISearchController) { reload() }

  private func reload() {
    let all = BotItemLinkRow.rows(model.item?.links ?? [])
    let present = Kind.allCases.filter { kind in kind == .all || all.contains(where: kind.has) }
    if !present.contains(kind) { kind = .all }
    let titles = present.map { "\($0.title) \(all.count(where: $0.has))" }
    if present != kinds || titles != (0..<filter.numberOfSegments).map({ filter.titleForSegment(at: $0) ?? "" }) {
      kinds = present
      filter.removeAllSegments()
      for (index, title) in titles.enumerated() { filter.insertSegment(withTitle: title, at: index, animated: false) }
    }
    filter.selectedSegmentIndex = kinds.firstIndex(of: kind) ?? 0
    let words = (search.searchBar.text ?? "").trimmingCharacters(in: .whitespaces)
    rows = all.filter { row in
      kind.has(row) && (words.isEmpty || BotItemLinkRows.searchWords(row).localizedCaseInsensitiveContains(words))
    }
    tableView.reloadData()
    var empty = UIContentUnavailableConfiguration.empty()
    empty.text = String(localized: "common.noMatch.title", defaultValue: "No matches")
    contentUnavailableConfiguration = rows.isEmpty ? empty : nil
  }

  override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    guard kinds.count > 2 else { return nil }
    let header = UITableViewHeaderFooterView()
    filter.translatesAutoresizingMaskIntoConstraints = false
    header.contentView.addSubview(filter)
    NSLayoutConstraint.activate([
      filter.topAnchor.constraint(equalTo: header.contentView.topAnchor, constant: Spacing.sm),
      filter.bottomAnchor.constraint(equalTo: header.contentView.bottomAnchor, constant: -Spacing.md),
      filter.leadingAnchor.constraint(equalTo: header.contentView.leadingAnchor),
      filter.trailingAnchor.constraint(equalTo: header.contentView.trailingAnchor),
    ])
    return header
  }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    cell.backgroundColor = Palette.bgPanel
    cell.accessibilityLabel = nil
    links.fill(cell, rows[indexPath.row])
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    links.open(rows[indexPath.row], from: tableView.cellForRow(at: indexPath))
  }

  override func tableView(
    _ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint
  ) -> UIContextMenuConfiguration? { links.menu(rows[indexPath.row]) }
}
