import Foundation

/// Orca's own sign-in to an app, as a client sees it (shared/bot-tool-sign-in.ts).
public struct ToolSignIn: Sendable, Equatable {
  public enum State: String, Sendable { case signedIn = "signed-in", signedOut = "signed-out", lost }
  public enum Problem: String, Sendable { case unsupported, unreachable }
  public var state: State
  /// Why the last sign-in couldn't start.
  public var problem: Problem?
  /// What is saved for it doesn't open on this computer: sign in again, or enter its key again.
  public var unreadable: Bool

  init?(_ json: JSONValue?) {
    guard let json, json.objectValue != nil else { return nil }
    // A state a newer host adds reads as not signed in.
    state = json["state"]?.stringValue.flatMap(State.init) ?? .signedOut
    problem = json["problem"]?.stringValue.flatMap(Problem.init)
    unreadable = state == .lost && json["unreadable"]?.boolValue == true
  }
}

/// What a tool's check found wrong; a working one has none (shared/bot-tools.ts).
public struct ToolProblem: Sendable, Equatable {
  public enum Kind: String, Sendable { case signIn = "sign-in", failed, unconfirmed }
  public var kind: Kind
  public var detail: String?
  /// Its saved sign-in or key is missing, in Orca's own words rather than the host's.
  public var lostLogin: Bool

  public init(kind: Kind, detail: String? = nil, lostLogin: Bool = false) {
    self.kind = kind
    self.detail = detail
    self.lostLogin = lostLogin
  }

  init?(_ json: JSONValue) {
    guard let kind = json["kind"]?.stringValue.flatMap(Kind.init) else { return nil }
    self.init(kind: kind, detail: json["detail"]?.stringValue, lostLogin: json["reason"] == "lost-login")
  }

  static func all(_ json: JSONValue?) -> [String: ToolProblem] { (json?.objectValue ?? [:]).compactMapValues(ToolProblem.init) }
}

/// One of a bot's own tools.
public struct BotTool: Sendable, Equatable, Identifiable {
  public var name: String
  /// The URL, or the command line that starts it.
  public var detail: String
  /// Its agent's CLI signs in to it.
  public var remote: Bool
  /// Present only on a tool Orca signs in to itself.
  public var signIn: ToolSignIn?
  public var keyMissing: Bool

  public var id: String { name }

  public init(name: String, detail: String, remote: Bool = false, signIn: ToolSignIn? = nil, keyMissing: Bool = false) {
    self.name = name
    self.detail = detail
    self.remote = remote
    self.signIn = signIn
    self.keyMissing = keyMissing
  }

  init?(_ json: JSONValue) {
    guard let name = json["name"]?.stringValue, let detail = json["detail"]?.stringValue else { return nil }
    self.init(
      name: name, detail: detail, remote: json["remote"]?.boolValue ?? false, signIn: ToolSignIn(json["signIn"]),
      keyMissing: json["keyMissing"]?.boolValue ?? false)
  }

  /// The Composio tool, which is drawn as its apps under Connectors.
  public var isComposio: Bool {
    detail.wholeMatch(of: /https:\/\/backend\.composio\.dev\/tool_router\/[A-Za-z0-9_\-]+\/mcp/) != nil
  }

  /// A server with an address, whoever signs in to it.
  public var isURL: Bool { remote || ToolNaming.isURL(detail) }
  public var title: String { BotMCPApp.all.first { $0.id == name }?.name ?? ToolNaming.title(name) }
  public var subtitle: String { ToolNaming.subtitle(detail, isURL: isURL) }

  public func face(_ problem: ToolProblem?, attempt: ToolSignInFace.Attempt? = nil, failure: ToolSignInFailure? = nil, needsUpdate: Bool = false)
    -> ToolSignInFace?
  {
    ToolSignInFace.of(signIn, problem: problem, attempt: attempt, failure: failure, needsUpdate: needsUpdate)
  }
}

public struct BotTools: Sendable, Equatable {
  public struct Inherited: Sendable, Equatable {
    public var name: String
    public var isPlugin: Bool
  }

  public var own: [BotTool]
  /// The servers in its owner's own agent config; read-only here.
  public var inherited: [Inherited]
  /// Whether its sessions also take the host's MCP servers; nil from a host without them.
  public var hostServers: Bool?
  /// What this host scopes its MCP servers by for this bot.
  public var hostWorkspaceKey: String?

  init(_ json: JSONValue) {
    own = (json["own"]?.arrayValue ?? []).compactMap(BotTool.init)
    inherited = (json["inherited"]?.arrayValue ?? []).compactMap { entry in
      entry["name"]?.stringValue.map { Inherited(name: $0, isPlugin: entry["plugin"]?.boolValue ?? false) }
    }
    hostServers = json["hostMcpServers"]?.boolValue
    hostWorkspaceKey = json["hostMcpWorkspaceKey"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
  }

  /// The names a new tool can't take: its own but `name`, and its owner's own servers'. A plugin's doesn't clash.
  public func taken(besides name: String? = nil) -> Set<String> {
    Set(own.map(\.name).filter { $0 != name } + inherited.filter { !$0.isPlugin }.map(\.name))
  }
}

/// A tool's sign-in as one face, for every surface (shared/bots/bot-tool-sign-in-face.ts).
public enum ToolSignInFace: Sendable, Equatable {
  public enum Attempt: Sendable { case waiting, finishing }
  case signedIn, needsSignIn, signInAgain, waiting, finishing, unreachable, unsupported
  /// The host runs an Orca that can't sign in for this phone.
  case updateNeeded

  static func of(
    _ signIn: ToolSignIn?, problem: ToolProblem?, attempt: Attempt?, failure: ToolSignInFailure?, needsUpdate: Bool
  ) -> ToolSignInFace? {
    // The agent's CLI signs in; its check reports a missing sign-in.
    guard let signIn else { return problem?.kind == .signIn ? .needsSignIn : nil }
    if let attempt { return attempt == .finishing ? .finishing : .waiting }
    if signIn.state == .signedIn { return .signedIn }
    if needsUpdate { return .updateNeeded }
    let stored = signIn.problem ?? (failure == .unsupported ? .unsupported : failure == .unavailable ? .unreachable : nil)
    switch stored {
    case .unsupported: return .unsupported
    case .unreachable: return .unreachable
    case nil: return signIn.state == .lost ? .signInAgain : .needsSignIn
    }
  }
}

/// How a tool's name and address read (shared/bots/bot-tool-labels.ts, shared/bot-tools.ts).
public enum ToolNaming {
  public static func isURL(_ text: String) -> Bool { text.prefixMatch(of: /https?:\/\//.ignoresCase()) != nil }

  /// notion → Notion, globex-metrics → Globex metrics.
  public static func title(_ name: String) -> String {
    let words = name.replacing(/[-_]+/, with: " ").trimmingCharacters(in: .whitespaces)
    return words.isEmpty ? name : words.prefix(1).uppercased() + words.dropFirst()
  }

  /// A URL's host with its port, unless it is the scheme's own.
  static func host(_ url: String) -> String? {
    guard let parts = URLComponents(string: url), let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
    guard let port = parts.port, port != (parts.scheme?.lowercased() == "https" ? 443 : 80) else { return host }
    return "\(host):\(port)"
  }

  static func origin(_ url: String) -> String? {
    guard let scheme = URLComponents(string: url)?.scheme?.lowercased(), let host = host(url) else { return nil }
    return "\(scheme)://\(host)"
  }

  /// A remote server's host, or the package or program a command runs.
  public static func subtitle(_ detail: String, isURL: Bool) -> String {
    if isURL { return host(detail) ?? detail }
    let words = detail.split(whereSeparator: \.isWhitespace)
    let runs = words.dropFirst().first { !$0.hasPrefix("-") } ?? words.first ?? ""
    let base = runs.split { $0 == "/" || $0 == "\\" }
    let last = String(base.last ?? runs)
    // A script names its folder: node ~/tools/metrics-mcp/index.js → metrics-mcp.
    if last.wholeMatch(of: /index\.[cm]?[jt]s/) != nil, base.count > 1 { return String(base[base.count - 2]) }
    return last.replacing(/@[^@\/]*$/, with: "")
  }

  private static let noise: Set<String> = ["mcp", "server", "servers", "api", "www", "app", "com", "io", "dev", "ai"]
  private static let pathNoise: Set<String> = ["index", "main", "src", "dist", "build", "bin", "lib", "out"]

  private static func meaningful(_ words: [Substring]) -> String {
    let kept = words.map { $0.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) } }
      .filter { !$0.isEmpty && !noise.contains($0) }
    return String(kept.joined(separator: "-").prefix(64))
  }

  /// The script's last meaningful path segment; never the user folder under Users/ or home/.
  private static func scriptName(_ path: Substring) -> String {
    let parts = path.split { $0 == "/" || $0 == "\\" }
    let home = parts.firstIndex { ["users", "home"].contains($0.lowercased()) }
    let first = home.map { $0 + 2 } ?? 0
    for index in parts.indices.reversed() where index >= first {
      let part = index == parts.count - 1 ? parts[index].replacing(/\.[^.]+$/, with: "") : parts[index]
      let name = pathNoise.contains(part.lowercased()) ? "" : meaningful(part.split { "-_.".contains($0) })
      if !name.isEmpty { return name }
    }
    return ""
  }

  /// A short name from a URL's host or a command's package: mcp.notion.com → notion.
  public static func name(from detail: String) -> String {
    var name: String
    if let parts = URLComponents(string: detail), parts.scheme != nil, let host = parts.host, !host.isEmpty {
      name = meaningful(host.split(separator: "."))
    } else {
      let parts = detail.split(whereSeparator: \.isWhitespace)
      let package = parts.dropFirst().first { !$0.hasPrefix("-") } ?? parts.first ?? ""
      if !package.hasPrefix("@"), package.contains(where: { $0 == "/" || $0 == "\\" }) {
        name = scriptName(package)
      } else {
        // The package's own name, else its scope (@sentry/mcp-server → sentry); never its version.
        let scoped = package.hasPrefix("@") ? package.dropFirst().split(separator: "/", maxSplits: 1) : []
        let base = (package.hasPrefix("@") ? (scoped.count > 1 ? scoped[1] : "") : package).replacing(/@[^@]*$/, with: "")
        name = meaningful(base.split { "-_.".contains($0) })
        if name.isEmpty, let scope = scoped.first { name = meaningful([scope]) }
      }
    }
    return isValid(name) ? name : "tool"
  }

  public static func isValid(_ name: String) -> Bool { name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_\-]{0,63}/) != nil }

  /// `name`, or the first of name-2, name-3… nothing in `taken` uses.
  public static func free(_ name: String, taken: Set<String>) -> String {
    guard taken.contains(name) else { return name }
    var number = 2
    while true {
      let suffix = "-\(number)"
      let candidate = name.prefix(64 - suffix.count) + suffix
      if !taken.contains(String(candidate)) { return String(candidate) }
      number += 1
    }
  }
}

/// A tool as its host saved it: secrets by name only, and the version a save must match.
public struct ToolDetails: Sendable, Equatable {
  public struct Secret: Sendable, Equatable {
    public var key: String
    public var configured: Bool
  }

  public enum Server: Sendable, Equatable {
    case url(String, headers: [Secret])
    case command(String, args: [String], env: [Secret])
  }

  public var version: String
  public var name: String
  public var server: Server

  init?(_ json: JSONValue) {
    guard let version = json["version"]?.stringValue, let server = json["server"], let name = server["name"]?.stringValue else { return nil }
    self.version = version
    self.name = name
    func secrets(_ key: String) -> [Secret] {
      (server[key]?.arrayValue ?? []).compactMap { row in
        row["key"]?.stringValue.map { Secret(key: $0, configured: row["configured"]?.boolValue ?? false) }
      }
    }
    if let url = server["url"]?.stringValue {
      self.server = .url(url, headers: secrets("headers"))
    } else if let command = server["command"]?.stringValue {
      self.server = .command(command, args: (server["args"]?.arrayValue ?? []).compactMap(\.stringValue), env: secrets("env"))
    } else {
      return nil
    }
  }
}

/// A tool's editor draft and why it can't be saved (shared/bots/bot-tool-draft.ts).
public struct ToolDraft: Sendable, Equatable {
  public struct Secret: Sendable, Equatable, Identifiable {
    public let id: UUID
    public var key: String
    public var value: String
    /// The name the host keeps this row's saved value under, so renaming back keeps it.
    public var savedKey: String?

    public init(id: UUID = UUID(), key: String, value: String, savedKey: String? = nil) {
      self.id = id
      self.key = key
      self.value = value
      self.savedKey = savedKey
    }

    /// A header's name ignores case.
    public func keepsSaved(as key: String, header: Bool) -> Bool {
      guard let savedKey else { return false }
      return header ? key.lowercased() == savedKey.lowercased() : key == savedKey
    }
  }

  public enum Problem: Sendable, Equatable { case invalid, namesRepeat, rowInvalid, destinationChanged }

  public var name: String
  public var isURL: Bool
  public var url: String
  public var command: String
  public var args: [String]
  public var headers: [Secret]
  public var env: [Secret]

  public init(_ details: ToolDetails) {
    name = details.name
    isURL = true
    url = ""
    command = ""
    args = []
    headers = []
    env = []
    func rows(_ saved: [ToolDetails.Secret]) -> [Secret] {
      saved.map { Secret(key: $0.key, value: "", savedKey: $0.configured ? $0.key : nil) }
    }
    switch details.server {
    case .url(let address, let saved):
      url = address
      headers = rows(saved)
    case .command(let executable, let arguments, let saved):
      isURL = false
      command = executable
      args = arguments
      env = rows(saved)
    }
  }

  public var secrets: [Secret] {
    get { isURL ? headers : env }
    set { if isURL { headers = newValue } else { env = newValue } }
  }

  /// What `bots.tools.update` takes.
  public var json: JSONValue {
    let rows = JSONValue.array(
      secrets.map { row in
        row.keepsSaved(as: row.key, header: isURL) && row.value.isEmpty
          ? ["key": .string(row.key), "keep": true] : ["key": .string(row.key), "value": .string(row.value)]
      })
    return isURL
      ? ["name": .string(name), "url": .string(url), "transport": "http", "headers": rows]
      : ["name": .string(name), "command": .string(command), "args": .array(args.map(JSONValue.string)), "env": rows]
  }

  public func problem(onWindows: Bool, saved: ToolDetails) -> Problem? {
    guard ToolNaming.isValid(name), isURL ? Self.isValidURL(url) : Self.isValidCommand(command, args: args), secrets.count <= 64,
      secrets.allSatisfy({ (1...256).contains($0.key.utf16.count) && Self.isValidText($0.value) })
    else { return .invalid }
    let names = secrets.map { isURL || onWindows ? $0.key.lowercased() : $0.key }
    if Set(names).count != names.count { return .namesRepeat }
    for row in secrets {
      let named = isURL ? Self.isHeaderName(row.key) : row.key.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil
      if !named || (row.value.isEmpty && !row.keepsSaved(as: row.key, header: isURL)) || (isURL && row.value.contains(where: \.isNewline)) {
        return .rowInvalid
      }
    }
    // A saved value goes only where it was saved for.
    if secrets.contains(where: { $0.value.isEmpty && $0.keepsSaved(as: $0.key, header: isURL) }) {
      switch saved.server {
      case .url(let address, _): if !isURL || ToolNaming.origin(address) != ToolNaming.origin(url) { return .destinationChanged }
      case .command(let executable, _, _): if isURL || executable != command { return .destinationChanged }
      }
    }
    return nil
  }

  public static func isHeaderName(_ name: String) -> Bool { name.wholeMatch(of: /[!#$%&'*+.^_`|~0-9A-Za-z\-]+/) != nil }

  /// HTTP or HTTPS, without a user or password in it.
  static func isValidURL(_ url: String) -> Bool {
    guard url.utf16.count <= 2048, let match = url.prefixMatch(of: /https?:\/\/[\/\\]*([^\/?#\\]*)/.ignoresCase()), URL(string: url) != nil
    else { return false }
    let authority = match.1
    let user = authority.lastIndex(of: "@").map { authority[..<$0] } ?? ""
    return !authority.isEmpty && (user.isEmpty || user == ":")
  }

  private static func isValidText(_ text: String) -> Bool { text.utf16.count <= 4096 && !text.contains("\0") }

  private static func isValidCommand(_ command: String, args: [String]) -> Bool {
    (1...1024).contains(command.utf16.count) && isValidText(command) && !command.contains(where: \.isNewline)
      && command.trimmingCharacters(in: .whitespacesAndNewlines) == command && args.count <= 64 && args.allSatisfy(isValidText)
  }
}

// MARK: Signing in

public enum ToolSignInFailure: String, Sendable, Equatable {
  case noTool = "no-tool", unsupported, unavailable, expired, cancelled, denied, issuerMismatch = "issuer-mismatch", refused, superseded
  case desktopOnly = "desktop-only"
}

/// A sign-in the host runs for this phone: the phone opens the page, and sends back the address its browser landed on.
public struct ToolSignInAttempt: Sendable, Equatable {
  public enum State: Sendable, Equatable {
    case waiting(authorizationURL: String, redirectURI: String)
    /// The returned code is being exchanged and stored.
    case finishing
    case done
    case failed(ToolSignInFailure)
  }

  public var flowId: String
  public var revision: Int
  public var expiresAt: Double
  public var state: State

  public init(flowId: String, revision: Int, expiresAt: Double, state: State) {
    self.flowId = flowId
    self.revision = revision
    self.expiresAt = expiresAt
    self.state = state
  }

  init(_ json: JSONValue) throws {
    guard let flowId = json["flowId"]?.stringValue, let state = json["state"]?.stringValue else {
      throw RPCError(code: "bad_response", message: "", data: nil)
    }
    self.flowId = flowId
    revision = json["revision"]?.intValue ?? 0
    expiresAt = json["expiresAt"]?.doubleValue ?? 0
    switch state {
    case "waiting":
      guard let page = json["authorizationUrl"]?.stringValue, let back = json["redirectUri"]?.stringValue else {
        throw RPCError(code: "bad_response", message: "", data: nil)
      }
      self.state = .waiting(authorizationURL: page, redirectURI: back)
    case "finishing": self.state = .finishing
    case "done": self.state = .done
    default: self.state = .failed(json["code"]?.stringValue.flatMap(ToolSignInFailure.init) ?? .refused)
    }
  }

  /// The query to send for a pasted address, or nil when it isn't from this sign-in: its return address and state,
  /// with no user, fragment or repeated parameter. The host checks again.
  public func query(pasted: String) -> String? {
    guard case .waiting(let page, let back) = state,
      let address = URLComponents(string: pasted.trimmingCharacters(in: .whitespacesAndNewlines)),
      let expected = URLComponents(string: back), let asked = Self.parameters(URLComponents(string: page))["state"]?.first
    else { return nil }
    let parameters = Self.parameters(address)
    func path(_ url: URLComponents) -> String { url.percentEncodedPath.isEmpty ? "/" : url.percentEncodedPath }
    guard address.scheme?.lowercased() == expected.scheme?.lowercased(), address.host?.lowercased() == expected.host?.lowercased(),
      address.port == expected.port, path(address) == path(expected), (address.user ?? "").isEmpty, (address.password ?? "").isEmpty,
      (address.fragment ?? "").isEmpty, parameters.values.allSatisfy({ $0.count == 1 }), parameters["state"] == [asked]
    else { return nil }
    return address.percentEncodedQuery
  }

  private static func parameters(_ url: URLComponents?) -> [String: [String]] {
    guard let query = url?.percentEncodedQuery else { return [:] }
    var all: [String: [String]] = [:]
    for pair in query.split(separator: "&") {
      let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      func decoded(_ text: Substring) -> String {
        let spaced = text.replacingOccurrences(of: "+", with: " ")
        return spaced.removingPercentEncoding ?? spaced
      }
      all[decoded(parts[0]), default: []].append(parts.count > 1 ? decoded(parts[1]) : "")
    }
    return all
  }
}

/// What a phone signs in to, by whoever runs the sign-in.
public enum ToolSignInTarget: Sendable, Equatable {
  case tool(botId: String, name: String)
  case server(id: String)

  fileprivate var family: String {
    switch self {
    case .tool: "bots.tools.signIn"
    case .server: "mcpServers.signIn"
    }
  }

  fileprivate var params: JSONValue {
    switch self {
    case .tool(let botId, let name): ["botId": .string(botId), "name": .string(name), "mode": "paste"]
    case .server(let id): ["id": .string(id), "mode": "paste"]
    }
  }
}

extension HostAPI {
  // MARK: Orca signs in

  public func startSignIn(_ target: ToolSignInTarget) async throws -> ToolSignInAttempt {
    try ToolSignInAttempt(try await connection.request("\(target.family).start", target.params, timeout: .seconds(60)))
  }

  /// Answers once the attempt changes past `revision`, or as it is when nothing did.
  public func waitSignIn(_ target: ToolSignInTarget, flowId: String, after revision: Int) async throws -> ToolSignInAttempt {
    try ToolSignInAttempt(
      try await connection.request(
        "\(target.family).wait", ["flowId": .string(flowId), "afterRevision": .number(Double(revision))], timeout: .seconds(60)))
  }

  public func finishSignIn(_ target: ToolSignInTarget, flowId: String, query: String) async throws -> ToolSignInAttempt {
    try ToolSignInAttempt(
      try await connection.request("\(target.family).finish", ["flowId": .string(flowId), "query": .string(query)], timeout: .seconds(60)))
  }

  public func cancelSignIn(_ target: ToolSignInTarget, flowId: String) async {
    _ = try? await connection.request("\(target.family).cancel", ["flowId": .string(flowId)])
  }

  // MARK: The agent's CLI signs in

  private func tool(_ botId: String, _ name: String) -> [String: JSONValue] { ["botId": .string(botId), "name": .string(name)] }

  /// The page the CLI names; nil when it opened one on its computer.
  public func connectBotTool(botId: String, name: String) async throws -> String? {
    try await connection.request("bots.tools.connect", .object(tool(botId, name)), timeout: .seconds(60))["authorizationUrl"]?.stringValue
  }

  public func finishBotToolSignIn(botId: String, name: String, address: String) async throws {
    _ = try await connection.request(
      "bots.tools.finishSignIn", .object(tool(botId, name).merging(["address": .string(address)]) { $1 }), timeout: .seconds(60))
  }

  /// `pending`, `done`, or another word for a sign-in that failed.
  public func botToolSignInStatus(botId: String, name: String) async throws -> String {
    try await connection.request("bots.tools.signInStatus", .object(tool(botId, name)))["status"]?.stringValue ?? "failed"
  }

  // MARK: Tools

  public func botTools(botId: String) async throws -> BotTools {
    BotTools(try await connection.request("bots.tools.list", ["botId": .string(botId)]))
  }

  /// Starts the servers and says what is wrong with each; the host waits up to 30 s for them.
  public func botToolProblems(botId: String, remoteOnly: Bool = false) async throws -> [String: ToolProblem] {
    ToolProblem.all(
      try await connection.request(
        "bots.tools.problems", ["botId": .string(botId), "scope": remoteOnly ? "remote" : "all"], timeout: .seconds(120))["problems"])
  }

  public func cancelBotToolProblems(botId: String) async {
    _ = try? await connection.request("bots.tools.cancelProblems", ["botId": .string(botId)])
  }

  /// Adds a server URL or start command; the host reads it.
  public func addBotTool(botId: String, source: String, name: String) async throws -> BotTool {
    try Self.tool(
      try await connection.request(
        "bots.tools.add", .object(tool(botId, name).merging(["source": .string(source)]) { $1 }), timeout: .seconds(60)))
  }

  public func botToolDetails(botId: String, name: String) async throws -> ToolDetails {
    guard let details = ToolDetails(try await connection.request("bots.tools.details", .object(tool(botId, name)))) else {
      throw RPCError(code: "bad_response", message: "", data: nil)
    }
    return details
  }

  /// Whether the bot's tools run on Windows, where environment names ignore case.
  public func botToolsRunOnWindows(botId: String) async throws -> Bool {
    try await connection.request("bots.tools.context", ["botId": .string(botId)])["platform"] == "win32"
  }

  public func updateBotTool(botId: String, name: String, version: String, config: JSONValue) async throws -> BotTool {
    try Self.tool(
      try await connection.request(
        "bots.tools.update", .object(tool(botId, name).merging(["version": .string(version), "config": config]) { $1 }),
        timeout: .seconds(60)))
  }

  public func removeBotTool(botId: String, name: String) async throws {
    _ = try await connection.request("bots.tools.remove", .object(tool(botId, name)), timeout: .seconds(60))
  }

  public func setBotHostServers(botId: String, enabled: Bool) async throws {
    _ = try await connection.request("bots.tools.setHostMcpServers", ["botId": .string(botId), "enabled": .bool(enabled)])
  }

  private static func tool(_ json: JSONValue) throws -> BotTool {
    guard let tool = json["tool"].flatMap(BotTool.init) else { throw RPCError(code: "bad_response", message: "", data: nil) }
    return tool
  }
}
