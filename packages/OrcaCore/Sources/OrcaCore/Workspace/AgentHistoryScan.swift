import Foundation

/// Something a history scan couldn't read, or has to say (`aiVault.listSessions` issue).
public struct AgentHistoryIssue: Sendable, Equatable {
  /// Nil: one transcript the scan skipped.
  public enum Kind: String, Sendable { case host, scope, notice }

  public var kind: Kind?
  public var agent: String
  public var path: String
  public var message: String
  var executionHostId: String?

  init?(_ json: JSONValue) {
    guard let message = json["message"]?.stringValue else { return nil }
    self.message = message
    kind = json["kind"]?.stringValue.map { Kind(rawValue: $0) ?? .notice }
    agent = json["agent"]?.stringValue ?? ""
    path = json["path"]?.stringValue ?? ""
    executionHostId = json["executionHostId"]?.stringValue
  }

  /// The same notice from the same computer, for showing it once and for remembering it was closed.
  public var noticeKey: String { "\(executionHostId ?? "local"):\(kind?.rawValue ?? "notice"):\(message)" }
}

public struct AgentHistoryListing: Sendable, Equatable {
  public var sessions: [AgentHistorySession]
  public var issues: [AgentHistoryIssue]

  /// Why there is nothing to list: a computer the scan couldn't reach.
  public var blockingIssue: AgentHistoryIssue? {
    sessions.isEmpty ? issues.first { $0.kind == .host } : nil
  }

  public var notices: [AgentHistoryIssue] {
    var seen = Set([blockingIssue?.noticeKey].compactMap { $0 })
    return issues.filter { $0.kind != nil && seen.insert($0.noticeKey).inserted }
  }

  public var skipped: [AgentHistoryIssue] { issues.filter { $0.kind == nil } }

  /// The skipped transcripts as one closable notice; another set brings it back.
  public var skippedKey: String {
    "skipped:" + skipped.map { "\($0.noticeKey):\($0.agent):\($0.path)" }.joined(separator: "|")
  }
}

/// Where a project is set up on the host (`projectHostSetup.list`), for the Project scope.
public struct AgentHistoryProjectSetup: Sendable, Equatable {
  var projectId: String?
  var repoId: String
  var path: String

  init?(_ json: JSONValue) {
    guard let repoId = json["repoId"]?.stringValue else { return nil }
    self.repoId = repoId
    projectId = json["projectId"]?.stringValue
    path = json["path"]?.stringValue ?? ""
  }

  static func projectKey(_ projectId: String?, repoId: String) -> String {
    guard let projectId, !projectId.isEmpty else { return "repo:" + repoId }
    return projectId.hasPrefix("repo:") ? projectId : "project:" + projectId
  }

  var projectKey: String { Self.projectKey(projectId, repoId: repoId) }
}

public enum AgentHistoryScope {
  /// The most folders a host accepts in one scan.
  static let maxPaths = 64

  /// Folders whose sessions belong to a workspace: its own, and where it was before a move or rename unless
  /// another workspace is there now.
  public static func workspacePaths(_ workspace: Worktree, worktrees: [Worktree]) -> [String] {
    var folders = Folders(claimedBy: worktrees.filter { $0.id != workspace.id })
    folders.add(workspace.path)
    folders.addPrior(of: workspace)
    return folders.paths
  }

  /// Those, and every workspace and setup of its project.
  public static func projectPaths(
    _ workspace: Worktree, worktrees: [Worktree], repos: [Repo], setups: [AgentHistoryProjectSetup]
  ) -> [String] {
    var folders = Folders(claimedBy: worktrees.filter { $0.id != workspace.id })
    folders.add(workspace.path)
    folders.addPrior(of: workspace)
    let project = AgentHistoryProjectSetup.projectKey(
      setups.first { $0.repoId == workspace.repoId }?.projectId, repoId: workspace.repoId)
    let ofProject = setups.filter { $0.projectKey == project }
    let repoIds = Set(ofProject.map(\.repoId)).union([workspace.repoId])
    let members = worktrees.filter { repoIds.contains($0.repoId) }
    for member in members { folders.add(member.path) }
    for setup in ofProject { folders.add(setup.path) }
    if let root = repos.first(where: { $0.id == workspace.repoId })?.path { folders.add(root) }
    // Old folders only take spare places, so they never push a live one past the host's cap.
    for member in members { folders.addPrior(of: member, upTo: maxPaths) }
    return folders.paths
  }

  private struct Folders {
    private(set) var paths: [String] = []
    private var seen: Set<String> = []
    private let claimed: Set<String>

    init(claimedBy others: [Worktree]) {
      claimed = Set(others.map(\.path).filter(AgentHistoryScope.isAbsolute).map(AgentHistoryScope.comparable))
    }

    mutating func add(_ path: String) {
      let path = path.trimmingCharacters(in: .whitespacesAndNewlines)
      guard AgentHistoryScope.isAbsolute(path), seen.insert(AgentHistoryScope.comparable(path)).inserted else { return }
      paths.append(path)
    }

    mutating func addPrior(of workspace: Worktree, upTo limit: Int = .max) {
      for id in workspace.priorWorktreeIds where paths.count < limit {
        guard let split = id.range(of: "::"), id[..<split.lowerBound] == workspace.repoId else { continue }
        let path = String(id[split.upperBound...]).replacing(/::workspace:[0-9a-f-]{36}$/, with: "")
        if !claimed.contains(AgentHistoryScope.comparable(path)) { add(path) }
      }
    }
  }

  private static func isWindows(_ path: String) -> Bool {
    path.hasPrefix("\\\\") || path.prefixMatch(of: /[A-Za-z]:[\\\/]/) != nil
  }

  private static func isAbsolute(_ path: String) -> Bool { path.hasPrefix("/") || isWindows(path) }

  private static func comparable(_ path: String) -> String {
    let normalized = AgentHistorySession.normalizedPath(path)
    return isWindows(path) ? normalized.lowercased() : normalized
  }

  /// Whether a session ran in one of `paths`; everything is while no path is known.
  public static func contains(_ session: AgentHistorySession, paths: [String]) -> Bool {
    guard !paths.isEmpty else { return true }
    let folders = ([session.cwd].compactMap { $0 } + session.cwdAliases).map(comparable)
    return paths.map(comparable).contains { root in
      folders.contains { $0 == root || $0.hasPrefix(root.hasSuffix("/") ? root : root + "/") }
    }
  }
}

extension AgentHistorySession {
  /// What a live chat is called now, and whether it is a fork.
  public struct ChatName: Sendable, Equatable {
    var name: String?
    var forked: Bool
  }

  /// The names of the chats in `worktrees` by session id.
  public static func chatNames(in worktrees: [Worktree]) -> [String: ChatName] {
    var names: [String: ChatName] = [:]
    for agent in worktrees.lazy.flatMap(\.agents) {
      guard let id = agent.structuredSessionId, agent.conversationName != nil || agent.conversationForked else { continue }
      names[id] = ChatName(name: agent.conversationName, forked: agent.conversationForked)
    }
    return names
  }

  /// The row under its chat's current name.
  public func named(_ names: [String: ChatName]) -> Self {
    guard let chat = structuredSessionId.flatMap({ names[$0] }) else { return self }
    var row = self
    if let name = chat.name, !name.isEmpty { row.title = name }
    if chat.forked { row.forked = true }
    return row
  }

  /// Nil when the host can't count: a Cursor ACP conversation is unreadable on its disk.
  public var knownMessageCount: Int? {
    if agent == "cursor", filePath.contains(/[\\\/]acp-sessions[\\\/][^\\\/]+[\\\/]store\.db$/) { return nil }
    return messageCount
  }

  /// An Antigravity IDE conversation its CLI can't resume, only continue from the transcript.
  public var continuesFromTranscript: Bool {
    guard agent == "antigravity", structuredSessionId == nil else { return false }
    let parts = filePath.split(whereSeparator: { $0 == "/" || $0 == "\\" })
    guard let brain = parts.lastIndex(of: "brain"), brain >= 1 else { return false }
    if parts[brain - 1] == "antigravity-acp" { return true }
    return brain >= 2 && parts[brain - 2] == ".gemini" && ["antigravity-ide", "antigravity"].contains(parts[brain - 1])
  }
}

extension HostAPI {
  /// The host's project setups; empty on a host that doesn't list them.
  public func agentHistoryProjectSetups() async -> [AgentHistoryProjectSetup] {
    let reply = try? await connection.request("projectHostSetup.list", [:])
    return (reply?["setups"]?.arrayValue ?? []).compactMap(AgentHistoryProjectSetup.init)
  }
}
