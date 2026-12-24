import OrcaCore
import UIKit

/// A bot's panel (bots/MobileBotPanel.tsx), pushed over its home: what it has taken on, its chats and its files,
/// with its settings behind the gear.
final class BotPanelViewController: UIViewController {
  enum Tab: Int, CaseIterable { case items, chats, files }

  /// What the panel opens on, straight to that page.
  enum Landing {
    case item(BotItem)
    case settings(BotSettingsPage)
    case access(BotAccessRequest)
    case automation(String)
  }

  let route: BotRoute
  private let session: HostSession
  private let botId: String
  /// The session the panel was opened over; chats it opens show there.
  private weak var home: SessionViewController?
  private let tabs = UISegmentedControl()
  private var shownTab = Tab.items
  private var shown: UIViewController?
  private lazy var items = makeItems()
  private lazy var chats = BotChatsViewController(route: route) { [weak self] in self?.openChat($0) }
  private lazy var files = bot.map { FileExplorerViewController(session: session, worktreeId: $0.homeWorktreeId) }
  private var gear: UIBarButtonItem!

  init(session: HostSession, botId: String, home: SessionViewController?) {
    self.session = session
    self.botId = botId
    self.home = home
    route = BotRoute(session: session, botId: botId)
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var bot: Bot? { session.bot(id: botId) }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    navigationItem.largeTitleDisplayMode = .never
    navigationItem.backButtonDisplayMode = .minimal
    gear = UIBarButtonItem(
      image: Lucide.settings.image(size: 20, strokeWidth: 2),
      primaryAction: UIAction(image: Lucide.settings.image(size: 20, strokeWidth: 2)) { [weak self] _ in self?.openSettings() })
    gear.accessibilityLabel = String(localized: "bots.sheet.settings", defaultValue: "Settings")
    // A desktop without bot items refuses to read them.
    let hasItems = session.status?.supports(HostCapability.botItems) != false
    for tab in Tab.allCases where hasItems || tab != .items {
      tabs.insertSegment(
        action: UIAction(title: title(tab)) { [weak self] _ in
          UISelectionFeedbackGenerator().selectionChanged()
          self?.show(tab)
        }, at: tabs.numberOfSegments, animated: false)
    }
    tabs.selectedSegmentIndex = 0
    tabs.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(tabs)
    NSLayoutConstraint.activate([
      tabs.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Spacing.xs),
      tabs.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
      tabs.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
      tabs.heightAnchor.constraint(equalToConstant: 34),
    ])
    show(hasItems ? .items : .chats)
    // The page under it fades out below the control as it does below the bar.
    let edge = UIScrollEdgeElementContainerInteraction()
    edge.scrollView = (shown as? UITableViewController)?.tableView
    edge.edge = .top
    tabs.addInteraction(edge)
    edgeInteraction = edge
  }

  private var edgeInteraction: UIScrollEdgeElementContainerInteraction?

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    route.start()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    // Settings pages pushed over the panel read the same route.
    if isMovingFromParent || navigationController == nil { route.stop() }
  }

  override func updateProperties() {
    super.updateProperties()
    guard let bot else {
      // Deleted here or on its desktop.
      if route.online, session.botsAvailability == .ready { leave() }
      return
    }
    title = bot.name
    navigationItem.subtitle = "\(BotRowText.agentName(bot.agent)) · \(session.name)"
    guard tabs.numberOfSegments == Tab.allCases.count else { return }
    let needsYou = session.bots.needsYou[botId] ?? 0
    tabs.setTitle(needsYou > 0 ? "\(title(.items)) \(needsYou)" : title(.items), forSegmentAt: Tab.items.rawValue)
  }

  private func leave() {
    guard let navigation = navigationController else { return }
    let below = navigation.viewControllers.prefix { $0 !== self && $0 !== home }
    navigation.setViewControllers(below.isEmpty ? [navigation.viewControllers[0]] : Array(below), animated: true)
  }

  private func title(_ tab: Tab) -> String {
    switch tab {
    case .items: String(localized: "bots.items.tab", defaultValue: "Items")
    case .chats: String(localized: "bots.panel.chats", defaultValue: "Chats")
    case .files: String(localized: "bots.panel.files", defaultValue: "Files")
    }
  }

  private func makeItems() -> BotItemsViewController {
    let items = BotItemsViewController(route: route)
    items.onOpenChat = { [weak self] in self?.openChat($0) }
    items.onDraft = { [weak self] in self?.draft($0) }
    items.onOpenHome = { [weak self] in self?.openHome() }
    items.onBarItems = { [weak self, weak items] in
      guard let self, let items, self.shown === items else { return }
      self.navigationItem.rightBarButtonItems = [self.gear] + (items.navigationItem.rightBarButtonItems ?? [])
    }
    return items
  }

  private func show(_ next: Tab) {
    shownTab = next
    let page: UIViewController? = switch next {
    case .items: items
    case .chats: chats
    case .files: files
    }
    guard let page, page !== shown else { return }
    shown?.willMove(toParent: nil)
    shown?.view.removeFromSuperview()
    shown?.removeFromParent()
    shown = page
    addChild(page)
    page.additionalSafeAreaInsets.top = 34 + Spacing.xs * 2
    page.view.frame = view.bounds
    page.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.insertSubview(page.view, belowSubview: tabs)
    page.didMove(toParent: self)
    if let table = (page as? UITableViewController)?.tableView {
      setContentScrollView(table)
      edgeInteraction?.scrollView = table
    }
    navigationItem.searchController = page.navigationItem.searchController
    navigationItem.hidesSearchBarWhenScrolling = false
    navigationItem.preferredSearchBarPlacement = .automatic
    navigationItem.rightBarButtonItems = [gear] + (page.navigationItem.rightBarButtonItems ?? [])
  }

  // MARK: What it opens

  func land(on landing: Landing) {
    loadViewIfNeeded()
    switch landing {
    case .item(let item): items.open(item, animated: false)
    case .settings(let page): push(page.controller(route), animated: false)
    case .access(let request): push(BotWhoCanAskViewController(route: route, review: request.id), animated: false)
    case .automation(let id): items.openAutomation(id)
    }
  }

  private func push(_ page: UIViewController, animated: Bool = true) {
    navigationController?.pushViewController(page, animated: animated)
  }

  private func openSettings() { push(BotSettingsViewController(route: route)) }

  /// Shows a chat of this bot in its home, closing the panel.
  private func openChat(_ sessionId: String) {
    if let home, navigationController?.viewControllers.contains(home) == true { return home.showChat(sessionId) }
    guard let bot else { return }
    BotDirectory.open(bot, in: session, from: navigationController, paneKey: ChatPane.key(sessionId))
  }

  private func openHome() {
    guard let bot else { return }
    if let home, navigationController?.viewControllers.contains(home) == true {
      navigationController?.popToViewController(home, animated: true)
      home.startHomeChat(of: bot, draft: nil)
    } else {
      BotDirectory.open(bot, in: session, from: navigationController)
    }
  }

  /// Puts words in the Home Chat's composer, unsent, and shows it.
  private func draft(_ text: String) {
    guard let bot else { return }
    if let home, navigationController?.viewControllers.contains(home) == true {
      navigationController?.popToViewController(home, animated: true)
      home.startHomeChat(of: bot, draft: text)
    } else {
      BotDirectory.open(bot, in: session, from: navigationController, draft: text)
    }
  }
}
