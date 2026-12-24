import OrcaCore
import UIKit

/// A bot's Items (items/MobileBotItemsTab.tsx): what needs the owner first, asks from its chats and workers among
/// it, then what it has taken on by status, its automations and what it suggests. Needs you, In progress and Waiting
/// start open and the rest folded; a group shows five rows, then Show N more.
final class BotItemsViewController: UITableViewController {
  /// Called with an item's chat id when its Chat row is tapped, so the caller can open that chat.
  var onOpenChat: ((String) -> Void)?
  /// Called with words to put in the Home Chat's composer, unsent.
  var onDraft: ((String) -> Void)?
  /// Called to show the Home Chat.
  var onOpenHome: (() -> Void)?
  /// The bar items changed with a selection or a filter.
  var onBarItems: (() -> Void)?

  typealias Group = BotItemsModel.Group

  private enum Section: Equatable {
    /// The last read failed, or the desktop is away.
    case notice, clear
    case group(Group)
    case automations, suggestions
  }

  private enum Row {
    case notice
    case ask(BotAsk)
    case item(BotItem)
    case access(BotAccessRequest)
    case connector(BotConnectorEntry)
    case more(Int)
    case automation(BotAutomationRow)
    case wait(BotAutomationRow)
    case newAutomation
    case suggestion(BotSuggestion)
    case note(String)
  }

  /// Rows a group shows before Show N more.
  private static let groupRows = 5

  private let route: BotRoute
  private let model: BotItemsModel
  private var session: HostSession { route.session }
  private var needsYouOnly = false
  private var folded: Set<Group> = Set(Group.allCases.filter(\.foldedByDefault))
  private var shown: [Group: Int] = [:]
  private var selected: Set<String> = []
  private var selecting: Bool { !selected.isEmpty }
  private var readingClosed = false
  /// Automations being saved, and ones deleted here before the list says so.
  private var saving: Set<String> = []
  private var removed: Set<String> = []
  private var startingSuggestion: String?
  private var dismissed: Set<String> = []
  private var seenSuggestions = false
  private var sections: [(section: Section, count: Int, rows: [Row])] = []
  private var filterItem: UIBarButtonItem!
  private lazy var images = ChatImageLoader(api: session.api, worktreeId: route.bot?.homeWorktreeId ?? "")
  private var ticking: Timer?
  private var visible = false
  /// The automation whose menu opens once its row is on screen.
  private var focusedAutomation: String?

  init(route: BotRoute) {
    self.route = route
    model = BotItemsModel(route: route)
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var bot: Bot? { route.bot }
  private var online: Bool { route.online }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.items.tab", defaultValue: "Items")
    navigationItem.largeTitleDisplayMode = .never
    tableView.backgroundColor = Palette.bgBase
    tableView.selfSizingInvalidation = .enabledIncludingConstraints
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    tableView.register(BotItemGroupHeader.self, forHeaderFooterViewReuseIdentifier: "group")
    tableView.refreshControl = UIRefreshControl(
      frame: .zero,
      primaryAction: UIAction { [weak self] action in
        self?.model.read()
        self?.route.read()
        (action.sender as? UIRefreshControl)?.endRefreshing()
      })
    filterItem = UIBarButtonItem(image: Lucide.listFilter.image(size: 20), style: .plain, target: nil, action: nil)
    filterItem.accessibilityLabel = String(localized: "bots.items.filter.label", defaultValue: "Filter items")
    showBar()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    visible = true
    model.start()
    route.connectors.watch()
    route.tools.read()
    // Ages, snoozes that end and the switch to Stale move with the clock.
    ticking = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.rebuild() }
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    visible = false
    ticking?.invalidate()
    ticking = nil
    model.stop()
    BotNeedsYouAnswers.shared.flush()
  }

  override func updateProperties() {
    super.updateProperties()
    rebuild()
  }

  // MARK: Rows

  private func rebuild() {
    let now = Date().timeIntervalSince1970 * 1000
    var next: [(section: Section, count: Int, rows: [Row])] = []
    let groups = model.groups(now: now)
    let needs = needsYouRows(groups[.needsYou] ?? [])
    if model.listing != nil, !online || model.error != nil { next.append((.notice, 0, [.notice])) }
    if !needsYouOnly, model.listing != nil, !model.all.isEmpty, needs.isEmpty, (groups[.working] ?? []).isEmpty, online,
      bot?.paused == false
    {
      next.append((.clear, 0, []))
    }
    for group in Group.allCases where !needsYouOnly || group == .needsYou {
      if group == .needsYou {
        if !needs.isEmpty { next.append((.group(group), needs.count, folded.contains(group) ? [] : fold(needs, group))) }
        continue
      }
      let items = groups[group] ?? []
      let total = group == .closed ? max(items.count, model.closedTotal) : items.count
      guard total > 0 else { continue }
      if folded.contains(group) {
        next.append((.group(group), total, []))
        continue
      }
      let limit = shown[group] ?? Self.groupRows
      let listed = items.prefix(limit)
      var rows = listed.map(Row.item)
      if total > rows.count { rows.append(.more(total - rows.count)) }
      next.append((.group(group), total, rows))
    }
    if !needsYouOnly { next += extras() }
    sections = next
    selected.formIntersection(model.all.map(\.uid))
    tableView.reloadData()
    showState()
    openFocused()
  }

  /// Approvals and questions first, the items among the questions, then access requests and sign-ins.
  private func needsYouRows(_ items: [BotItem]) -> [Row] {
    var rows = selecting ? [] : model.asks.map(Row.ask)
    rows += items.map(Row.item)
    guard !selecting else { return rows }
    rows += model.accessRequests.map(Row.access)
    return rows + (bot.map(route.connectors.needs) ?? []).map(Row.connector)
  }

  /// Five rows, then Show N more; approvals never fold.
  private func fold(_ rows: [Row], _ group: Group) -> [Row] {
    let limit = shown[group] ?? Self.groupRows
    let approvals = rows.filter { if case .ask(let ask) = $0 { ask.approval } else { false } }.count
    let count = max(limit, approvals)
    // A single row more takes no more room than the line that would hide it.
    guard rows.count > count + 1 else { return rows }
    return Array(rows.prefix(count)) + [.more(rows.count - count)]
  }

  private func extras() -> [(section: Section, count: Int, rows: [Row])] {
    guard !selecting else { return [] }
    guard let activity = route.activity else {
      guard route.loading, model.listing != nil else { return [] }
      return [(.automations, 0, [.note(String(localized: "bots.activity.loading", defaultValue: "Loading activity…"))])]
    }
    let gone = removed
    let automations = activity.automations.filter { !gone.contains($0.id) }.map(Row.automation)
    let waits = activity.waits.filter { !gone.contains($0.id) }.map(Row.wait)
    var sections: [(section: Section, count: Int, rows: [Row])] = [(.automations, 0, automations + waits + [.newAutomation])]
    if let upNext = activity.upNext {
      let items = upNext.items.filter { !dismissed.contains($0.id) }
      var rows = items.map(Row.suggestion)
      if items.isEmpty {
        rows = [
          .note(
            upNext.lastLookedAt == nil
              ? String(
                localized: "bots.upNext.notYet",
                defaultValue:
                  "\(bot?.name ?? "") hasn’t looked around yet. Look now in Settings, or it looks on its own a few times a day.")
              : String(localized: "bots.upNext.empty", defaultValue: "No suggestions from the last look."))
        ]
      }
      sections.append((.suggestions, 0, rows))
      if visible, !seenSuggestions, online, upNext.items.contains(where: { $0.createdAt > upNext.seenAt }) {
        seenSuggestions = true
        let api = session.api
        let botId = route.botId
        Task { await api.markBotSuggestionsSeen(botId: botId) }
      }
    }
    return sections
  }

  private func showState() {
    var config: UIContentUnavailableConfiguration?
    let needsRoom = sections.contains { if case .group = $0.section { true } else { false } }
    if model.listing == nil {
      guard !needsRoom else { return contentUnavailableConfiguration = nil }
      if !online {
        config = .empty()
        config?.image = Lucide.wifiOff.image(size: 34, strokeWidth: 1.6)
        config?.text = String(
          format: String(localized: "common.offline.waitingFor", defaultValue: "Waiting for %@"), session.name)
      } else if let error = model.error {
        config = .empty()
        config?.image = Lucide.circleAlert.image(size: 34, strokeWidth: 1.6)
        config?.text = String(localized: "bots.items.readFailedTitle", defaultValue: "Couldn’t load items")
        config?.secondaryText = error
        config?.button = Self.button(String(localized: "common.retry", defaultValue: "Retry"))
        config?.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.model.read() }
      } else {
        config = .loading()
        config?.text = String(localized: "bots.items.loading", defaultValue: "Loading items…")
      }
    } else if needsYouOnly, !needsRoom {
      config = .empty()
      config?.image = Lucide.inbox.image(size: 34, strokeWidth: 1.6)
      config?.text = String(localized: "bots.items.empty.needsYou", defaultValue: "Nothing needs you.")
      config?.button = Self.button(String(localized: "bots.items.filter.clear", defaultValue: "Clear filter"))
      config?.buttonProperties.primaryAction = UIAction { [weak self] _ in
        self?.needsYouOnly = false
        self?.showBar()
        self?.rebuild()
      }
    }
    config?.imageProperties.tintColor = Palette.textMuted
    contentUnavailableConfiguration = config
    showEmpty(model.listing != nil && model.all.isEmpty && !needsYouOnly)
  }

  /// No items yet: said above the automations, which stay in reach.
  private func showEmpty(_ empty: Bool) {
    guard empty else {
      if tableView.tableHeaderView != nil { tableView.tableHeaderView = nil }
      return
    }
    var config = UIContentUnavailableConfiguration.empty()
    config.image = Lucide.inbox.image(size: 34, strokeWidth: 1.6)
    config.imageProperties.tintColor = Palette.textMuted
    config.text = String(localized: "bots.items.empty.title", defaultValue: "No items yet")
    config.secondaryText = String(
      localized: "bots.items.empty.work", defaultValue: "\(bot?.name ?? "")’s tasks and questions will appear here.")
    if online, model.error == nil, bot?.paused == false, onOpenHome != nil {
      config.button = Self.button(String(localized: "bots.items.empty.openHome", defaultValue: "Open Home Chat"))
      config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.onOpenHome?() }
    }
    let view = (tableView.tableHeaderView as? UIContentUnavailableView) ?? UIContentUnavailableView(configuration: config)
    view.configuration = config
    let height = view.systemLayoutSizeFitting(
      CGSize(width: tableView.bounds.width, height: 0), withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    ).height
    if view.frame.height != height || tableView.tableHeaderView !== view {
      view.frame = CGRect(x: 0, y: 0, width: tableView.bounds.width, height: height)
      tableView.tableHeaderView = view
    }
  }

  private static func button(_ title: String) -> UIButton.Configuration {
    var button = UIButton.Configuration.glass()
    button.title = title
    return button
  }

  // MARK: The bar

  private func showBar() {
    let all = Set(model.all.map(\.uid))
    if selecting {
      let count = UIBarButtonItem(
        customView: TextLabel(
          String(localized: "bots.items.selected", defaultValue: "\(selected.count) selected"), size: 15, color: Palette.textSecondary))
      count.hidesSharedBackground = true
      let items = model.all.filter { selected.contains($0.uid) }
      let move = UIBarButtonItem(
        title: String(localized: "bots.items.pill.moveTo", defaultValue: "Move to"),
        menu: moves.moveMenu(
          items, title: String(localized: "bots.items.pill.moveCount", defaultValue: "Move \(items.count) items to")))
      move.isEnabled = online && !all.isEmpty
      let clear = UIBarButtonItem(
        image: Lucide.x.image(size: 20),
        primaryAction: UIAction(image: Lucide.x.image(size: 20)) { [weak self] _ in self?.select([]) })
      clear.accessibilityLabel = String(localized: "bots.items.pill.clear", defaultValue: "Clear selection")
      let host = parent ?? self
      host.setToolbarItems([count, .flexibleSpace(), move, .fixedSpace(8), clear], animated: true)
    } else {
      (parent ?? self).setToolbarItems(nil, animated: true)
    }
    navigationController?.setToolbarHidden(!selecting, animated: true)
    filterItem.menu = UIMenu(children: [
      UIAction(
        title: String(localized: "bots.items.filter.needsYou", defaultValue: "Needs you only"),
        image: Lucide.hand.image(size: 18), state: needsYouOnly ? .on : .off
      ) { [weak self] _ in
        guard let self else { return }
        self.needsYouOnly.toggle()
        self.showBar()
        self.rebuild()
      }
    ])
    filterItem.isSelected = needsYouOnly
    navigationItem.rightBarButtonItem = filterItem
    onBarItems?()
  }

  private func select(_ next: Set<String>) {
    UISelectionFeedbackGenerator().selectionChanged()
    selected = next
    showBar()
    rebuild()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    if selecting { navigationController?.setToolbarHidden(true, animated: animated) }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if selecting { navigationController?.setToolbarHidden(false, animated: animated) }
  }

  private var moves: BotItemMoves {
    BotItemMoves(session: session, presenter: self) { [weak self] landed in
      // A move that failed keeps the selection.
      if landed, self?.selecting == true { self?.select([]) }
      self?.model.read()
    }
  }

  // MARK: Opening

  func open(_ item: BotItem, animated: Bool = true) { open(item, walk: [], animated: animated) }

  private func open(_ item: BotItem, walk: [String], animated: Bool = true) {
    let page = BotItemViewController(session: session, item: item)
    page.onOpenChat = onOpenChat
    page.walk = walk
    page.findItem = { [weak self] in self?.model.item($0) }
    page.readMoreClosed = { [weak self] in
      guard let self, await self.model.readMoreClosed() else { return nil }
      return self.model.groups(now: Date().timeIntervalSince1970 * 1000)[.closed]?.map(\.uid)
    }
    navigationController?.pushViewController(page, animated: animated)
  }

  /// Shows a linked automation and its menu.
  func openAutomation(_ id: String) {
    focusedAutomation = id
    if viewIfLoaded != nil { openFocused() }
  }

  private func openFocused() {
    guard let id = focusedAutomation, visible, route.activity != nil else { return }
    focusedAutomation = nil
    for (section, entry) in sections.enumerated() {
      guard
        let row = entry.rows.firstIndex(where: {
          switch $0 {
          case .automation(let automation), .wait(let automation): automation.id == id
          default: false
          }
        })
      else { continue }
      tableView.selectRow(at: IndexPath(row: row, section: section), animated: true, scrollPosition: .middle)
      Task { [weak self] in
        try? await Task.sleep(for: .seconds(1))
        self?.tableView.indexPathsForSelectedRows?.forEach { self?.tableView.deselectRow(at: $0, animated: true) }
      }
      return
    }
  }

  private func open(_ ask: BotAsk) {
    BotNeedsYouAnswers.shared.flush()
    switch ask.target {
    case .chat(let chat): onOpenChat?(chat.liveSessionId ?? chat.id)
    case .worker(let worker): BotChatOpener.open(worker, near: session, from: navigationController)
    case nil: break
    }
  }

  private func push(_ page: UIViewController) { navigationController?.pushViewController(page, animated: true) }

  // MARK: Table

  override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }

  override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    let entry = sections[section]
    guard entry.section != .notice else { return nil }
    let header = tableView.dequeueReusableHeaderFooterView(withIdentifier: "group") as? BotItemGroupHeader
    switch entry.section {
    case .notice: return nil
    case .clear: header?.showClear(String(localized: "bots.items.empty.allClear", defaultValue: "Nothing needs you"))
    case .automations: header?.show(String(localized: "bots.sheet.automations", defaultValue: "Automations"))
    case .suggestions:
      header?.show(String(localized: "bots.upNext.title", defaultValue: "Suggestions"), trailing: lookedText)
    case .group(let group):
      let isFolded = folded.contains(group)
      let fresh =
        group == .closed && isFolded
        ? (model.groups(now: Date().timeIntervalSince1970 * 1000)[.closed] ?? []).filter(model.unseen).count : 0
      header?.configure(title: group.title, count: entry.count, unseen: fresh, folded: isFolded) { [weak self] in
        guard let self else { return }
        self.folded.formSymmetricDifference([group])
        self.rebuild()
      }
      if group == .stale, !isFolded, online, model.error == nil {
        header?.setAction(String(localized: "bots.items.stale.cancelAll", defaultValue: "Cancel all")) { [weak self] in
          self?.confirmCancelStale(from: $0)
        }
      }
    }
    return header
  }

  private var lookedText: String? {
    guard let upNext = route.activity?.upNext else { return nil }
    if upNext.running { return String(localized: "bots.upNext.looking", defaultValue: "Looking around…") }
    guard let at = upNext.lastLookedAt else { return nil }
    let date = Date(timeIntervalSince1970: at / 1000)
    let clock = date.formatted(date: .omitted, time: .shortened)
    let time =
      Calendar.current.isDateInToday(date)
      ? clock
      : Calendar.current.isDateInYesterday(date)
        ? String(localized: "bots.upNext.yesterdayAt", defaultValue: "yesterday \(clock)")
        : date.formatted(.dateTime.month(.abbreviated).day())
    return String(localized: "bots.upNext.looked", defaultValue: "Looked \(time)")
  }

  override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
    guard sections[section].section == .suggestions, let error = route.activity?.upNext?.error, !error.isEmpty else { return nil }
    let footer = UITableViewHeaderFooterView(reuseIdentifier: nil)
    var content = UIListContentConfiguration.footer()
    content.text = error
    content.textProperties.color = Palette.statusRed
    footer.contentConfiguration = content
    return footer
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    cell.backgroundColor = Palette.bgPanel
    cell.accessoryView = nil
    cell.accessoryType = .none
    cell.accessibilityLabel = nil
    cell.selectionStyle = .default
    cell.contentView.alpha = 1
    cell.accessibilityCustomActions = nil
    BotRowMenuButton.remove(from: cell)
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
      if online {
        var style = UIButton.Configuration.gray()
        style.cornerStyle = .capsule
        style.title = String(localized: "bots.items.retry", defaultValue: "Retry")
        let retry = UIButton(configuration: style, primaryAction: UIAction { [weak self] _ in self?.model.read() })
        retry.sizeToFit()
        cell.accessoryView = retry
      }
    case .item(let item):
      guard case .group(let group) = entry.section else { break }
      cell.contentConfiguration = configuration(item, in: group, dead: dead)
      cell.contentView.alpha = dead ? 0.6 : 1
      cell.accessibilityLabel =
        selecting
        ? String(localized: "bots.items.row.select", defaultValue: "Select \(item.title)")
        : "#\(item.number) \(item.title), \(BotItemStatusText.name(item.status))"
    case .ask(let ask):
      var row = BotItemRowConfiguration(
        glyph: .image((ask.approval ? Lucide.shield : .circleHelp).image(size: 17), Palette.agentQuestion), title: ask.title)
      row.line = ask.text
      row.trailing = RelativeTime.short(ask.at)
      cell.contentConfiguration = row
      cell.contentView.alpha = dead || ask.target == nil ? 0.5 : 1
      cell.accessibilityLabel = Self.actionFor(String(localized: "bots.needs.open", defaultValue: "Open"), ask.title)
    case .access(let request):
      let title = String(localized: "bots.needs.access", defaultValue: "\(request.person) asked for access")
      var row = BotItemRowConfiguration(glyph: .image(Lucide.userPlus.image(size: 17), Palette.agentQuestion), title: title)
      row.line = [BotConnectorName.names[request.source] ?? request.source, request.workspaceName].filter { !$0.isEmpty }
        .joined(separator: " · ")
      row.trailing = RelativeTime.short(request.createdAt)
      row.width = tableView.bounds.width - tableView.layoutMargins.left - tableView.layoutMargins.right
      if !dead {
        row.chips = [
          .init(label: String(localized: "bots.access.confirm", defaultValue: "Give access")) { [weak self] in
            self?.review(request)
          },
          .init(label: String(localized: "bots.access.decline", defaultValue: "Decline"), quiet: true) { [weak self] in
            self?.decline(request)
          },
        ]
      }
      cell.contentConfiguration = row
      cell.accessibilityLabel = Self.actionFor(String(localized: "bots.accessRequest.review", defaultValue: "Review"), title)
    case .connector(let connector):
      let title = ConnectorText.titled(connector.service, connector.place)
      var row = BotItemRowConfiguration(glyph: .image(Lucide.plug.image(size: 17), Palette.agentQuestion), title: title)
      row.line =
        route.connectors.needsUpdate(connector)
        ? SlackText.updateNeededText : String(localized: "bots.needs.connectorFix", defaultValue: "Sign in or fix it")
      cell.contentConfiguration = row
      cell.accessibilityLabel = Self.actionFor(String(localized: "bots.needs.open", defaultValue: "Open"), title)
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
    case .automation(let automation): configure(cell, automation)
    case .wait(let wait): configure(cell, wait: wait)
    case .newAutomation:
      cell.contentConfiguration = BotItemRowConfiguration(
        glyph: .image(Lucide.plus.image(size: 18), Palette.textSecondary),
        title: String(localized: "bots.automations.newAutomation", defaultValue: "New automation"))
    case .suggestion(let suggestion): configure(cell, suggestion)
    case .note(let text):
      var content = UIListContentConfiguration.cell()
      content.text = text
      content.textProperties.color = Palette.textSecondary
      content.textProperties.font = .systemFont(ofSize: 14)
      cell.contentConfiguration = content
      cell.selectionStyle = .none
    }
    return cell
  }

  private static func actionFor(_ action: String, _ title: String) -> String {
    String(localized: "bots.needs.actionFor", defaultValue: "\(action): \(title)")
  }

  private func configuration(_ item: BotItem, in group: Group, dead: Bool) -> BotItemRowConfiguration {
    let quiet = group == .stale || group == .snoozed
    let asking = group == .needsYou
    let glyph: BotItemRowConfiguration.Glyph
    if selecting {
      let checked = selected.contains(item.uid)
      glyph = .image((checked ? Lucide.circleCheck : .circle).image(size: 18), checked ? Palette.textPrimary : Palette.textMuted)
    } else if asking {
      glyph = .image(Lucide.circleHelp.image(size: 17), Palette.agentQuestion)
    } else if item.status == .working, item.isLive, !quiet {
      glyph = .spinner
    } else {
      glyph = .image(BotItemStatusText.glyph(item.status, faded: quiet), nil)
    }
    var row = BotItemRowConfiguration(glyph: glyph, number: item.number, title: item.title)
    row.dimmed = quiet
    row.unseen = model.unseen(item)
    row.strong = row.unseen
    row.line = asking ? BotItemStatusText.question(item) : group != .snoozed && item.status == .waiting ? item.waitText : nil
    row.trailing =
      group == .snoozed
      ? item.snoozedUntil.map {
        String(localized: "bots.items.snooze.rowUntil", defaultValue: "until \(BotItemStatusText.snoozeTime($0))")
      }
      : RelativeTime.short(item.activityAt(now: Date().timeIntervalSince1970 * 1000))
    guard asking else { return row }
    row.lines = 2
    if let path = item.question?.images.first?.path, !dead {
      let images = images
      row.thumbnail = images.cached(path).map { .image($0) } ?? .load { await images.image(path) }
    }
    if !selecting, !dead {
      row.chips = chips(item)
      if !row.chips.isEmpty { row.lines = 3 }
    }
    row.width = tableView.bounds.width - tableView.layoutMargins.left - tableView.layoutMargins.right
    return row
  }

  /// One question with single picks answers from its row, on a desktop that ties the reply to the question; anything
  /// else opens the item.
  private func chips(_ item: BotItem) -> [BotItemRowConfiguration.Chip] {
    guard session.status?.supports(HostCapability.botItemQuestionId) == true,
      let ask = BotItemOpenAsk(item, events: [], asks: BotItemAsks(status: item.status, events: []))
    else { return [] }
    let single = ask.shape.decisions.count == 1 && !ask.shape.decisions[0].multi ? ask.shape.decisions[0].replies : []
    let replies = single.enumerated().map { index, reply in
      BotItemRowConfiguration.Chip(label: reply.label) { [weak self] in self?.answer(item, ask, reply: index, reply.label) }
    }
    let other = BotItemRowConfiguration.Chip(
      label: replies.isEmpty
        ? String(localized: "bots.needs.answer", defaultValue: "Answer…")
        : String(localized: "chat.ask.other", defaultValue: "Other…"), quiet: !replies.isEmpty
    ) { [weak self] in self?.open(item) }
    return replies + [other]
  }

  private func answer(_ item: BotItem, _ ask: BotItemOpenAsk, reply: Int, _ label: String) {
    let session = session
    let moves = moves
    BotNeedsYouAnswers.shared.hold(
      BotNeedsYouAnswers.key(item), toast: String(localized: "bots.needs.sent", defaultValue: "Sent “\(label)”")
    ) {
      let changed = String(localized: "bots.needs.changed", defaultValue: "It changed before your answer went. Check it again.")
      do {
        // The same ask must still wait, also on hosts that don't refuse an answer to one that ended.
        guard let now = try await session.api.botItem(uid: item.uid), now.item.status.isOpen,
          BotItemOpenAsk(now.item, events: now.events, asks: BotItemAsks(status: now.item.status, events: now.events))?.askId
            == ask.askId
        else { return changed }
      } catch let error as RPCError where error.code == "not_found" {
        return changed
      } catch {
        return session.connectionState == .connected
          ? String(localized: "common.loadError.generic", defaultValue: "Something went wrong. Try again.")
          : moves.why(.notSent)
      }
      var comment = BotItemComment(text: label)
      comment.questionId = ask.askId
      // The same reply to the same ask is one comment, however often a lost answer is sent again.
      comment.requestId = "needs-you:\(ask.askId):\(reply)"
      do throws(BotItemWriteFailure) {
        try await session.api.commentOnBotItem(uid: item.uid, comment, status: session.status)
        return nil
      } catch {
        if case .refused("item_changed", let message) = error, message.isEmpty {
          return String(localized: "bots.items.ask.replaced", defaultValue: "The agent asked a new question. Read it, then reply.")
        }
        return moves.why(error)
      }
    }
  }

  private func review(_ request: BotAccessRequest) { push(BotWhoCanAskViewController(route: route, review: request.id)) }

  private func decline(_ request: BotAccessRequest) {
    let api = session.api
    BotNeedsYouAnswers.shared.hold(
      "access:\(request.id)", toast: String(localized: "chat.botCards.request.declined", defaultValue: "Declined")
    ) { await api.decideBotAccess(requestId: request.id, granted: false) }
  }

  // MARK: Taps

  override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
    switch sections[indexPath.section].rows[indexPath.row] {
    case .note, .notice, .wait: false
    case .item: selecting || (online && model.error == nil)
    case .ask(let ask): ask.target != nil && online
    default: online
    }
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    let entry = sections[indexPath.section]
    switch entry.rows[indexPath.row] {
    case .item(let item):
      if selecting { return select(selected.symmetricDifference([item.uid])) }
      Haptics.select()
      guard case .group(let group) = entry.section else { return }
      let items = model.groups(now: Date().timeIntervalSince1970 * 1000)[group] ?? []
      let missing = group == .closed ? max(0, model.closedTotal - items.count) : 0
      open(item, walk: group == .needsYou ? [] : items.map(\.uid) + Array(repeating: "", count: missing))
    case .more:
      guard case .group(let group) = entry.section else { return }
      showMore(group)
    case .ask(let ask):
      Haptics.select()
      open(ask)
    case .access(let request):
      Haptics.select()
      review(request)
    case .connector(let connector):
      Haptics.select()
      BotConnectorsViewController.open(connector, route: route, from: navigationController)
    case .newAutomation:
      Haptics.select()
      onDraft?(String(localized: "bots.automations.newDraft", defaultValue: "Set up an automation that "))
    case .suggestion(let suggestion): start(suggestion)
    case .automation, .wait, .note, .notice: break
    }
  }

  private func showMore(_ group: Group) {
    UISelectionFeedbackGenerator().selectionChanged()
    let next = group == .needsYou ? .max : (shown[group] ?? Self.groupRows) + Self.groupRows
    let loaded = model.groups(now: Date().timeIntervalSince1970 * 1000)[group]?.count ?? 0
    guard group == .closed, next > loaded, model.closedCursor != nil else {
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
    guard case .item(let item) = sections[indexPath.section].rows[indexPath.row], !selecting, online, model.error == nil else { return nil }
    return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
      guard let self else { return nil }
      let moves = self.moves
      var actions: [UIMenuElement] = [
        UIAction(title: String(localized: "bots.items.menu.select", defaultValue: "Select"), image: Lucide.circleCheck.image(size: 18)) {
          [weak self] _ in self?.select([item.uid])
        }
      ]
      if item.status.isOpen {
        actions.append(
          UIAction(title: String(localized: "bots.items.menu.done", defaultValue: "Done"), image: Lucide.check.image(size: 18)) { _ in
            moves.move([item], to: .done)
          })
      }
      actions.append(
        moves.moveMenu(
          [item], title: String(localized: "bots.items.menu.changeStatus", defaultValue: "Change status"),
          image: Lucide.circleDashed.image(size: 18)))
      if item.status.isOpen { actions.append(moves.snoozeMenu([item])) }
      actions.append(
        UIAction(
          title: String(localized: "bots.items.menu.openChat", defaultValue: "Open \(BotItemStatusText.chat(item))"),
          image: (item.chatKind == "home" || item.chatGone ? Lucide.house : .messageSquare).image(size: 18)
        ) { [weak self] _ in
          if item.chatGone { self?.onOpenHome?() } else { self?.onOpenChat?(item.chatId) }
        })
      guard item.status.isOpen else { return UIMenu(children: actions) }
      let cancel = UIAction(
        title: String(localized: "bots.items.menu.cancelShort", defaultValue: "Cancel"), image: Lucide.circleSlash.image(size: 18),
        attributes: .destructive
      ) { _ in moves.move([item], to: .canceled) }
      return UIMenu(children: [
        UIMenu(options: .displayInline, children: actions), UIMenu(options: .displayInline, children: [cancel]),
      ])
    })
  }

  private func confirmCancelStale(from button: UIView) {
    guard let days = model.staleDays else { return }
    let items = model.groups(now: Date().timeIntervalSince1970 * 1000)[.stale] ?? []
    guard !items.isEmpty else { return }
    let reason = String(localized: "bots.items.stale.reason", defaultValue: "No activity for \(Int(days)) days.")
    let sheet = UIAlertController(
      title: String(localized: "bots.items.stale.confirm", defaultValue: "Cancel \(items.count) stale items?"),
      message: String(
        localized: "bots.items.stale.confirmWhy", defaultValue: "Reason sent to the bot: “\(reason)” Nothing is deleted."),
      preferredStyle: .actionSheet)
    let moves = moves
    sheet.addAction(
      UIAlertAction(
        title: String(localized: "bots.items.cancel.confirmMany", defaultValue: "Cancel \(items.count)"), style: .destructive
      ) { _ in moves.move(items, to: .canceled, note: reason) })
    sheet.addAction(UIAlertAction(title: String(localized: "bots.items.cancel.keep", defaultValue: "Keep"), style: .cancel))
    sheet.popoverPresentationController?.sourceView = button
    sheet.popoverPresentationController?.sourceRect = button.bounds
    present(sheet, animated: true)
  }

  // MARK: Automations

  private func configure(_ cell: UITableViewCell, _ row: BotAutomationRow) {
    var content = BotItemRowConfiguration(
      glyph: .image((row.hasSchedule ? Lucide.clock : .zap).image(size: 18), Palette.textSecondary), title: row.name)
    var notes = [BotAutomationText.when(row)]
    if row.needsSignIn {
      notes.append(String(localized: "bots.upcoming.needsSignIn", defaultValue: "Needs sign-in"))
    } else if row.failing {
      notes.append(String(localized: "bots.automations.couldNotFinish", defaultValue: "Couldn’t finish"))
    }
    content.line = notes.filter { !$0.isEmpty }.joined(separator: " · ")
    if let bot, let wontFire = BotAutomationText.wontFire(row, bot: bot) { content.line = [content.line!, wontFire].joined(separator: "\n") }
    content.lines = 4
    cell.contentConfiguration = content
    cell.selectionStyle = .none
    let toggle = UISwitch()
    toggle.isOn = row.enabled
    toggle.isEnabled = online && !saving.contains(row.id)
    toggle.accessibilityLabel =
      row.enabled
      ? String(localized: "bots.automations.pause", defaultValue: "Pause \(row.name)")
      : String(localized: "bots.automations.resume", defaultValue: "Resume \(row.name)")
    toggle.addAction(
      UIAction { [weak self, weak toggle] _ in
        guard let toggle else { return }
        self?.write(row.id) { try await $0.setBotAutomation(id: row.id, enabled: toggle.isOn) }
      }, for: .valueChanged)
    // The row itself is the menu's button, so the menu hangs from it.
    let button = UIButton(type: .custom)
    button.menu = automationMenu(row)
    button.showsMenuAsPrimaryAction = true
    button.accessibilityLabel = "\(row.name), \(content.line ?? "")"
    cell.accessoryView = toggle
    BotRowMenuButton.attach(button, to: cell)
  }

  private func automationMenu(_ row: BotAutomationRow) -> UIMenu {
    let off: UIMenuElement.Attributes = online && !saving.contains(row.id) ? [] : .disabled
    let main: [UIMenuElement] = [
      UIAction(
        title: String(localized: "bots.automations.runNow", defaultValue: "Run now"), image: Lucide.play.image(size: 18), attributes: off
      ) { [weak self] _ in self?.runNow(row) },
      UIAction(title: String(localized: "common.edit", defaultValue: "Edit"), image: Lucide.pencil.image(size: 18), attributes: off) {
        [weak self] _ in self?.edit(row)
      },
      UIAction(
        title: String(localized: "automations.botEvents.editInChat", defaultValue: "Edit in chat"),
        image: Lucide.messageSquare.image(size: 18)
      ) { [weak self] _ in
        self?.onDraft?(
          String(localized: "automations.botEvents.editDraft", defaultValue: "Change the automation “\(row.name)”: "))
      },
      UIAction(
        title: String(localized: "bots.automations.viewRuns", defaultValue: "View runs"), image: Lucide.history.image(size: 18)
      ) { [weak self] _ in
        guard let self else { return }
        self.push(HostAutomationsViewController(session: self.session, focus: row.id))
      },
    ]
    let delete = UIAction(
      title: String(localized: "automations.mobile.deleteAutomation", defaultValue: "Delete automation"),
      image: Lucide.trash2.image(size: 18), attributes: off.union(.destructive)
    ) { [weak self] _ in self?.confirmDelete(row) }
    return UIMenu(children: [
      UIMenu(options: .displayInline, children: main), UIMenu(options: .displayInline, children: [delete]),
    ])
  }

  private func configure(_ cell: UITableViewCell, wait: BotAutomationRow) {
    var content = BotItemRowConfiguration(glyph: .image(Lucide.hourglass.image(size: 18), Palette.textSecondary), title: wait.name)
    content.line =
      wait.by.map { String(localized: "bots.waits.until", defaultValue: "Until \(BotItemStatusText.snoozeTime($0))") }
      ?? String(localized: "bots.waits.noDeadline", defaultValue: "No deadline")
    cell.contentConfiguration = content
    var style = UIButton.Configuration.gray()
    style.cornerStyle = .capsule
    style.title = String(localized: "bots.waits.cancel", defaultValue: "Cancel")
    style.buttonSize = .small
    let cancel = UIButton(configuration: style, primaryAction: UIAction { [weak self] _ in self?.remove(wait) })
    cancel.isEnabled = online && !saving.contains(wait.id)
    cancel.accessibilityLabel = String(localized: "bots.waits.cancelNamed", defaultValue: "Cancel waiting for \(wait.name)")
    cancel.sizeToFit()
    cell.accessoryView = cancel
  }

  private func write(_ id: String, _ call: @escaping (HostAPI) async throws -> Void) {
    saving.insert(id)
    let api = session.api
    Task {
      do { try await call(api) } catch {
        Toast.shared.show(BotRoute.saveError(error, session: session), kind: .error)
        removed.remove(id)
      }
      saving.remove(id)
      route.read()
      rebuild()
    }
  }

  private func runNow(_ row: BotAutomationRow) {
    saving.insert(row.id)
    let api = session.api
    Task {
      do {
        try await api.runBotAutomation(id: row.id)
        Toast.shared.show(String(localized: "bots.automations.runQueued", defaultValue: "Automation run queued."))
      } catch {
        Toast.shared.show(String(localized: "bots.automations.runFailed", defaultValue: "Couldn’t start the run"), kind: .error)
      }
      saving.remove(row.id)
      route.read()
    }
  }

  private func edit(_ row: BotAutomationRow) {
    let session = session
    Task {
      do {
        guard let automation = try await session.api.automations().first(where: { $0.id == row.id }) else {
          return Toast.shared.show(BotRoute.saveError(HostAPI.invalidBotReply, session: session), kind: .error)
        }
        let editor = AutomationEditorViewController(session: session, automation: automation) { [weak self] _ in
          self?.navigationController?.popViewController(animated: true)
          self?.route.read()
        }
        push(editor)
      } catch {
        Toast.shared.show(BotRoute.saveError(error, session: session), kind: .error)
      }
    }
  }

  private func confirmDelete(_ row: BotAutomationRow) {
    let alert = UIAlertController(
      title: String(localized: "common.delete", defaultValue: "Delete"),
      message: String(localized: "automations.mobile.deleteRetained", defaultValue: "Delete “\(row.name)” and its retained runs?"),
      preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    alert.addAction(
      UIAlertAction(title: String(localized: "common.delete", defaultValue: "Delete"), style: .destructive) { [weak self] _ in
        self?.remove(row)
      })
    present(alert, animated: true)
  }

  private func remove(_ row: BotAutomationRow) {
    removed.insert(row.id)
    write(row.id) { try await $0.deleteBotAutomation(id: row.id) }
    rebuild()
  }

  // MARK: Suggestions

  private func configure(_ cell: UITableViewCell, _ suggestion: BotSuggestion) {
    var content = BotItemRowConfiguration(
      glyph: suggestion.source.map { .image(ConnectorMark.logo($0, size: 16), nil) }
        ?? .image(Lucide.lightbulb.image(size: 17), Palette.textSecondary), title: suggestion.title)
    content.line = suggestion.why
    content.lines = 3
    cell.contentConfiguration = content
    cell.contentView.alpha = online ? 1 : 0.6
    if startingSuggestion == suggestion.id {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      cell.accessoryView = spinner
    } else if let link = suggestion.link, let url = URL(string: link), let name = BotItemLinkName.names(["url:\(link)"], links: []).first ?? nil {
      var style = UIButton.Configuration.plain()
      style.title = name
      style.image = Lucide.arrowUpRight.image(size: 12)
      style.imagePlacement = .trailing
      style.imagePadding = 2
      style.buttonSize = .small
      let button = UIButton(configuration: style, primaryAction: UIAction { _ in UIApplication.shared.open(url) })
      button.tintColor = Palette.textMuted
      button.accessibilityLabel = String(localized: "bots.upNext.openSource", defaultValue: "Open \(name)")
      button.sizeToFit()
      button.frame.size = CGSize(width: min(button.bounds.width, 150), height: 44)
      cell.accessoryView = button
    }
    cell.accessibilityCustomActions = [
      UIAccessibilityCustomAction(
        name: String(localized: "bots.upNext.dismissTitle", defaultValue: "Dismiss \(suggestion.title)")
      ) { [weak self] _ in
        self?.dismiss(suggestion)
        return true
      }
    ]
  }

  private func start(_ suggestion: BotSuggestion) {
    guard startingSuggestion == nil, online else { return }
    Haptics.select()
    startingSuggestion = suggestion.id
    rebuild()
    Task {
      do {
        let ask = try await session.api.startBotSuggestion(botId: route.botId, suggestionId: suggestion.id)
        startingSuggestion = nil
        route.read()
        onDraft?(ask)
      } catch {
        startingSuggestion = nil
        Toast.shared.show(
          online
            ? String(localized: "bots.upNext.startFailed", defaultValue: "That suggestion is no longer listed.") : route.offlineText,
          kind: .error)
        route.read()
        rebuild()
      }
    }
  }

  private func dismiss(_ suggestion: BotSuggestion) {
    dismissed.insert(suggestion.id)
    rebuild()
    Task {
      do { try await session.api.dismissBotSuggestion(botId: route.botId, suggestionId: suggestion.id) } catch {
        dismissed.remove(suggestion.id)
        Toast.shared.show(
          online ? String(localized: "bots.saveFailed", defaultValue: "Couldn’t save") : route.offlineText, kind: .error)
        rebuild()
      }
      route.read()
    }
  }

  override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
    -> UISwipeActionsConfiguration?
  {
    guard case .suggestion(let suggestion) = sections[indexPath.section].rows[indexPath.row], online, startingSuggestion == nil else {
      return nil
    }
    let dismiss = UIContextualAction(
      style: .destructive, title: String(localized: "bots.upNext.dismiss", defaultValue: "Dismiss")
    ) { [weak self] _, _, done in
      done(true)
      self?.dismiss(suggestion)
    }
    dismiss.image = Lucide.x.image(size: 20)
    return UISwipeActionsConfiguration(actions: [dismiss])
  }
}

/// A clear button over a cell's content, so a tap on the row opens a menu that hangs from it.
@MainActor
enum BotRowMenuButton {
  private static let tag = 7_301

  static func attach(_ button: UIButton, to cell: UITableViewCell) {
    remove(from: cell)
    button.tag = tag
    button.frame = cell.contentView.bounds
    button.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    cell.contentView.addSubview(button)
  }

  static func remove(from cell: UITableViewCell) { cell.contentView.viewWithTag(tag)?.removeFromSuperview() }
}

/// A section's heading: a group's name and count with a chevron that folds it, or a plain title.
final class BotItemGroupHeader: UITableViewHeaderFooterView {
  private let button = UIButton(configuration: .plain())
  private let action = UIButton(configuration: .plain())
  private let note = TextLabel(size: 13, color: Palette.textMuted)
  private var onTap: (() -> Void)?
  private var onAction: ((UIView) -> Void)?

  override init(reuseIdentifier: String?) {
    super.init(reuseIdentifier: reuseIdentifier)
    button.contentHorizontalAlignment = .leading
    button.configuration?.contentInsets = .zero
    button.configuration?.imagePlacement = .trailing
    button.configuration?.imagePadding = 6
    button.addAction(UIAction { [weak self] _ in self?.onTap?() }, for: .primaryActionTriggered)
    action.configuration?.contentInsets = .zero
    action.tintColor = Palette.accentBlue
    action.addAction(
      UIAction { [weak self] _ in
        guard let self else { return }
        self.onAction?(self.action)
      }, for: .primaryActionTriggered)
    for view in [button, action, note] as [UIView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(view)
    }
    NSLayoutConstraint.activate([
      button.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      button.trailingAnchor.constraint(lessThanOrEqualTo: note.leadingAnchor, constant: -Spacing.sm),
      button.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Spacing.md),
      button.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -Spacing.xs),
      action.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      action.centerYAnchor.constraint(equalTo: button.centerYAnchor),
      note.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      note.centerYAnchor.constraint(equalTo: button.centerYAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func set(_ title: AttributedString, icon: UIImage?, placement: NSDirectionalRectEdge, onTap: (() -> Void)?) {
    self.onTap = onTap
    onAction = nil
    action.isHidden = true
    note.text = nil
    button.configuration?.attributedTitle = title
    button.configuration?.image = icon
    button.configuration?.imagePlacement = placement
    button.tintColor = Palette.textMuted
    button.isUserInteractionEnabled = onTap != nil
    button.accessibilityTraits = onTap == nil ? .header : [.header, .button]
  }

  private static func heading(_ title: String) -> AttributedString {
    AttributedString(
      title,
      attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: Palette.textPrimary]))
  }

  func configure(title: String, count: Int, unseen: Int, folded: Bool, onTap: @escaping () -> Void) {
    var text = Self.heading(title)
    text += AttributedString(
      "  \(count)", attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15), .foregroundColor: Palette.textMuted]))
    if unseen > 0 {
      text += AttributedString(
        "  " + String(localized: "bots.items.group.new", defaultValue: "\(unseen) new"),
        attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: Palette.accentBlue]))
    }
    set(text, icon: (folded ? Lucide.chevronRight : Lucide.chevronDown).image(size: 14, strokeWidth: 2.2), placement: .trailing, onTap: onTap)
  }

  func show(_ title: String, trailing: String? = nil) {
    set(Self.heading(title), icon: nil, placement: .trailing, onTap: nil)
    note.text = trailing
  }

  func showClear(_ text: String) {
    set(
      AttributedString(text, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 14), .foregroundColor: Palette.textMuted])),
      icon: Lucide.check.image(size: 14, strokeWidth: 2.2), placement: .leading, onTap: nil)
  }

  func setAction(_ title: String, _ action: @escaping (UIView) -> Void) {
    onAction = action
    self.action.isHidden = false
    self.action.configuration?.attributedTitle = AttributedString(
      title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 14, weight: .medium)]))
  }
}
