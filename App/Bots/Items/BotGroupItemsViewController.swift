import Observation
import OrcaCore
import UIKit

/// The items of a room's bots (bots/use-mobile-bot-group-items.tsx): what its rooms took on, or everything its members
/// have, read bot by bot and merged into one set of groups.
@MainActor
@Observable
final class BotGroupItemsModel {
  @ObservationIgnored let session: HostSession
  @ObservationIgnored let groupId: String
  /// Everything the members have, not only what came from this group.
  var everywhere = false { didSet { if everywhere != oldValue { rebuild() } } }
  /// The members picked; nil for all of them.
  var picked: Set<String>?
  var needsYouOnly = false
  private(set) var models: [BotItemsModel] = []
  @ObservationIgnored private var routes: [String: BotRoute] = [:]
  @ObservationIgnored private var chats: [String] = []
  @ObservationIgnored private var running = false

  init(session: HostSession, group: BotGroup) {
    self.session = session
    groupId = group.id
  }

  var group: BotGroup? { session.botGroups.first { $0.id == groupId } }
  /// Only this desktop's members: it holds no one else's items.
  var members: [Bot] { group?.members.compactMap { session.bot(id: $0.botId) } ?? [] }

  var shown: [BotItemsModel] {
    guard let picked, models.contains(where: { picked.contains($0.route.botId) }) else { return models }
    return models.filter { picked.contains($0.route.botId) }
  }

  var filters: Bool { everywhere || needsYouOnly || shown.count < models.count }

  func clearFilters() {
    everywhere = false
    picked = nil
    needsYouOnly = false
  }

  func start() {
    running = true
    sync()
    for route in routes.values { route.start() }
    for model in models { model.start() }
  }

  func stop() {
    running = false
    for route in routes.values { route.stop() }
    for model in models { model.stop() }
  }

  func read() {
    for route in routes.values { route.read() }
    for model in models { model.read() }
  }

  /// Follows the members and the rooms' sessions as they change.
  func sync() {
    let ids = members.map(\.id)
    let next = group?.sessionIds ?? []
    if ids != models.map(\.route.botId) || (!everywhere && next != chats) { rebuild() }
  }

  private func rebuild() {
    chats = group?.sessionIds ?? []
    for model in models { model.stop() }
    let ids = members.map(\.id)
    for (id, route) in routes where !ids.contains(id) {
      route.stop()
      routes[id] = nil
    }
    models = ids.map { id in
      let route = routes[id] ?? BotRoute(session: session, botId: id)
      if routes[id] == nil {
        routes[id] = route
        if running { route.start() }
      }
      let model = BotItemsModel(route: route, chatIds: everywhere ? nil : chats)
      model.marksSeen = false
      if running { model.start() }
      return model
    }
  }

  func owner(_ item: BotItem) -> BotItemsModel? { models.first { $0.item(item.uid) != nil } }

  func groups(now: Double) -> [BotItemsModel.Group: [BotItem]] {
    let shown = shown
    var groups = BotItemsModel.groups(shown, now: now)
    groups[.closed] = BotItem.closedInTimeOrder(
      shown.map { model in (model.all.filter { !$0.status.isOpen }, model.closedCursor != nil) })
    return needsYouOnly ? groups.filter { $0.key == .needsYou } : groups
  }

  var asks: [(ask: BotAsk, bot: BotItemsModel)] {
    let asks = shown.flatMap { model in model.asks.map { ($0, model) } }
    return asks.filter(\.0.approval) + asks.filter { !$0.0.approval }
  }

  var closedTotal: Int { needsYouOnly ? 0 : shown.reduce(0) { $0 + $1.closedTotal } }
  var allRead: Bool { group != nil && shown.allSatisfy { $0.listing != nil } }
  var error: String? { shown.lazy.compactMap(\.error).first }
  var hasMoreClosed: Bool { shown.contains { $0.closedCursor != nil } }

  func readMoreClosed() async -> Bool {
    var read = true
    for model in shown where model.closedCursor != nil {
      if await !model.readMoreClosed() { read = false }
    }
    return read
  }

  /// Where an item comes from, once the list holds more than this group's.
  func source(chatId: String, home: Bool, title: String?) -> String? {
    guard everywhere, group?.room(ofSession: chatId) == nil else { return nil }
    if let name = session.botGroups.first(where: { $0.room(ofSession: chatId) != nil })?.name { return name }
    if home { return String(localized: "bots.items.homeChat", defaultValue: "Home Chat") }
    return title?.isEmpty == false ? title : String(localized: "bots.items.chatFallback", defaultValue: "Chat")
  }
}

/// A room's Items (bots/MobileBotGroupItems.tsx): its members' items in one list, each saying whose it is.
final class BotGroupItemsViewController: UITableViewController {
  /// Shows the group's room with this thread, its first room for nil.
  var onOpenRoom: ((String?) -> Void)?

  private typealias Group = BotItemsModel.Group
  private enum Row {
    case notice
    case ask(BotAsk, BotItemsModel)
    case item(BotItem)
    case more(Int)
  }

  private enum Section: Equatable {
    case notice, clear
    case group(Group)
  }

  private static let groupRows = 5
  private let model: BotGroupItemsModel
  private var session: HostSession { model.session }
  private var online: Bool { session.connectionState == .connected }
  private var folded: Set<Group> = Set(Group.allCases.filter(\.foldedByDefault))
  private var shown: [Group: Int] = [:]
  private var readingClosed = false
  private var sections: [(section: Section, count: Int, rows: [Row])] = []
  private var filterItem: UIBarButtonItem!
  private var ticking: Timer?
  private lazy var desk: BotItemRowDesk = {
    let desk = BotItemRowDesk(
      session: session, homeOf: { [weak self] in self?.model.owner($0)?.route.bot?.homeWorktreeId ?? "" },
      moves: { [unowned self] in BotItemMoves(session: self.session, presenter: self) { [weak self] _ in self?.model.read() } })
    desk.onOpen = { [weak self] in self?.open($0, walk: []) }
    desk.onOpenChat = { [weak self] item in
      self?.openChat(item.chatGone ? nil : item.originChatId, of: item)
    }
    return desk
  }()

  init(session: HostSession, group: BotGroup) {
    model = BotGroupItemsModel(session: session, group: group)
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.largeTitleDisplayMode = .never
    tableView.backgroundColor = Palette.bgBase
    tableView.selfSizingInvalidation = .enabledIncludingConstraints
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    tableView.register(BotItemGroupHeader.self, forHeaderFooterViewReuseIdentifier: "group")
    tableView.refreshControl = UIRefreshControl(
      frame: .zero,
      primaryAction: UIAction { [weak self] action in
        self?.model.read()
        (action.sender as? UIRefreshControl)?.endRefreshing()
      })
    filterItem = UIBarButtonItem(image: Lucide.listFilter.image(size: 20), style: .plain, target: nil, action: nil)
    filterItem.accessibilityLabel = String(localized: "bots.items.filter.label", defaultValue: "Filter items")
    filterItem.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] in $0(self?.filterMenu() ?? []) }])
    navigationItem.rightBarButtonItem = filterItem
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    model.start()
    // Ages, snoozes that end and the switch to Stale move with the clock.
    ticking = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.rebuild() }
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    ticking?.invalidate()
    ticking = nil
    model.stop()
    BotNeedsYouAnswers.shared.flush()
  }

  override func updateProperties() {
    super.updateProperties()
    model.sync()
    rebuild()
  }

  // MARK: Rows

  private func rebuild() {
    model.shown.forEach { $0.followPrompts() }
    let groups = model.groups(now: Date().timeIntervalSince1970 * 1000)
    let needs = model.asks.map { Row.ask($0.ask, $0.bot) } + (groups[.needsYou] ?? []).map(Row.item)
    let waiting = needs.count - model.asks.count { $0.bot.isOthers($0.ask) }
    let working = groups[.working]?.count ?? 0
    title = model.group?.name ?? String(localized: "bots.groups.group", defaultValue: "Group")
    navigationItem.subtitle = [
      waiting == 0 ? nil : String(localized: "bots.groups.items.needsYouCount", defaultValue: "\(waiting) needs you"),
      working == 0 ? nil : String(localized: "bots.groups.items.workingCount", defaultValue: "\(working) working"),
    ].compactMap { $0 }.joined(separator: " · ")
    filterItem?.isSelected = model.filters

    var next: [(section: Section, count: Int, rows: [Row])] = []
    let listed = needs.count + groups.reduce(0) { $0 + ($1.key == .needsYou ? 0 : $1.value.count) } + model.closedTotal
    if model.allRead, listed > 0 {
      if !online || model.error != nil { next.append((.notice, 0, [.notice])) }
      if online, model.error == nil, needs.isEmpty, working == 0, !model.needsYouOnly, model.shown.count == model.models.count {
        next.append((.clear, 0, []))
      }
      for group in Group.allCases {
        let rows = group == .needsYou ? needs : (groups[group] ?? []).map(Row.item)
        let total = group == .closed ? max(rows.count, model.closedTotal) : rows.count
        guard total > 0 else { continue }
        guard !folded.contains(group) else {
          next.append((.group(group), total, []))
          continue
        }
        // Approvals never fold away.
        let approvals = rows.filter { if case .ask(let ask, _) = $0 { ask.approval } else { false } }.count
        var shownRows = Array(rows.prefix(max(shown[group] ?? Self.groupRows, approvals)))
        if group == .needsYou, rows.count == shownRows.count + 1 { shownRows = rows }
        if total > shownRows.count { shownRows.append(.more(total - shownRows.count)) }
        next.append((.group(group), total, shownRows))
      }
    }
    sections = next
    tableView.reloadData()
    contentUnavailableConfiguration = next.isEmpty ? state() : nil
  }

  private func state() -> UIContentUnavailableConfiguration {
    var glass = UIButton.Configuration.glass()
    if !model.allRead {
      guard online else {
        var config = UIContentUnavailableConfiguration.empty()
        config.image = Lucide.wifiOff.image(size: 34, strokeWidth: 1.6)
        config.imageProperties.tintColor = Palette.textMuted
        config.text = String(
          format: String(localized: "common.offline.waitingFor", defaultValue: "Waiting for %@"), session.name)
        return config
      }
      guard let error = model.error else {
        var config = UIContentUnavailableConfiguration.loading()
        config.text = String(localized: "bots.items.loading", defaultValue: "Loading items…")
        return config
      }
      var config = UIContentUnavailableConfiguration.empty()
      config.image = Lucide.circleAlert.image(size: 34, strokeWidth: 1.6)
      config.imageProperties.tintColor = Palette.textMuted
      config.text = String(localized: "bots.items.readFailedTitle", defaultValue: "Couldn’t load items")
      config.secondaryText = error
      glass.title = String(localized: "common.retry", defaultValue: "Retry")
      config.button = glass
      config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.model.read() }
      return config
    }
    var config = UIContentUnavailableConfiguration.empty()
    config.image = Lucide.inbox.image(size: 34, strokeWidth: 1.6)
    config.imageProperties.tintColor = Palette.textMuted
    if model.filters {
      config.text =
        !model.needsYouOnly
        ? String(localized: "bots.items.empty.filtered", defaultValue: "No items match.")
        : model.everywhere
          ? String(localized: "bots.items.empty.needsYou", defaultValue: "Nothing needs you.")
          : String(
            localized: "bots.groups.items.allClearInGroup", defaultValue: "Nothing needs you in \(model.group?.name ?? "")")
      glass.title = String(localized: "bots.items.filter.clearAll", defaultValue: "Clear filters")
      config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.model.clearFilters() }
    } else {
      config.text = String(localized: "bots.groups.items.emptyTitle", defaultValue: "No items from this group yet")
      guard !model.members.isEmpty else { return config }
      glass.title = String(localized: "bots.groups.items.showEverywhere", defaultValue: "Show everywhere")
      config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.model.everywhere = true }
    }
    config.button = glass
    return config
  }

  /// Which bots, which rooms and Needs you only (bots/MobileBotGroupItemsFilter.tsx).
  private func filterMenu() -> [UIMenuElement] {
    let model = model
    let scope = [
      UIAction(title: model.group?.name ?? "", state: model.everywhere ? .off : .on) { _ in model.everywhere = false },
      UIAction(
        title: String(localized: "bots.groups.items.filterEverywhere", defaultValue: "Everywhere"), state: model.everywhere ? .on : .off
      ) { _ in model.everywhere = true },
    ]
    let on = Set(model.shown.map(\.route.botId))
    let bots = model.models.map { member in
      let id = member.route.botId
      let open = member.all.filter(\.status.isOpen).count
      return UIAction(
        title: member.route.bot?.name ?? "", subtitle: open > 0 ? "\(open)" : nil, attributes: .keepsMenuPresented,
        state: on.contains(id) ? .on : .off
      ) { action in
        let now = Set(model.shown.map(\.route.botId))
        let next = now.symmetricDifference([id])
        // Every bot, or none, is the same list: all of them.
        model.picked = next.isEmpty || next.count == model.models.count ? nil : next
        action.state = next.contains(id) || next.isEmpty ? .on : .off
      }
    }
    var menu: [UIMenuElement] = [
      UIMenu(
        title: String(localized: "bots.groups.items.filterShow", defaultValue: "Show items from"),
        options: [.displayInline, .singleSelection], children: scope),
      UIMenu(title: String(localized: "bots.groups.items.filterBot", defaultValue: "Bot"), options: .displayInline, children: bots),
      UIMenu(
        options: .displayInline,
        children: [
          UIAction(
            title: String(localized: "bots.items.filter.needsYou", defaultValue: "Needs you only"),
            image: Lucide.hand.image(size: 18), state: model.needsYouOnly ? .on : .off
          ) { _ in model.needsYouOnly.toggle() }
        ]),
    ]
    if model.filters {
      menu.append(
        UIAction(
          title: String(localized: "bots.items.filter.clearAll", defaultValue: "Clear filters"), image: Lucide.x.image(size: 18)
        ) { _ in model.clearFilters() })
    }
    return menu
  }

  // MARK: Opening

  private func open(_ item: BotItem, walk: [String]) {
    let page = BotItemViewController(session: session, item: item)
    page.onOpenChat = { [weak self] in self?.openChat($0, of: item) }
    page.walk = walk
    page.findItem = { [weak self] uid in self?.model.models.lazy.compactMap { $0.item(uid) }.first }
    page.readMoreClosed = { [weak self] in
      guard let self, await self.model.readMoreClosed() else { return nil }
      return self.model.groups(now: Date().timeIntervalSince1970 * 1000)[.closed]?.map(\.uid)
    }
    navigationController?.pushViewController(page, animated: true)
  }

  private func openChat(_ chatId: String?, of item: BotItem) {
    guard let bot = model.owner(item)?.route.bot else { return }
    openChat(chatId, of: bot)
  }

  /// This group's room in place, another group's, or the bot's own chat; its Home Chat for nil.
  private func openChat(_ chatId: String?, of bot: Bot) {
    guard let chatId, chatId != bot.chatSessionId else {
      BotDirectory.open(bot, in: session, from: navigationController)
      return
    }
    if let room = model.group?.room(ofSession: chatId) { onOpenRoom?(room); return }
    for group in session.botGroups {
      guard let room = group.room(ofSession: chatId) else { continue }
      navigationController?.pushViewController(BotGroupViewController(session: session, group: group, threadId: room), animated: true)
      return
    }
    BotDirectory.open(bot, in: session, from: navigationController, paneKey: ChatPane.key(chatId))
  }

  private func open(_ ask: BotAsk, of member: BotItemsModel) {
    BotNeedsYouAnswers.shared.flush()
    switch ask.target {
    case .chat(let chat):
      if let bot = member.route.bot { openChat(chat.isHome ? nil : chat.liveSessionId ?? chat.id, of: bot) }
    case .worker(let worker): BotChatOpener.open(worker, near: session, from: navigationController)
    case nil: break
    }
  }

  // MARK: Table

  override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }

  override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    let entry = sections[section]
    guard entry.section != .notice else { return nil }
    let header = tableView.dequeueReusableHeaderFooterView(withIdentifier: "group") as? BotItemGroupHeader
    switch entry.section {
    case .notice: return nil
    case .clear:
      header?.showClear(
        model.everywhere
          ? String(localized: "bots.items.empty.allClear", defaultValue: "Nothing needs you")
          : String(
            localized: "bots.groups.items.allClearInGroup", defaultValue: "Nothing needs you in \(model.group?.name ?? "")"))
    case .group(let group):
      let isFolded = folded.contains(group)
      let fresh =
        group == .closed && isFolded
        ? (model.groups(now: Date().timeIntervalSince1970 * 1000)[.closed] ?? []).filter { model.owner($0)?.unseen($0) == true }.count : 0
      header?.configure(title: group.title, count: entry.count, unseen: fresh, folded: isFolded) { [weak self] in
        guard let self else { return }
        self.folded.formSymmetricDifference([group])
        self.rebuild()
      }
    }
    return header
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    cell.backgroundColor = Palette.bgPanel
    cell.accessoryView = nil
    cell.accessibilityLabel = nil
    cell.selectionStyle = .default
    cell.contentView.alpha = 1
    let entry = sections[indexPath.section]
    let dead = !online || model.error != nil
    switch entry.rows[indexPath.row] {
    case .notice:
      var content = UIListContentConfiguration.subtitleCell()
      content.text =
        online
        ? String(localized: "bots.items.readFailedShort", defaultValue: "Couldn’t load items.")
        : String(localized: "bots.items.write.offline", defaultValue: "\(session.name) is offline.")
      content.secondaryText = String(localized: "bots.items.lastRead", defaultValue: "Showing the last items read.")
      content.secondaryTextProperties.color = Palette.textSecondary
      cell.contentConfiguration = content
      cell.selectionStyle = .none
      guard online else { break }
      var style = UIButton.Configuration.gray()
      style.cornerStyle = .capsule
      style.title = String(localized: "bots.items.retry", defaultValue: "Retry")
      let retry = UIButton(configuration: style, primaryAction: UIAction { [weak self] _ in self?.model.read() })
      retry.sizeToFit()
      cell.accessoryView = retry
    case .item(let item):
      guard case .group(let group) = entry.section, let owner = model.owner(item), let bot = owner.route.bot else { break }
      var row = desk.configuration(
        item, in: group, unseen: owner.unseen(item), checked: nil, dead: dead,
        width: tableView.bounds.width - tableView.layoutMargins.left - tableView.layoutMargins.right)
      row.owner = .init(
        bot: bot, session: session,
        source: model.source(chatId: item.originChatId, home: item.chatKind == "home", title: item.chatTitle))
      cell.contentConfiguration = row
      cell.contentView.alpha = dead ? 0.6 : 1
      cell.accessibilityLabel = "#\(item.number) \(item.title), \(bot.name), \(BotItemStatusText.name(item.status))"
    case .ask(let ask, let member):
      var row = BotItemRowDesk.ask(
        ask, prompts: online && model.error == nil ? member.prompts : nil,
        width: tableView.bounds.width - tableView.layoutMargins.left - tableView.layoutMargins.right
      ) { [weak self] in self?.open(ask, of: member) }
      if let bot = member.route.bot {
        let chat = member.tree?.chats.first { $0.id == ask.chatId }
        row.owner = .init(
          bot: bot, session: session, source: model.source(chatId: ask.chatId, home: chat?.isHome == true, title: chat?.title))
      }
      cell.contentConfiguration = row
      cell.contentView.alpha = dead || ask.target == nil ? 0.5 : 1
      cell.accessibilityLabel = String(
        localized: "bots.needs.actionFor",
        defaultValue: "\(String(localized: "bots.needs.open", defaultValue: "Open")): \(ask.title)")
    case .more(let count):
      var content = UIListContentConfiguration.cell()
      content.text = String(localized: "bots.items.group.showMore", defaultValue: "Show \(count) more")
      content.textProperties.color = Palette.accentBlue
      content.textProperties.font = .systemFont(ofSize: 15)
      cell.contentConfiguration = content
      if readingClosed, entry.section == .group(.closed) {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        cell.accessoryView = spinner
      }
    }
    return cell
  }

  override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
    switch sections[indexPath.section].rows[indexPath.row] {
    case .notice: false
    case .ask(let ask, _): ask.target != nil && online
    default: online && model.error == nil
    }
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard case .group(let group) = sections[indexPath.section].section else { return }
    switch sections[indexPath.section].rows[indexPath.row] {
    case .notice: break
    case .item(let item):
      Haptics.select()
      let items = model.groups(now: Date().timeIntervalSince1970 * 1000)[group] ?? []
      let missing = group == .closed ? max(0, model.closedTotal - items.count) : 0
      open(item, walk: group == .needsYou ? [] : items.map(\.uid) + Array(repeating: "", count: missing))
    case .ask(let ask, let member):
      Haptics.select()
      open(ask, of: member)
    case .more: showMore(group)
    }
  }

  private func showMore(_ group: Group) {
    UISelectionFeedbackGenerator().selectionChanged()
    let next = group == .needsYou ? .max : (shown[group] ?? Self.groupRows) + Self.groupRows
    let loaded = model.groups(now: Date().timeIntervalSince1970 * 1000)[group]?.count ?? 0
    guard group == .closed, next > loaded, model.hasMoreClosed else {
      shown[group] = next
      return rebuild()
    }
    guard !readingClosed else { return }
    readingClosed = true
    rebuild()
    Task {
      let read = await model.readMoreClosed()
      readingClosed = false
      if read {
        shown[group] = next
      } else {
        Toast.shared.show(
          String(localized: "bots.items.readFailedClosedPage", defaultValue: "Couldn’t read more closed items."), kind: .error)
      }
      rebuild()
    }
  }

  override func tableView(
    _ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard case .item(let item) = sections[indexPath.section].rows[indexPath.row], online, model.error == nil else { return nil }
    return UIContextMenuConfiguration(actionProvider: { [weak self] _ in self?.desk.menu(item) })
  }
}
