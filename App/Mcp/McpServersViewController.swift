import OrcaCore
import UIKit

/// A page over one host's MCP servers: it follows the list and says when the host is away.
class McpPageController: SettingsActionPageController {
  let model: McpServersModel

  init(model: McpServersModel) {
    self.model = model
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  var session: HostSession { model.session }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.backButtonDisplayMode = .minimal
  }

  override func updateProperties() {
    super.updateProperties()
    refresh()
  }

  func refresh() {
    guard isViewLoaded else { return }
    decor = [:]
    let rows = build()
    // A page with nothing read says it is offline in full.
    sections = (model.online || model.list == nil ? [] : [offlineSection]) + rows
  }

  func build() -> [Section] { [] }

  override var firstSection: Int { model.online || model.list == nil ? 0 : 1 }

  private var offlineSection: Section {
    Section(rows: [
      .value(
        icon: .wifiOff, title: String(localized: "bots.items.write.offline", defaultValue: "\(session.name) is offline."),
        value: String(localized: "common.retry", defaultValue: "Retry"),
        action: { [weak self] in self?.session.nudge(retryRelay: true) })
    ])
  }

  func signIn(_ server: McpServer) {
    guard presentedViewController == nil else { return }
    let flow = ToolSignInFlow(session: session, way: .owned(.server(id: server.id), capability: nil))
    present(
      ToolSignInViewController.sheet(app: server.title, session: session, flow: flow) { [weak self] in
        self?.model.read()
        Toast.shared.show(McpText.signedIn(server.title))
      }, animated: true)
  }
}

/// A host's own MCP servers: yours, a plugin's, and the ones set up inside its agents
/// (mcp-servers/MobileMcpServersScreen.tsx, MobileMcpServerList.tsx).
final class McpServersViewController: McpPageController {
  init(session: HostSession) { super.init(model: McpServersModel(session: session)) }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "mcpServers.title", defaultValue: "MCP servers")
    navigationItem.subtitle = session.name
    refreshControl = UIRefreshControl(
      frame: .zero,
      primaryAction: UIAction { [weak self] _ in
        guard let self else { return }
        Task {
          await self.model.reread()
          self.refreshControl?.endRefreshing()
        }
      })
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    model.open()
    model.read()
  }

  isolated deinit { model.close() }

  override func build() -> [Section] {
    guard let list = model.list else {
      showState()
      return []
    }
    contentUnavailableConfiguration = nil
    var sections: [Section] = []
    func add(_ header: String, _ servers: [McpServer], adds: Bool) {
      var rows = servers.enumerated().map { index, server in
        row(server, at: IndexPath(row: index, section: firstSection + sections.count))
      }
      if adds {
        rows.append(
          .value(icon: .plus, title: String(localized: "mcpServers.addServer", defaultValue: "Add a server"), enabled: model.online) {
            [weak self] in self?.add()
          })
      }
      if !rows.isEmpty { sections.append(Section(header: header, rows: rows)) }
    }
    add(String(localized: "mcpServers.yours", defaultValue: "Yours"), list.servers.filter { $0.pluginName == nil }, adds: true)
    add(
      String(localized: "mcpServers.fromPlugins", defaultValue: "From plugins"), list.servers.filter { $0.pluginName != nil }, adds: false)
    if let discovered = model.discovered, !discovered.isEmpty {
      let section = firstSection + sections.count
      sections.append(
        Section(
          header: String(localized: "mcpServers.inYourAgents", defaultValue: "In your agents"),
          rows: discovered.enumerated().map { found($1, at: IndexPath(row: $0, section: section)) }))
    }
    return sections
  }

  private func showState() {
    var state: UIContentUnavailableConfiguration
    if model.online, session.status != nil, !model.capable {
      state = .empty()
      state.image = Lucide.server.image(size: 28)
      state.text = String(localized: "mcpServers.unavailable", defaultValue: "MCP servers aren’t on \(session.name)")
    } else if !model.online {
      if session.connectionState == .disconnected || session.connectionState == .authFailed {
        state = .empty()
        state.image = Lucide.wifiOff.image(size: 28)
        state.text = String(localized: "bots.items.write.offline", defaultValue: "\(session.name) is offline.")
        state.button = .plain()
        state.button.title = String(localized: "common.retry", defaultValue: "Retry")
        state.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.session.nudge(retryRelay: true) }
      } else {
        state = .loading()
        state.text = String(localized: "mcpServers.connecting", defaultValue: "Connecting to \(session.name)…")
      }
    } else if let error = model.error {
      state = .empty()
      state.image = Lucide.triangleAlert.image(size: 28)
      state.text = error
      state.button = .plain()
      state.button.title = String(localized: "common.retry", defaultValue: "Retry")
      state.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.model.read() }
    } else {
      state = .loading()
      state.text = String(localized: "mcpServers.reading", defaultValue: "Reading MCP servers…")
    }
    contentUnavailableConfiguration = state
  }

  private func row(_ server: McpServer, at path: IndexPath) -> Row {
    let problem = model.problems[server.id]
    // Only the host says a key is missing: an older host's unreadable entry may still be a sign-in.
    let needsSignIn = server.needsSignIn || (!server.keyMissing && server.signIn == nil && problem?.kind == .signIn)
    let failed = !server.keyMissing && !needsSignIn && problem?.kind == .failed
    let detail = ToolText.detail(problem)?.trimmingCharacters(in: .whitespacesAndNewlines)
    let ownWords = failed && problem?.lostLogin == true && detail != nil
    let line: String
    if server.keyMissing {
      line = ToolText.keyMissing
    } else if needsSignIn {
      line = server.signIn?.state == .lost ? McpText.signInAgain : McpText.needsSignIn
    } else if failed {
      line =
        detail.flatMap { $0.isEmpty ? nil : $0 }
        ?? (server.isCommand
          ? String(localized: "mcpServers.commandFailed", defaultValue: "Command not found")
          : String(localized: "mcpServers.cantReach", defaultValue: "Can’t reach \(server.address)"))
    } else {
      let everywhere = server.workspaces.isAll(known: model.workspaceKeys)
      line =
        server.pluginName
        ?? [server.address, everywhere ? nil : McpText.workspaces(server.workspaces, of: model.workspaces)].compactMap { $0 }
        .joined(separator: " · ")
    }
    decor[path] = Decor(
      image: McpText.mark(server.catalogEntry, isCommand: server.isCommand),
      lineColor: failed ? Palette.statusRed : server.keyMissing || needsSignIn ? Palette.agentQuestion : nil, lines: ownWords ? 0 : 1)
    return .value(
      title: server.title, value: ownWords ? nil : server.canSignIn ? McpText.signIn : McpText.agents(off: server.agentsOff, of: model.agents),
      subtitle: line, navigates: true
    ) { [weak self] in self.map { $0.push(McpServerViewController(model: $0.model, id: server.id)) } }
  }

  private func found(_ entry: DiscoveredMcpServer, at path: IndexPath) -> Row {
    var decor = Decor(image: McpText.mark(entry.catalogEntry, isCommand: entry.isCommand))
    if entry.movable {
      var actions: [UIAction] = []
      if !entry.movesFrom.isEmpty {
        actions.append(
          UIAction(
            title: String(localized: "mcpServers.moveToOrca", defaultValue: "Move to Orca"), image: Lucide.arrowDownToLine.image(size: 18)
          ) { [weak self] _ in self?.move(entry, from: path) })
      }
      actions.append(
        UIAction(title: String(localized: "mcpServers.copyToOrca", defaultValue: "Copy to Orca"), image: Lucide.copy.image(size: 18)) {
          [weak self] _ in self.map { page in Task { await page.model.change { try await $0.copyMcpServer(key: entry.key) } } }
        })
      decor.accessory = Self.rowMenu(
        String(localized: "mcpServers.moreFor", defaultValue: "More for \(entry.name)"), enabled: model.online, UIMenu(children: actions))
    }
    self.decor[path] = decor
    let only =
      entry.projectNames.isEmpty
      ? nil : String(localized: "mcpServers.projectsOnly", defaultValue: "\(ConnectorText.names(entry.projectNames)) only")
    return .value(
      title: entry.name, subtitle: [entry.agents.map(McpText.agent).joined(separator: ", "), only].compactMap { $0 }.joined(separator: " · "))
  }

  private func move(_ entry: DiscoveredMcpServer, from path: IndexPath) {
    let agents = entry.movesFrom.map(McpText.agent).formatted(.list(type: .and))
    confirm(
      title: String(localized: "mcpServers.moveTitle", defaultValue: "Move \(entry.name) to Orca?"),
      message: String(
        localized: "mcpServers.moveMessage",
        defaultValue:
          "Orca uses a new or existing entry on this host’s MCP server list. It tries to remove eligible copies from the settings for \(agents). Before removing entries from a settings file, Orca backs up that file."
      ), action: String(localized: "mcpServers.move", defaultValue: "Move"), destructive: false,
      at: tableView.cellForRow(at: path)?.accessoryView
    ) { [weak self] in self.map { page in Task { await page.model.change { try await $0.moveMcpServer(entry) } } } }
  }

  private func add() {
    present(
      McpAddViewController.sheet(model: model) { [weak self] server in
        guard let self else { return }
        let page = McpServerViewController(model: self.model, id: server.id)
        page.signsInFirst = server.canSignIn
        self.push(page)
      }, animated: true)
  }
}
