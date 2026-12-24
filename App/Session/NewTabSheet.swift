import OrcaCore
import UIKit

/// What a new tab can be (session/tabs/MobileNewTabSheet.tsx): an agent as a chat or its CLI, a terminal, a browser
/// or a note. In a bot's home, a new Home Chat and side chats with the bot take the agents' place.
final class NewTabSheet: UITableViewController {
  enum Choice {
    /// `asChat` nil starts it as its host would. `terminalView`: the CLI was picked, so it shows as one.
    case agent(String, asChat: Bool?, chatOnly: Bool, terminalView: Bool)
    case terminal(WindowsShell?)
    case browser(profileId: String?)
    case note
    case homeChat(Bot)
    /// `agent` nil: the bot's own.
    case sideChat(Bot, agent: String?)
  }

  private enum Row {
    case status(String, hint: String?, loading: Bool)
    case agent(String)
    case terminal(WindowsShell?)
    case browser, profile, note
    case homeChat(Bot)
    case sideChat(BotAgentChoices.NewChat, Bot)
  }

  private struct Section {
    var title: String?
    var rows: [Row]
  }

  private let session: HostSession
  private let worktreeId: String
  private let bot: Bot?
  private let onChoose: (Choice) -> Void
  /// Keeps what was read for the next time the sheet opens.
  private let onLoaded: (NewTabAgents, _ rescanned: Bool) -> Void
  private let rescans: Bool
  private var agents: NewTabAgents?
  private var failure: NewTabAgentsFailure?
  private var shells: [WindowsShell] = []
  private var profiles: [(id: String, label: String)] = []
  private var profileId: String?
  private var sections: [Section] = []
  private var sideChats: [BotAgentChoices.NewChat] = []
  private var loadTask: Task<Void, Never>?
  private lazy var surfaces = UISegmentedControl(
    items: [
      String(localized: "session.sheets.chat", defaultValue: "Chat"), String(localized: "session.sheets.cli", defaultValue: "CLI"),
    ])

  /// The Chat | CLI choice, remembered on this phone; nil until one is made.
  private static var picked: NewTabAgents.Surface? {
    get { UserDefaults.standard.string(forKey: "orca.newAgentSurface").flatMap(NewTabAgents.Surface.init) }
    set { UserDefaults.standard.set(newValue?.rawValue, forKey: "orca.newAgentSurface") }
  }

  init(
    session: HostSession, worktreeId: String, bot: Bot?, workspaceName: String?, agents: NewTabAgents?, rescans: Bool,
    onLoaded: @escaping (NewTabAgents, _ rescanned: Bool) -> Void, onChoose: @escaping (Choice) -> Void
  ) {
    self.session = session
    self.worktreeId = worktreeId
    self.bot = bot
    self.agents = agents
    self.rescans = rescans
    self.onLoaded = onLoaded
    self.onChoose = onChoose
    // Its own is always offered: if it can't start, the desktop's refusal says why.
    sideChats = bot.map { [BotAgentChoices.NewChat(agent: $0.agent)] } ?? []
    super.init(style: .insetGrouped)
    title = String(localized: "session.sheets.newTab", defaultValue: "New tab")
    navigationItem.subtitle = workspaceName
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit { loadTask?.cancel() }

  /// In its own navigation, as a sheet.
  func sheet() -> UINavigationController {
    let navigation = UINavigationController(rootViewController: self)
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    if let sheet = navigation.sheetPresentationController {
      sheet.detents = [.medium(), .large()]
      sheet.prefersGrabberVisible = true
    }
    return navigation
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
    surfaces.addAction(
      UIAction { [weak self] _ in
        guard let self else { return }
        Self.picked = self.surfaces.selectedSegmentIndex == 0 ? .chat : .terminal
        self.reload()
      }, for: .valueChanged)
    reload()
    load()
  }

  private var streamsBrowser: Bool { session.status?.supports(BrowserCapability.screencast) == true }
  private var isFloating: Bool { worktreeId == Worktree.floatingId }
  private var hostsBrowser: Bool {
    !isFloating || (streamsBrowser && session.status?.supports(HostCapability.floatingBrowser) == true)
  }
  /// A note is a file on the paired computer; the Floating Workspace has no folder, another server's isn't there.
  private var hostsNotes: Bool { !isFloating && session.worktree(id: worktreeId)?.hostId?.hasPrefix("runtime:") != true }

  private func load() {
    let api = session.api
    let asksShells = session.status?.supports(HostCapability.terminalShells) == true
    let asksProfiles = hostsBrowser && streamsBrowser
    loadTask = Task { [weak self, worktreeId, rescans, bot] in
      async let shells = asksShells ? api.terminalShells(worktree: "id:\(worktreeId)") : []
      async let profiles = asksProfiles ? api.browserProfiles() : []
      if let bot {
        let choices = (await api.botAgentChoices().chatAgents(own: bot.agent) ?? []).filter { BotAgentChoices.known.contains($0.agent) }
        self?.sideChats = (choices.contains { $0.agent == bot.agent } ? [] : [BotAgentChoices.NewChat(agent: bot.agent)]) + choices
        self?.reload()
      } else {
        await self?.readAgents(rescan: false)
      }
      let read = await (shells: shells, profiles: profiles)
      guard let self, !Task.isCancelled else { return }
      self.shells = read.shells
      self.profiles = read.profiles.count > 1 ? read.profiles.map { ($0.id, $0.label) } : []
      self.reload()
      // What the host already knew shows at once; agents installed since then follow.
      if rescans, bot == nil, self.failure == nil { await self.readAgents(rescan: true) }
    }
  }

  private func readAgents(rescan: Bool) async {
    let repo = session.worktree(id: worktreeId).flatMap { session.repo(id: $0.repoId) }
    do {
      let read = try await session.api.newTabAgents(
        worktree: worktreeId, repo: repo, capabilities: session.status?.capabilities ?? [], rescan: rescan)
      guard !Task.isCancelled else { return }
      agents = read
      failure = nil
      onLoaded(read, rescan)
    } catch {
      guard !Task.isCancelled else { return }
      let reason = error as? NewTabAgentsFailure ?? .unavailable
      // A failed read keeps the agents already listed.
      if agents == nil || reason == .otherServer { failure = reason }
    }
    reload()
  }

  /// The agents, or a line saying why there are none.
  private var agentRows: [Row] {
    if failure == .otherServer {
      return [
        .status(
          String(localized: "session.usePanelRouteActions.otherServerAgents", defaultValue: "Agents on Another Server"),
          hint: String(localized: "session.usePanelRouteActions.pairServerHint", defaultValue: "Pair that server directly"),
          loading: false)
      ]
    }
    if let agents {
      guard agents.isEmpty else { return (agents.clis + agents.chatOnly).map(Row.agent) }
      return [
        .status(
          String(localized: "session.usePanelRouteActions.noEnabledAgents", defaultValue: "No Enabled Agents"), hint: nil,
          loading: false)
      ]
    }
    if failure != nil {
      return [
        .status(
          String(localized: "session.usePanelRouteActions.presetsUnavailable", defaultValue: "Agent Presets Unavailable"),
          hint: String(localized: "session.usePanelRouteActions.checkHostHint", defaultValue: "Check the host connection"),
          loading: false)
      ]
    }
    return [
      .status(
        String(localized: "session.usePanelRouteActions.detectingAgents", defaultValue: "Detecting Agents"), hint: nil, loading: true)
    ]
  }

  private func reload() {
    let picked = Self.picked
    var rows: [Row] = []
    rows += shells.isEmpty ? [.terminal(nil)] : shells.map { .terminal($0) }
    if hostsBrowser {
      rows.append(.browser)
      if !profiles.isEmpty { rows.append(.profile) }
    }
    if hostsNotes { rows.append(.note) }
    if let bot {
      sections = [
        Section(rows: [.homeChat(bot)]),
        Section(
          title: String(localized: "bots.sideChatsWith", defaultValue: "Side chats with \(bot.name)"),
          rows: sideChats.map { .sideChat($0, bot) }),
        Section(title: String(localized: "session.sheets.more", defaultValue: "More"), rows: rows),
      ]
    } else {
      sections = [Section(rows: agentRows + rows)]
    }

    if bot == nil, failure != .otherServer, let agents, agents.offersSurface {
      surfaces.selectedSegmentIndex =
        switch agents.surface(picked: picked) {
        case .chat: 0
        case .terminal: 1
        case nil: UISegmentedControl.noSegment
        }
      if tableView.tableHeaderView == nil { tableView.tableHeaderView = surfaceHeader() }
    } else {
      tableView.tableHeaderView = nil
    }
    tableView.reloadData()
  }

  private func surfaceHeader() -> UIView {
    let header = UIView(frame: CGRect(x: 0, y: 0, width: tableView.bounds.width, height: 52))
    header.preservesSuperviewLayoutMargins = true
    surfaces.translatesAutoresizingMaskIntoConstraints = false
    header.addSubview(surfaces)
    NSLayoutConstraint.activate([
      surfaces.leadingAnchor.constraint(equalTo: header.layoutMarginsGuide.leadingAnchor),
      surfaces.trailingAnchor.constraint(equalTo: header.layoutMarginsGuide.trailingAnchor),
      surfaces.topAnchor.constraint(equalTo: header.topAnchor, constant: Spacing.sm),
      surfaces.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -Spacing.xs),
    ])
    return header
  }

  override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].title }

  private func row(_ path: IndexPath) -> Row { sections[path.section].rows[path.row] }

  private static func isBlocked(_ chat: BotAgentChoices.NewChat, _ bot: Bot) -> Bool { chat.unavailable != nil && chat.agent != bot.agent }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
    var content = UIListContentConfiguration.valueCell()
    content.textProperties.color = Palette.textPrimary
    content.secondaryTextProperties.color = Palette.textSecondary
    content.imageProperties.tintColor = Palette.textSecondary
    content.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
    cell.accessoryView = nil
    cell.selectionStyle = .default
    switch row(indexPath) {
    case .status(let text, let hint, let loading):
      content = .subtitleCell()
      content.text = text
      content.secondaryText = hint
      content.textProperties.color = Palette.textSecondary
      content.secondaryTextProperties.color = Palette.textMuted
      cell.selectionStyle = .none
      if loading {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        cell.accessoryView = spinner
      }
    case .agent(let id):
      content.text = NewWorkspaceViewController.agentNames[id] ?? id
      content.image = AgentMark.menuImage(for: id, size: 18)
      content.secondaryText = note(for: id)
    case .terminal(let shell):
      content.text = Self.terminalTitle(shell)
      content.image = Lucide.squareTerminal.image(size: 18)
    case .browser:
      content.text = String(localized: "session.sheets.browser", defaultValue: "Browser")
      content.image = Lucide.globe.image(size: 18)
    case .profile:
      content.text = String(localized: "session.browserProfile.title", defaultValue: "Profile")
      content.image = Lucide.userRound.image(size: 18)
      cell.selectionStyle = .none
      cell.accessoryView = profileButton()
    case .note:
      content.text = String(localized: "session.sheets.markdownNote", defaultValue: "Markdown note")
      content.image = Lucide.fileText.image(size: 18)
    case .homeChat(let bot):
      let avatar = BotAvatarView(size: 22)
      avatar.show(bot, session: session)
      content.text = String(localized: "bots.newHomeChat.sheetLabel", defaultValue: "Home chat")
      content.secondaryText = String(localized: "bots.newHomeChat.hint", defaultValue: "starts fresh")
      content.image = avatar.snapshotImage()
    case .sideChat(let chat, let bot):
      let blocked = Self.isBlocked(chat, bot)
      content.text = BotRowText.agentName(chat.agent)
      content.image = AgentMark.menuImage(for: chat.agent, size: 18)
      content.secondaryText = blocked ? String(localized: "bots.newAgentChatUnavailable", defaultValue: "Unavailable") : nil
      if blocked {
        content.textProperties.color = Palette.textMuted
        cell.selectionStyle = .none
      }
    }
    cell.contentConfiguration = content
    return cell
  }

  /// Said only where it differs from the segment picked.
  private func note(for agent: String) -> String? {
    guard let agents, agents.offersSurface else {
      return agents?.chatOnly.contains(agent) == true ? String(localized: "session.sheets.chatOnly", defaultValue: "Chat only") : nil
    }
    let chat = agents.surface(picked: Self.picked) == .chat
    if agents.chatOnly.contains(agent) {
      return chat ? nil : String(localized: "session.sheets.chatOnly", defaultValue: "Chat only")
    }
    return chat && !agents.canChat(agent) ? String(localized: "session.sheets.cliOnly", defaultValue: "CLI only") : nil
  }

  private static func terminalTitle(_ shell: WindowsShell?) -> String {
    let name: String
    switch shell {
    case nil: return String(localized: "session.sheets.terminal", defaultValue: "Terminal")
    case .powerShell: name = String(localized: "session.sheets.shellPowerShell", defaultValue: "PowerShell")
    case .cmd: name = String(localized: "session.sheets.shellCmd", defaultValue: "CMD Prompt")
    case .gitBash: name = String(localized: "session.sheets.shellGitBash", defaultValue: "Git Bash")
    case .wsl: name = String(localized: "session.sheets.shellWsl", defaultValue: "WSL")
    }
    return String(format: String(localized: "session.sheets.terminalWithShell", defaultValue: "Terminal: %1$@"), name)
  }

  private func profileButton() -> UIButton {
    let standard = String(localized: "session.browserProfile.default", defaultValue: "Default")
    let options: [(id: String?, title: String)] =
      [(nil, String(localized: "session.browserProfile.workspaceDefault", defaultValue: "Workspace default"))]
      + profiles.map { ($0.id, BrowserProfile.label($0.label, id: $0.id, defaultLabel: standard)) }
    var configuration = UIButton.Configuration.plain()
    configuration.title = options.first { $0.id == profileId }?.title
    configuration.image = UIImage(systemName: "chevron.up.chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11))
    configuration.imagePlacement = .trailing
    configuration.imagePadding = 4
    configuration.baseForegroundColor = Palette.textSecondary
    configuration.contentInsets = .zero
    let button = UIButton(configuration: configuration)
    button.showsMenuAsPrimaryAction = true
    button.menu = UIMenu(
      options: .singleSelection,
      children: options.map { option in
        UIAction(title: option.title, state: option.id == profileId ? .on : .off) { [weak self] _ in
          self?.profileId = option.id
          self?.tableView.reloadData()
        }
      })
    button.sizeToFit()
    return button
  }

  override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
    switch row(indexPath) {
    case .status, .profile: false
    case .sideChat(let chat, let bot): !Self.isBlocked(chat, bot)
    default: true
    }
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    let choice: Choice
    switch row(indexPath) {
    case .status, .profile: return
    case .agent(let id):
      choice = .agent(
        id, asChat: agents?.asChat(id, picked: Self.picked), chatOnly: agents?.chatOnly.contains(id) == true,
        terminalView: agents?.offersSurface == true && Self.picked == .terminal)
    case .terminal(let shell): choice = .terminal(shell)
    case .browser: choice = .browser(profileId: profileId)
    case .note: choice = .note
    case .homeChat(let bot): choice = .homeChat(bot)
    case .sideChat(let chat, let bot):
      guard !Self.isBlocked(chat, bot) else { return }
      choice = .sideChat(bot, agent: chat.agent == bot.agent ? nil : chat.agent)
    }
    let onChoose = onChoose
    dismiss(animated: true) { onChoose(choice) }
  }
}
