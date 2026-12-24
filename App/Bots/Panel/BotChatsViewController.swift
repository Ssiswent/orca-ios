import OrcaCore
import UIKit

/// The panel's Chats tab (bots/MobileBotChatsTab.tsx): Home Chat, side chats, connector threads and automation
/// runs, each with the workers it started. A tap opens the chat, or the worker's workspace.
final class BotChatsViewController: UITableViewController, UISearchResultsUpdating {
  private enum Search {
    case idle, reading
    case found(BotChatSearch)
    case failed
  }

  private let route: BotRoute
  private let model: BotChatsModel
  private let onOpen: (String) -> Void
  private let search = UISearchController(searchResultsController: nil)
  private var query = ""
  private var searching: Task<Void, Never>?
  private var found = Search.idle
  private var drawn = BotChatsModel.Drawn()
  private var lines: [BotChatLine] = []
  private var ticking: Timer?

  init(route: BotRoute, onOpen: @escaping (String) -> Void) {
    self.route = route
    self.onOpen = onOpen
    model = BotChatsModel(session: route.session, botId: route.botId)
    super.init(style: .plain)
    search.searchResultsUpdater = self
    search.obscuresBackgroundDuringPresentation = false
    search.hidesNavigationBarDuringPresentation = false
    search.searchBar.placeholder = String(localized: "bots.chats.search", defaultValue: "Search chats and workers")
    navigationItem.searchController = search
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var session: HostSession { route.session }

  override func viewDidLoad() {
    super.viewDidLoad()
    tableView.backgroundColor = Palette.bgBase
    tableView.separatorStyle = .none
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    tableView.refreshControl = UIRefreshControl(
      frame: .zero,
      primaryAction: UIAction { [weak self] action in
        self?.model.read()
        (action.sender as? UIRefreshControl)?.endRefreshing()
      })
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    model.start()
    ticking = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    model.stop()
    ticking?.invalidate()
  }

  /// A running worker's clock.
  private func tick() {
    for path in tableView.indexPathsForVisibleRows ?? [] where path.row < lines.count {
      guard case .worker(let chat, let key) = lines[path.row], drawn.worker(chat, key)?.state == .running,
        let cell = tableView.cellForRow(at: path)
      else { continue }
      cell.contentConfiguration = configuration(lines[path.row])
    }
  }

  private func configuration(_ line: BotChatLine) -> BotChatLineConfiguration? {
    BotChatLineConfiguration.make(line, in: drawn, model: model)
  }

  override func updateProperties() {
    super.updateProperties()
    rebuild()
  }

  private var result: BotChatSearch? {
    if case .found(let result) = found { return result }
    return nil
  }

  private func rebuild() {
    drawn = model.drawn(search: result)
    lines = drawn.lines
    if !query.isEmpty, result == nil { lines = [] }
    let bare = model.tree.map { $0.chats.allSatisfy(\.isHome) } ?? true
    search.searchBar.isEnabled = route.online && !bare
    tableView.reloadData()
    showState()
  }

  private var notes: [String] {
    if let result { return result.more > 0 ? [String(localized: "bots.chats.moreMatches", defaultValue: "\(result.more) more matches. Search for more of a name to narrow it.")] : [] }
    guard let chats = model.tree?.chats, chats.count == 1, chats[0].isHome, chats[0].preview == nil else { return [] }
    return [
      String(
        localized: "bots.chats.empty",
        defaultValue: "Side chats, Slack and Linear threads and automation runs show up here, each with the workers it starts.")
    ]
  }

  private func showState() {
    var config: UIContentUnavailableConfiguration?
    func empty(_ icon: Lucide, _ title: String?, _ body: String? = nil, button: String? = nil, action: (() -> Void)? = nil) {
      var next = UIContentUnavailableConfiguration.empty()
      next.image = icon.image(size: 34, strokeWidth: 1.6)
      next.imageProperties.tintColor = Palette.textMuted
      next.text = title
      next.secondaryText = body
      if let button, let action {
        var glass = UIButton.Configuration.glass()
        glass.title = button
        next.button = glass
        next.buttonProperties.primaryAction = UIAction { _ in action() }
      }
      config = next
    }
    let retry = String(localized: "common.retry", defaultValue: "Retry")
    if !query.isEmpty {
      switch found {
      case .idle, .reading:
        config = .loading()
        config?.text = String(localized: "bots.chats.searching", defaultValue: "Searching chats and workers…")
      case .failed:
        empty(
          .circleAlert, String(localized: "bots.chats.searchFailedTitle", defaultValue: "Couldn’t search chats"),
          button: String(localized: "bots.chats.searchRetry", defaultValue: "Try again")
        ) { [weak self] in self?.ask() }
      case .found(let result) where result.rows.isEmpty:
        empty(.searchX, String(localized: "bots.chats.noResults", defaultValue: "Try a different chat or worker name."))
      case .found: break
      }
    } else if model.tree == nil {
      if !route.online {
        empty(.wifiOff, route.offlineText)
      } else if model.failed {
        empty(.circleAlert, String(localized: "bots.chats.readFailedTitle", defaultValue: "Couldn’t load chats"), button: retry) {
          [weak self] in self?.model.read()
        }
      } else {
        config = .loading()
        config?.text = String(localized: "bots.chats.loading", defaultValue: "Loading chats…")
      }
    } else if lines.isEmpty {
      empty(
        .messageSquare, String(localized: "bots.chats.none", defaultValue: "No chats yet"),
        String(localized: "bots.chats.noneBody", defaultValue: "Conversations with \(route.bot?.name ?? "") will appear here."))
    }
    contentUnavailableConfiguration = config
  }

  // MARK: Search, on the desktop

  func updateSearchResults(for searchController: UISearchController) {
    let next = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard next != query else { return }
    query = next
    ask(after: .milliseconds(200))
  }

  private func ask(after delay: Duration = .zero) {
    searching?.cancel()
    guard !query.isEmpty else {
      found = .idle
      return rebuild()
    }
    if result == nil { found = .reading }
    rebuild()
    let words = query
    searching = Task {
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      let answer = try? await session.api.searchBotChats(botId: route.botId, query: words)
      guard !Task.isCancelled else { return }
      found = answer.map(Search.found) ?? .failed
      rebuild()
    }
  }

  // MARK: Table

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { lines.count }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    cell.backgroundColor = .clear
    cell.contentConfiguration = configuration(lines[indexPath.row])
    return cell
  }

  /// Why the list may be old, above it.
  override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    guard model.tree != nil, !route.online || model.failed else { return nil }
    let view = UITableViewHeaderFooterView()
    var content = UIListContentConfiguration.subtitleCell()
    content.image = (route.online ? Lucide.circleAlert : Lucide.wifiOff).image(size: 18, strokeWidth: 2)
    content.imageProperties.tintColor = Palette.textSecondary
    content.text = route.online ? String(localized: "bots.chats.refreshFailed", defaultValue: "Couldn’t refresh chats") : route.offlineText
    content.secondaryText = String(localized: "bots.chats.lastRead", defaultValue: "Showing the last available chats.")
    content.textProperties.font = .systemFont(ofSize: 14, weight: .medium)
    content.secondaryTextProperties.color = Palette.textSecondary
    view.contentConfiguration = content
    if route.online {
      let retry = UIButton(
        configuration: .plain(),
        primaryAction: UIAction(title: String(localized: "common.retry", defaultValue: "Retry")) { [weak self] _ in self?.model.read() })
      retry.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(retry)
      NSLayoutConstraint.activate([
        retry.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
        retry.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      ])
    }
    return view
  }

  override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
    lines.isEmpty ? nil : notes.first.map(SettingsList.footer)
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    BotChatOpener.tap(lines[indexPath.row], drawn: drawn, model: model, from: navigationController, openChat: onOpen)
  }

  override func tableView(
    _ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard case .chat(let id, _) = lines[indexPath.row], let chat = drawn.chats[id], route.online, chat.offersDelete,
      session.status?.supports(HostAPI.phoneChatDelete) == true
    else { return nil }
    return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
      UIMenu(children: [
        UIAction(title: String(localized: "bots.chats.open", defaultValue: "Open"), image: Lucide.messageSquare.image(size: 18)) { _ in
          self?.onOpen(chat.liveSessionId ?? chat.id)
        },
        UIAction(
          title: String(localized: "bots.chats.delete", defaultValue: "Delete chat"), image: Lucide.trash2.image(size: 18),
          attributes: .destructive
        ) { _ in self?.confirmDelete(chat) },
      ])
    })
  }

  private func confirmDelete(_ chat: BotChat) {
    guard let row = lines.firstIndex(where: { if case .chat(chat.id, _) = $0 { true } else { false } }),
      let cell = tableView.cellForRow(at: IndexPath(row: row, section: 0))
    else { return }
    let sheet = UIAlertController(
      title: String(localized: "chats.delete.title", defaultValue: "Delete this chat?"),
      message: String(
        localized: "chats.delete.descriptionHost",
        defaultValue: "It's deleted permanently from \(session.name). This can't be undone."), preferredStyle: .actionSheet)
    sheet.addAction(
      UIAlertAction(title: String(localized: "chats.delete.action", defaultValue: "Delete"), style: .destructive) { [weak self] _ in
        self?.delete(chat)
      })
    sheet.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    sheet.popoverPresentationController?.sourceView = cell
    sheet.popoverPresentationController?.sourceRect = cell.bounds
    present(sheet, animated: true)
  }

  private func delete(_ chat: BotChat) {
    // Not queued: a chat deleted on some later reconnect would surprise.
    guard route.online else { return Toast.shared.show(route.offlineText, kind: .error) }
    Task {
      do {
        let refusal = try await session.api.deleteBotChat(sessionId: chat.id)
        if let refusal, refusal != "not-found" { Toast.shared.show(Self.refusal(refusal), kind: .error) }
        model.read()
      } catch {
        Toast.shared.show(String(localized: "chats.delete.failed", defaultValue: "Couldn't delete the chat"), kind: .error)
      }
    }
  }

  private static func refusal(_ reason: String) -> String {
    switch reason {
    case "group": String(localized: "chats.delete.groupRoom", defaultValue: "A group room's chat can't be deleted")
    case "home": String(localized: "chats.delete.home", defaultValue: "A managed agent's Home Chat can't be deleted")
    case "workers": String(localized: "chats.delete.workerOwed", defaultValue: "An orchestration still waits on this chat")
    default: String(localized: "chats.delete.failed", defaultValue: "Couldn't delete the chat")
    }
  }
}

/// What a tap on a line of a bot's chats does, the same in the panel and the workspace list.
@MainActor
enum BotChatOpener {
  static func tap(
    _ line: BotChatLine, drawn: BotChatsModel.Drawn, model: BotChatsModel, from navigation: UINavigationController?,
    openChat: (String) -> Void
  ) {
    switch line {
    case .chat(let id, _):
      guard let chat = drawn.chats[id] else { return }
      if let run = chat.run {
        // A run in a terminal alone lives on the desktop's Automations page.
        guard let worktreeId = run.worktreeId else { return }
        push(model.session, worktreeId, run.paneKey, from: navigation)
      } else {
        openChat(chat.liveSessionId ?? chat.id)
      }
    case .worker(let chat, let key):
      if let worker = drawn.worker(chat, key) { open(worker, near: model.session, from: navigation) }
    case .runs(let id):
      UISelectionFeedbackGenerator().selectionChanged()
      model.toggleRuns(id)
    default:
      UISelectionFeedbackGenerator().selectionChanged()
      model.step(line)
    }
  }

  static func open(_ worker: BotChatWorker, near session: HostSession, from navigation: UINavigationController?) {
    guard let worktreeId = worker.worktreeId, let session = self.session(running: worker, near: session) else { return }
    push(session, worktreeId, worker.paneKey, from: navigation)
  }

  private static func push(_ session: HostSession, _ worktreeId: String, _ paneKey: String?, from navigation: UINavigationController?) {
    Haptics.select()
    navigation?.pushViewController(SessionViewController(session: session, worktreeId: worktreeId, paneKey: paneKey), animated: true)
  }

  /// The paired desktop that has the worker's workspace: usually the bot's own.
  private static func session(running worker: BotChatWorker, near session: HostSession) -> HostSession? {
    guard worker.hostId != nil, let id = worker.worktreeId, session.worktree(id: id) == nil else { return session }
    return AppModel.shared.hosts.lazy.compactMap { AppModel.shared.session(for: $0.id) }.first { $0.worktree(id: id) != nil }
  }
}
