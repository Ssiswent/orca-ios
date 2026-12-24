import OrcaCore
import UIKit

/// One server: how it connects, where it's on, a switch per installed agent, and Remove
/// (mcp-servers/MobileMcpServerPage.tsx). A plugin's server is the plugin's to change or remove.
final class McpServerViewController: McpPageController {
  private let id: String
  /// Just added and waiting for its sign-in.
  var signsInFirst = false
  private var details: ToolDetails?
  /// What `details` was read for.
  private var detailsKey: String?
  private var detailsRead = 0
  private var removing = false

  init(model: McpServersModel, id: String) {
    self.id = id
    super.init(model: model)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if signsInFirst, let server = model.server(id) {
      signsInFirst = false
      signIn(server)
    }
  }

  override func build() -> [Section] {
    guard let server = model.server(id) else {
      // Removed elsewhere: its page goes with it.
      if model.list != nil, !removing {
        DispatchQueue.main.async { [weak self] in
          guard let self, let navigation = self.navigationController, let index = navigation.viewControllers.firstIndex(of: self), index > 0
          else { return }
          navigation.popToViewController(navigation.viewControllers[index - 1], animated: true)
        }
      }
      return []
    }
    title = server.title
    navigationItem.subtitle = server.fullAddress
    let unreadable = server.signIn?.unreadable == true
    readDetails(server, wanted: server.signIn == nil || server.keyMissing || unreadable)
    showMenu(server, unreadable: unreadable)
    let enabled = model.online
    var sections: [Section] = []
    let place = Row.value(
      title: String(localized: "mcpServers.workspaces", defaultValue: "Workspaces"),
      value: McpText.workspaces(server.workspaces, of: model.workspaces), navigates: true, enabled: enabled
    ) { [weak self] in self.map { $0.push(McpWorkspacesViewController(model: $0.model, id: $0.id)) } }
    if server.canSignIn {
      sections.append(Section(rows: [.button(title: McpText.signIn, enabled: enabled) { [weak self] in self?.signIn(server) }]))
    }
    if server.signIn != nil || server.keyMissing {
      let needs = server.needsSignIn || server.keyMissing
      let line: String? =
        server.keyMissing
        ? ToolText.keyMissing
        : unreadable
          ? server.isCommand
            ? String(
              localized: "mcpServers.unreadableCommand",
              defaultValue: "Saved environment values can’t be opened. Re-enter them below.")
            : String(
              localized: "mcpServers.unreadableHttp",
              defaultValue: "Saved sign-in or key can’t be opened. Sign in again, or re-enter its headers below.")
          : server.signIn?.state == .lost ? McpText.signInAgain : needs ? McpText.needsSignIn : nil
      decor[IndexPath(row: 0, section: firstSection + sections.count)] = Decor(lineColor: Palette.agentQuestion, lines: 3)
      sections.append(
        Section(
          rows: [
            .value(
              title: unreadable || server.keyMissing
                ? String(localized: "mcpServers.credentials", defaultValue: "Credentials")
                : String(localized: "mcpServers.account", defaultValue: "Account"),
              value: needs ? nil : String(localized: "mcpServers.signedIn", defaultValue: "Signed in"), subtitle: line)
          ] + (unreadable || server.keyMissing ? [] : [place])))
    }
    if let details { sections.append(Section(rows: rows(of: details, server, unreadable: unreadable, section: firstSection + sections.count))) }
    if server.signIn == nil || unreadable || server.keyMissing { sections.append(Section(rows: [place])) }
    sections += agentSections(server, after: firstSection + sections.count)
    if server.isCommand {
      sections.append(
        Section(
          header: String(localized: "mcpServers.advanced", defaultValue: "Advanced"),
          rows: [
            .toggle(
              title: String(localized: "mcpServers.sharedProcess", defaultValue: "Share one process across agents"),
              subtitle: String(
                localized: "mcpServers.sharedProcessNote", defaultValue: "Uses less memory. Runs outside the workspace folder."),
              isOn: server.sharedProcess, enabled: enabled && !model.sharedBusy
            ) { [weak self] in self?.model.setShared(server, $0) }
          ]))
    }
    if server.pluginName == nil {
      sections.append(
        Section(rows: [
          .button(
            title: String(localized: "mcpServers.removeServer", defaultValue: "Remove server"), destructive: true, enabled: enabled && !removing
          ) { [weak self] in self?.confirmRemove(server) }
        ]))
    }
    return sections
  }

  /// An entry that doesn't open has no sign-in to sign out of; Sign in goes over it.
  private func showMenu(_ server: McpServer, unreadable: Bool) {
    guard let signIn = server.signIn, !server.keyMissing, signIn.state != .signedOut, !unreadable else {
      return navigationItem.rightBarButtonItem = nil
    }
    let menu = UIMenu(children: [
      UIAction(title: McpText.signInAgain, image: Lucide.refreshCw.image(size: 18)) { [weak self] _ in self?.signIn(server) },
      UIAction(title: String(localized: "mcpServers.signOut", defaultValue: "Sign out"), image: Lucide.logOut.image(size: 18)) {
        [weak self] _ in self.map { page in Task { await page.model.change { try await $0.signOutMcpServer(id: server.id) } } }
      },
    ])
    let item = navigationItem.rightBarButtonItem ?? UIBarButtonItem(image: Lucide.moreHorizontal.image(size: 20), menu: nil)
    item.accessibilityLabel = String(localized: "mcpServers.moreFor", defaultValue: "More for \(server.title)")
    item.menu = menu
    item.isEnabled = model.online
    navigationItem.rightBarButtonItem = item
  }

  // MARK: How it runs

  private func readDetails(_ server: McpServer, wanted: Bool) {
    guard wanted else { return details = nil }
    let key = "\(server.detail)\0\(detailsRead)"
    guard model.online, key != detailsKey else { return }
    detailsKey = key
    Task {
      let read = try? await model.api.mcpServerDetails(id: id)
      guard key == detailsKey else { return }
      if let read { details = read } else { detailsKey = nil }
      if read != nil { refresh() }
    }
  }

  private func rows(of details: ToolDetails, _ server: McpServer, unreadable: Bool, section: Int) -> [Row] {
    var rows: [Row] = []
    func add(_ title: String, _ value: String) {
      decor[IndexPath(row: rows.count, section: section)] = Decor(lines: 0, code: true)
      rows.append(.value(title: title, subtitle: value))
    }
    let secret: String
    let secrets: [String]
    switch details.server {
    case .url(let url, let headers):
      add(String(localized: "mcpServers.url", defaultValue: "URL"), url)
      secrets = headers.map(\.key)
      secret = String(localized: "mcpServers.reenterHeader", defaultValue: "Re-enter headers")
    case .command(let command, let args, let env):
      add(String(localized: "mcpServers.command", defaultValue: "Command"), command)
      if !args.isEmpty { add(String(localized: "mcpServers.arguments", defaultValue: "Arguments"), args.joined(separator: " ")) }
      secrets = env.map(\.key)
      secret = String(localized: "mcpServers.reenterEnv", defaultValue: "Re-enter environment value")
    }
    for name in secrets { add(name, "••••••••••••") }
    if (unreadable || server.keyMissing) && server.pluginName == nil {
      rows.append(
        .value(icon: .keyRound, title: secret, navigates: true, enabled: model.online) { [weak self] in self?.reenter(server, details) })
    }
    return rows
  }

  private func reenter(_ server: McpServer, _ details: ToolDetails) {
    let page = McpSecretsViewController.sheet(server: server, details: details) { [weak self] config in
      guard let self, await self.model.change({ try await $0.updateMcpServer(id: server.id, version: details.version, config: config) })
      else { return false }
      self.detailsRead += 1
      self.refresh()
      return true
    }
    present(page, animated: true)
  }

  // MARK: Agents

  private func agentSections(_ server: McpServer, after section: Int) -> [Section] {
    let header = String(localized: "mcpServers.agents", defaultValue: "Agents")
    if model.agentsFailed {
      return [
        Section(
          header: header,
          rows: [
            .status(
              icon: .triangleAlert, color: Palette.statusRed,
              title: String(localized: "mcpServers.agentsUnread", defaultValue: "Couldn’t read the agents on this computer."), detail: nil)
          ])
      ]
    }
    guard let agents = model.agents, !agents.isEmpty else { return [] }
    let enabled = model.online && !model.agentsBusy
    var rows: [Row] = agents.enumerated().map { index, agent in
      let problem = model.list?.agentProblems[agent]
      let line =
        problem?.kind == "blocked" && agent == "claude"
        ? String(localized: "mcpServers.agentBlocked", defaultValue: "Blocked by your organization’s Claude settings") : problem?.detail
      decor[IndexPath(row: index, section: section)] = Decor(
        image: AgentMark.menuImage(for: agent, size: 18),
        lineColor: problem.map { $0.kind == "terminal-off" } == false ? Palette.agentQuestion : nil, lines: 2)
      return .toggle(
        title: McpText.agent(agent), subtitle: line.flatMap { $0.isEmpty ? nil : $0 }, isOn: !server.agentsOff.contains(agent),
        enabled: enabled
      ) { [weak self] in self?.setAgents(server, [agent], on: $0) }
    }
    if agents.count > 1 {
      let off = agents.filter(server.agentsOff.contains)
      rows.append(
        .button(
          title: off.isEmpty
            ? String(localized: "mcpServers.turnAllOff", defaultValue: "Turn all off")
            : String(localized: "mcpServers.turnAllOn", defaultValue: "Turn all on"), enabled: enabled
        ) { [weak self] in self?.setAgents(server, off.isEmpty ? agents : off, on: off.isEmpty ? false : true) })
    }
    return [Section(header: header, rows: rows)]
  }

  /// A file-based agent Orca hasn't been let into asks first.
  private func setAgents(_ server: McpServer, _ agents: [String], on: Bool) {
    let asking = on ? agents.filter { McpServerList.agentFiles[$0] != nil && model.list?.allowedFiles.contains($0) != true } : []
    guard let first = asking.first else { return model.setAgents(server, agents, on: on) }
    let names = asking.map(McpText.agent).formatted(.list(type: .and))
    let alert = UIAlertController(
      title: String(localized: "mcpServers.agentFileTitle", defaultValue: "Turn on \(server.title) for \(names)?"),
      message: asking.count == 1
        ? String(
          localized: "mcpServers.agentFileMessage",
          defaultValue:
            "Orca will keep your MCP servers in \(names)’s settings file (\(McpServerList.agentFiles[first] ?? "")). Your own entries stay as they are."
        )
        : String(
          localized: "mcpServers.agentFilesMessage",
          defaultValue: "Orca will keep your MCP servers in their settings files. Your own entries stay as they are."),
      preferredStyle: .alert)
    alert.addAction(
      UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel) { [weak self] _ in self?.refresh() })
    let allow = UIAlertAction(title: String(localized: "mcpServers.allow", defaultValue: "Allow"), style: .default) { [weak self] _ in
      self?.model.setAgents(server, agents, on: on, allowing: asking)
    }
    alert.addAction(allow)
    alert.preferredAction = allow
    present(alert, animated: true)
  }

  private func confirmRemove(_ server: McpServer) {
    confirm(
      title: String(localized: "mcpServers.removeTitle", defaultValue: "Remove \(server.title)?"),
      message: String(
        localized: "mcpServers.removeMessageSavedData",
        defaultValue:
          "Sessions using it may lose access now. This can delete any saved headers, environment variables or sign-in for it. If so, you may need to re-enter them or sign in again to get that access back."
      ), action: String(localized: "mcpServers.remove", defaultValue: "Remove"), at: tapped
    ) { [weak self] in
      guard let self else { return }
      self.removing = true
      Task {
        if await self.model.remove(server) {
          self.navigationController?.popViewController(animated: true)
        } else {
          self.removing = false
          self.refresh()
        }
      }
    }
  }
}

/// Where a server is on: every workspace, or only the ones ticked (mcp-servers/MobileMcpWorkspacesPage.tsx).
final class McpWorkspacesViewController: McpPageController {
  private let id: String
  /// Taps build on the last one, not on the host's answer still on its way.
  private var draft: McpServer.Workspaces?
  private var writes = 0

  init(model: McpServersModel, id: String) {
    self.id = id
    super.init(model: model)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "mcpServers.workspaces", defaultValue: "Workspaces")
  }

  override func build() -> [Section] {
    guard let server = model.server(id) else { return [] }
    navigationItem.subtitle = server.title
    let chosen = draft ?? server.workspaces
    let keys = model.workspaceKeys
    let all = chosen.isAll(known: keys)
    let enabled = model.online
    var sections = [
      Section(rows: [
        .check(
          title: String(localized: "mcpServers.allWorkspaces", defaultValue: "All workspaces"),
          subtitle: String(localized: "mcpServers.includingLater", defaultValue: "Including ones added later"), checked: all, enabled: enabled
        ) { [weak self] in self?.choose(.all, base: nil) }
      ])
    ]
    if let workspaces = model.workspaces, !workspaces.isEmpty {
      sections.append(
        Section(
          rows: workspaces.enumerated().map { index, workspace in
            decor[IndexPath(row: index, section: firstSection + 1)] = Decor(
              image: Lucide.folder.image(size: 18, strokeWidth: 2).withRenderingMode(.alwaysTemplate))
            return .check(title: workspace.name, checked: !all && chosen.isOn(workspace.key), enabled: enabled) { [weak self] in
              // From All a tick sets the whole choice; any other edits the one shown.
              self?.choose(chosen.toggling(workspace.key, known: keys), base: all ? nil : chosen)
            }
          }))
    }
    var footer = String(localized: "mcpServers.appliesToNewNote", defaultValue: "Changes apply to new sessions.")
    if session.bots.enabled {
      let setting = String(localized: "bots.tools.hostMcpServers", defaultValue: "Your MCP servers")
      footer +=
        "\n"
        + String(
          localized: "mcpServers.workspacesBotsHint", defaultValue: "Bots also need “\(setting)” on in each bot’s Tools settings.")
    }
    sections.append(
      Section(
        footer: footer,
        rows: [
          .toggle(
            title: String(localized: "mcpServers.workspacesAddedLater", defaultValue: "Workspaces added later"), isOn: chosen.later,
            enabled: enabled && model.workspaces != nil
          ) { [weak self] in
            guard let self, let known = self.model.workspaces else { return }
            self.choose(chosen.settingLater($0, known: known.map(\.key)), base: chosen)
          }
        ]))
    return sections
  }

  private func choose(_ next: McpServer.Workspaces, base: McpServer.Workspaces?) {
    draft = next
    writes += 1
    let mine = writes
    refresh()
    Task {
      await model.setWorkspaces(id, next, base: base)
      guard mine == writes else { return }
      draft = nil
      refresh()
    }
  }
}
