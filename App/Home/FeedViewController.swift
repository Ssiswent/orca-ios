import OrcaCore
import UIKit

/// Feed (home/tabs/MobileHomeFeedTab.tsx): what waits on the user and what is working, under the bots; then desktops.
/// The pairing guide replaces the list until a desktop is paired.
final class FeedViewController: UIViewController {
  private struct HostUpdate {
    var id: PairedHost.ID
    var version: String
  }

  private enum Section: Hashable { case update, botStrip, needsYou, working, waiting, calm, desktops }
  private enum Item: Hashable {
    /// A newer build of this app, until it is dismissed.
    case appUpdate(version: String)
    case hostUpdate(PairedHost.ID, version: String)
    /// Something waiting on the user, on any desktop: an agent chat's ask, or all of one bot's.
    case ask(String)
    case moreAsks(Int)
    case working(String)
    case moreWorking(Int)
    /// Room for an agent row still being read.
    case waitingAgent(Int)
    case nothingNeedsYou
    case botStrip
    case host(PairedHost.ID)
    case notConnected(count: Int, open: Bool)
    case pair
  }

  private let model = AppModel.shared
  private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: layout())
  private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
  private let empty = HomeEmptyStateView()
  private let botStrip = FeedBotStripModel()
  private let agentWait = FeedAgentWait()
  /// Asks and working agents shown before the rest are counted.
  private static let shown = 3
  private var awayOpen = false
  /// Computers folded under Not connected, and when each was last connected.
  private var away: [PairedHost.ID: Date] = [:]
  private var wasConnected: Set<PairedHost.ID> = []
  /// When a connection ended while Home was up; the saved times are when one began.
  private var droppedAt: [PairedHost.ID: Date] = [:]
  private let home = AgentHome.shared
  private let reader = BotAskReader()
  private var asks: [String: FeedAsks.Line] = [:]
  private var asksTotal = 0
  private var working: [String: AgentListRow] = [:]
  private var namesDesktop = false
  private var clock: Task<Void, Never>?
  private let search = UISearchController(searchResultsController: nil)
  private lazy var results = HomeSearchViewController(page: self)
  private lazy var startButton = UIBarButtonItem(
    image: Lucide.plus.image(size: 20, strokeWidth: 2),
    menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] in $0(self.map { HomeStart(screen: $0).menu() } ?? []) }]))
  private lazy var settingsButton = UIBarButtonItem(
    image: Lucide.settings.image(size: 22, strokeWidth: 2),
    primaryAction: UIAction { [weak self] _ in
      self?.navigationController?.pushViewController(SettingsViewController(), animated: true)
    })

  override func viewDidLoad() {
    super.viewDidLoad()
    title = HomeTab.feed.title
    view.backgroundColor = Palette.bgBase
    navigationItem.largeTitleDisplayMode = .inline
    settingsButton.accessibilityLabel = String(localized: "common.settings", defaultValue: "Settings")
    startButton.accessibilityLabel = String(localized: "home.start.title", defaultValue: "Start")
    search.searchBar.placeholder = String(localized: "home.search.placeholder", defaultValue: "Search or start new")
    search.searchResultsUpdater = self
    search.delegate = self
    search.obscuresBackgroundDuringPresentation = false
    navigationItem.preferredSearchBarPlacement = .integratedButton

    collection.backgroundColor = Palette.bgBase
    collection.delegate = self
    collection.refreshControl = UIRefreshControl(
      frame: .zero,
      primaryAction: UIAction { [weak self] _ in
        Task {
          await AgentHome.refresh()
          await self?.reader.read()
          self?.collection.refreshControl?.endRefreshing()
        }
      })
    view.addSubview(collection)
    collection.pin(to: view)
    view.addSubview(empty)
    empty.pin(to: view)
    empty.onScan = { [weak self] in self?.pairDesktop() }
    empty.onPaste = { [weak self] in
      guard let self else { return }
      PairingViewController.askForCode(over: self) { [weak self] offer in self?.pairDesktop(offer) }
    }
    configureDataSource()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    reader.start()
    setNeedsUpdateProperties()
    clock = Task { [weak self] in
      while (try? await Task.sleep(for: .seconds(60))) != nil { self?.setNeedsUpdateProperties() }
    }
  }

  // Leaving with what was found ends the search, so the next visit starts clean.
  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    clock?.cancel()
    reader.stop()
    if search.isActive { search.isActive = false }
  }

  // UIKit tracks the @Observable reads made here and calls it again when they change.
  override func updateProperties() {
    super.updateProperties()
    let hosts = model.orderedHosts
    let readFailed = model.credentialsUnavailable && hosts.isEmpty
    empty.isHidden = !model.loaded || readFailed || !hosts.isEmpty
    collection.isHidden = hosts.isEmpty
    let searches = hosts.isEmpty ? nil : search
    if navigationItem.searchController !== searches { navigationItem.searchController = searches }
    navigationItem.rightBarButtonItems = HomeStart.connected.isEmpty ? [settingsButton] : [settingsButton, startButton]
    // Do not offer to pair again when the saved list is merely unavailable.
    if readFailed {
      var configuration = UIContentUnavailableConfiguration.empty()
      configuration.text = String(
        localized: "settings.notificationDisplayTest.loadFailed", defaultValue: "Could not load paired desktops.")
      var retry = UIButton.Configuration.gray()
      retry.title = String(localized: "common.retry", defaultValue: "Retry")
      configuration.button = retry
      configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in
        Task { await self?.model.load() }
      }
      contentUnavailableConfiguration = configuration
    } else if contentUnavailableConfiguration != nil {
      contentUnavailableConfiguration = nil
    }
    var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
    var updates: [Item] = AppUpdateChecker.shared.undismissed.map { [.appUpdate(version: $0.version)] } ?? []
    for host in hosts {
      guard let session = model.session(for: host.id), let version = HostUpdateNotice.dueVersion(session),
        !HostUpdateNotice.isDismissed(version, for: host.id)
      else { continue }
      updates.append(.hostUpdate(host.id, version: version))
    }
    if !updates.isEmpty {
      snapshot.appendSections([.update])
      snapshot.appendItems(updates, toSection: .update)
    }
    if botStrip.isShown(hosts) {
      snapshot.appendSections([.botStrip])
      snapshot.appendItems([.botStrip], toSection: .botStrip)
    }
    let agentItems = appendAgents(to: &snapshot)
    snapshot.appendSections([.desktops])
    snapshot.appendItems(computers(hosts) + [.pair], toSection: .desktops)
    Task { await ArtifactHosts.shared.check() }
    for host in hosts {
      // Read what each row shows, so a change to any of it reconfigures that row.
      if let session = model.session(for: host.id) {
        _ = (session.connectionState, session.status, session.worktrees, session.isLoading)
      }
    }
    snapshot.reconfigureItems(agentItems + snapshot.itemIdentifiers(inSection: .desktops))
    dataSource.apply(snapshot, animatingDifferences: view.window != nil)
  }

  /// The computers in reach, then a fold for those that haven't connected in a day.
  private func computers(_ hosts: [PairedHost]) -> [Item] {
    let connected = Set(hosts.map(\.id).filter { model.session(for: $0)?.connectionState == .connected })
    for id in wasConnected.subtracting(connected) { droppedAt[id] = Date() }
    wasConnected = connected
    let seen = hosts.reduce(into: [PairedHost.ID: Date]()) { seen, host in
      let times = [host.lastConnectedAt, model.session(for: host.id)?.lastConnectedAt, droppedAt[host.id]].compactMap { $0 }
      seen[host.id] = times.max() ?? host.pairedAt
    }
    let split = ComputersAway.split(
      hosts.map { .init(id: $0.id, connected: connected.contains($0.id), seenAt: seen[$0.id] ?? $0.pairedAt) }, now: Date())
    away = seen.filter { split.away.contains($0.key) }
    guard !split.away.isEmpty else { return split.shown.map { .host($0) } }
    return split.shown.map { .host($0) } + [.notConnected(count: split.away.count, open: awayOpen)]
      + (awayOpen ? split.away.map { .host($0) } : [])
  }

  /// Needs you, then Working, or a line saying neither; the rows to draw again.
  private func appendAgents(to snapshot: inout NSDiffableDataSourceSnapshot<Section, Item>) -> [Item] {
    reader.readWhenMoved()
    let agentHosts = home.hosts()
    let (feed, anyLive) = home.asks()
    asks = Dictionary(feed.lines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    asksTotal = feed.total
    var busy: [AgentListRow] = []
    for host in agentHosts where host.live {
      busy += AgentList.agents(of: host, now: AgentHome.now, pending: home.writes.pending, typeLabel: AgentHome.typeLabel)
        .filter { !$0.stale && $0.state.group == .working }
    }
    busy.sort { $0.timeAt != $1.timeAt ? $0.timeAt > $1.timeAt : $0.id < $1.id }
    working = Dictionary(busy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    namesDesktop = Set(busy.map(\.computerId)).count > 1

    var items: [Item] = []
    if !feed.lines.isEmpty {
      var rows = feed.lines.prefix(Self.shown).map { Item.ask($0.id) }
      if feed.lines.count > Self.shown { rows.append(.moreAsks(feed.lines.count - Self.shown)) }
      snapshot.appendSections([.needsYou])
      snapshot.appendItems(rows, toSection: .needsYou)
      items += rows
    }
    if !busy.isEmpty {
      var rows = busy.prefix(Self.shown).map { Item.working($0.id) }
      if busy.count > Self.shown { rows.append(.moreWorking(busy.count - Self.shown)) }
      snapshot.appendSections([.working])
      snapshot.appendItems(rows, toSection: .working)
      items += rows
    }
    let shown = min(feed.lines.count, Self.shown) + min(busy.count, Self.shown)
    let waiting = agentWait.placeholders(shown: shown) { [weak self] in self?.setNeedsUpdateProperties() }
    if waiting > 0 {
      snapshot.appendSections([.waiting])
      snapshot.appendItems((0..<waiting).map { .waitingAgent($0) }, toSection: .waiting)
    } else if items.isEmpty, anyLive, !home.activity.isLoading {
      snapshot.appendSections([.calm])
      snapshot.appendItems([.nothingNeedsYou], toSection: .calm)
    }
    return items
  }

  private func layout() -> UICollectionViewLayout {
    UICollectionViewCompositionalLayout { [weak self] index, environment in
      if self?.dataSource?.sectionIdentifier(for: index) == .botStrip { return FeedBotStripCell.section() }
      var list = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
      list.backgroundColor = Palette.bgBase
      switch self?.dataSource?.sectionIdentifier(for: index) {
      case .calm, .waiting: list.headerMode = .none
      default: list.headerMode = .supplementary
      }
      list.leadingSwipeActionsConfigurationProvider = { path in self?.agent(at: path).flatMap(AgentRowActions.readSwipe) }
      list.trailingSwipeActionsConfigurationProvider = { path in
        self?.agent(at: path).flatMap(AgentRowActions.clearSwipe(for:)) ?? self?.removeSwipe(at: path)
      }
      list.separatorConfiguration.color = Palette.borderSubtle
      // Separators start where a tile row's text does (home-list-styles tileSeparator).
      list.itemSeparatorHandler = { _, configuration in
        var configuration = configuration
        configuration.color = Palette.borderSubtle
        configuration.bottomSeparatorInsets.leading = Spacing.lg + 30 + 11
        return configuration
      }
      let section = NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
      section.contentInsetsReference = .safeArea
      section.contentInsets.leading = Spacing.lg
      section.contentInsets.trailing = Spacing.lg
      return section
    }
  }

  /// Old pairings pile up under Not connected, so clearing one out is a swipe.
  private func removeSwipe(at path: IndexPath) -> UISwipeActionsConfiguration? {
    guard case .host(let id) = dataSource.itemIdentifier(for: path), away[id] != nil, let session = model.session(for: id)
    else { return nil }
    let remove = UIContextualAction(
      style: .destructive, title: String(localized: "common.remove", defaultValue: "Remove")
    ) { [weak self] _, _, done in
      done(false)
      if let self { HostActions.confirmRemove(session, from: self) }
    }
    remove.image = Lucide.trash2.image(size: 20)
    let swipe = UISwipeActionsConfiguration(actions: [remove])
    swipe.performsFirstActionWithFullSwipe = false
    return swipe
  }

  /// The one agent a row stands for, so it takes Sessions' swipes and menu.
  private func agent(at path: IndexPath) -> AgentListRow? {
    switch dataSource.itemIdentifier(for: path) {
    case .working(let id): return working[id]
    case .ask(let id):
      guard let line = asks[id], line.more == 0, case .agent(let row) = line.first.content else { return nil }
      return row
    default: return nil
    }
  }

  private func askConfiguration(_ line: FeedAsks.Line) -> HomeRowConfiguration {
    var row = HomeRowConfiguration(leading: .icon(.bot), title: line.bot?.name ?? "", words: "", more: line.more, at: line.first.at)
    if let bot = line.bot { row.leading = .bot(bot) }
    switch line.first.content {
    case .agent(let agent):
      row.words = AgentAsk(agent.agent).text
      row.unread = agent.unread == true
      if line.bot == nil {
        row.leading = .agent(agent.agent.agentType)
        row.title = agent.workspaceName
      }
    case .item(let item, _): row.words = item.asked.isEmpty ? item.title : item.asked
    case .access(let request, let bot):
      row.words = String(localized: "activity.access.title", defaultValue: "\(request.person) wants to ask \(bot.name)")
    }
    return row
  }

  private func configureDataSource() {
    let hostCell = UICollectionView.CellRegistration<UICollectionViewListCell, PairedHost.ID> { [weak self] cell, _, id in
      guard let self, let host = self.model.hosts.first(where: { $0.id == id }) else { return }
      cell.contentConfiguration = TileRowConfiguration.host(host, session: self.model.session(for: id), seenAt: self.away[id])
      cell.accessories = [.disclosureIndicator(options: .init(tintColor: Palette.textMuted))]
      cell.backgroundConfiguration = Self.rowBackground()
    }
    let pairCell = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { cell, _, _ in
      var content = UIListContentConfiguration.cell()
      content.text = String(localized: "home.computers.pairComputer", defaultValue: "Pair a computer")
      content.textProperties.color = Palette.accentBlue
      content.textProperties.font = .systemFont(ofSize: 16)
      content.image = Lucide.plus.image(size: 18, strokeWidth: 2)
      content.imageProperties.tintColor = Palette.accentBlue
      content.imageToTextPadding = 10
      // home-list-styles.ts actionRow: 44 pt tall, 16 pt in from the group.
      content.axesPreservingSuperviewLayoutMargins = []
      content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: Spacing.lg, bottom: 12, trailing: Spacing.lg)
      cell.contentConfiguration = content
      cell.backgroundConfiguration = Self.rowBackground()
    }
    let foldCell = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { cell, _, item in
      guard case .notConnected(let count, let open) = item else { return }
      var content = UIListContentConfiguration.valueCell()
      content.text = String(localized: "hostScreen.hostScreenHeader.notConnected", defaultValue: "Not connected")
      content.textProperties.font = .systemFont(ofSize: 16)
      content.textProperties.color = Palette.textSecondary
      content.secondaryText = "\(count)"
      content.secondaryTextProperties.color = Palette.textMuted
      content.image = (open ? Lucide.chevronDown : .chevronRight).image(size: 16, strokeWidth: 2)
      content.imageProperties.tintColor = Palette.textMuted
      content.imageToTextPadding = 10
      content.axesPreservingSuperviewLayoutMargins = []
      content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: Spacing.lg, bottom: 12, trailing: Spacing.lg)
      cell.contentConfiguration = content
      cell.backgroundConfiguration = Self.rowBackground()
      cell.accessibilityTraits = .button
      cell.accessibilityValue =
        open
        ? String(localized: "orcaios.chat.expanded", defaultValue: "Expanded") : String(localized: "orcaios.chat.collapsed", defaultValue: "Collapsed")
    }
    let updateCell = UICollectionView.CellRegistration<UICollectionViewListCell, String> { cell, _, version in
      var content = UIListContentConfiguration.cell()
      content.text = String(
        format: String(localized: "home.appUpdateCard.title", defaultValue: "Orca %1$@ is available"), version)
      content.textProperties.color = Palette.textPrimary
      content.textProperties.font = .systemFont(ofSize: 16)
      content.image = Lucide.circleArrowUp.image(size: 20, strokeWidth: 2)
      content.imageProperties.tintColor = Palette.accentBlue
      content.imageToTextPadding = 10
      cell.contentConfiguration = content
      let dismiss = UIButton(
        primaryAction: UIAction(image: Lucide.x.image(size: 16, strokeWidth: 2)) { _ in
          if let release = AppUpdateChecker.shared.available { AppUpdateChecker.shared.dismiss(release) }
        })
      dismiss.tintColor = Palette.textMuted
      dismiss.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
      dismiss.accessibilityLabel = String(
        format: String(localized: "home.appUpdateCard.dismissAccessibilityLabel", defaultValue: "Dismiss Orca %1$@ update"), version)
      cell.accessories = [
        .customView(configuration: .init(customView: dismiss, placement: .trailing(), reservedLayoutWidth: .custom(28)))
      ]
      cell.accessibilityHint = String(
        format: String(localized: "home.appUpdateCard.updateAccessibilityLabel", defaultValue: "Orca %1$@ is available, tap to update"),
        version)
      cell.backgroundConfiguration = Self.rowBackground()
    }
    let hostUpdateCell = UICollectionView.CellRegistration<UICollectionViewListCell, HostUpdate> { [weak self] cell, _, update in
      guard let session = self?.model.session(for: update.id) else { return }
      cell.contentConfiguration = HostUpdateNotice.content(update.version, on: session)
      let dismiss = UIButton(
        primaryAction: UIAction(image: Lucide.x.image(size: 16, strokeWidth: 2)) { [weak self] _ in
          HostUpdateNotice.dismiss(update.version, for: update.id)
          self?.setNeedsUpdateProperties()
        })
      dismiss.tintColor = Palette.textMuted
      dismiss.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
      dismiss.accessibilityLabel = String(
        format: String(localized: "home.appUpdateCard.dismissAccessibilityLabel", defaultValue: "Dismiss Orca %1$@ update"), update.version)
      cell.accessories = [
        .customView(configuration: .init(customView: dismiss, placement: .trailing(), reservedLayoutWidth: .custom(28)))
      ]
      cell.accessibilityTraits = .button
      cell.backgroundConfiguration = Self.rowBackground()
    }
    let header = UICollectionView.SupplementaryRegistration<HomeSectionHeader>(
      elementKind: UICollectionView.elementKindSectionHeader
    ) { [weak self] header, _, indexPath in
      guard let self else { return }
      switch self.dataSource.sectionIdentifier(for: indexPath.section) {
      case .desktops:
        header.label.text = String(localized: "home.listHeader.computersHeading", defaultValue: "Computers")
        header.isHidden = false
      case .needsYou:
        header.label.runs = [
          (String(localized: "agents.sections.needsYou", defaultValue: "Needs you"), Palette.textPrimary),
          ("  \(self.asksTotal)", Palette.statusRed),
        ]
        header.isHidden = false
      case .working:
        header.label.text = String(localized: "agents.sections.working", defaultValue: "Working")
        header.isHidden = false
      default:
        header.label.text = nil
        header.isHidden = true
      }
    }
    let stripCell = UICollectionView.CellRegistration<FeedBotStripCell, Item> { [weak self] cell, _, _ in
      cell.model = self?.botStrip
      cell.onOpen = { [weak self] row in row.open(from: self?.navigationController) }
      cell.onEmpty = { [weak self] in DispatchQueue.main.async { self?.setNeedsUpdateProperties() } }
    }
    let agentCell = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { [weak self] cell, _, item in
      guard let self else { return }
      cell.backgroundConfiguration = Self.rowBackground()
      switch item {
      case .ask(let id): cell.contentConfiguration = self.asks[id].map(self.askConfiguration)
      case .working(let id):
        guard let row = self.working[id] else { return }
        let bot = self.home.bot(of: row)
        let place = [bot?.name ?? row.workspaceName, row.host(namingComputer: self.namesDesktop)].compactMap { $0 }
        cell.contentConfiguration = AgentCardConfiguration(row: row, place: place.joined(separator: " · "), bot: bot, workersOpen: nil)
      case .waitingAgent: cell.contentConfiguration = AgentPlaceholderConfiguration()
      default: break
      }
    }
    let wordsCell = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { cell, _, item in
      var content = UIListContentConfiguration.cell()
      content.textProperties.font = .systemFont(ofSize: 14)
      content.textProperties.color = Palette.textSecondary
      cell.backgroundConfiguration = Self.rowBackground()
      cell.accessories = [.disclosureIndicator(options: .init(tintColor: Palette.textMuted))]
      switch item {
      case .moreAsks(let count):
        content.text = String(localized: "home.feed.moreWaiting", defaultValue: "\(count) more waiting")
      case .moreWorking(let count):
        content.text = String(localized: "home.feed.moreInSessions", defaultValue: "\(count) more in Sessions")
      default:
        content.text = String(localized: "home.feed.nothingNeedsYou", defaultValue: "Nothing needs you")
        content.textProperties.color = Palette.textMuted
        cell.backgroundConfiguration = .clear()
        cell.accessories = []
      }
      cell.contentConfiguration = content
    }
    dataSource = UICollectionViewDiffableDataSource(collectionView: collection) { collection, indexPath, item in
      switch item {
      case .hostUpdate(let id, let version):
        collection.dequeueConfiguredReusableCell(using: hostUpdateCell, for: indexPath, item: HostUpdate(id: id, version: version))
      case .appUpdate(let version): collection.dequeueConfiguredReusableCell(using: updateCell, for: indexPath, item: version)
      case .ask, .working, .waitingAgent: collection.dequeueConfiguredReusableCell(using: agentCell, for: indexPath, item: item)
      case .moreAsks, .moreWorking, .nothingNeedsYou:
        collection.dequeueConfiguredReusableCell(using: wordsCell, for: indexPath, item: item)
      case .botStrip: collection.dequeueConfiguredReusableCell(using: stripCell, for: indexPath, item: item)
      case .host(let id): collection.dequeueConfiguredReusableCell(using: hostCell, for: indexPath, item: id)
      case .notConnected: collection.dequeueConfiguredReusableCell(using: foldCell, for: indexPath, item: item)
      case .pair: collection.dequeueConfiguredReusableCell(using: pairCell, for: indexPath, item: item)
      }
    }
    dataSource.supplementaryViewProvider = { collection, kind, indexPath in
      collection.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
    }
  }

  private static func rowBackground() -> UIBackgroundConfiguration {
    var background = UIBackgroundConfiguration.listCell()
    background.backgroundColor = Palette.bgPanel
    background.backgroundColorTransformer = UIConfigurationColorTransformer { _ in Palette.bgPanel }
    return background
  }

  func pairDesktop(_ offer: PairingOffer? = nil) {
    let pairing = PairingViewController(offer: offer)
    present(UINavigationController(rootViewController: pairing), animated: true)
  }

  private func openHost(_ id: PairedHost.ID) {
    guard let session = model.session(for: id) else { return }
    navigationController?.pushViewController(HostViewController(session: session), animated: true)
  }
}

extension FeedViewController: UICollectionViewDelegate {
  func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    Haptics.select()
    collectionView.deselectItem(at: indexPath, animated: true)
    switch dataSource.itemIdentifier(for: indexPath) {
    case .appUpdate:
      if let release = AppUpdateChecker.shared.available { UIApplication.shared.open(release.url) }
    case .hostUpdate(let id, _):
      if let session = model.session(for: id) { HostUpdateNotice.openSheet(session, from: self) }
    case .ask(let id):
      guard let line = asks[id] else { return }
      let actions = AskActions(screen: self, asks: reader)
      if line.more > 0, let bot = line.bot { actions.openItems(of: bot, hostId: line.first.hostId) } else { actions.open(line.first) }
    case .working(let id): if let row = working[id] { AgentRowActions(screen: self).open(row) }
    case .moreAsks: (tabBarController as? HomeTabController)?.open(.activity)
    case .moreWorking: (tabBarController as? HomeTabController)?.open(.agents)
    case .nothingNeedsYou, .waitingAgent: break
    case .botStrip: break
    case .host(let id): openHost(id)
    case .notConnected:
      awayOpen.toggle()
      setNeedsUpdateProperties()
    case .pair: pairDesktop()
    case .none: break
    }
  }

  func collectionView(
    _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard let indexPath = indexPaths.first else { return nil }
    if let row = agent(at: indexPath) {
      return UIContextMenuConfiguration(actionProvider: { [weak self] _ in self.map { AgentRowActions(screen: $0).menu(for: row) } })
    }
    guard case .host(let id) = dataSource.itemIdentifier(for: indexPath), let session = model.session(for: id)
    else { return nil }
    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
      self.map { HostActions.menu(for: session, from: $0) }
    }
  }
}

extension FeedViewController: UISearchResultsUpdating, UISearchControllerDelegate {
  func updateSearchResults(for searchController: UISearchController) { results.search(searchController.searchBar.text ?? "") }

  func willPresentSearchController(_ searchController: UISearchController) {
    guard results.parent == nil else { return }
    addChild(results)
    view.addSubview(results.view)
    results.view.pin(to: view)
    results.didMove(toParent: self)
  }

  func willDismissSearchController(_ searchController: UISearchController) {
    results.willMove(toParent: nil)
    results.view.removeFromSuperview()
    results.removeFromParent()
  }
}

/// A Home list row with a 30 pt tile in the status column (home/home-list-styles.ts): desktops, with the
/// connection dot on the tile's corner (home/MobileHomeDesktopRow.tsx), and Tasks.
struct TileRowConfiguration: UIContentConfiguration {
  var icon: Lucide
  var title: String
  var subtitle: [(String, UIColor)]
  /// What to know or do about it, under the line.
  var details: [String] = []
  var dot: UIColor?
  var needsYou = 0
  var enabled = true

  func makeContentView() -> UIView & UIContentView { TileRowView(configuration: self) }
  func updated(for state: UIConfigurationState) -> TileRowConfiguration { self }
}

extension TileRowConfiguration {
  /// `seenAt` for one folded under Not connected: when it last connected tells same-named computers apart.
  @MainActor static func host(_ host: PairedHost, session: HostSession?, seenAt: Date? = nil) -> TileRowConfiguration {
    let status = HostConnectionPresentation(session)
    var line = (status.label, status.labelColor)
    if let session, status.connected {
      line.1 = Palette.textSecondary
      if session.loadError != nil, !session.hasLiveWorktrees {
        line.0 = String(localized: "home.hostCard.workspaceListUnavailable", defaultValue: "Workspace list unavailable")
      } else if let summary = HostWorktreeSummary.text(for: session) {
        line.0 = summary
      }
    } else if let seenAt, session?.verdict != .pairingInvalid, let ago = RelativeTime.short(seenAt.timeIntervalSince1970 * 1000) {
      line = (String(localized: "agents.sections.seenAgo", defaultValue: "Seen \(ago) ago"), Palette.textMuted)
    } else if host.relay == nil, case .outage(let outage) = session?.verdict, outage == .desktopUnreachable(checkTailscale: false) {
      line.0 = String(localized: "components.hostCard.offlineSameWifiOnly", defaultValue: "Offline · same Wi-Fi only")
    }
    var subtitle: [(String, UIColor)] = [line]
    if let machine = session?.machineLine ?? host.knownMachine?.machineLine { subtitle.append((" · \(machine)", Palette.textSecondary)) }
    let icon: Lucide =
      switch session?.machineKind ?? host.knownMachine?.kind {
      case "laptop": .laptop
      case "server": .server
      default: .monitor
      }
    var details = seenAt == nil ? [status.detail].compactMap { $0 } : []
    if let session, status.connected { details += HostWorktreeSummary.tooLarge(behind: session) }
    return TileRowConfiguration(
      icon: icon, title: session?.name ?? host.name, subtitle: subtitle, details: details, dot: status.dot,
      needsYou: session.map { status.connected ? HostWorktreeSummary.needsYou(in: $0) : 0 } ?? 0)
  }
}

private final class TileRowView: RowContentView, UIContentView {
  private static let leading: CGFloat = Spacing.lg
  private let tile = UIView()
  private let glyph = LucideView(.monitor, size: 17, strokeWidth: 1.8)
  private let dot = UIView()
  private let titleLabel = TextLabel(size: 16, lineHeight: 20)
  private let subtitleLabel = TextLabel(size: 14, color: Palette.textSecondary, lineHeight: 18)
  private let detailLabel = TextLabel(size: 14, color: Palette.textSecondary, lineHeight: 18)
  private let countPill = UIView()
  private let countLabel = TextLabel(size: 12, weight: .bold, color: .black, alignment: .center, tabular: true)

  var configuration: UIContentConfiguration {
    didSet { apply() }
  }

  init(configuration: TileRowConfiguration) {
    self.configuration = configuration
    super.init(frame: .zero)
    tile.translatesAutoresizingMaskIntoConstraints = false
    tile.backgroundColor = Palette.bgRaised
    tile.layer.cornerRadius = Radius.tile
    dot.translatesAutoresizingMaskIntoConstraints = false
    // A 10 pt dot ringed 2 pt in the group's colour, hanging 3 pt off the tile's corner.
    dot.layer.cornerRadius = 7
    dot.layer.borderWidth = 2
    countPill.translatesAutoresizingMaskIntoConstraints = false
    countPill.backgroundColor = Palette.statusAmber
    countPill.layer.cornerRadius = 10
    countPill.addSubview(countLabel)
    for view in [tile, titleLabel, subtitleLabel, detailLabel, countPill] as [UIView] { addSubview(view) }
    tile.addSubview(glyph)
    tile.addSubview(dot)
    NSLayoutConstraint.activate([
      tile.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.leading),
      tile.topAnchor.constraint(equalTo: topAnchor, constant: 9),
      tile.widthAnchor.constraint(equalToConstant: 30),
      tile.heightAnchor.constraint(equalToConstant: 30),
      glyph.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
      glyph.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
      dot.widthAnchor.constraint(equalToConstant: 14),
      dot.heightAnchor.constraint(equalToConstant: 14),
      dot.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 5),
      dot.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: 5),
      titleLabel.leadingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 11),
      titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 9),
      titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: countPill.leadingAnchor, constant: -10),
      subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
      subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),
      subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: countPill.leadingAnchor, constant: -10),
      detailLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
      detailLabel.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor),
      detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: countPill.leadingAnchor, constant: -10),
      detailLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
      countPill.trailingAnchor.constraint(equalTo: trailingAnchor),
      countPill.centerYAnchor.constraint(equalTo: centerYAnchor),
      countPill.heightAnchor.constraint(equalToConstant: 20),
      countPill.widthAnchor.constraint(greaterThanOrEqualToConstant: 20),
      countLabel.leadingAnchor.constraint(equalTo: countPill.leadingAnchor, constant: 6),
      countLabel.trailingAnchor.constraint(equalTo: countPill.trailingAnchor, constant: -6),
      countLabel.centerYAnchor.constraint(equalTo: countPill.centerYAnchor),
    ])
    apply()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func apply() {
    guard let configuration = configuration as? TileRowConfiguration else { return }
    glyph.icon = configuration.icon
    titleLabel.text = configuration.title
    subtitleLabel.runs = configuration.subtitle
    detailLabel.text = configuration.details.joined(separator: "\n")
    dot.isHidden = configuration.dot == nil
    dot.backgroundColor = configuration.dot
    dot.layer.borderColor = Palette.bgPanel.resolvedColor(with: traitCollection).cgColor
    countPill.isHidden = configuration.needsYou == 0
    countLabel.text = "\(configuration.needsYou)"
    alpha = configuration.enabled ? 1 : 0.45
    isAccessibilityElement = true
    accessibilityLabel = ([configuration.title] + configuration.subtitle.map(\.0) + configuration.details).joined(separator: ", ")
  }
}

/// A Home section heading (home/MobileHomeSectionHeading.tsx): 15 pt semibold, 4 pt in from the group.
final class HomeSectionHeader: UICollectionReusableView {
  let label = TextLabel(size: 15, weight: .semibold)

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.xs),
      label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Spacing.xs),
      label.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.xs),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
    ])
    label.accessibilityTraits = .header
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
