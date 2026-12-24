import OrcaCore
import UIKit

enum HomeTab: String, CaseIterable {
  case feed, bots, agents, activity, usage, automations, tasks, artifacts

  var title: String {
    switch self {
    case .feed: String(localized: "home.tabs.feed", defaultValue: "Feed")
    case .bots: String(localized: "home.tabs.bots", defaultValue: "Bots")
    case .agents: String(localized: "home.tabs.sessions", defaultValue: "Sessions")
    case .usage: String(localized: "home.tabs.usage", defaultValue: "Usage")
    case .automations: String(localized: "home.tabs.automations", defaultValue: "Automations")
    case .activity: String(localized: "home.tabs.activity", defaultValue: "Activity")
    case .tasks: String(localized: "home.sections.tasks", defaultValue: "Tasks")
    case .artifacts: String(localized: "home.more.artifacts", defaultValue: "Artifacts")
    }
  }

  static let titleAttributes: [NSAttributedString.Key: Any] = [
    .font: UIFont.systemFont(ofSize: 22, weight: .bold), .kern: -0.4, .foregroundColor: Palette.textPrimary,
  ]

  /// Settings › Orca iOS can hide a tab the person doesn't use; Feed, the way in to everything, always stays.
  var canHide: Bool { self != .feed }

  static let hiddenChanged = Notification.Name("orca.tabs.hiddenChanged")

  static var hidden: Set<HomeTab> {
    get { Set((UserDefaults.standard.stringArray(forKey: "orca.tabs.hidden") ?? []).compactMap(HomeTab.init).filter(\.canHide)) }
    set {
      UserDefaults.standard.set(newValue.filter(\.canHide).map(\.rawValue), forKey: "orca.tabs.hidden")
      NotificationCenter.default.post(name: hiddenChanged, object: nil)
    }
  }

  /// The official app's glyph for each tab (home/tabs/MobileHomeTabBar.tsx).
  var icon: Lucide {
    switch self {
    case .feed: .layoutList
    case .bots: .bot
    case .agents: .squareTerminal
    case .usage: .gauge
    case .automations: .calendarClock
    case .activity: .bell
    case .tasks: .listTodo
    case .artifacts: .files
    }
  }

  /// Opens a computer's page over the tab on screen instead of holding one.
  var opensPage: Bool { self == .tasks || self == .artifacts }
}

/// What sits in the bar after Feed, and what waits under More (home/tabs/home-tab-order.ts).
extension HomeTab {
  static let barSlots = 3
  static let defaultOrder: [HomeTab] = [.bots, .agents, .activity, .usage, .automations, .tasks, .artifacts]
  static let orderChanged = Notification.Name("orca.tabs.orderChanged")

  /// Unknown and repeated names drop out; ones the saved order predates join the end.
  static var order: [HomeTab] {
    get {
      let saved = (UserDefaults.standard.stringArray(forKey: "orca.tabs.order") ?? []).compactMap(HomeTab.init)
      var seen: Set<HomeTab> = [.feed]
      return (saved + defaultOrder).filter { seen.insert($0).inserted }
    }
    set {
      UserDefaults.standard.set(newValue.map(\.rawValue), forKey: "orca.tabs.order")
      NotificationCenter.default.post(name: orderChanged, object: nil)
    }
  }

  static var bar: [HomeTab] {
    let hidden = hidden
    return Array(order.filter { !hidden.contains($0) }.prefix(barSlots))
  }

  /// Artifacts is listed while a connected computer has them, or it holds a slot.
  @MainActor static var listed: [HomeTab] {
    let bar = bar
    let has = !ArtifactHosts.shared.sessions.isEmpty
    return order.filter { $0 != .artifacts || has || bar.contains($0) }
  }

  /// A reorder of the listed ones; any not listed keep their place.
  static func applying(_ listed: [HomeTab], to order: [HomeTab]) -> [HomeTab] {
    var next = listed.makeIterator()
    return order.map { listed.contains($0) ? next.next()! : $0 }
  }
}

/// Home (home/MobileHomeScreen.tsx) on the system tab bar: Feed, the first three of the person's order, and More. Each
/// tab has its own navigation stack, loaded on first visit.
final class HomeTabController: UITabBarController {
  private static let moreId = "more"
  private var tabsByID: [HomeTab: UITab] = [:]
  /// Every tab, hidden or not; the bar shows the ones Settings leaves on.
  private var allTabs: [UITab] = []
  private let more = UITab(
    title: String(localized: "home.tabs.more", defaultValue: "More"), image: Lucide.ellipsis.image(size: 24, strokeWidth: 2),
    identifier: HomeTabController.moreId
  ) { _ in UIViewController() }
  private var badges: [HomeTab: Int] = [:]

  init() {
    super.init(nibName: nil, bundle: nil)
    allTabs = HomeTab.allCases.map { homeTab in
      let tab = UITab(
        title: homeTab.title, image: homeTab.icon.image(size: 24, strokeWidth: 2), identifier: homeTab.rawValue
      ) { [weak self] _ in
        let navigation = ListNavigationController(rootViewController: self?.root(for: homeTab) ?? UIViewController())
        navigation.navigationBar.prefersLargeTitles = true
        // A tab's title shares the row with its buttons (home/tabs/MobileHomeTabHeader.tsx): 22 pt bold, -0.4 pt
        // tracking, never iOS's 34 pt large title.
        navigation.navigationBar.largeTitleTextAttributes = HomeTab.titleAttributes
        return ColumnsController(list: navigation)
      }
      tabsByID[homeTab] = tab
      return tab
    }
    delegate = self
    applyOrder()
    for change in [HomeTab.hiddenChanged, HomeTab.orderChanged] {
      NotificationCenter.default.addObserver(forName: change, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.applyOrder() }
      }
    }
    tabBarMinimizeBehavior = .onScrollDown
    // The official bar marks the selected tab in the primary text colour, not the accent.
    tabBar.tintColor = Palette.textPrimary
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  // Counted here, so the badge shows before the tab is first opened.
  override func updateProperties() {
    super.updateProperties()
    let home = AgentHome.shared
    badges = [.agents: home.needingYou, .bots: home.botAsks, .activity: home.activityNeedingYou]
    showBadges()
  }

  private func showBadges() {
    func words(_ count: Int) -> String? { count > 0 ? (count > 99 ? "99+" : "\(count)") : nil }
    let bar = HomeTab.bar
    for (tab, item) in tabsByID { item.badgeValue = words(badges[tab] ?? 0) }
    more.badgeValue = words(badges.reduce(0) { $0 + (bar.contains($1.key) ? 0 : $1.value) })
  }

  /// Shows what the order and Settings leave in the bar; a tab on screen as it goes hands over to Feed first.
  private func applyOrder() {
    let bar = [HomeTab.feed] + HomeTab.bar
    if let selected = selectedTab, let current = HomeTab(rawValue: selected.identifier), !bar.contains(current) {
      selectedTab = tabsByID[.feed]
    }
    let shown = bar.compactMap { tabsByID[$0] } + [more]
    if shown.map(\.identifier) != tabs.map(\.identifier) { setTabs(shown, animated: view.window != nil) }
    showBadges()
  }

  private func showMore() {
    let sheet = HomeMoreViewController.sheet { [weak self] tab in self?.badges[tab] ?? 0 } onOpen: { [weak self] tab in
      if let tab { self?.open(tab) } else { self?.selectedList?.pushViewController(SettingsViewController(), animated: true) }
    }
    present(sheet, animated: true)
  }

  private func openPage(_ tab: HomeTab) {
    guard let screen = selectedList?.topViewController else { return }
    let destinations = HomeDestinations(screen: screen)
    if tab == .tasks { destinations.openTasks(from: tabBar) } else { destinations.openArtifacts(from: tabBar) }
  }

  /// Switches to a tab, back at its root, and lets it show one desktop. One that isn't in the bar opens over the tab
  /// on screen instead.
  func open(_ homeTab: HomeTab, hostId: PairedHost.ID? = nil) {
    if homeTab.opensPage { return openPage(homeTab) }
    if homeTab != .feed, !HomeTab.bar.contains(homeTab) {
      let page = root(for: homeTab)
      if let hostId, let scoped = page as? HostScoped { scoped.show(hostId: hostId) }
      selectedList?.pushViewController(page, animated: true)
      return
    }
    guard let tab = tabsByID[homeTab] else { return }
    selectedTab = tab
    let navigation = (tab.viewController as? ColumnsController)?.list
    navigation?.popToRootViewController(animated: false)
    (navigation?.viewControllers.first as? AgentsViewController)?.showSessions()
    if let hostId, let root = navigation?.viewControllers.first as? HostScoped { root.show(hostId: hostId) }
  }

  /// The list stack of the tab on screen.
  var selectedList: ListNavigationController? { (selectedTab?.viewController as? ColumnsController)?.list }

  private func root(for tab: HomeTab) -> UIViewController {
    switch tab {
    case .feed: return FeedViewController()
    case .activity: return ActivityViewController()
    case .bots: return BotsViewController()
    case .usage: return UsageViewController()
    case .automations: return AutomationsViewController()
    case .agents: return AgentsViewController()
    case .tasks, .artifacts: return UIViewController()
    }
  }
}

extension HomeTabController: UITabBarControllerDelegate {
  // More, Tasks and Artifacts open something over the tab on screen, which stays selected.
  func tabBarController(_ tabBarController: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
    if tab === more {
      Haptics.select()
      showMore()
      return false
    }
    guard let destination = HomeTab(rawValue: tab.identifier), destination.opensPage else { return true }
    openPage(destination)
    return false
  }
}

/// A tab that shows one desktop at a time and can be pointed at another.
@MainActor
protocol HostScoped: AnyObject {
  func show(hostId: PairedHost.ID)
}
