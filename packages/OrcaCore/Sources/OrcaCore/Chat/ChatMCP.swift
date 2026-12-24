import Foundation
import Observation

/// An MCP server the chat's agent connects (agent-session-mcp.ts).
public struct ChatMCPServer: Sendable, Equatable, Identifiable {
  public enum Status: String, Sendable {
    case connected, pending, failed, disabled, unreported
    case needsAuth = "needs-auth"
    /// Connected only once the chat starts.
    case notStarted = "not-started"
  }

  public var name: String
  public var status: Status
  /// Where the agent found it: `orca`, `claudeai`, `project`, `user`, `local`, `plugin`, `dynamic`….
  public var source: String?
  public var toolCount: Int?
  public var error: String?
  public var canSignIn: Bool
  public var canReconnect: Bool
  public var canToggle: Bool
  /// `removed` or `changed` in Orca since the chat got it; the chat keeps its copy until the next message.
  public var orcaChange: String?
  /// The host's own entry for it, when Orca added it.
  public var orca: Owned?

  public struct Owned: Sendable, Equatable {
    public var id: String
    /// Nil for one a command starts.
    public var url: String?
    /// Orca signs in to it, not the agent.
    public var signsIn: Bool

    init?(_ json: JSONValue?) {
      guard let id = json?["id"]?.stringValue else { return nil }
      self.id = id
      url = json?["url"]?.stringValue
      signsIn = json?["signsIn"]?.boolValue ?? false
    }
  }

  public var id: String { name }
  /// One Orca removed is neither failing nor waiting for a sign-in, only gone after the next message.
  public var shownStatus: Status { orcaChange == "removed" ? .notStarted : status }
  /// claude.ai connectors already sit under a claude.ai heading.
  public var displayName: String {
    let prefix = "claude.ai "
    return source == "claudeai" && name.hasPrefix(prefix) && name.count > prefix.count ? String(name.dropFirst(prefix.count)) : name
  }

  init?(_ json: JSONValue) {
    guard let name = json["name"]?.stringValue else { return nil }
    self.name = name
    status = json["status"]?.stringValue.flatMap(Status.init) ?? .unreported
    source = json["source"]?.stringValue
    toolCount = json["toolCount"]?.intValue
    error = json["error"]?.stringValue
    canSignIn = json["canSignIn"]?.boolValue ?? false
    canReconnect = json["canReconnect"]?.boolValue ?? false
    canToggle = json["canToggle"]?.boolValue ?? false
    orcaChange = json["orcaChange"]?.stringValue
    orca = Owned(json["orca"])
  }
}

/// The chat's MCP servers and what can be done to them, while their sheet is open (use-agent-session-mcp-panel.ts).
@MainActor
@Observable
public final class ChatMCPPanel {
  public enum Phase: Sendable, Equatable {
    case loading, ready
    /// No agent runs; its servers connect when it next starts.
    case notRunning
    case unsupported
    case failed(String?)
  }

  public enum Action: Sendable, Equatable {
    case signIn
    /// The address the browser landed on, for an agent the browser can't reach.
    case finishSignIn(String)
    case reconnect
    case toggle(Bool)
  }

  public struct SignIn: Sendable, Equatable {
    public var server: String
    public var url: URL
    /// The provider's own site finishes it and a reconnect follows; otherwise the agent waits for the browser.
    public var isExternal: Bool

    init?(_ json: JSONValue?) {
      // Providers pass on addresses from server-controlled metadata.
      guard let json, let server = json["server"]?.stringValue, let url = json["url"]?.stringValue.flatMap(URL.init(string:)),
        ["http", "https"].contains(url.scheme?.lowercased())
      else { return nil }
      self.server = server
      self.url = url
      isExternal = json["finish"]?.stringValue == "external"
    }
  }

  public struct Failure: Sendable, Equatable {
    public var server: String
    public var message: String?
    /// A reconnect left it failed: said even when the reason is the same.
    public var stillFailing = false
  }

  /// What a server's row says of its last refused action.
  public enum RowFailure: Sendable, Equatable {
    case signInUnfinished, stillFailing
    case message(String?)
  }

  public func rowFailure(_ server: ChatMCPServer) -> RowFailure? {
    guard let failure, failure.server == server.name else { return nil }
    // The provider refuses a reconnect until its own site finishes the sign-in.
    if signIn?.server == server.name, signIn?.isExternal == true { return .signInUnfinished }
    if failure.stillFailing {
      guard server.shownStatus == .failed else { return nil }
      if failure.message == nil || failure.message == server.error { return .stillFailing }
    }
    // The status line already says why the server failed.
    return failure.message != nil && failure.message == server.error ? nil : .message(failure.message)
  }

  /// How many servers are connected, wait for a sign-in and failed.
  public var counts: (connected: Int, needsSignIn: Int, failed: Int) {
    func count(_ status: ChatMCPServer.Status) -> Int { servers.count { $0.shownStatus == status } }
    return (count(.connected), count(.needsAuth), count(.failed))
  }

  public private(set) var phase: Phase = .loading
  public private(set) var listed: [ChatMCPServer] = []
  /// What Orca's own check found with its servers while no agent runs, by their ids.
  private var problems: [String: ToolProblem] = [:]
  /// The action in flight, one at a time.
  public private(set) var pending: (server: String, action: Action)?
  public private(set) var signIn: SignIn?
  public private(set) var failure: Failure?
  @ObservationIgnored public var onOpenURL: ((URL) -> Void)?

  @ObservationIgnored private let request: (JSONValue) async throws -> JSONValue
  @ObservationIgnored private var polling: Task<Void, Never>?
  @ObservationIgnored private var isReading = false
  @ObservationIgnored private var readsAgain = false
  /// Moves as each action starts and ends, so a read that overlapped one can't show older state.
  @ObservationIgnored private var actions = 0
  @ObservationIgnored private var isClosed = false

  /// The agent and the host that check Orca's servers before the agent starts; nil where the host can't.
  public struct Checker: Sendable {
    var api: HostAPI
    var agent: String
  }

  @ObservationIgnored private let checker: Checker?
  @ObservationIgnored private var checked: (ids: [String], requestId: String, task: Task<Void, Never>)?

  init(checker: Checker? = nil, request: @escaping (JSONValue) async throws -> JSONValue) {
    self.checker = checker
    self.request = request
  }

  /// The check signs in as Claude Code or Codex, so only their chats take its word on a sign-in, and never for
  /// a server Orca itself signs in to.
  public var servers: [ChatMCPServer] {
    guard !problems.isEmpty else { return listed }
    let checksSignIn = ["claude", "codex"].contains(checker?.agent)
    return listed.map { server in
      guard server.status == .notStarted, let orca = server.orca, let problem = problems[orca.id] else { return server }
      var server = server
      switch problem.kind {
      case .failed: server.status = .failed
      case .signIn where checksSignIn && !orca.signsIn: server.status = .needsAuth
      default: break
      }
      return server
    }
  }

  /// Orca signs in to its own servers from here; the sheet needs the host's entry for that.
  public var signsInWithOrca: Bool { checker != nil }

  /// Looks at Orca's servers before the agent does, once for each set of them.
  private func check() {
    let ids = listed.compactMap { $0.status == .notStarted ? $0.orca?.id : nil }.sorted()
    guard let checker, !isClosed, checked?.ids != ids else { return }
    endCheck()
    problems = [:]
    guard !ids.isEmpty else { return }
    let requestId = UUID().uuidString
    let agent = ["claude", "codex"].contains(checker.agent) ? checker.agent : nil
    checked = (
      ids, requestId,
      Task { [weak self] in
        // A check that can't run leaves the rows as the host listed them.
        guard let found = try? await checker.api.mcpServerProblems(ids: ids, agent: agent, requestId: requestId), !Task.isCancelled
        else { return }
        self?.problems = found
      }
    )
  }

  private func endCheck() {
    guard let checked, let checker else { return }
    self.checked = nil
    checked.task.cancel()
    Task { _ = try? await checker.api.connection.request("mcpServers.cancelProblems", ["requestId": .string(checked.requestId)]) }
  }

  /// After Orca signed in to one of its servers.
  public func checkAgain() async {
    endCheck()
    await read()
  }

  /// Orca's servers first, the others in the order the agent listed them.
  public var groups: [(source: String?, servers: [ChatMCPServer])] {
    var groups: [(source: String?, servers: [ChatMCPServer])] = []
    for server in servers {
      if let index = groups.firstIndex(where: { $0.source == server.source }) {
        groups[index].servers.append(server)
      } else {
        groups.append((server.source, [server]))
      }
    }
    return groups.filter { $0.source == "orca" } + groups.filter { $0.source != "orca" }
  }

  public func read() async {
    guard !isReading else {
      readsAgain = true
      return
    }
    isReading = true
    defer { isReading = false }
    repeat {
      readsAgain = false
      let started = actions
      let reply = try? await request(["action": "status"])
      if actions == started { apply(reply, to: nil) }
    } while readsAgain && !isClosed
  }

  public func run(_ action: Action, on server: String) async {
    guard pending == nil else { return }
    var operation: [String: JSONValue] = ["server": .string(server)]
    switch action {
    case .signIn: operation["action"] = "signIn"
    case .finishSignIn(let address):
      operation["action"] = "finishSignIn"
      operation["callbackUrl"] = .string(address)
    case .reconnect: operation["action"] = "reconnect"
    case .toggle(let on):
      operation["action"] = "toggle"
      operation["enabled"] = .bool(on)
    }
    actions += 1
    pending = (server, action)
    failure = nil
    let reply = try? await request(.object(operation))
    actions += 1
    pending = nil
    // A sheet closed while the request ran must not open a browser.
    if !isClosed, let signIn = SignIn(reply?["signIn"]) { onOpenURL?(signIn.url) }
    apply(reply, to: server)
    if action == .reconnect, checker != nil {
      if reply?["status"]?.stringValue == "failed" {
        if failure?.message != nil { failure?.stillFailing = true }
      } else if listed.contains(where: { $0.name == server && $0.status == .failed }) {
        failure = Failure(server: server, message: nil, stillFailing: true)
      }
    }
    // Agents refuse an action that half happened; this shows where it ended up.
    if failure != nil { await read() }
  }

  public func dismissSignIn() {
    signIn = nil
    failure = nil
    poll()
  }

  public func close() {
    isClosed = true
    polling?.cancel()
    endCheck()
  }

  func apply(_ reply: JSONValue?, to server: String?) {
    defer {
      poll()
      check()
    }
    let found = (reply?["servers"]?.arrayValue ?? []).compactMap(ChatMCPServer.init)
    switch reply?["status"]?.stringValue {
    case "ok":
      phase = .ready
      listed = found
      if let begun = SignIn(reply?["signIn"]) {
        signIn = begun
        pollStart = nil
      } else if let waiting = signIn, !found.contains(where: { $0.name == waiting.server && $0.status != .connected }) {
        signIn = nil
      }
    case "not-running":
      phase = .notRunning
      listed = found
      signIn = nil
    case "unsupported":
      phase = .unsupported
      listed = []
      signIn = nil
    default:
      let message = reply?["message"]?.stringValue
      if let server {
        failure = Failure(server: server, message: message)
      } else if signIn == nil {
        // A failed look at a sign-in under way keeps the list and the sign-in.
        phase = .failed(message)
      }
    }
  }

  /// Nothing says when a sign-in finishes or a server settles, so it is read again, less and less often, for the
  /// five minutes agents wait.
  private func poll() {
    polling?.cancel()
    polling = nil
    let waitsForBrowser = signIn?.isExternal == false
    guard !isClosed, waitsForBrowser || servers.contains(where: { $0.status == .pending }) else {
      pollStart = nil
      return
    }
    if pollStart == nil { pollStart = Date() }
    guard let pollStart, Date().timeIntervalSince(pollStart) < 300 else {
      if waitsForBrowser { signIn = nil }
      return
    }
    let delay = min(2 * pow(1.5, Date().timeIntervalSince(pollStart) / 6), 15)
    polling = Task { [weak self] in
      guard (try? await Task.sleep(for: .seconds(delay))) != nil, let self else { return }
      if self.pending == nil { await self.read() } else { self.poll() }
    }
  }

  @ObservationIgnored private var pollStart: Date?
}

/// `/usage`: the limits of the account this chat runs on (agent-session-account-usage.ts).
public enum ChatAccountUsage: Sendable, Equatable {
  public enum Account: Sendable, Equatable {
    case named(String)
    case system(email: String?)
    /// A managed account with neither name nor email.
    case managed
    case shared
    case signedOut
    case unknown
    case apiKey, geminiKey, googlePlatform
    case geminiEnterprise(String?)
  }

  case ok(account: Account, usage: ProviderUsage)
  /// `codexVersion` or `apiKeyAuth`.
  case unsupported(String)
  case failed

  init(_ json: JSONValue?) {
    switch json?["status"]?.stringValue {
    case "ok":
      guard let usage = ProviderUsage(json?["rateLimits"]) else {
        self = .failed
        return
      }
      self = .ok(account: Account(json?["account"]), usage: usage)
    case "unsupported": self = .unsupported(json?["reason"]?.stringValue ?? "")
    default: self = .failed
    }
  }
}

extension ChatAccountUsage.Account {
  init(_ json: JSONValue?) {
    let email = json?["email"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    let name = json?["displayName"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    // A name the person gave the account, with the address it signs in with.
    let label = name.map { name in email.map { $0 == name ? name : "\(name) (\($0))" } ?? name } ?? email
    self =
      switch json?["kind"]?.stringValue {
      case "managed": label.map { .named($0) } ?? .managed
      case "system": .system(email: email)
      case "shared": email.map { .named($0) } ?? .shared
      case "billing":
        switch json?["method"]?.stringValue {
        case "apiKey": .apiKey
        case "gemini-api-key": .geminiKey
        case "agent-platform": .googlePlatform
        case "oauth-business": .geminiEnterprise(label)
        default: .unknown
        }
      default: json?["reason"]?.stringValue == "signedOut" ? .signedOut : .unknown
      }
  }
}

extension ChatSessionModel {
  public func mcpPanel() -> ChatMCPPanel {
    let api = api
    let sessionId = sessionId
    let checker = capabilities.contains(HostCapability.mcpServers) ? ChatMCPPanel.Checker(api: api, agent: agent ?? "") : nil
    return ChatMCPPanel(checker: checker) { operation in
      try await api.connection.request(
        "agentSession.mcp", ["sessionId": .string(sessionId), "operation": operation], timeout: .seconds(90))
    }
  }

  /// The host gives the agent 40 seconds to answer.
  public func accountUsage() async -> ChatAccountUsage {
    ChatAccountUsage(
      try? await api.connection.request("agentSession.accountUsage", ["sessionId": .string(sessionId)], timeout: .seconds(45)))
  }
}
