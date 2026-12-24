import OrcaCore
import UIKit

struct BotKey: Hashable {
  let hostId: UUID
  let botId: String
}

/// Every bot on every paired desktop, newest activity first, with the desktop it runs on.
@MainActor
enum BotDirectory {
  /// The paired desktops, each followed by the servers behind it (home-relayed-bot-groups.ts): none while its own Bots
  /// are off, nor one that is down with nothing kept to show.
  static func sessions(_ model: AppModel) -> [HostSession] {
    let computers = model.orderedHosts.compactMap { model.session(for: $0.id) }
    let servers = RelayedServer.once(computers.filter { $0.botsAvailability != .off }.map { ($0, HostServers.shown($0)) })
    return computers.flatMap { computer -> [HostSession] in
      let behind = servers.filter { $0.computer === computer }.compactMap { _, server -> HostSession? in
        guard let session = computer.session(forServer: server.id) else { return nil }
        // Reading one that sleeps would wake it.
        if server.relay == .ready { Task { session.start() } }
        return server.relay == .ready || !session.bots.bots.isEmpty || !session.botGroups.isEmpty ? session : nil
      }
      return [computer] + behind
    }
  }

  static func all(_ model: AppModel) -> [(key: BotKey, bot: Bot, session: HostSession)] {
    var rows: [(BotKey, Bot, HostSession, Bool, Double)] = []
    for session in sessions(model) {
      for bot in session.bots.bots {
        let facts = session.rowFacts(of: bot)
        rows.append((BotKey(hostId: session.host.id, botId: bot.id), bot, session, facts.face == .ask, max(facts.activityAt, bot.createdAt ?? 0)))
      }
    }
    // What asks leads, then newest activity.
    return rows.sorted { $0.3 != $1.3 ? $0.3 : $0.4 > $1.4 }.map { ($0.0, $0.1, $0.2) }
  }

  /// Names two rows share, which then say their desktop.
  static func sharedNames(_ bots: [Bot]) -> Set<String> {
    var seen = Set<String>()
    return Set(bots.map { $0.name.lowercased() }.filter { !seen.insert($0).inserted })
  }

  /// Why a new bot can't go on this desktop; nil when it can.
  static func refusal(_ session: HostSession) -> String? {
    if session.connectionState != .connected { return BotRowText.offline }
    if session.botsAvailability == .off {
      return String(localized: "bots.new.botsOffOn", defaultValue: "Bots are off on \(session.name)")
    }
    guard let status = session.status, session.botsAvailability != .loading else {
      return String(localized: "bots.new.checking", defaultValue: "Checking…")
    }
    return status.supports(HostCapability.botCreate)
      ? nil : String(localized: "bots.list.updateOrcaOn", defaultValue: "Update Orca on \(session.name)")
  }

  /// Opens the bot's home on the chat `paneKey` names, else on its Home Chat, started when it never ran.
  /// `draft` goes in Home Chat's composer, unsent.
  @discardableResult
  static func open(
    _ bot: Bot, in session: HostSession, from navigation: UINavigationController?, paneKey: String? = nil, draft: String? = nil
  ) -> SessionViewController {
    let home = SessionViewController(
      session: session, worktreeId: bot.homeWorktreeId, sessionId: paneKey == nil ? bot.chatSessionId : nil, paneKey: paneKey)
    navigation?.pushViewController(home, animated: true)
    if let chat = paneKey.flatMap(ChatPane.sessionId) {
      home.loadViewIfNeeded()
      home.showChat(chat)
    } else if paneKey == nil {
      home.startHomeChat(of: bot, draft: draft)
    }
    return home
  }

  /// A tap on the bot's row: the chat whose words the row shows.
  static func openRow(_ bot: Bot, in session: HostSession, from navigation: UINavigationController?) {
    open(bot, in: session, from: navigation, paneKey: session.rowFacts(of: bot).paneKey)
  }
}

/// The Bots tab (home/tabs/MobileHomeBotsTab.tsx): the bots that need the owner first, then every bot, room and
/// desktop folder, newest activity first.
final class BotsViewController: UIViewController, UICollectionViewDelegate, UISearchResultsUpdating, OpenRowList {
  private enum Section: Hashable { case requests, needsYou, all, notes }

  private struct FolderKey: Hashable {
    let hostId: UUID
    let folderId: String
  }

  private enum RowKey: Hashable {
    case bot(BotKey)
    case group(hostId: UUID, groupId: String)
    case folder(FolderKey)
    case shared(hostId: UUID, shareId: String)
    case request(hostId: UUID, shareId: String)
    case retry(UUID)
    case groupStatus(UUID)
    case note(String)
  }

  private struct Entry {
    var key: RowKey
    var at: Double
    var name: String
    var host: String
    var inFolder = false
  }

  private let model = AppModel.shared
  private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: layout())
  private var dataSource: UICollectionViewDiffableDataSource<Section, RowKey>!
  private var bots: [BotKey: (bot: Bot, session: HostSession)] = [:]
  private var groups: [RowKey: (group: BotGroup, session: HostSession)] = [:]
  private var folders: [FolderKey: (folder: BotFolder, title: String, members: [RowKey])] = [:]
  private var shared: [RowKey: SharedAgents.Row] = [:]
  private var requests: [RowKey: SharedAgentRequest] = [:]
  private var answering: Set<RowKey> = []
  private var texts: [RowKey: (title: String, detail: String?)] = [:]
  private var sharedNames: Set<String> = []
  private var indented: Set<RowKey> = []
  private var needsYouCount = 0
  /// Folds this phone changed; the desktop's own say goes for the rest.
  private var folds = UserDefaults.standard.dictionary(forKey: "orca.bots.folderFolds") as? [String: Bool] ?? [:]
  private var query = ""
  private let search = UISearchController(searchResultsController: nil)
  private var retrying: Set<UUID> = []
  private var add: UIBarButtonItem!
  private var clock: Timer?

  private var sessions: [HostSession] { BotDirectory.sessions(model) }

  // MARK: New bot, new group

  private func newBot() {
    let ready = sessions.first { BotDirectory.refusal($0) == nil }
    guard let session = ready else { return }
    present(
      NewBotViewController.sheet(session: session, sessions: sessions) { [weak self] bot, session, draft in
        BotDirectory.open(bot, in: session, from: self?.navigationController, draft: draft)
      }, animated: true)
  }

  private var groupHosts: [HostSession] {
    sessions.filter {
      $0.connectionState == .connected && $0.status?.supports(HostCapability.botGroups) == true && $0.bots.bots.count >= 2
    }
  }

  private func newGroup(on session: HostSession) {
    present(
      BotGroupMembersViewController.sheet(session: session, group: nil) { [weak self] group in
        self?.navigationController?.pushViewController(BotGroupViewController(session: session, group: group), animated: true)
      }, animated: true)
  }

  private func updateAdd() {
    let canBot = sessions.contains { BotDirectory.refusal($0) == nil }
    let hosts = groupHosts
    let bot = UIAction(
      title: String(localized: "bots.new.title", defaultValue: "New bot"), image: Lucide.bot.image(size: 18)
    ) { [weak self] _ in self?.newBot() }
    let groupTitle = String(localized: "bots.groups.newGroup", defaultValue: "New group")
    let groupImage = Lucide.users.image(size: 18)
    let group: UIMenuElement = hosts.count == 1
      ? UIAction(title: groupTitle, image: groupImage) { [weak self] _ in self?.newGroup(on: hosts[0]) }
      : UIMenu(
        title: String(localized: "home.bots.newGroupOn", defaultValue: "New group on"), image: groupImage,
        children: hosts.map { host in UIAction(title: host.name) { [weak self] _ in self?.newGroup(on: host) } })
    // One thing to make runs on the tap; two ask which.
    add.menu = nil
    add.primaryAction = nil
    add.image = Lucide.plus.image(size: 20, strokeWidth: 2)
    if canBot, hosts.isEmpty {
      add.primaryAction = UIAction(image: Lucide.plus.image(size: 20, strokeWidth: 2)) { [weak self] _ in self?.newBot() }
      add.accessibilityLabel = String(localized: "bots.new.title", defaultValue: "New bot")
    } else {
      add.menu = UIMenu(children: (canBot ? [bot] : []) + [group])
      add.accessibilityLabel = String(localized: "home.bots.new", defaultValue: "New bot or group")
    }
    navigationItem.rightBarButtonItem = canBot || !hosts.isEmpty ? add : nil
  }

  // MARK: View

  override func viewDidLoad() {
    super.viewDidLoad()
    title = HomeTab.bots.title
    view.backgroundColor = Palette.bgBase
    navigationItem.largeTitleDisplayMode = .inline
    add = UIBarButtonItem(image: Lucide.plus.image(size: 20, strokeWidth: 2))
    search.searchResultsUpdater = self
    search.obscuresBackgroundDuringPresentation = false
    search.searchBar.placeholder = String(localized: "home.bots.search", defaultValue: "Search bots")
    navigationItem.preferredSearchBarPlacement = .integratedButton
    collection.backgroundColor = Palette.bgBase
    collection.delegate = self
    collection.keyboardDismissMode = .onDrag
    view.addSubview(collection)
    collection.pin(to: view)
    makeDataSource()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    for session in sessions { session.watchChatStatuses() }
    setNeedsUpdateProperties()
    // Ages, stale asks and limits move without an event.
    clock = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.setNeedsUpdateProperties() }
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    clock?.invalidate()
  }

  private func isOpen(_ key: RowKey) -> Bool {
    switch key {
    case .bot(let id): bots[id].map { isOpen(workspace: $0.0.homeWorktreeId, on: $0.1) } ?? false
    case .group(_, let id): groups[key].map { isOpen(group: id, on: $0.1) } ?? false
    case .shared(_, let id): isOpen(sharedAgent: id)
    default: false
    }
  }

  func showOpenRow() { if isViewLoaded { dataSource.redraw(collection) } }

  private func makeDataSource() {
    let cell = UICollectionView.CellRegistration<UICollectionViewListCell, RowKey> { [weak self] cell, _, key in
      guard let self else { return }
      fill(cell, key)
      cell.backgroundConfiguration = rowBackground(isOpen: isOpen(key))
    }
    dataSource = UICollectionViewDiffableDataSource(collectionView: collection) { collection, indexPath, key in
      collection.dequeueConfiguredReusableCell(using: cell, for: indexPath, item: key)
    }
    let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
      elementKind: UICollectionView.elementKindSectionHeader
    ) { [weak self] cell, _, indexPath in
      guard let self else { return }
      var content = UIListContentConfiguration.header()
      content.textProperties.font = .systemFont(ofSize: 13, weight: .medium)
      content.textProperties.color = Palette.textSecondary
      content.textProperties.transform = .none
      switch self.dataSource.sectionIdentifier(for: indexPath.section) {
      case .needsYou:
        content.text = "\(String(localized: "agents.sections.needsYou", defaultValue: "Needs you"))  \(self.needsYouCount)"
        content.textProperties.color = Palette.agentQuestionText
      default: content.text = String(localized: "home.bots.allBots", defaultValue: "All bots")
      }
      cell.contentConfiguration = content
    }
    dataSource.supplementaryViewProvider = { collection, _, indexPath in
      collection.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
    }
  }

  private func fill(_ cell: UICollectionViewListCell, _ key: RowKey) {
    cell.accessories = []
    let inset = indented.contains(key) ? Spacing.lg + 26 : Spacing.lg
    switch key {
    case .bot(let id):
      guard let (bot, session) = bots[id] else { return }
      let host = sharedNames.contains(bot.name.lowercased()) || session.connectionState != .connected ? session.name : nil
      var content = BotRowConfiguration.make(bot: bot, session: session, hostName: host)
      content.inset = inset
      cell.contentConfiguration = content
    case .group:
      guard let (group, session) = groups[key] else { return }
      var content = BotGroupRowConfiguration(group: group, session: session)
      content.inset = inset
      if sharedNames.contains(group.name.lowercased()) || session.connectionState != .connected { content.hostName = session.name }
      cell.contentConfiguration = content
    case .folder(let id):
      guard let (folder, title, members) = folders[id] else { return }
      cell.contentConfiguration = BotFolderRowConfiguration(
        folder: folder, title: title, faces: members.compactMap(face), count: members.count,
        hasGroup: members.contains { if case .group = $0 { true } else { false } }, folded: isFolded(id, folder),
        unread: members.contains(where: isLoud))
    case .shared:
      cell.contentConfiguration = shared[key].map(SharedAgentRowConfiguration.init)
    case .request:
      cell.contentConfiguration = requests[key].map {
        SharedAgentRequestRowConfiguration(request: $0, answering: answering.contains(key))
      }
    case .retry, .groupStatus, .note:
      var content = UIListContentConfiguration.subtitleCell()
      content.text = texts[key]?.title
      content.textProperties.font = .systemFont(ofSize: 13)
      content.textProperties.color = Palette.textMuted
      content.secondaryText = texts[key]?.detail
      content.secondaryTextProperties.color = Palette.textMuted
      cell.contentConfiguration = content
      if case .retry = key {
        cell.accessories = [
          .label(
            text: String(localized: "common.retry", defaultValue: "Retry"),
            options: .init(tintColor: Palette.textPrimary, font: .systemFont(ofSize: 14, weight: .medium)))
        ]
      }
    }
  }

  private func face(_ key: RowKey) -> (Bot, HostSession)? {
    switch key {
    case .bot(let id): bots[id].map { ($0.bot, $0.session) }
    case .group:
      groups[key].flatMap { entry in
        entry.group.members.lazy.compactMap { entry.session.bot(id: $0.botId) }.first.map { ($0, entry.session) }
      }
    default: nil
    }
  }

  private func isLoud(_ key: RowKey) -> Bool {
    guard case .bot(let id) = key, let (bot, session) = bots[id] else { return false }
    return [.unread, .ask].contains(session.rowFacts(of: bot).face)
  }

  // MARK: Rows

  override func updateProperties() {
    super.updateProperties()
    let sessions = sessions
    let now = Date().timeIntervalSince1970 * 1000
    bots = [:]
    groups = [:]
    folders = [:]
    shared = [:]
    requests = [:]
    texts = [:]
    indented = []
    var asking: [(RowKey, Double)] = []
    var entries: [Entry] = []
    for session in sessions {
      for bot in session.bots.bots {
        let key = BotKey(hostId: session.host.id, botId: bot.id)
        bots[key] = (bot, session)
        let facts = session.rowFacts(of: bot, now: now)
        entries.append(
          Entry(key: .bot(key), at: max(facts.activityAt, bot.createdAt ?? 0), name: bot.name, host: session.name))
        if facts.face == .ask { asking.append((.bot(key), facts.asking.first?.updatedAt ?? facts.activityAt)) }
      }
      for group in session.botGroups {
        let key = RowKey.group(hostId: session.host.id, groupId: group.id)
        groups[key] = (group, session)
        entries.append(Entry(key: key, at: group.latest?.at ?? group.createdAt, name: group.name, host: session.name))
      }
      let hostId = session.host.id
      for agent in model.sharedAgents.rows(on: hostId) {
        let key = RowKey.shared(hostId: hostId, shareId: agent.id)
        shared[key] = agent
        // Read here, so the row redraws when its host comes and goes.
        _ = agent.isLive
        entries.append(
          Entry(
            key: key, at: agent.bot.flatMap(SharedAgentText.activityAt) ?? 0, name: agent.name, host: agent.listing.ownerName))
      }
      for request in model.sharedAgents.requests(on: hostId) {
        requests[.request(hostId: hostId, shareId: request.id)] = request
      }
    }
    entries.sort { $0.at > $1.at }
    asking.sort { $0.1 > $1.1 }
    needsYouCount = asking.count
    let names = entries.map { $0.name.lowercased() }
    var seen = Set<String>()
    sharedNames = Set(names.filter { !seen.insert($0).inserted })

    var snapshot = NSDiffableDataSourceSnapshot<Section, RowKey>()
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if !needle.isEmpty {
      let filed = Dictionary(
        sessions.flatMap { session in
          session.bots.folders.flatMap { folder in
            folder.keys.map { ("\(session.host.id)/\($0.split(separator: "/").last ?? "")", folder.name.lowercased()) }
          }
        }, uniquingKeysWith: { a, _ in a })
      let found = entries.filter { entry in
        entry.name.lowercased().contains(needle) || entry.host.lowercased().contains(needle)
          || filed[Self.memberKey(entry.key)]?.contains(needle) == true
      }
      if !found.isEmpty {
        snapshot.appendSections([.all])
        snapshot.appendItems(found.map(\.key), toSection: .all)
      }
    } else {
      if !requests.isEmpty {
        snapshot.appendSections([.requests])
        snapshot.appendItems(requests.sorted { ($0.value.botName, $0.value.id) < ($1.value.botName, $1.value.id) }.map(\.key))
      }
      if !asking.isEmpty {
        snapshot.appendSections([.needsYou])
        snapshot.appendItems(asking.map(\.0), toSection: .needsYou)
      }
      let rest = filed(entries.filter { entry in !asking.contains { $0.0 == entry.key } }, sessions: sessions)
      if !rest.isEmpty {
        snapshot.appendSections([.all])
        snapshot.appendItems(rest, toSection: .all)
      }
      let notes = notes(sessions)
      if !notes.isEmpty, !entries.isEmpty || !requests.isEmpty {
        snapshot.appendSections([.notes])
        snapshot.appendItems(notes, toSection: .notes)
      }
    }
    snapshot.reconfigureItems(snapshot.itemIdentifiers)
    dataSource.apply(snapshot, animatingDifferences: view.window != nil)
    for path in collection.indexPathsForVisibleSupplementaryElements(ofKind: UICollectionView.elementKindSectionHeader)
    where dataSource.sectionIdentifier(for: path.section) == .needsYou {
      let cell = collection.supplementaryView(forElementKind: UICollectionView.elementKindSectionHeader, at: path)
        as? UICollectionViewListCell
      if var content = cell?.contentConfiguration as? UIListContentConfiguration {
        content.text = "\(String(localized: "agents.sections.needsYou", defaultValue: "Needs you"))  \(needsYouCount)"
        cell?.contentConfiguration = content
      }
    }
    if navigationItem.searchController == nil, !entries.isEmpty { navigationItem.searchController = search }
    if entries.isEmpty, needle.isEmpty { navigationItem.searchController = nil }
    updateAdd()
    contentUnavailableConfiguration =
      entries.isEmpty && requests.isEmpty ? emptyState(sessions) : snapshot.numberOfItems == 0 ? UIContentUnavailableConfiguration.search() : nil
  }

  private static func memberKey(_ key: RowKey) -> String {
    switch key {
    case .bot(let id): "\(id.hostId)/\(id.botId)"
    case .group(let hostId, let groupId): "\(hostId)/\(groupId)"
    default: ""
    }
  }

  private func isFolded(_ key: FolderKey, _ folder: BotFolder) -> Bool {
    folds["\(key.hostId)/\(key.folderId)"] ?? folder.folded
  }

  /// Each desktop's own folders, where their newest member would be, with the members under an open one.
  private func filed(_ entries: [Entry], sessions: [HostSession]) -> [RowKey] {
    var folderOf: [String: FolderKey] = [:]
    var names: [String: Int] = [:]
    var known: [FolderKey: (BotFolder, HostSession)] = [:]
    // A desktop files its servers' bots too; where two desktops disagree, neither does.
    var servers: [String: FolderKey?] = [:]
    for session in sessions where session.server == nil {
      for folder in session.bots.folders {
        let id = FolderKey(hostId: session.host.id, folderId: folder.id)
        known[id] = (folder, session)
        names[folder.name.lowercased(), default: 0] += 1
        // A folder's keys are `<computer>/<id>`.
        for key in folder.keys {
          let slash = key.lastIndex(of: "/")
          let place = slash.map { key[..<$0] } ?? "local"
          let member = slash.map { key[key.index(after: $0)...] } ?? key[...]
          if place == "local" {
            folderOf["\(session.host.id)/\(member)"] = id
          } else if place.hasPrefix("runtime:"), let server = session.session(forServer: String(place)) {
            let key = "\(server.host.id)/\(member)"
            if let held = servers[key], held != id { servers[key] = .some(nil) } else { servers[key] = id }
          }
        }
      }
    }
    for case (let key, let id?) in servers where folderOf[key] == nil { folderOf[key] = id }
    var members: [FolderKey: [RowKey]] = [:]
    for entry in entries {
      if let id = folderOf[Self.memberKey(entry.key)] { members[id, default: []].append(entry.key) }
    }
    for (id, rows) in members {
      guard let (folder, session) = known[id] else { continue }
      let title = names[folder.name.lowercased(), default: 0] > 1 ? "\(folder.name) · \(session.name)" : folder.name
      folders[id] = (folder, title, rows)
    }
    var placed = Set<FolderKey>()
    return entries.flatMap { entry -> [RowKey] in
      guard let id = folderOf[Self.memberKey(entry.key)], let folder = folders[id] else { return [entry.key] }
      guard placed.insert(id).inserted else { return [] }
      guard !isFolded(id, folder.folder) else { return [.folder(id)] }
      indented.formUnion(folder.members)
      return [.folder(id)] + folder.members
    }
  }

  /// Quiet lines under the rows: a desktop whose bots couldn't be read, is off, too old or away.
  private func notes(_ sessions: [HostSession]) -> [RowKey] {
    var keys: [RowKey] = []
    func add(_ key: RowKey, _ title: String) {
      texts[key] = (title, nil)
      keys.append(key)
    }
    for session in sessions where session.connectionState == .connected {
      switch session.botsAvailability {
      case .failed:
        add(
          .retry(session.host.id),
          retrying.contains(session.host.id)
            ? String(localized: "home.bots.loading", defaultValue: "Loading bots…")
            : String(localized: "home.bots.readFailed", defaultValue: "Couldn’t load bots on \(session.name)."))
      case .off:
        add(.note("off-\(session.host.id)"), String(localized: "bots.list.offEnd", defaultValue: "Bots are off on \(session.name)."))
      case .unsupported:
        add(
          .note("old-\(session.host.id)"),
          String(localized: "bots.list.updateToSee", defaultValue: "Update Orca on \(session.name) to see its bots."))
      case .loading, .ready: break
      }
      let message: String? = switch session.botGroupListingState {
      case .failed: String(localized: "bots.groups.listFailed", defaultValue: "Couldn’t load group chats")
      case .ready(incomplete: true):
        String(localized: "bots.groups.listIncomplete", defaultValue: "Some group chat data couldn’t be loaded")
      case .loading, .unavailable, .ready(incomplete: false): nil
      }
      if let message { add(.groupStatus(session.host.id), message) }
    }
    let away = sessions.filter { $0.connectionState != .connected && $0.bots.bots.isEmpty }
    if away.count == 1 {
      add(.note("away"), String(localized: "bots.list.cantReach", defaultValue: "Can’t reach \(away[0].name). Its bots show when it’s back."))
    } else if away.count > 1 {
      add(
        .note("away"),
        String(localized: "home.bots.cantReachMany", defaultValue: "Can’t reach \(away.count) computers. Their bots show when they’re back."))
    }
    return keys
  }

  // MARK: Empty states

  private func emptyState(_ sessions: [HostSession]) -> UIContentUnavailableConfiguration {
    var config = UIContentUnavailableConfiguration.empty()
    config.textProperties.font = .systemFont(ofSize: 17, weight: .semibold)
    config.secondaryTextProperties.color = Palette.textSecondary
    config.imageProperties.tintColor = Palette.textMuted
    func button(_ title: String, _ action: @escaping () -> Void) {
      var button = UIButton.Configuration.prominentGlass()
      button.title = title
      button.baseBackgroundColor = Palette.createActionFill
      config.button = button
      config.buttonProperties.primaryAction = UIAction { _ in action() }
    }
    guard !sessions.isEmpty else {
      config.image = Self.mascots()
      config.text = String(localized: "home.bots.pairTitle", defaultValue: "Bots on your phone")
      config.secondaryText = String(localized: "home.bots.pairComputer", defaultValue: "Pair a computer to see its bots here.")
      button(String(localized: "bots.link.pairAction", defaultValue: "Pair a computer")) { [weak self] in self?.pairDesktop() }
      return config
    }
    let connected = sessions.filter { $0.connectionState == .connected }
    if connected.contains(where: { $0.botsAvailability == .ready }) {
      config.image = Self.mascots()
      config.text = String(localized: "home.bots.noBotsTitle", defaultValue: "No bots yet")
      if let session = connected.first(where: { BotDirectory.refusal($0) == nil }) {
        _ = session
        config.secondaryText = String(
          localized: "home.bots.firstBody", defaultValue: "Start with a template or describe what you want your bot to do.")
        button(String(localized: "bots.new.title", defaultValue: "New bot")) { [weak self] in self?.newBot() }
      }
      return config
    }
    if connected.contains(where: { $0.botsAvailability == .loading }) {
      var loading = UIContentUnavailableConfiguration.loading()
      loading.text = String(localized: "home.bots.loading", defaultValue: "Loading bots…")
      return loading
    }
    if let failed = connected.first(where: { $0.botsAvailability == .failed }) {
      config.image = Lucide.circleAlert.image(size: 34, strokeWidth: 1.6)
      config.text = String(localized: "home.bots.readFailed", defaultValue: "Couldn’t load bots on \(failed.name).")
      button(String(localized: "common.retry", defaultValue: "Retry")) { [weak self] in self?.retry(failed.host.id) }
      return config
    }
    let off = connected.filter { $0.botsAvailability == .off }
    if !off.isEmpty {
      config.image = Lucide.bot.image(size: 34, strokeWidth: 1.6)
      config.text = off.count == 1
        ? String(localized: "bots.new.botsOffOn", defaultValue: "Bots are off on \(off[0].name)")
        : String(localized: "home.bots.offManyTitle", defaultValue: "Bots are off on your computers")
      config.secondaryText = off.count == 1
        ? String(
          localized: "home.bots.offOneBody",
          defaultValue: "To turn them on, open Orca on \(off[0].name) and go to Settings › Bots › Enable bots.")
        : String(
          localized: "home.bots.offManyBody",
          defaultValue: "To turn them on, open Orca on each computer and go to Settings › Bots › Enable bots.")
      return config
    }
    if let old = connected.first {
      return HostUpdateNotice.screen(
        old, feature: String(localized: "home.bots.needsNewerOrca", defaultValue: "Bots need a newer version."), from: self,
        recheck: { [weak self] in self?.retry(old.host.id) })
    }
    config.image = Lucide.wifiOff.image(size: 34, strokeWidth: 1.6)
    config.text = String(localized: "home.bots.unavailable", defaultValue: "Bots unavailable")
    config.secondaryText = String(localized: "home.bots.checkComputers", defaultValue: "Check your computer connections in Feed.")
    button(String(localized: "home.bots.openFeed", defaultValue: "Open Feed")) { [weak self] in
      (self?.tabBarController as? HomeTabController)?.open(.feed)
    }
    return config
  }

  private static func mascots() -> UIImage {
    let size = CGSize(width: 116, height: 52)
    return UIGraphicsImageRenderer(size: size).image { context in
      for (index, id) in ["A1", "G1", "D1"].enumerated() {
        let view = BotAvatarView(size: 48, circular: true)
        view.show(mascot: id)
        view.frame = CGRect(x: 0, y: 0, width: 48, height: 48)
        view.layoutIfNeeded()
        context.cgContext.saveGState()
        context.cgContext.translateBy(x: CGFloat(index) * 34, y: 2)
        view.layer.render(in: context.cgContext)
        context.cgContext.restoreGState()
      }
    }.withRenderingMode(.alwaysOriginal)
  }

  private func pairDesktop() {
    (tabBarController as? HomeTabController)?.open(.feed)
    let feed = (tabBarController as? HomeTabController)?.selectedList?.viewControllers.first as? FeedViewController
    feed?.pairDesktop()
  }

  private func answer(_ request: SharedAgentRequest, on hostId: UUID, accept: Bool) {
    let key = RowKey.request(hostId: hostId, shareId: request.id)
    guard answering.insert(key).inserted else { return }
    setNeedsUpdateProperties()
    Task {
      let done = await model.sharedAgents.answer(request, on: hostId, accept: accept)
      answering.remove(key)
      setNeedsUpdateProperties()
      guard !done else { return }
      Toast.shared.show(
        String(localized: "bots.share.requestFailed", defaultValue: "Couldn’t answer the request. Try again."), kind: .error)
    }
  }

  private func retry(_ hostId: UUID) {
    guard let session = model.session(for: hostId), retrying.insert(hostId).inserted else { return }
    setNeedsUpdateProperties()
    Task {
      await session.refresh()
      retrying.remove(hostId)
      setNeedsUpdateProperties()
    }
  }

  private func layout() -> UICollectionViewLayout {
    UICollectionViewCompositionalLayout { [weak self] index, environment in
      var list = UICollectionLayoutListConfiguration(appearance: .plain)
      list.showsSeparators = false
      list.backgroundColor = Palette.bgBase
      let section = self?.dataSource.sectionIdentifier(for: index)
      // "All bots" is only said under something.
      list.headerMode = section == .needsYou || (section == .all && index > 0) ? .supplementary : .none
      return NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
    }
  }

  func updateSearchResults(for searchController: UISearchController) {
    let text = searchController.searchBar.text ?? ""
    guard text != query else { return }
    query = text
    setNeedsUpdateProperties()
  }

  func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
    switch dataSource.itemIdentifier(for: indexPath) {
    case .note, .groupStatus, nil: false
    case .request(let hostId, let shareId): !answering.contains(.request(hostId: hostId, shareId: shareId))
    default: true
    }
  }

  func collectionView(
    _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard let key = indexPaths.first.flatMap(dataSource.itemIdentifier), let (group, session) = groups[key] else { return nil }
    let menu = BotGroupActions.menu(for: group, session: session, from: self)
    return menu.isEmpty ? nil : UIContextMenuConfiguration(actionProvider: { _ in UIMenu(children: menu) })
  }

  func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    Haptics.select()
    collectionView.deselectItem(at: indexPath, animated: true)
    guard let key = dataSource.itemIdentifier(for: indexPath) else { return }
    switch key {
    case .bot(let id):
      guard let (bot, session) = bots[id] else { return }
      BotDirectory.openRow(bot, in: session, from: navigationController)
    case .group:
      guard let (group, session) = groups[key] else { return }
      navigationController?.pushViewController(BotGroupViewController(session: session, group: group), animated: true)
    case .folder(let id):
      guard let folder = folders[id]?.folder else { return }
      folds["\(id.hostId)/\(id.folderId)"] = !isFolded(id, folder)
      UserDefaults.standard.set(folds, forKey: "orca.bots.folderFolds")
      setNeedsUpdateProperties()
    case .shared:
      // It opens while its owner's computer is away: its page says so.
      guard let agent = shared[key] else { return }
      navigationController?.pushViewController(SharedAgentViewController(row: agent), animated: true)
    case .request(let hostId, _):
      guard let request = requests[key] else { return }
      present(SharedAgentInviteViewController.sheet(request) { [weak self] in self?.answer(request, on: hostId, accept: $0) }, animated: true)
    case .retry(let hostId): retry(hostId)
    case .note, .groupStatus: break
    }
  }
}
