import OrcaCore
import UIKit

/// Feed's search (home/search/MobileHomeFeedSearchResults.tsx): starts something new, or finds a bot, workspace or agent
/// on any computer.
final class HomeSearchViewController: UIViewController {
  private enum Section: Hashable { case start, bots, workspaces, agents }
  private enum Item: Hashable {
    case newWorkspace, newBot
    case bot(BotKey)
    case workspace(hostId: UUID, worktreeId: String)
    case agent(String)
  }

  /// The page searched from; what a row opens goes on its stack.
  private unowned let page: UIViewController
  private let model = AppModel.shared
  private let home = AgentHome.shared
  private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: layout())
  private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
  private var bots: [BotKey: (bot: Bot, session: HostSession)] = [:]
  private var agents: [String: AgentListRow] = [:]
  private var pending: Task<Void, Never>?

  private var query = ""

  init(page: UIViewController) {
    self.page = page
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Ranks once typing pauses; clearing the field clears the results at once.
  func search(_ text: String) {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    pending?.cancel()
    guard text != query else { return }
    pending = Task { [weak self] in
      if !text.isEmpty, (try? await Task.sleep(for: .milliseconds(120))) == nil { return }
      self?.query = text
      self?.setNeedsUpdateProperties()
    }
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    collection.backgroundColor = Palette.bgBase
    collection.keyboardDismissMode = .onDrag
    collection.delegate = self
    view.addSubview(collection)
    collection.pin(to: view)
    configureDataSource()
  }

  override func updateProperties() {
    super.updateProperties()
    var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
    let search = HomeSearch(query)
    if search.isEmpty {
      if !HomeStart.connected.isEmpty {
        snapshot.appendSections([.start])
        snapshot.appendItems([.newWorkspace, .newBot])
      }
    } else {
      let everyBot = BotDirectory.all(model)
      bots = Dictionary(everyBot.map { ($0.key, ($0.bot, $0.session)) }, uniquingKeysWith: { first, _ in first })
      append(
        search.best(
          everyBot, title: \.bot.name, fields: { [$0.session.name] },
          activity: { $0.session.worktree(id: $0.bot.homeWorktreeId)?.lastActivityAt ?? 0 }
        ).map { .bot($0.key) }, to: .bots, in: &snapshot)

      let homes = Set(everyBot.map { "\($0.key.hostId)\($0.bot.homeWorktreeId)" })
      let sessions = model.orderedHosts.compactMap { model.session(for: $0.id) } + HostServers.reached().map(\.server)
      let workspaces = sessions.flatMap { session in
        session.worktrees.filter { !$0.isArchived && !homes.contains("\(session.host.id)\($0.id)") }.map { (session, $0) }
      }
      append(
        search.best(
          workspaces, title: \.1.displayName, fields: { [$0.1.repo, $0.1.branch, $0.0.name] }, activity: { $0.1.lastActivityAt ?? 0 }
        ).map { .workspace(hostId: $0.0.host.id, worktreeId: $0.1.id) }, to: .workspaces, in: &snapshot)

      let rows = home.hosts().flatMap {
        AgentList.agents(of: $0, now: AgentHome.now, pending: home.writes.pending, typeLabel: AgentHome.typeLabel)
      }
      let found = search.best(
        rows, title: \.title, fields: { [$0.workspaceName, $0.branch, $0.repo, $0.hostName, $0.computer?.name ?? ""] }, activity: \.timeAt)
      agents = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      append(found.map { .agent($0.id) }, to: .agents, in: &snapshot)
    }
    snapshot.reconfigureItems(snapshot.itemIdentifiers)
    dataSource.apply(snapshot, animatingDifferences: false)
    collection.backgroundView = words(searching: !search.isEmpty, found: snapshot.numberOfItems > 0)
  }

  private func append(_ items: [Item], to section: Section, in snapshot: inout NSDiffableDataSourceSnapshot<Section, Item>) {
    guard !items.isEmpty else { return }
    snapshot.appendSections([section])
    snapshot.appendItems(items, toSection: section)
  }

  private func words(searching: Bool, found: Bool) -> UIView? {
    if !searching {
      return HomeListState.view(
        "", String(localized: "home.search.hint", defaultValue: "Search bots, workspaces and agents on every computer."))
    }
    return found ? nil : HomeListState.view(
      "", String(localized: "home.search.noResults", defaultValue: "No bots, workspaces or agents match “\(query)”."))
  }

  // MARK: List

  private func layout() -> UICollectionViewLayout {
    UICollectionViewCompositionalLayout { _, environment in
      var list = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
      list.backgroundColor = Palette.bgBase
      list.headerMode = .supplementary
      list.separatorConfiguration.color = Palette.borderSubtle
      let section = NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
      section.contentInsetsReference = .safeArea
      section.contentInsets.leading = Spacing.lg
      section.contentInsets.trailing = Spacing.lg
      return section
    }
  }

  private func configureDataSource() {
    let cell = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { [weak self] cell, _, item in
      cell.contentConfiguration = self?.configuration(for: item)
      var background = UIBackgroundConfiguration.listCell()
      background.backgroundColor = Palette.bgPanel
      cell.backgroundConfiguration = background
    }
    let header = UICollectionView.SupplementaryRegistration<HomeSectionHeader>(
      elementKind: UICollectionView.elementKindSectionHeader
    ) { [weak self] header, _, path in
      header.label.text =
        switch self?.dataSource.sectionIdentifier(for: path.section) {
        case .start: String(localized: "home.search.start", defaultValue: "Start")
        case .bots: String(localized: "bots.section.title", defaultValue: "Bots")
        case .workspaces: String(localized: "home.search.workspaces", defaultValue: "Workspaces")
        case .agents: String(localized: "home.search.agents", defaultValue: "Agents")
        case nil: nil
        }
    }
    dataSource = UICollectionViewDiffableDataSource(collectionView: collection) { collection, path, item in
      collection.dequeueConfiguredReusableCell(using: cell, for: path, item: item)
    }
    dataSource.supplementaryViewProvider = { collection, _, path in
      collection.dequeueConfiguredReusableSupplementary(using: header, for: path)
    }
  }

  private func configuration(for item: Item) -> UIContentConfiguration? {
    let namesComputer = model.hosts.count > 1
    switch item {
    case .newWorkspace, .newBot:
      var content = UIListContentConfiguration.cell()
      content.text = item == .newBot
        ? String(localized: "home.search.newBot", defaultValue: "New bot")
        : String(localized: "home.search.newWorkspace", defaultValue: "New workspace")
      content.textProperties.font = .systemFont(ofSize: 16)
      content.textProperties.color = Palette.textPrimary
      content.image = (item == .newBot ? Lucide.bot : .plus).image(size: 18, strokeWidth: 2)
      content.imageProperties.tintColor = Palette.textSecondary
      return content
    case .bot(let key):
      guard let (bot, session) = bots[key] else { return nil }
      return HomeRowConfiguration(leading: .bot(bot), title: bot.name, words: session.name)
    case .workspace(let hostId, let worktreeId):
      guard let session = model.session(for: hostId), let row = session.worktree(id: worktreeId) else { return nil }
      let words = [row.repo, row.branch, namesComputer ? session.name : ""].filter { !$0.isEmpty && $0 != row.displayName }
      return HomeRowConfiguration(leading: .icon(.folderGit2), title: row.displayName, words: words.joined(separator: " · "))
    case .agent(let id):
      guard let row = agents[id] else { return nil }
      let bot = home.bot(of: row)
      let place = [bot?.name ?? row.workspaceName, row.host(namingComputer: namesComputer)].compactMap { $0 }
      return AgentCardConfiguration(row: row, place: place.joined(separator: " · "), bot: bot, workersOpen: nil)
    }
  }
}

extension HomeSearchViewController: UICollectionViewDelegate {
  func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    collectionView.deselectItem(at: indexPath, animated: true)
    guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
    Haptics.select()
    let row = collectionView.cellForItem(at: indexPath) ?? collectionView
    switch item {
    case .newWorkspace: HomeStart(screen: page).chooseWorkspace(from: row)
    case .newBot: HomeStart(screen: page).chooseBot(from: row)
    case .bot(let key):
      if let (bot, session) = bots[key] { BotDirectory.open(bot, in: session, from: page.navigationController) }
    case .workspace(let hostId, let worktreeId):
      guard let session = model.session(for: hostId) else { return }
      page.navigationController?.pushViewController(SessionViewController(session: session, worktreeId: worktreeId), animated: true)
    case .agent(let id): if let row = agents[id] { AgentRowActions(screen: page).open(row) }
    }
  }

  func collectionView(
    _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard let path = indexPaths.first, case .agent(let id) = dataSource.itemIdentifier(for: path), let row = agents[id] else { return nil }
    return UIContextMenuConfiguration(actionProvider: { [page] _ in AgentRowActions(screen: page).menu(for: row) })
  }
}
