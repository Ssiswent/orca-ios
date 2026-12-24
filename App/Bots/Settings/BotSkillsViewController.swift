import OrcaCore
import UIKit

/// The bot's own skills, then each linked project's (skills/MobileBotSkills.tsx).
final class BotSkillsViewController: BotSettingsPageController {
  private var projects: [IndexPath: BotSkillProject] = [:]
  /// Removed but not yet saved.
  private var removed: Set<String> = []

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.skills.title", defaultValue: "Skills")
    route.home.open()
  }

  static func count(_ count: Int) -> String { String(localized: "bots.skills.count", defaultValue: "\(count) skills") }

  override func build(_ bot: Bot) -> [Section] {
    projects = [:]
    guard let scan = route.home.skills else {
      return [Section(rows: [.spinner(String(localized: "bots.skills.reading", defaultValue: "Reading its skills…"))])]
    }
    var rows: [Row] = []
    if let own = scan.own {
      let name = String(localized: "bots.skills.own", defaultValue: "\(bot.name)’s own skills")
      rows.append(
        .value(
          icon: .folder, title: name,
          subtitle: own.isEmpty ? String(localized: "bots.skills.ownNone", defaultValue: "No skills of its own yet.") : Self.count(own.count),
          navigates: !own.isEmpty,
          action: own.isEmpty ? nil : { [weak self] in self?.push(BotSkillListViewController(title: name, skills: own)) }))
    }
    let linked = bot.skillProjects.filter { !removed.contains($0) }
    let section = route.online ? 0 : 1
    for id in linked {
      // Just linked: it shows once the re-read lands.
      guard let project = scan.project(id) else { continue }
      projects[IndexPath(row: rows.count, section: section)] = project
      let has = !project.skills.isEmpty
      let line =
        switch project.status {
        case .remote: String(localized: "bots.skills.remoteShort", defaultValue: "On another host")
        case .missing: String(localized: "bots.skills.missingShort", defaultValue: "No longer in Orca")
        case .local:
          has ? Self.count(project.skills.count) : String(localized: "bots.skills.none", defaultValue: "No skills in this project yet")
        }
      rows.append(
        .value(
          icon: .folder, title: project.name, subtitle: line, navigates: has,
          action: has ? { [weak self] in self?.push(BotSkillListViewController(title: project.name, skills: project.skills)) } : nil))
    }
    rows.append(
      .value(icon: .plus, title: String(localized: "bots.skills.link", defaultValue: "Link a project"), enabled: route.online) {
        [weak self] in self.map { $0.push(BotLinkProjectViewController(route: $0.route)) }
      })
    var footer = String(localized: "bots.skills.nextChat", defaultValue: "Skills load in \(bot.name)’s next chat.")
    if BotSkillScan.listingAgents.contains(bot.agent), linked.contains(where: { scan.project($0)?.skills.isEmpty == false }) {
      footer = [
        String(localized: "bots.skills.listedTitle", defaultValue: "\(BotRowText.agentName(bot.agent)) can’t load these skills directly."),
        String(
          localized: "bots.skills.listedBody",
          defaultValue:
            "\(bot.name) gets a list of them in its instructions and reads one when it fits. They won’t appear in its / menu."),
        footer,
      ].joined(separator: "\n")
    }
    return [Section(footer: footer, rows: rows)]
  }

  override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
    -> UISwipeActionsConfiguration?
  {
    guard let project = projects[indexPath], !route.locked else { return nil }
    let remove = UIContextualAction(style: .destructive, title: String(localized: "bots.skills.remove", defaultValue: "Remove")) {
      [weak self] _, _, done in
      done(true)
      self?.remove(project.id)
    }
    remove.image = Lucide.unlink.image(size: 20)
    remove.accessibilityLabel = String(localized: "bots.skills.removeProject", defaultValue: "Remove \(project.name)")
    return UISwipeActionsConfiguration(actions: [remove])
  }

  private func remove(_ id: String) {
    guard let bot = route.bot else { return }
    removed.insert(id)
    refresh()
    Task {
      await route.save(["skillProjects": .array(bot.skillProjects.filter { !removed.contains($0) }.map(JSONValue.string))])
      removed.remove(id)
      refresh()
    }
  }
}

/// One source's skills: name over its description.
final class BotSkillListViewController: SettingsPageViewController {
  init(title: String, skills: [BotSkill]) {
    super.init()
    self.title = title
    navigationItem.subtitle = BotSkillsViewController.count(skills.count)
    sections = [Section(rows: skills.map { .value(title: $0.name, subtitle: $0.description) })]
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// The desktop's projects with ticks; each tap links or unlinks at once.
final class BotLinkProjectViewController: BotSettingsPageController, UISearchResultsUpdating {
  private var scan: BotSkillScan?
  private var picked: [String]
  private var sent = 0
  private let search = UISearchController(searchResultsController: nil)

  override init(route: BotRoute) {
    picked = route.bot?.skillProjects ?? []
    super.init(route: route)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.skills.link", defaultValue: "Link a project")
    search.searchResultsUpdater = self
    search.obscuresBackgroundDuringPresentation = false
    search.searchBar.placeholder = String(localized: "bots.skills.search", defaultValue: "Search projects")
    navigationItem.searchController = search
    navigationItem.hidesSearchBarWhenScrolling = false
    let ids = session.repos.map(\.id) + picked.filter { id in !session.repos.contains { $0.id == id } }
    Task {
      scan = (try? await session.api.botSkills(botId: route.botId, repoIds: ids)) ?? .empty
      refresh()
    }
  }

  func updateSearchResults(for searchController: UISearchController) { refresh() }

  override func build(_ bot: Bot) -> [Section] {
    let repos = session.repos
    // Linked projects the desktop no longer lists stay, so they can still be unlinked.
    let unlisted = picked.filter { id in !repos.contains { $0.id == id } }
    let all = repos.map { ($0.id, $0.displayName) } + unlisted.map { ($0, scan?.project($0)?.name ?? $0) }
    let query = (search.searchBar.text ?? "").trimmingCharacters(in: .whitespaces)
    let shown = all.filter { query.isEmpty || $0.1.localizedStandardContains(query) }
    guard !shown.isEmpty else {
      return [
        Section(rows: [.custom(noteCell(String(localized: "bots.skills.noMatch", defaultValue: "No projects match your search.")))])
      ]
    }
    return [
      Section(
        rows: shown.map { id, name in
          let project = scan?.project(id)
          let isLinked = picked.contains(id)
          let detail: String? = project.map {
            $0.status == .remote
              ? String(localized: "bots.skills.notYet", defaultValue: "Not available yet")
              : $0.skills.isEmpty
                ? String(localized: "bots.skills.noneShort", defaultValue: "No skills") : BotSkillsViewController.count($0.skills.count)
          }
          return .check(
            title: name, subtitle: detail, checked: isLinked, enabled: route.online && (project?.status != .remote || isLinked)
          ) { [weak self] in self?.toggle(id) }
        })
    ]
  }

  /// Each tap saves every pick so far; only the newest save's failure goes back to what the desktop has.
  private func toggle(_ id: String) {
    if let index = picked.firstIndex(of: id) {
      picked.remove(at: index)
    } else if picked.count < BotSkillScan.maxProjects {
      picked.append(id)
    }
    sent += 1
    let mine = sent
    let next = picked
    refresh()
    Task {
      do {
        try await route.edit(["skillProjects": .array(next.map(JSONValue.string))])
        route.home.refresh()
      } catch {
        guard mine == sent else { return }
        Toast.shared.show(BotRoute.saveError(error, session: session), kind: .error)
        picked = route.bot?.skillProjects ?? []
        refresh()
      }
    }
  }
}
