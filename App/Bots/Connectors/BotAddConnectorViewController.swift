import OrcaCore
import UIKit

/// Everything a bot can be connected to (connectors/MobileBotAddConnector.tsx).
final class BotAddConnectorViewController: BotConnectorPageController, UISearchResultsUpdating {
  private enum Filter: Equatable { case mine, category(BotMCPApp.Category) }

  private struct Service {
    var id: String
    var name: String
    var category: BotMCPApp.Category?
    var added: Bool
    /// Another account of the same service, where one more can be added.
    var again: Bool
  }

  /// Popular apps listed through Composio before Browse.
  private static let composioShown = 6
  private var picked: Filter?
  private var browsing = false
  private let search = UISearchController(searchResultsController: nil)
  private var catalog: (search: String, apps: [ComposioApp], next: String?)?
  private var catalogFailed = false
  private var reading: Task<Void, Never>?
  private var asked: String?

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "settings.bots.addConnector", defaultValue: "Add a connector")
    search.searchResultsUpdater = self
    search.obscuresBackgroundDuringPresentation = false
    search.searchBar.placeholder = String(localized: "bots.apps.search", defaultValue: "Search apps")
    navigationItem.searchController = search
    navigationItem.hidesSearchBarWhenScrolling = false
  }

  isolated deinit { reading?.cancel() }

  private var query: String { (search.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

  func updateSearchResults(for searchController: UISearchController) { refresh() }

  private static func name(_ category: BotMCPApp.Category) -> String {
    switch category {
    case .coding: String(localized: "bots.apps.category.coding", defaultValue: "Coding")
    case .chat: String(localized: "bots.apps.category.chat", defaultValue: "Chat")
    case .docs: String(localized: "bots.apps.category.docs", defaultValue: "Docs and projects")
    case .mail: String(localized: "bots.apps.category.mail", defaultValue: "Mail and meetings")
    case .monitoring: String(localized: "bots.apps.category.monitoring", defaultValue: "Monitoring")
    case .sales: String(localized: "bots.apps.category.sales", defaultValue: "Sales and support")
    case .design: String(localized: "bots.apps.category.design", defaultValue: "Design")
    }
  }

  private func services(_ bot: Bot) -> [Service] {
    [
      Service(id: "slack", name: "Slack", category: .chat, added: !bot.slackApps.isEmpty, again: true),
      Service(id: "github", name: "GitHub", category: .coding, added: bot.onGitHub, again: route.connectors.github.value?.installUrl.isEmpty == false),
      Service(id: "linear", name: "Linear", category: .docs, added: !bot.linearWorkspaces.isEmpty, again: true),
      Service(id: "google", name: "Google", category: .mail, added: bot.google, again: false),
      Service(
        id: "webhooks", name: ConnectorText.webhooks, category: nil, added: route.connectors.hooks?.isEmpty == false, again: false),
    ]
  }

  private static func line(_ service: Service) -> String {
    service.id == "webhooks"
      ? String(localized: "bots.apps.webhooks.line", defaultValue: "Events from any tool or script") : ToolText.line(ofApp: service.id) ?? ""
  }

  override func build(_ bot: Bot) -> [Section] {
    navigationItem.subtitle = bot.name
    let services = services(bot)
    let query = query
    func matches(_ words: String) -> Bool { query.isEmpty || words.localizedCaseInsensitiveContains(query) }
    let onBot = Set((route.tools.tools?.own ?? []).filter { $0.isURL && !$0.isComposio }.map(\.name))
    let listed = BotMCPApp.Category.allCases.flatMap { category in BotMCPApp.all.filter { $0.category == category } }
    let mine = services.contains(where: \.added) || listed.contains { onBot.contains($0.id) }
    // On <bot> lapses once nothing is on it.
    let filter = picked == .mine && !mine ? nil : picked
    setFilter(filter, mine: mine, bot, services)

    func shows(_ category: BotMCPApp.Category?, added: Bool) -> Bool {
      switch filter {
      case nil: true
      case .mine: added
      case .category(let wanted): category == wanted
      }
    }
    let added = String(localized: "bots.apps.added", defaultValue: "Added")
    let online = route.online
    var sections: [Section] = []

    let direct: [Styled] = services.filter { shows($0.category, added: $0.added) && matches("\($0.name) \(Self.line($0))") }.map { service in
      let row = Row.value(
        icon: service.id == "webhooks" ? .webhook : nil, title: service.name, value: service.added ? added : nil,
        subtitle: Self.line(service), navigates: true, enabled: online || (service.added && !service.again)
      ) { [weak self] in self?.open(service) }
      return service.id == "webhooks" ? (row, nil) : marked(row, service.id)
    }
    if !direct.isEmpty {
      add(direct, header: String(localized: "bots.apps.connectors", defaultValue: "Connectors"), to: &sections)
    }

    let apps: [Styled] = listed.filter {
      shows($0.category, added: onBot.contains($0.id)) && matches("\($0.name) \(ToolText.line(ofApp: $0.id) ?? "")")
    }.map { app in
      let has = onBot.contains(app.id)
      return (
        .value(
          icon: .blocks, title: app.name, value: has ? added : nil, subtitle: ToolText.line(ofApp: app.id), navigates: true,
          enabled: online || has
        ) { [weak self] in self?.open(app, added: has) }, Decor(image: AppLogos.shared.image(app.id))
      )
    }
    if !apps.isEmpty { add(apps, header: String(localized: "bots.apps.appsCaption", defaultValue: "Apps"), to: &sections) }

    let composio = composioRows(filter: filter, listed: listed, matches: matches)
    if !composio.isEmpty {
      add(composio, header: String(localized: "bots.composio.group", defaultValue: "More apps with Composio"), to: &sections)
    }
    if sections.isEmpty {
      sections.append(note(String(localized: "bots.apps.noMatch", defaultValue: "No app matches “\(query)”.")))
    }
    sections.append(
      Section(rows: [
        .value(
          icon: .plus, title: String(localized: "bots.apps.addByUrl", defaultValue: "Add by URL"), navigates: true, enabled: online
        ) { [weak self] in self?.addTool(nil) }
      ]))
    return sections
  }

  // MARK: Composio

  private func composioRows(filter: Filter?, listed: [BotMCPApp], matches: (String) -> Bool) -> [Styled] {
    let facts = route.connectors.composio
    let active = Set(facts.signIns.filter(\.active).map(\.app))
    let searching = !query.isEmpty
    // Browsing or searching with a key reads Composio's whole catalog.
    let whole = facts.key == "ok" && (browsing || searching) && filter == nil
    readCatalog(whole ? query : nil)
    let current = whole && catalog?.search == query ? catalog : nil
    let apps: [ComposioApp]
    if whole {
      apps = current?.apps ?? []
    } else {
      let direct = Set(listed.flatMap(\.composio))
      apps = ComposioApp.curated.filter { app in
        let has = active.contains(app.slug)
        return (!direct.contains(app.slug) || has) && (filter == nil || (filter == .mine && has))
          && matches("\(app.name) \(ToolText.line(ofComposio: app.slug) ?? "")")
      }
    }
    let shown = whole || browsing || searching ? apps : Array(apps.prefix(Self.composioShown))
    var rows: [Styled] = shown.map { app in
      (
        .value(
          icon: .blocks, title: app.name,
          value: active.contains(app.slug) ? String(localized: "bots.apps.added", defaultValue: "Added") : nil,
          subtitle: ToolText.line(ofComposio: app.slug), navigates: true, enabled: route.online
        ) { [weak self] in self?.open(app) }, Decor(image: AppLogos.shared.image(app.slug))
      )
    }
    if whole {
      if catalogFailed {
        rows.append((.value(title: String(localized: "bots.composio.unreadShort", defaultValue: "Couldn’t load Composio’s apps.")), nil))
      } else if current == nil || reading != nil {
        rows.append((.spinner(String(localized: "bots.composio.loading", defaultValue: "Reading Composio’s apps…")), nil))
      } else if let next = current?.next {
        rows.append(
          (
            .button(title: String(localized: "bots.composio.showMore", defaultValue: "Show more")) { [weak self] in
              self?.fetch(cursor: next, after: .zero)
              self?.refresh()
            }, nil
          ))
      }
    } else if shown.count < apps.count {
      rows.append(
        (
          .button(title: String(localized: "bots.apps.composio.browseAll", defaultValue: "Browse Composio apps")) { [weak self] in
            self?.browsing = true
            self?.refresh()
          }, nil
        ))
    }
    return rows
  }

  /// Asks once per search, after the typing settles.
  private func readCatalog(_ search: String?) {
    guard search != asked else { return }
    asked = search
    reading?.cancel()
    reading = nil
    catalogFailed = false
    if search != nil { fetch(cursor: nil, after: .milliseconds(300)) }
  }

  private func fetch(cursor: String?, after pause: Duration) {
    guard let search = asked else { return }
    let api = session.api
    let botId = route.botId
    reading = Task { [weak self] in
      try? await Task.sleep(for: pause)
      guard !Task.isCancelled else { return }
      let page = try? await api.composioApps(botId: botId, search: search, cursor: cursor)
      guard !Task.isCancelled, let self else { return }
      if let page {
        self.catalog = (search, (cursor == nil ? [] : self.catalog?.apps ?? []) + page.apps, page.next)
      }
      self.catalogFailed = page == nil
      self.reading = nil
      self.refresh()
    }
  }

  // MARK: Filter

  private func setFilter(_ filter: Filter?, mine: Bool, _ bot: Bot, _ services: [Service]) {
    func choice(_ value: Filter?, _ label: String) -> UIAction {
      UIAction(title: label, state: value == filter ? .on : .off) { [weak self] _ in
        self?.picked = value
        self?.refresh()
      }
    }
    let onBot = String(localized: "bots.apps.onBot", defaultValue: "On \(bot.name)")
    let categories = BotMCPApp.Category.allCases.filter { category in
      services.contains { $0.category == category } || BotMCPApp.all.contains { $0.category == category }
    }
    let menu = UIMenu(
      options: .singleSelection,
      children: [choice(nil, String(localized: "bots.apps.all", defaultValue: "All apps"))] + (mine ? [choice(.mine, onBot)] : [])
        + categories.map { choice(.category($0), Self.name($0)) })
    let button = UIBarButtonItem(image: Lucide.slidersHorizontal.image(size: 20), menu: menu)
    let current: String? =
      switch filter {
      case nil: nil
      case .mine: onBot
      case .category(let category): Self.name(category)
      }
    button.isSelected = current != nil
    button.accessibilityLabel =
      current.map { String(localized: "bots.apps.filterActive", defaultValue: "Filter, \($0)") }
      ?? String(localized: "bots.apps.filter", defaultValue: "Filter")
    navigationItem.rightBarButtonItem = button
  }

  // MARK: Opening

  /// Takes this page's place, so Back leads to Connectors.
  private func become(_ page: UIViewController) {
    guard let navigationController else { return }
    navigationController.setViewControllers(navigationController.viewControllers.filter { $0 !== self } + [page], animated: true)
  }

  private func show(_ page: BotConnectorSetupController) {
    guard presentedViewController == nil else { return }
    present(Self.sheet(page), animated: true)
  }

  private func open(_ service: Service) {
    switch service.id {
    case "slack":
      show(BotSlackSetupViewController(route: route, teamId: nil) { [weak self] team in
        self.map { $0.become(BotSlackViewController(route: $0.route, teamId: team)) }
      })
    case "linear":
      show(BotLinearSetupViewController(route: route, workspaceId: nil) { [weak self] workspace in
        self.map { $0.become(BotLinearViewController(route: $0.route, workspaceId: workspace)) }
      })
    case "github":
      if service.added {
        // Another org is picked on GitHub's install page.
        guard service.again, let url = route.connectors.github.value?.installUrl else { return goBack() }
        _ = openLink(url, on: ConnectorLink.gitHub)
      } else {
        show(BotGitHubSetupViewController(route: route) { [weak self] in self?.goBack() })
      }
    case "google":
      guard !service.added else { return goBack() }
      show(BotGoogleSetupViewController(route: route) { [weak self] in self?.goBack() })
    default:
      guard !service.added else { return goBack() }
      // The bot sets hooks up with you in chat.
      route.ask(String(localized: "bots.webhooks.setUpDraft", defaultValue: "Set up a webhook that "), from: navigationController)
    }
  }

  private func open(_ app: BotMCPApp, added: Bool) {
    if added { return push(BotToolViewController(route: route, name: app.id, signInFirst: false)) }
    addTool((app.address(), app.id))
  }

  private func addTool(_ preset: (source: String, name: String)?) {
    present(
      BotAddToolViewController.sheet(route: route, preset: preset) { [weak self] tool in
        self.map { $0.become(BotToolViewController(route: $0.route, name: tool.name, signInFirst: tool.signIn != nil)) }
      }, animated: true)
  }

  private func open(_ app: ComposioApp) {
    let facts = route.connectors.composio
    if let own = facts.signIns.first(where: { $0.app == app.slug && $0.active }) {
      return push(BotComposioAppViewController(route: route, app: own.app, label: own.label))
    }
    guard facts.key != "ok" else { return connect(app) }
    show(BotComposioKeyViewController(route: route) { [weak self] in self?.connect(app) })
  }

  private func connect(_ app: ComposioApp) { show(BotComposioConnectViewController(route: route, app: app)) }
}
