import Foundation

/// One server in a host's own MCP list (shared/mcp-servers/mcp-servers.ts).
public struct McpServer: Sendable, Equatable, Identifiable {
  /// Where a server is on: a workspace in `on` has it, one in `off` doesn't, and any other follows `later`.
  public struct Workspaces: Sendable, Equatable {
    public var later: Bool
    public var on: [String]
    public var off: [String]

    public static let all = Workspaces(later: true, on: [], off: [])

    public init(later: Bool, on: [String], off: [String]) {
      self.later = later
      self.on = on
      self.off = off
    }

    /// One Orca can't read is on nowhere, never everywhere.
    init(_ json: JSONValue?) {
      guard let later = json?["later"]?.boolValue, let on = json?["on"]?.arrayValue, let off = json?["off"]?.arrayValue else {
        self.init(later: false, on: [], off: [])
        return
      }
      self.init(later: later, on: on.compactMap(\.stringValue), off: off.compactMap(\.stringValue))
    }

    var json: JSONValue {
      ["later": .bool(later), "on": .array(on.map(JSONValue.string)), "off": .array(off.map(JSONValue.string))]
    }

    /// Every known workspace, including ones added later; `known` nil while they are read.
    public func isAll(known: Set<String>?) -> Bool { later && (known.map { $0.isDisjoint(with: off) } ?? off.isEmpty) }

    public func isOn(_ key: String) -> Bool { on.contains(key) || (later && !off.contains(key)) }

    /// Ticks or unticks one workspace. From All, a tick picks only that one; otherwise the choice for workspaces
    /// added later stays.
    public func toggling(_ key: String, known: Set<String>?) -> Workspaces {
      if isAll(known: known) { return Workspaces(later: false, on: [key], off: []) }
      let was = isOn(key)
      var next = Workspaces(later: later, on: on.filter { $0 != key }, off: off.filter { $0 != key })
      if later, was { next.off.append(key) }
      if !later, !was { next.on.append(key) }
      return next
    }

    /// The choice for workspaces added later flipped; known ones keep their state, written out.
    public func settingLater(_ later: Bool, known: [String]) -> Workspaces {
      later
        ? Workspaces(later: true, on: [], off: known.filter { !isOn($0) })
        : Workspaces(later: false, on: known.filter(isOn), off: [])
    }
  }

  /// Stable across renames.
  public var id: String
  public var name: String
  public var detail: String
  public var isCommand: Bool
  public var remote: Bool
  public var signIn: ToolSignIn?
  public var keyMissing: Bool
  /// Agents it is off for; on for every other.
  public var agentsOff: [String]
  public var workspaces: Workspaces
  /// Orca runs it once for every agent.
  public var sharedProcess: Bool
  /// The plugin that adds it: its settings and removal are the plugin's.
  public var pluginName: String?

  init?(_ json: JSONValue) {
    guard let id = json["id"]?.stringValue, let name = json["name"]?.stringValue, let detail = json["detail"]?.stringValue else { return nil }
    self.id = id
    self.name = name
    self.detail = detail
    isCommand = json["transport"] == "command"
    remote = json["remote"]?.boolValue ?? false
    signIn = ToolSignIn(json["signIn"])
    keyMissing = json["keyMissing"]?.boolValue ?? false
    agentsOff = (json["agentsOff"]?.arrayValue ?? []).compactMap(\.stringValue)
    workspaces = Workspaces(json["workspaces"])
    sharedProcess = json["sharedProcess"]?.boolValue ?? false
    pluginName = json["plugin"]?["name"]?.stringValue
  }

  public var catalogEntry: McpCatalogEntry? { McpCatalogEntry.of(name: name, detail: detail) }
  public var title: String { catalogEntry?.name ?? ToolNaming.title(name) }
  public var address: String { McpNaming.address(detail, isCommand: isCommand, withPath: false) }
  public var fullAddress: String { McpNaming.address(detail, isCommand: isCommand, withPath: true) }
  public var needsSignIn: Bool { !keyMissing && signIn.map { $0.state != .signedIn } ?? false }
  /// Orca signs in to it, and it isn't signed in.
  public var canSignIn: Bool { needsSignIn && !isCommand }
}

public enum McpNaming {
  /// `mcp.linear.app` on a row, `mcp.linear.app/mcp` under a page's title; a command as `npx server-postgres`.
  static func address(_ detail: String, isCommand: Bool, withPath: Bool) -> String {
    if isCommand {
      let program = detail.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
      let runs = ToolNaming.subtitle(detail, isURL: false)
      return runs == program ? program : "\(program) \(runs)"
    }
    guard withPath, let host = ToolNaming.host(detail) else { return ToolNaming.subtitle(detail, isURL: true) }
    let path = URLComponents(string: detail)?.percentEncodedPath ?? ""
    return host + (path.hasSuffix("/") ? String(path.dropLast()) : path)
  }
}

/// A server Add an MCP server lists: the bots' apps, plus GitHub and Linear (shared/mcp-servers/mcp-server-catalog.ts).
public struct McpCatalogEntry: Sendable, Equatable, Identifiable {
  public enum Category: String, Sendable, CaseIterable { case coding, chat, monitoring, docs, more }

  public struct Header: Sendable, Equatable {
    public var key: String
    /// What goes before the token.
    public var prefix: String
  }

  public var app: BotMCPApp
  public var category: Category
  /// It takes a token, so Add opens Custom server filled in.
  public var headers: [Header] = []

  public var id: String { app.id }
  public var name: String { app.name }

  public static let all: [McpCatalogEntry] = {
    let github = McpCatalogEntry(
      app: BotMCPApp(id: "github", name: "GitHub", url: "https://api.githubcopilot.com/mcp/", category: .coding, signsIn: false),
      category: .coding, headers: [Header(key: "Authorization", prefix: "Bearer ")])
    let linear = McpCatalogEntry(
      app: BotMCPApp(id: "linear", name: "Linear", url: "https://mcp.linear.app/mcp", category: .docs), category: .docs)
    return [github]
      + BotMCPApp.all.flatMap { app in
        let entry = McpCatalogEntry(app: app, category: Category(rawValue: app.category.rawValue) ?? .more)
        return app.id == "atlassian" ? [linear, entry] : [entry]
      }
  }()

  /// The entry a server was added from, by its name or its address.
  static func of(name: String, detail: String) -> McpCatalogEntry? {
    let host = ToolNaming.host(detail)
    return all.first { $0.id == name } ?? all.first { $0.app.blank == nil && host != nil && ToolNaming.host($0.app.url) == host }
  }

  public func prefix(of header: String) -> String? {
    let key = header.trimmingCharacters(in: .whitespaces).lowercased()
    return headers.first { $0.key.lowercased() == key }?.prefix
  }

  /// A bare token gets its prefix; an explicit scheme stays as typed.
  public static func filled(_ value: String, prefix: String?) -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let prefix, !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return value }
    return prefix + trimmed
  }
}

/// A server set up in an agent's own config or a repo's files.
public struct DiscoveredMcpServer: Sendable, Equatable, Identifiable {
  public var id: String { key }
  public var key: String
  public var name: String
  public var detail: String
  public var isCommand: Bool
  public var agents: [String]
  /// The agents Move takes it out of; nil from older hosts, which take it out of every one.
  public var removesFrom: [String]?
  public var projectNames: [String]
  /// False for a repo's own files: listed, never moved.
  public var movable: Bool

  init?(_ json: JSONValue) {
    guard let key = json["key"]?.stringValue, let name = json["name"]?.stringValue, let detail = json["detail"]?.stringValue else { return nil }
    self.key = key
    self.name = name
    self.detail = detail
    isCommand = json["transport"] == "command"
    agents = (json["agents"]?.arrayValue ?? []).compactMap(\.stringValue)
    removesFrom = json["removesFrom"]?.arrayValue?.compactMap(\.stringValue)
    projectNames = (json["projectNames"]?.arrayValue ?? []).compactMap(\.stringValue)
    movable = json["movable"]?.boolValue ?? false
  }

  public var movesFrom: [String] { removesFrom ?? agents }
  public var catalogEntry: McpCatalogEntry? { McpCatalogEntry.of(name: name, detail: detail) }
}

public struct McpServerList: Sendable, Equatable {
  public struct AgentProblem: Sendable, Equatable {
    /// `blocked` (an organization's settings), `terminal-off`, or a newer word.
    public var kind: String
    public var detail: String
  }

  /// The agents Orca delivers servers to, in the order they are listed.
  public static let agents = ["claude", "codex", "opencode", "copilot", "pi", "amp", "grok", "cursor", "droid", "antigravity"]
  /// Agents whose terminal reads only its own file, so Orca keeps its servers there once allowed.
  public static let agentFiles = [
    "grok": "~/.grok/config.toml", "cursor": "~/.cursor/mcp.json", "droid": "~/.factory/mcp.json",
    "antigravity": "~/.gemini/config/mcp_config.json",
  ]
  public static func normalized(_ agent: String) -> String { agent == "opencode2" ? "opencode" : agent }

  public var servers: [McpServer]
  /// The file agents the user let Orca keep its servers in.
  public var allowedFiles: Set<String>
  public var agentProblems: [String: AgentProblem]
  /// Bot homes whose servers a bound project controls.
  public var boundBotHomes: Set<String>

  init(_ json: JSONValue) {
    servers = (json["servers"]?.arrayValue ?? []).compactMap(McpServer.init)
    allowedFiles = Self.allowed(json["agentFiles"])
    agentProblems = (json["agentProblems"]?.objectValue ?? [:]).compactMapValues { problem in
      problem["kind"]?.stringValue.map { AgentProblem(kind: $0, detail: problem["detail"]?.stringValue ?? "") }
    }
    boundBotHomes = Set((json["projectBoundBotHomeKeys"]?.arrayValue ?? []).compactMap(\.stringValue))
  }

  static func allowed(_ json: JSONValue?) -> Set<String> {
    Set((json?.objectValue ?? [:]).filter { $0.value.boolValue == true }.keys)
  }
}

/// What a pasted server, command or config names, under the names Add would keep.
public struct McpPastePreview: Sendable, Equatable {
  public var name: String
  public var isCommand: Bool
}

/// Terminals still on the old server list.
public struct McpStaleSessions: Sendable, Equatable {
  public var restartable: Int
  public var busy: Int
}

/// A workspace a server can be limited to: a repo by its id, a folder as `folder:<id>`.
public struct McpWorkspace: Sendable, Equatable, Identifiable {
  public var key: String
  public var name: String
  public var id: String { key }

  public init(key: String, name: String) {
    self.key = key
    self.name = name
  }
}

extension HostAPI {
  public func mcpServers() async throws -> McpServerList { McpServerList(try await connection.request("mcpServers.list", [:])) }

  /// The servers its agents already have; nil from a host that can't look yet.
  public func discoveredMcpServers() async throws -> [DiscoveredMcpServer]? {
    do {
      return (try await connection.request("mcpServers.discover", [:], timeout: .seconds(60))["servers"]?.arrayValue ?? [])
        .compactMap(DiscoveredMcpServer.init)
    } catch let error as RPCError
      where ["mcp_servers_not_yet", "method_not_found", "forbidden"].contains(error.code) || error.message == "mcp_servers_not_yet"
    {
      return nil
    }
  }

  /// The installed agents servers reach, in the order they are listed.
  public func mcpAgents() async throws -> [String] {
    let reply = try await connection.request("preflight.detectAgents", ["configuredWindowsRuntime": true], timeout: .seconds(30))
    let found = Set((reply.arrayValue ?? reply["agents"]?.arrayValue ?? []).compactMap(\.stringValue).map(McpServerList.normalized))
    return McpServerList.agents.filter(found.contains)
  }

  /// This host's own folder workspaces.
  public func mcpFolders() async throws -> [McpWorkspace] {
    (try await connection.request("folderWorkspace.list", [:])["folderWorkspaces"]?.arrayValue ?? []).compactMap { folder in
      guard let id = folder["id"]?.stringValue, let path = folder["folderPath"]?.stringValue, folder["connectionId"]?.stringValue == nil,
        folder["executionHostId"]?.stringValue == nil, folder["isArchived"]?.boolValue != true
      else { return nil }
      let name = folder["name"]?.stringValue ?? ""
      return McpWorkspace(
        key: "folder:\(id)", name: name.isEmpty ? String(path.split { $0 == "/" || $0 == "\\" }.last ?? Substring(path)) : name)
    }
  }

  /// Adds a pasted URL, command or config; a config naming several adds each.
  public func addMcpServer(source: String, name: String? = nil) async throws -> [McpServer] {
    var params: [String: JSONValue] = ["source": .string(source)]
    if let name { params["name"] = .string(name) }
    return try await addMcpServer(.object(params))
  }

  /// Adds a URL with headers.
  public func addMcpServer(name: String, url: String, headers: [(key: String, value: String)]) async throws -> [McpServer] {
    try await addMcpServer([
      "config": [
        "name": .string(name), "url": .string(url), "transport": "http",
        "headers": .array(headers.map { ["key": .string($0.key), "value": .string($0.value)] }),
      ]
    ])
  }

  private func addMcpServer(_ params: JSONValue) async throws -> [McpServer] {
    let reply = try await connection.request("mcpServers.add", params, timeout: .seconds(60))
    let many = (reply["servers"]?.arrayValue ?? []).compactMap(McpServer.init)
    return many.isEmpty ? [try Self.server(reply)] : many
  }

  public func previewMcpPaste(_ source: String) async throws -> [McpPastePreview] {
    (try await connection.request("mcpServers.previewPaste", ["source": .string(source)])["servers"]?.arrayValue ?? []).compactMap { row in
      row["name"]?.stringValue.map { McpPastePreview(name: $0, isCommand: row["transport"] == "command") }
    }
  }

  public func removeMcpServer(id: String) async throws { _ = try await connection.request("mcpServers.remove", ["id": .string(id)]) }

  public func mcpServerDetails(id: String) async throws -> ToolDetails {
    guard let details = ToolDetails(try await connection.request("mcpServers.details", ["id": .string(id)])) else {
      throw RPCError(code: "bad_response", message: "", data: nil)
    }
    return details
  }

  public func updateMcpServer(id: String, version: String, config: JSONValue) async throws -> McpServer {
    try Self.server(
      try await connection.request(
        "mcpServers.update", ["id": .string(id), "version": .string(version), "config": config], timeout: .seconds(60)))
  }

  public func setMcpServer(id: String, agent: String, enabled: Bool) async throws -> McpServer {
    try Self.server(
      try await connection.request(
        "mcpServers.setAgentEnabled", ["id": .string(id), "agent": .string(agent), "enabled": .bool(enabled)]))
  }

  /// `base` names the choice a tap edited, so the host keeps what another client saved meanwhile.
  public func setMcpServer(id: String, workspaces: McpServer.Workspaces, base: McpServer.Workspaces?) async throws -> McpServer {
    var params: [String: JSONValue] = ["id": .string(id), "workspaces": workspaces.json]
    if let base { params["base"] = base.json }
    return try Self.server(try await connection.request("mcpServers.setWorkspaces", .object(params)))
  }

  public func setMcpServer(id: String, sharedProcess: Bool) async throws -> McpServer {
    try Self.server(
      try await connection.request("mcpServers.setSharedProcess", ["id": .string(id), "enabled": .bool(sharedProcess)]))
  }

  public func signOutMcpServer(id: String) async throws -> McpServer {
    try Self.server(try await connection.request("mcpServers.signOut", ["id": .string(id)]))
  }

  /// Lets Orca keep its servers in an agent's own settings file; the agents allowed now.
  public func allowMcpAgentFile(agent: String) async throws -> Set<String> {
    McpServerList.allowed(
      try await connection.request("mcpServers.agentFiles.allow", ["agent": .string(agent), "allowed": true])["agentFiles"])
  }

  /// Starts the servers Orca doesn't sign in to and says what is wrong with each.
  public func mcpServerProblems() async throws -> [String: ToolProblem] {
    ToolProblem.all(try await connection.request("mcpServers.problems", [:], timeout: .seconds(120))["problems"])
  }

  /// The same check over some servers only, as a resting chat's agent would meet them. `requestId` names it, so
  /// ending it leaves other checks running.
  func mcpServerProblems(ids: [String], agent: String?, requestId: String) async throws -> [String: ToolProblem] {
    var params: [String: JSONValue] = ["ids": .array(ids.map(JSONValue.string)), "requestId": .string(requestId)]
    if let agent { params["agent"] = .string(agent) }
    return ToolProblem.all(try await connection.request("mcpServers.problems", .object(params), timeout: .seconds(120))["problems"])
  }

  public func cancelMcpServerProblems() async { _ = try? await connection.request("mcpServers.cancelProblems", [:]) }

  public func copyMcpServer(key: String) async throws -> McpServer {
    try Self.server(try await connection.request("mcpServers.copy", ["key": .string(key)], timeout: .seconds(60)))
  }

  public func moveMcpServer(_ entry: DiscoveredMcpServer) async throws -> McpServer {
    var params: [String: JSONValue] = ["key": .string(entry.key)]
    if let agents = entry.removesFrom { params["agents"] = .array(agents.map(JSONValue.string)) }
    return try Self.server(try await connection.request("mcpServers.move", .object(params), timeout: .seconds(60)))
  }

  public func staleMcpSessions() async throws -> McpStaleSessions {
    let reply = try await connection.request("mcpServers.sessions.stale", [:])
    return McpStaleSessions(restartable: reply["restartable"]?.intValue ?? 0, busy: reply["busy"]?.intValue ?? 0)
  }

  public func restartMcpSessions() async throws -> (restarted: Int, skipped: Int) {
    let reply = try await connection.request("mcpServers.sessions.restart", [:], timeout: .seconds(60))
    return (reply["restarted"]?.intValue ?? 0, reply["skipped"]?.intValue ?? 0)
  }

  private static func server(_ json: JSONValue) throws -> McpServer {
    guard let server = json["server"].flatMap(McpServer.init) else { throw RPCError(code: "bad_response", message: "", data: nil) }
    return server
  }
}

extension ToolDetails {
  /// The saved form with its secrets entered again. A URL's headers are sealed together, so every one is replaced; a
  /// command's other variables stay as saved.
  public func reentering(_ secrets: [(key: String, value: String)], of server: McpServer) -> JSONValue {
    switch self.server {
    case .url(let url, _):
      [
        "name": .string(name), "url": .string(url), "transport": "http",
        "headers": .array(
          secrets.map {
            [
              "key": .string($0.key),
              "value": .string(McpCatalogEntry.filled($0.value, prefix: server.catalogEntry?.prefix(of: $0.key))),
            ]
          }),
      ]
    case .command(let command, let args, let env):
      [
        "name": .string(name), "command": .string(command), "args": .array(args.map(JSONValue.string)),
        "env": .array(
          env.filter { saved in !secrets.contains { $0.key == saved.key } }.map { ["key": .string($0.key), "keep": true] }
            + secrets.map { ["key": .string($0.key), "value": .string($0.value)] }),
      ]
    }
  }
}
