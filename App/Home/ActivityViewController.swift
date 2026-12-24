import OrcaCore
import UIKit

/// Activity (home/tabs/MobileHomeActivityTab.tsx): what waits on the user and the turns that finished, on every desktop.
final class ActivityViewController: UIViewController {
  private let model = AppModel.shared
  private let home = AgentHome.shared
  private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: layout())
  private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
  private var hostFilter: UUID?
  private var unreadOnly = false
  private var order = ActivityOrder()
  private var entries: [ActivityEntry] = []
  private var byId: [String: ActivityEntry] = [:]
  private var namesDesktop = false
  private var marks: [UUID: [String: ProjectMark]] = [:]
  private let asks = BotAskReader()
  private var clock: Task<Void, Never>?
  private let toggle = UIButton(type: .system)
  private let status = UIButton(type: .system)
  private lazy var moreButton = UIBarButtonItem(
    image: Lucide.ellipsis.image(size: 20, strokeWidth: 2),
    menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] in $0(self?.moreMenu() ?? []) }]))

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "home.tabs.activity", defaultValue: "Activity")
    view.backgroundColor = Palette.bgBase
    navigationItem.largeTitleDisplayMode = .inline
    moreButton.accessibilityLabel = String(localized: "agents.options.more", defaultValue: "More")
    navigationItem.rightBarButtonItem = moreButton

    collection.backgroundColor = Palette.bgBase
    collection.delegate = self
    collection.contentInset.bottom = 64
    collection.refreshControl = UIRefreshControl(
      frame: .zero,
      primaryAction: UIAction { [weak self] _ in
        Task {
          await AgentHome.refresh()
          await self?.asks.read()
          self?.collection.refreshControl?.endRefreshing()
        }
      })
    view.addSubview(collection)
    collection.pin(to: view)
    for button in [toggle, status] {
      button.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(button)
      button.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -Spacing.lg).isActive = true
    }
    toggle.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -Spacing.lg).isActive = true
    status.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: Spacing.lg).isActive = true
    status.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -Spacing.sm).isActive = true
    toggle.addAction(
      UIAction { [weak self] _ in
        Haptics.select()
        self?.unreadOnly.toggle()
        self?.setNeedsUpdateProperties()
      }, for: .primaryActionTriggered)
    var failed = UIButton.Configuration.glass()
    failed.title = String(localized: "activity.empty.itemsFailed", defaultValue: "Couldn’t load some bot items")
    failed.subtitle = String(localized: "activity.empty.retry", defaultValue: "Retry")
    failed.buttonSize = .small
    status.configuration = failed
    status.isHidden = true
    status.addAction(UIAction { [weak self] _ in self?.asks.schedule() }, for: .primaryActionTriggered)
    configureDataSource()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    guard clock == nil else { return }
    order.startVisit()
    asks.start()
    setNeedsUpdateProperties()
    clock = Task { [weak self] in
      while (try? await Task.sleep(for: .seconds(60))) != nil { self?.setNeedsUpdateProperties() }
    }
  }

  // A page opened from here comes back to the same visit.
  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    // As a tab it is never popped: leaving with nothing over it ends the visit too.
    guard isMovingFromParent || navigationController?.topViewController === self else { return }
    clock?.cancel()
    clock = nil
    asks.stop()
  }

  override func updateProperties() {
    super.updateProperties()
    if let hostFilter, model.session(for: hostFilter) == nil { self.hostFilter = nil }
    let hosts = home.hosts(only: hostFilter)
    let sessions = BotDirectory.sessions(model).filter { session in
      hostFilter == nil || (session.computer ?? session).host.id == hostFilter
    }
    let list = ActivityList(
      hosts: hosts, bots: sessions.flatMap(home.activity.bots(of:)), now: AgentHome.now, pending: home.writes.pending,
      typeLabel: AgentHome.typeLabel
    ) { hostId, worktreeId in
      model.session(for: hostId)?.bots.bots.contains { $0.homeWorktreeId == worktreeId } == true
    }
    entries = order.order(list.entries).filter { !unreadOnly || $0.unread }
    byId = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    namesDesktop = Set(entries.map(\.computerId)).count > 1
    marks = Dictionary(uniqueKeysWithValues: sessions.map { ($0.host.id, ProjectMark.resolve($0.repos)) })

    var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
    snapshot.appendSections([0])
    snapshot.appendItems(entries.map(\.id))
    snapshot.reconfigureItems(snapshot.itemIdentifiers)
    dataSource.apply(snapshot, animatingDifferences: view.window != nil)

    asks.readWhenMoved()
    status.isHidden = !home.activity.itemsFailed || home.activity.isLoading
    toggle.isHidden = list.entries.isEmpty && !unreadOnly
    showToggle()
    collection.backgroundView = entries.isEmpty ? emptyState(anyLive: list.anyLive, sessions: sessions) : nil
    navigationItem.leftItemsSupplementBackButton = true
    navigationItem.leftBarButtonItem = model.hosts.count > 1 ? computerButton() : nil
  }

  // MARK: Bars

  private func showToggle() {
    var configuration = unreadOnly ? UIButton.Configuration.prominentGlass() : .glass()
    configuration.title = String(localized: "activity.filter.unread", defaultValue: "Unread")
    if unreadOnly {
      configuration.baseBackgroundColor = Palette.accentBlue
      configuration.baseForegroundColor = Palette.onAccent
      configuration.image = Lucide.x.image(size: 16, strokeWidth: 2.6)
      configuration.imagePlacement = .trailing
      configuration.imagePadding = Spacing.xs
    }
    configuration.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: Spacing.lg, bottom: 11, trailing: Spacing.lg)
    toggle.configuration = configuration
    toggle.accessibilityTraits = unreadOnly ? [.button, .selected] : .button
  }

  private func computerButton() -> UIBarButtonItem {
    let all = String(localized: "agents.filterSheet.allComputers", defaultValue: "All computers")
    let name = hostFilter.flatMap { model.session(for: $0)?.name } ?? all
    let choices = [UIAction(title: all, state: hostFilter == nil ? .on : .off) { [weak self] _ in self?.show(only: nil) }]
      + model.orderedHosts.map { host in
        UIAction(title: model.session(for: host.id)?.name ?? host.name, state: hostFilter == host.id ? .on : .off) { [weak self] _ in
          self?.show(only: host.id)
        }
      }
    let button = UIBarButtonItem(title: name, menu: UIMenu(options: .singleSelection, children: choices))
    button.accessibilityLabel = String(localized: "home.tabs.chooseComputer", defaultValue: "\(name), choose another computer")
    return button
  }

  private func show(only hostId: UUID?) {
    hostFilter = hostId
    setNeedsUpdateProperties()
  }

  /// Both reach agents only: a bot's ask leaves when it is answered.
  private func moreMenu() -> [UIMenuElement] {
    let rows = entries.compactMap { entry -> AgentListRow? in
      if case .agent(let row) = entry.content { row } else { nil }
    }
    let unread = rows.filter { !$0.needsYou && $0.unread == true }
    let read = rows.filter { $0.clearable && $0.unread == false }
    return [
      UIAction(
        title: String(localized: "agents.options.markAllRead", defaultValue: "Mark all read"), image: Lucide.checkCheck.image(size: 18),
        attributes: unread.isEmpty ? .disabled : []
      ) { _ in AgentRowActions.setRead(unread, true) },
      UIAction(
        title: String(localized: "activity.options.clearRead", defaultValue: "Clear read"), image: Lucide.trash2.image(size: 18),
        attributes: read.isEmpty ? .disabled : []
      ) { _ in AgentRowActions.clear(read) },
    ]
  }

  private func emptyState(anyLive: Bool, sessions: [HostSession]) -> UIView {
    let caughtUp = String(localized: "activity.empty.caughtUp", defaultValue: "You’re all caught up")
    let loading = HomeListState.view(String(localized: "activity.empty.loading", defaultValue: "Loading activity…"), loading: true)
    if !model.loaded { return UIView() }
    if model.hosts.isEmpty {
      return HomeListState.view(
        caughtUp, String(localized: "activity.empty.pairComputer", defaultValue: "Pair a computer to see its activity here."))
    }
    if !anyLive {
      if sessions.contains(where: { $0.connectionState == .connected || HomeListState.isReaching($0) }) { return loading }
      return HomeListState.view(
        String(localized: "agents.list.noComputerTitle", defaultValue: "No computer connected"),
        String(localized: "activity.empty.noComputerBody", defaultValue: "Activity shows up here once a computer connects."))
    }
    if home.activity.isLoading { return loading }
    if unreadOnly { return HomeListState.view(String(localized: "activity.empty.noUnread", defaultValue: "No unread activity")) }
    return HomeListState.view(
      caughtUp,
      String(localized: "activity.empty.body", defaultValue: "Agents that need you, finished turns and bot asks show up here."))
  }

  // MARK: List

  private func layout() -> UICollectionViewLayout {
    var list = UICollectionLayoutListConfiguration(appearance: .plain)
    list.backgroundColor = Palette.bgBase
    list.separatorConfiguration.color = Palette.borderSubtle
    list.separatorConfiguration.bottomSeparatorInsets.leading = ActivityCardView.textInset
    list.leadingSwipeActionsConfigurationProvider = { [weak self] path in
      // An ask stays unread until it is answered.
      guard let entry = self?.entry(at: path), case .agent(let row) = entry.content, !entry.needsYou else { return nil }
      return AgentRowActions.readSwipe(for: row)
    }
    list.trailingSwipeActionsConfigurationProvider = { [weak self] path in
      switch self?.entry(at: path)?.content {
      case .agent(let row): AgentRowActions.clearSwipe(for: row)
      case .item(let item, let bot): AgentRowActions.clearSwipe {
          if let hostId = self?.entry(at: path)?.hostId { AskActions.clear(item, of: bot, hostId: hostId) }
        }
      case .access, nil: nil
      }
    }
    return UICollectionViewCompositionalLayout.list(using: list)
  }

  private func entry(at path: IndexPath) -> ActivityEntry? { dataSource.itemIdentifier(for: path).flatMap { byId[$0] } }

  private func configureDataSource() {
    let cell = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, id in
      guard let self, let entry = self.byId[id] else { return }
      cell.contentConfiguration = self.configuration(for: entry)
      var background = UIBackgroundConfiguration.listCell()
      background.backgroundColor = Palette.bgBase
      cell.backgroundConfiguration = background
    }
    dataSource = UICollectionViewDiffableDataSource(collectionView: collection) { collection, path, id in
      collection.dequeueConfiguredReusableCell(using: cell, for: path, item: id)
    }
  }

  private func configuration(for entry: ActivityEntry) -> ActivityRowConfiguration {
    var words = (title: "", preview: "", source: "")
    var avatar = ActivityRowConfiguration.Avatar.bot(nil)
    var failed = false
    var forked = false
    switch entry.content {
    case .agent(let row):
      let bot = home.bot(of: row)
      failed = row.state.group == .failed
      forked = row.forked
      let preview = row.needsYou
        ? AgentAsk(row.agent).text : MarkdownPreview.plain(AgentRowText.preview(row.agent, group: row.state.group, title: row.title))
      let source = bot?.name ?? model.session(for: row.hostId)?.repo(id: row.repoId)?.displayName ?? row.repo
      words = (
        row.title, [failed ? row.state.label : "", preview].filter { !$0.isEmpty }.joined(separator: " · "),
        source == row.title ? "" : source
      )
      avatar = bot.map { .bot($0) }
        ?? .project(marks[row.hostId]?[row.repoId] ?? ProjectMark(name: source.isEmpty ? row.workspaceName : source))
    case .item(let item, let bot):
      words = (item.title, item.asked, bot.name)
      avatar = .bot(bot)
    case .access(let request, let bot):
      words = (
        String(localized: "activity.access.title", defaultValue: "\(request.person) wants to ask \(bot.name)"),
        [request.service, request.workspaceName].filter { !$0.isEmpty }.joined(separator: " · "), bot.name
      )
      avatar = .bot(bot)
    }
    return ActivityRowConfiguration(
      avatar: avatar, title: words.title, forked: forked, preview: words.preview,
      place: [words.source, entry.host(namingComputer: namesDesktop) ?? ""].filter { !$0.isEmpty }.joined(separator: " · "), at: entry.at,
      unread: entry.unread, needsYou: entry.needsYou, failed: failed)
  }
}

extension ActivityViewController: UICollectionViewDelegate {
  func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    collectionView.deselectItem(at: indexPath, animated: true)
    guard let entry = entry(at: indexPath) else { return }
    Haptics.select()
    AskActions(screen: self, asks: asks).open(entry)
  }

  func collectionView(
    _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard let path = indexPaths.first, case .agent(let row)? = entry(at: path)?.content else { return nil }
    return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
      self.map { AgentRowActions(screen: $0).menu(for: row) }
    })
  }
}

/// One thing that waits on the user or finished (activity/MobileActivityRow.tsx).
private struct ActivityRowConfiguration: UIContentConfiguration {
  enum Avatar {
    case bot(Bot?)
    case project(ProjectMark)
  }

  let avatar: Avatar
  let title: String
  let forked: Bool
  let preview: String
  let place: String
  let at: Double
  let unread: Bool
  let needsYou: Bool
  let failed: Bool

  func makeContentView() -> UIView & UIContentView { ActivityCardView(configuration: self) }
  func updated(for state: UIConfigurationState) -> ActivityRowConfiguration { self }
}

private final class ActivityCardView: RowContentView, UIContentView {
  static let avatarSize: CGFloat = 36
  static let textInset = Spacing.lg + avatarSize + Spacing.md

  private let bot = BotAvatarView(size: avatarSize)
  private let project = ProjectTileView(size: avatarSize)
  private let fork = LucideView(.gitFork, size: 13, strokeWidth: 2, color: Palette.textSecondary)
  private let title = TextLabel(size: 16, lineHeight: 21)
  private let dot = UIView()
  private let time = TextLabel(size: 12, color: Palette.textMuted, alignment: .right, tabular: true)
  private let preview = TextLabel(size: 14, lineHeight: 19)
  private let place = TextLabel(size: 12, color: Palette.textMuted, lineHeight: 16)

  var configuration: UIContentConfiguration { didSet { apply() } }

  init(configuration: ActivityRowConfiguration) {
    self.configuration = configuration
    super.init(frame: .zero)
    dot.translatesAutoresizingMaskIntoConstraints = false
    dot.layer.cornerRadius = 4
    let titleLine = UIStackView(arrangedSubviews: [fork, title, dot, time])
    titleLine.spacing = Spacing.xs
    titleLine.setCustomSpacing(Spacing.sm, after: title)
    titleLine.alignment = .center
    title.setContentHuggingPriority(.defaultLow, for: .horizontal)
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    time.setContentCompressionResistancePriority(.required, for: .horizontal)
    let column = UIStackView(arrangedSubviews: [titleLine, preview, place])
    column.axis = .vertical
    column.spacing = 1
    column.translatesAutoresizingMaskIntoConstraints = false
    for view in [bot, project, column] as [UIView] { addSubview(view) }
    for avatar in [bot, project] as [UIView] {
      avatar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg).isActive = true
      avatar.topAnchor.constraint(equalTo: topAnchor, constant: 12).isActive = true
      avatar.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -10).isActive = true
    }
    NSLayoutConstraint.activate([
      dot.widthAnchor.constraint(equalToConstant: 8), dot.heightAnchor.constraint(equalToConstant: 8),
      time.widthAnchor.constraint(greaterThanOrEqualToConstant: 30),
      column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.textInset),
      column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      column.topAnchor.constraint(equalTo: topAnchor, constant: 10),
      column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
    ])
    isAccessibilityElement = true
    accessibilityTraits = .button
    apply()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func apply() {
    guard let row = configuration as? ActivityRowConfiguration else { return }
    switch row.avatar {
    case .bot(let owner):
      bot.isHidden = owner == nil
      project.isHidden = true
      if let owner { bot.show(owner) }
    case .project(let mark):
      bot.isHidden = true
      project.isHidden = false
      project.show(mark)
    }
    bot.alpha = row.unread ? 1 : 0.6
    project.alpha = bot.alpha
    fork.isHidden = !row.forked
    title.font = .systemFont(ofSize: 16, weight: row.unread ? .semibold : .regular)
    title.textColor = row.unread ? Palette.textPrimary : Palette.textSecondary
    title.text = row.title
    dot.isHidden = !row.needsYou && !row.failed
    dot.backgroundColor = row.needsYou ? Palette.agentQuestion : Palette.statusRed
    time.textColor = row.unread ? Palette.textSecondary : Palette.textMuted
    time.text = RelativeTime.short(row.at)
    preview.textColor = row.unread ? Palette.textSecondary : Palette.textMuted
    preview.text = row.preview
    preview.isHidden = row.preview.isEmpty
    place.text = row.place
    place.isHidden = row.place.isEmpty
    let state = row.needsYou
      ? String(localized: "agents.sections.needsYou", defaultValue: "Needs you")
      : row.unread ? String(localized: "agents.list.unread", defaultValue: "Unread") : ""
    accessibilityLabel = [row.title, state, row.preview, row.place, time.text ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
  }
}
