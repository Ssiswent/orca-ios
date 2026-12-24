import Foundation

/// One app sign-in a bot holds at Composio.
public struct ComposioConnection: Sendable, Equatable {
  /// The sign-in's account, which Disconnect names; nil from an older host.
  public var id: String?
  /// Composio's slug for the app.
  public var app: String
  public var name: String
  /// `active`, `pending`, `expired` or `failed`.
  public var status: String
  /// Who it signed in as, when Composio says.
  public var label: String?

  public init(id: String? = nil, app: String, name: String? = nil, status: String, label: String? = nil) {
    self.id = id
    self.app = app
    self.name = ComposioApp.name(app, name)
    self.status = status
    self.label = label
  }

  init?(_ json: JSONValue) {
    guard let app = json["app"]?.stringValue, let status = json["status"]?.stringValue else { return nil }
    self.init(id: json["id"]?.stringValue, app: app, name: json["name"]?.stringValue, status: status, label: json["label"]?.stringValue)
  }

  public var active: Bool { status == "active" }
}

/// `key`: the owner's Composio key is refused or unreadable; `unread`: the sign-ins couldn't be read.
public enum ComposioProblem: Sendable, Equatable { case key, unread }

/// What a host's reads say of Composio for one bot.
public struct ComposioFacts: Sendable, Equatable {
  /// `ok`, `none`, `rejected` or `unreadable`; nil until read.
  public var key: String?
  /// The bot has its Composio tool.
  public var added = false
  public var unread = false
  /// The last known ones when a read fails.
  public var connections: [ComposioConnection] = []
  /// Sign-ins the host still waits on, by app.
  public var pending: [String: String] = [:]

  public init() {}

  public var problem: ComposioProblem? { key == "rejected" || key == "unreadable" ? .key : unread ? .unread : nil }
  /// A sign-in still under way finishes in the browser; Add a connector shows it waiting.
  public var signIns: [ComposioConnection] { connections.filter { $0.status != "pending" } }
}

/// One Slack workspace of a bot as its row and page show it.
public enum BotSlackFace: Sendable, Equatable {
  case checking
  case signedOut
  case failed(ConnectorFailure)
  case installed(workspace: String, installer: String?, updateNeeded: Bool)
  /// Made, and waiting for the install in Slack.
  case waiting
  case notCreated
  /// Its setup stopped half way.
  case unfinished

  public enum Next: Sendable, Equatable { case retry, add, finish, update }

  /// The one thing to do next.
  public var next: Next? {
    switch self {
    case .checking, .signedOut: nil
    case .failed: .retry
    case .installed(_, _, let updateNeeded): updateNeeded ? .update : nil
    case .waiting, .unfinished: .finish
    case .notCreated: .add
    }
  }

  public var workspace: String? {
    if case .installed(let workspace, _, _) = self { workspace } else { nil }
  }

  public init(_ states: BotSlackStates?, failure: ConnectorFailure?, teamId: String?) {
    guard let states else {
      self = failure.map { $0.code == "signed_out" ? .signedOut : .failed($0) } ?? .checking
      return
    }
    if let teamId, states.orcaWorkspace(teamId) != nil {
      self = .waiting
      return
    }
    let team = states.team(teamId)
    self =
      switch team.state {
      case "installed":
        .installed(
          workspace: team.teamName ?? team.teamId ?? teamId ?? "Slack", installer: team.installerName ?? team.installerUserId,
          updateNeeded: team.updateNeeded)
      case "created": .waiting
      case "uncertain", "grant_expired": .unfinished
      default: .notCreated
      }
  }
}

/// One row of a bot's Connectors (shared/bots/bot-connector-entries.ts).
public struct BotConnectorEntry: Sendable, Equatable, Identifiable {
  public enum Kind: Sendable, Equatable {
    /// No team: its app was removed, but its Slack people remain.
    case slack(teamId: String?)
    case linear(Bot.LinearWorkspace)
    case chatApp(Bot.ChatApp)
    /// No installation: GitHub as a whole, until it is linked and installed.
    case github(BotGitHubState.Installation?)
    case google
    case webhooks
    case composio(ComposioConnection, ComposioProblem?)
    /// Composio is in trouble and no sign-ins are known yet: one row to fix it.
    case composioProblem(ComposioProblem)
    /// An app the bot has as a tool; `app` when it is one Add a connector lists.
    case app(BotTool, BotMCPApp?, ToolProblem?)
    case iMessage
  }

  public var id: String
  public var kind: Kind
  public var needsOwner: Bool
  /// Its app is installed but needs Slack's update, not a sign-in.
  public var updateNeeded = false
  public var service: String
  /// What tells it from the bot's other rows: a workspace, an org, "via Composio".
  public var place: String?

  /// What the reads say of the bot's services, as the list needs it.
  public struct Facts: Sendable {
    public var slack: BotSlackStates?
    public var slackFailure: ConnectorFailure?
    public var linear: BotLinearState?
    public var github: BotGitHubState?
    public var googleEmails: [String] = []
    /// The bot has a webhook.
    public var webhooks = false
    /// iMessage answers for this bot, with its status.
    public var iMessage: String?
    public var composio = ComposioFacts()
    public var tools: [BotTool] = []
    public var problems: [String: ToolProblem] = [:]
    public var words: Words

    public init(words: Words) { self.words = words }
  }

  public struct Words: Sendable {
    public var webhooks: String
    public var viaComposio: String
    public var composioApps: String
    public var separator: String

    public init(webhooks: String, viaComposio: String, composioApps: String, separator: String) {
      self.webhooks = webhooks
      self.viaComposio = viaComposio
      self.composioApps = composioApps
      self.separator = separator
    }
  }

  /// The list itself, in its drawn order.
  public static func all(of bot: Bot, _ facts: Facts) -> [BotConnectorEntry] {
    var entries: [BotConnectorEntry] = []
    var hints: [[String]] = []
    func add(_ id: String, _ kind: Kind, needsOwner: Bool = false, updateNeeded: Bool = false, _ service: String, place: String? = nil, hints more: [String?] = []) {
      entries.append(
        BotConnectorEntry(
          id: id, kind: kind, needsOwner: needsOwner, updateNeeded: updateNeeded, service: service,
          place: place.flatMap { $0.isEmpty ? nil : $0 }))
      hints.append(more.compactMap { $0.flatMap { $0.isEmpty ? nil : $0 } })
    }

    for teamId in bot.slackTeamIds {
      let face = BotSlackFace(facts.slack, failure: facts.slackFailure, teamId: teamId)
      add(
        "slack:\(teamId)", .slack(teamId: teamId), needsOwner: face.next != nil && face.next != .retry, updateNeeded: face.next == .update,
        "Slack", place: face.workspace)
    }
    // People added in Slack stay listed after the app is removed, so they can be removed too.
    if bot.slackPeopleOnly { add("slack", .slack(teamId: nil), "Slack") }
    for link in bot.linearWorkspaces {
      let linked = facts.linear?.workspace(link.workspaceId)
      add(
        "linear:\(link.workspaceId)", .linear(link), needsOwner: facts.linear != nil && linked?.installed != true, "Linear",
        place: link.name)
    }
    for app in bot.chatApps {
      add("\(app.source):\(app.workspaceId)", .chatApp(app), app.service, place: app.place, hints: app.source == "lark" ? [app.botName, app.workspaceId] : [])
    }
    if bot.onGitHub {
      let orgs = facts.github?.installations(of: bot) ?? []
      for org in orgs { add("github:\(org.installationId)", .github(org), "GitHub", place: org.login) }
      if orgs.isEmpty { add("github", .github(nil), needsOwner: facts.github != nil, "GitHub") }
    }
    if bot.google {
      add("google", .google, needsOwner: facts.googleEmails.isEmpty, "Google", hints: [facts.googleEmails.joined(separator: ", ")])
    }
    if facts.webhooks { add("webhooks", .webhooks, facts.words.webhooks) }
    let problem = facts.composio.problem
    for connection in facts.composio.signIns {
      add(
        "composio:\(connection.id ?? "\(connection.app):\(connection.label ?? "")")", .composio(connection, problem),
        needsOwner: problem != nil || !connection.active, connection.name, hints: [facts.words.viaComposio, connection.label])
    }
    if facts.composio.signIns.isEmpty, let problem, facts.composio.added {
      add("composio", .composioProblem(problem), needsOwner: true, facts.words.composioApps)
    }
    for tool in facts.tools where tool.isURL && !tool.isComposio {
      let trouble = facts.problems[tool.name]
      add(
        "app:\(tool.name)", .app(tool, BotMCPApp.all.first { $0.id == tool.name }, trouble),
        needsOwner: tool.signIn.map { $0.state != .signedIn } ?? (tool.keyMissing || trouble?.kind == .signIn || trouble?.kind == .failed),
        tool.title, hints: [tool.subtitle])
    }
    if let status = facts.iMessage { add("imessage", .iMessage, needsOwner: status != "connected" && status != "paused", "iMessage") }

    // Rows sharing a service each say what tells them apart.
    for group in Dictionary(grouping: entries.indices, by: { entries[$0].service.lowercased() }).values where group.count > 1 {
      func titles(_ level: Int) -> [String?] {
        group.map { index in entries[index].place ?? (hints[index].isEmpty ? nil : hints[index][min(level, hints[index].count - 1)]) }
      }
      let levels = max(1, group.map { hints[$0].count }.max() ?? 1)
      let telling = (0..<levels).first { level in
        Set(zip(group, titles(level)).map { ("\(entries[$0].service)\(facts.words.separator)\($1 ?? "")").lowercased() }).count == group.count
      }
      for (index, place) in zip(group, titles(telling ?? 0)) { entries[index].place = place }
    }
    return entries
  }
}

extension Bot {
  /// The workspaces it is in or waits in.
  public var slackTeamIds: [String] {
    var seen = Set<String>()
    return (slackApps.map(\.teamId) + [slackPending].compactMap { $0 }).filter { seen.insert($0).inserted }
  }

  var slackPeopleOnly: Bool {
    slackApps.isEmpty && members.contains { $0.source == "slack" && ($0.workspaceId == nil || $0.workspaceId != slackPending) }
  }

  /// The services its own record says it has, each once, for the Settings row; webhooks and Google are the caller's.
  public var connectorServices: [String] {
    var names: [String] = []
    if !slackApps.isEmpty || members.contains(where: { $0.source == "slack" }) { names.append("Slack") }
    if !linearWorkspaces.isEmpty { names.append("Linear") }
    names += chatApps.map(\.service)
    if onGitHub { names.append("GitHub") }
    if google { names.append("Google") }
    var seen = Set<String>()
    return names.filter { seen.insert($0).inserted }
  }

  /// The Slack workspaces this host's other bots are in, most recently changed first.
  public func slackTeams(ofOthers bots: [Bot]) -> [String] {
    let own = Set(slackApps.map(\.teamId))
    var seen = own
    return bots.filter { $0.id != id }.sorted { ($0.raw["updatedAt"]?.doubleValue ?? 0) > ($1.raw["updatedAt"]?.doubleValue ?? 0) }
      .flatMap { $0.slackApps.map(\.teamId) }.filter { seen.insert($0).inserted }
  }
}
