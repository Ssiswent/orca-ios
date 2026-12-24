import OrcaCore
import UIKit

/// The bot's own tools, the ones it gets from its owner's agent, and Add a tool (tools/MobileBotToolsPage.tsx).
final class BotToolsViewController: BotSettingsPageController {
  private var hostNames: [String]?
  private var pendingHost: Bool?

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.tools.title", defaultValue: "Tools")
    route.tools.open(self, scope: .all)
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if navigationController == nil { route.tools.close(self) }
  }

  isolated deinit { route.tools.close(self) }

  override func build(_ bot: Bot) -> [Section] {
    let model = route.tools
    let agent = BotRowText.agentName(bot.agent)
    var sections: [Section] = []
    if let on = model.tools?.hostServers, session.status?.supports(HostCapability.mcpServers) == true {
      readHostNames(bot)
      sections.append(
        Section(rows: [
          .toggle(
            title: String(localized: "bots.tools.hostMcpServers", defaultValue: "Your MCP servers"),
            subtitle: hostNames.map {
              $0.isEmpty ? String(localized: "bots.tools.none", defaultValue: "None") : ConnectorText.names($0)
            }, isOn: pendingHost ?? on, enabled: route.online && pendingHost == nil
          ) { [weak self] in self?.setHost($0) }
        ]))
    }
    guard let tools = model.tools else {
      return sections + [
        model.failed
          ? failedSection(
            String(localized: "bots.settings.readFailed", defaultValue: "Couldn’t load"), detail: model.error
          ) { [weak self] in self?.route.tools.runAgain() }
          : Section(rows: [.spinner(String(localized: "common.loading", defaultValue: "Loading…"))])
      ]
    }
    // Composio's own server is drawn as its apps, under Connectors.
    var rows: [Row] = []
    for tool in tools.own where !tool.isComposio {
      let row = BotToolRow(tool, problem: model.problems[tool.name], host: session.name)
      decor[IndexPath(row: rows.count, section: firstSection + sections.count)] = Decor(lineColor: row.color, lines: row.lines)
      rows.append(
        .value(icon: .wrench, title: tool.title, subtitle: row.line, navigates: true) { [weak self] in
          guard let self else { return }
          self.push(BotToolViewController(route: self.route, name: tool.name, signInFirst: row.signsIn && self.route.online))
        })
    }
    if route.online {
      rows.append(
        .value(icon: .plus, title: String(localized: "bots.tools.add", defaultValue: "Add a tool")) { [weak self] in self?.add() })
    }
    if !rows.isEmpty { sections.append(Section(footer: route.online ? model.error : nil, rows: rows)) }
    if !tools.inherited.isEmpty {
      decor[IndexPath(row: 0, section: firstSection + sections.count)] = Decor(lines: 3)
      sections.append(
        Section(
          footer: String(localized: "bots.tools.readOnly", defaultValue: "Read-only here. Change them in \(agent)."),
          rows: [
            .value(
              icon: .wrench,
              title: String(localized: "bots.tools.fromYours", defaultValue: "\(tools.inherited.count) from your \(agent)"),
              subtitle: ConnectorText.names(tools.inherited.map { ToolNaming.title($0.name) }))
          ]))
    }
    return sections
  }

  private func add() {
    present(
      BotAddToolViewController.sheet(route: route) { [weak self] tool in
        guard let self else { return }
        self.push(BotToolViewController(route: self.route, name: tool.name, signInFirst: false))
      }, animated: true)
  }

  // MARK: Your MCP servers

  /// The host's servers on for this bot's agent in its workspace; unread when the host doesn't name that workspace.
  private func readHostNames(_ bot: Bot) {
    guard hostNames == nil, let key = route.tools.tools?.hostWorkspaceKey else { return }
    hostNames = []
    let agent = McpServerList.normalized(bot.agent)
    Task {
      do {
        hostNames = try await session.api.mcpServers().servers.filter { !$0.agentsOff.contains(agent) && $0.workspaces.isOn(key) }
          .map(\.title)
      } catch { hostNames = nil }
      refresh()
    }
  }

  private func setHost(_ on: Bool) {
    pendingHost = on
    refresh()
    Task {
      do { try await session.api.setBotHostServers(botId: route.botId, enabled: on) } catch {
        Toast.shared.show(ToolText.error(error, session: session), kind: .error)
      }
      await route.tools.reread()
      pendingHost = nil
      refresh()
    }
  }
}

/// What a tool's row says under its name.
@MainActor
struct BotToolRow {
  let line: String
  let color: UIColor?
  let lines: Int
  /// It opens on its sign-in.
  let signsIn: Bool

  init(_ tool: BotTool, problem: ToolProblem?, host: String, usual: String? = nil) {
    let face = tool.face(problem)
    signsIn = ToolText.action(face) != nil
    let failed = problem?.kind == .failed
    if tool.keyMissing {
      (line, color, lines) = (ToolText.keyMissing, Palette.agentQuestion, 1)
    } else if face != .signedIn, let words = ToolText.line(face, host: host) {
      (line, color, lines) = (words, Palette.agentQuestion, 1)
    } else if let problem, problem.kind != .signIn {
      let own = failed && problem.lostLogin ? ToolText.detail(problem) : nil
      (line, color, lines) = (own ?? ToolText.trouble(problem), failed ? Palette.statusRed : nil, own == nil ? 1 : 2)
    } else {
      (line, color, lines) = (usual ?? tool.subtitle, nil, 1)
    }
  }
}

/// One tool: what its check found, its details, its sign-in, Edit and Remove (tools/MobileBotToolPage.tsx).
final class BotToolViewController: BotSettingsPageController {
  private var name: String
  private var signInFirst: Bool
  private var flow: ToolSignInFlow?
  private var busy = false
  private var error: String?

  init(route: BotRoute, name: String, signInFirst: Bool) {
    self.name = name
    self.signInFirst = signInFirst
    super.init(route: route)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    route.tools.open(self, scope: .apps)
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if signInFirst {
      signInFirst = false
      signIn()
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if navigationController == nil { route.tools.close(self) }
  }

  isolated deinit { route.tools.close(self) }

  private var tool: BotTool? { route.tools.tool(name) }
  private var problem: ToolProblem? { route.tools.problems[name] }

  override func build(_ bot: Bot) -> [Section] {
    guard let tool else {
      // Removed on the desktop meanwhile.
      if route.tools.tools != nil, !busy {
        DispatchQueue.main.async { [weak self] in
          guard let self, self.navigationController?.topViewController === self else { return }
          self.navigationController?.popViewController(animated: true)
        }
      }
      return []
    }
    title = tool.title
    let attempt: ToolSignInFace.Attempt? = flow?.attempt.map { $0.finishing ? .finishing : .waiting }
    let face = tool.face(problem, attempt: attempt, failure: flow?.failure, needsUpdate: flow?.needsUpdate == true)
    navigationItem.subtitle = tool.keyMissing ? ToolText.keyMissing : face == .updateNeeded ? nil : ToolText.line(face, host: session.name)
    let agent = BotRowText.agentName(bot.agent)
    let locked = busy || !route.online
    var sections: [Section] = []
    if face == .updateNeeded { sections.append(Section(rows: [ToolSignInViewController.updateRow(host: session.name)])) }

    if let trouble = problem, trouble.kind != .signIn, !tool.keyMissing {
      let detail = ToolText.detail(trouble)
      let label = ToolText.trouble(trouble)
      let whole = trouble.lostLogin
      decor[IndexPath(row: 0, section: firstSection + sections.count)] = Decor(lines: whole ? 0 : 1)
      sections.append(
        Section(
          header: String(localized: "bots.tools.problem", defaultValue: "Problem"),
          rows: [
            .value(
              title: label,
              subtitle: whole ? detail : detail?.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").first,
              navigates: !whole && detail != nil,
              action: whole || detail == nil
                ? nil : { [weak self] in self?.push(ToolProblemViewController(title: label, app: tool.title, text: detail ?? "")) }),
            .button(
              title: String(localized: "bots.tools.checkAgain", defaultValue: "Check again"), enabled: !locked && !route.tools.checking
            ) { [weak self] in self?.route.tools.runCheck() },
          ]))
    }

    var details: [Row] = []
    func add(_ title: String, _ line: String, code: Bool = false) {
      decor[IndexPath(row: details.count, section: firstSection + sections.count)] = Decor(lines: code ? 4 : 0, code: code)
      details.append(.value(title: title, subtitle: line))
    }
    if BotMCPApp.all.contains(where: { $0.id == tool.name }), let line = ToolText.line(ofApp: tool.name) {
      add(String(localized: "bots.tools.uses", defaultValue: "Uses"), line)
    }
    add(
      ToolNaming.isURL(tool.detail)
        ? String(localized: "bots.tools.address", defaultValue: "Address") : String(localized: "bots.tools.runs", defaultValue: "Runs"),
      tool.detail, code: true)
    add(
      String(localized: "bots.tools.people", defaultValue: "People"),
      String(localized: "bots.tools.peopleNote", defaultValue: "Anyone who can ask \(bot.name) can use it"))
    if tool.signIn == nil, tool.remote {
      add(
        String(localized: "bots.tools.signInLabel", defaultValue: "Sign-in"),
        problem?.kind == .signIn
          ? String(localized: "bots.tools.signInMissing", defaultValue: "\(agent) isn’t signed in")
          : String(localized: "bots.tools.signInHeld", defaultValue: "Held by \(agent)"))
    }
    sections.append(Section(header: String(localized: "bots.tools.details", defaultValue: "Details"), rows: details))

    var actions: [Row] = []
    let again = face == .signedIn ? String(localized: "bots.tools.face.signInAgain", defaultValue: "Sign in again") : nil
    if let action = ToolText.action(face) ?? again {
      actions.append(.button(title: action, enabled: !locked) { [weak self] in self?.signIn() })
    }
    actions.append(
      .value(title: String(localized: "bots.tools.edit", defaultValue: "Edit"), navigates: true, enabled: !locked) { [weak self] in
        self?.edit()
      })
    actions.append(
      .button(
        title: String(localized: "bots.tools.removeNamed", defaultValue: "Remove \(tool.title)"), destructive: true, enabled: !locked
      ) { [weak self] in self?.confirmRemove(tool, bot) })
    sections.append(Section(footer: error, rows: actions))
    return sections
  }

  private func signIn() {
    guard let tool, presentedViewController == nil else { return }
    let flow = ToolSignInFlow(session: session, botId: route.botId, tool: tool)
    self.flow = flow
    refresh()
    present(
      ToolSignInViewController.sheet(app: tool.title, session: session, flow: flow) { [weak self] in
        guard let self else { return }
        Toast.shared.show(ToolText.signedIn(tool.title))
        // Only the check knows a tool its agent's CLI signs in to is signed in now.
        Task { await self.route.tools.reread(recheck: tool.signIn == nil) }
      }, animated: true)
  }

  private func edit() {
    guard let tool else { return }
    present(
      BotEditToolViewController.sheet(route: route, name: tool.name) { [weak self] saved in
        self?.name = saved.name
        self?.refresh()
      }, animated: true)
  }

  private func confirmRemove(_ tool: BotTool, _ bot: Bot) {
    confirm(
      title: String(localized: "bots.tools.removeTitle", defaultValue: "Remove \(tool.title)?"),
      message: String(
        localized: "bots.tools.removeNote",
        defaultValue: "\(bot.name) can no longer use \(tool.title). You can add it again any time."),
      action: String(localized: "bots.tools.remove", defaultValue: "Remove"), at: tapped
    ) { [weak self] in self?.remove(tool) }
  }

  private func remove(_ tool: BotTool) {
    busy = true
    error = nil
    refresh()
    Task {
      do {
        try await session.api.removeBotTool(botId: route.botId, name: tool.name)
        await route.tools.reread()
        navigationController?.popViewController(animated: true)
      } catch {
        busy = false
        self.error = ToolText.error(error, session: session)
        refresh()
      }
    }
  }
}

/// What a server or its CLI printed, whole and selectable.
final class ToolProblemViewController: UIViewController {
  private let text: String

  init(title: String, app: String, text: String) {
    self.text = text
    super.init(nibName: nil, bundle: nil)
    self.title = title
    navigationItem.subtitle = app
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func loadView() {
    let view = UITextView()
    view.backgroundColor = Palette.bgBase
    view.textColor = Palette.textSecondary
    view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
    view.isEditable = false
    view.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 24, right: 12)
    view.text = text
    self.view = view
  }
}
