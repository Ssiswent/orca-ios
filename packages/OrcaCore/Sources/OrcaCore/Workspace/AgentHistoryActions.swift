import Foundation

/// Why a past session can't be picked up from here (agent-history-resume-target.ts).
public enum AgentHistoryTargetRefusal: Error, Sendable, Equatable {
  /// The workspace belongs to another Orca server.
  case runtimeHosted
  /// The conversation is on another computer than the workspaces that could take it.
  case differentHost
  case noWorkspace
}

/// The prompts the host wrote from a past session. No `focused`: there is nothing to hand off.
public struct SessionHandoffPrompts: Sendable, Equatable {
  /// The session's latest status.
  public var focused: String
  /// A pointer to the whole saved transcript; nil when the new agent couldn't read it.
  public var full: String?
}

/// Chats a desktop restart cut off, and how many it couldn't carry on.
public struct RestartOffer: Sendable, Equatable {
  public var count: Int
  public var failedCount: Int
}

extension AgentHistorySession {
  /// Its chat is a bot's seat in a group, answered in the group's room and never in a terminal.
  public var isGroupMember: Bool { structuredSessionId?.hasPrefix("bot-group-member-") == true }

  /// The live workspace that picks this session up: its own, else the one the list was opened from. Either must
  /// run on the computer that holds the transcript.
  public func resumeTarget(worktrees: [Worktree], repos: [Repo], activeWorktreeId: String?) throws -> Worktree {
    let host = { (worktree: Worktree) -> String in
      if let id = worktree.hostId, !id.isEmpty { return id }
      let repo = repos.first { $0.id == worktree.repoId }
      if let id = repo?.executionHostId, !id.isEmpty { return id }
      if let connection = repo?.connectionId, !connection.isEmpty {
        return "ssh:" + (connection.addingPercentEncoding(withAllowedCharacters: .encodeURIComponent) ?? connection)
      }
      return "local"
    }
    let live = worktrees.filter { !$0.isArchived }
    let active = live.first { $0.id == activeWorktreeId }
    let candidates = [ownWorkspace(in: live.filter { executionHostId == nil || host($0) == executionHostId }), active]
      .compactMap { $0 }
    var refusal: AgentHistoryTargetRefusal?
    for candidate in candidates {
      let hostId = host(candidate)
      if hostId.hasPrefix("runtime:") {
        refusal = refusal ?? .runtimeHosted
      } else if hostId == executionHostId ?? "local" {
        return candidate
      } else {
        refusal = refusal ?? .differentHost
      }
    }
    throw refusal ?? .noWorkspace
  }

  /// The workspace its chat is in, else the one whose folder holds the session's, closest first.
  private func ownWorkspace(in worktrees: [Worktree]) -> Worktree? {
    if let structuredWorkspaceId, let recorded = worktrees.first(where: { $0.id == structuredWorkspaceId }) {
      return recorded
    }
    let folders = ([cwd].compactMap { $0 } + cwdAliases).map(Self.normalizedPath)
    var best: (worktree: Worktree, rest: Int)?
    for worktree in worktrees where !worktree.path.isEmpty {
      for root in AgentHistoryScope.workspacePaths(worktree, worktrees: worktrees).map(Self.normalizedPath) {
        for folder in folders where folder == root || folder.hasPrefix(root == "/" ? root : root + "/") {
          let rest = folder.count - root.count
          if best.map({ rest < $0.rest }) ?? true { best = (worktree, rest) }
        }
      }
    }
    return best?.worktree
  }

  /// Forward slashes, composed, no trailing slash.
  public static func normalizedPath(_ path: String) -> String {
    var path = path.replacingOccurrences(of: "\\", with: "/").precomposedStringWithCanonicalMapping
    while path.count > 1, path.hasSuffix("/") { path.removeLast() }
    return path
  }

  /// The host's resume line with its settings applied: the command and arguments the user set for the agent, and
  /// the Codex home the host moved the conversation to. A Windows line is sent as the host wrote it.
  func resumeLine(posix: Bool, command: String?, arguments: String?, codexHome: String?, movesCodexHome: Bool) -> String {
    guard posix else { return resumeCommand }
    let quoted = #"(?:'(?:[^']|'\\'')*'|\S+)"#
    guard
      let parts = try? NSRegularExpression(
        pattern: "^(cd \(quoted) && )?((?:[A-Z_]+=\(quoted) )*)(\\S+)(.*)$", options: .dotMatchesLineSeparators
      ).firstMatch(in: resumeCommand, range: NSRange(resumeCommand.startIndex..., in: resumeCommand))
    else { return resumeCommand }
    let part = { (index: Int) in Range(parts.range(at: index), in: resumeCommand).map { String(resumeCommand[$0]) } ?? "" }
    var environment = part(2)
    if movesCodexHome {
      environment = codexHome.map { "CODEX_HOME='" + $0.replacingOccurrences(of: "'", with: "'\\''") + "' " } ?? ""
    }
    var program = part(3)
    // These start through a subcommand, so a replacement or an argument has no safe place in the line.
    if !["rovo", "opencode2", "kiro"].contains(agent) {
      if let command = command?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty { program = command }
      // Codex restores the thread's own permissions; the launch flags would undo a change made inside it.
      if agent != "codex", let arguments = arguments?.trimmingCharacters(in: .whitespacesAndNewlines), !arguments.isEmpty {
        program += " " + arguments
      }
    }
    return part(1) + environment + program + part(4)
  }

  /// A Codex home the host must ready first: the old shared one, or a local account's own.
  var needsCodexHome: Bool {
    guard agent == "codex", let codexHome else { return false }
    let parts = codexHome.split(whereSeparator: { $0 == "/" || $0 == "\\" })
    guard parts.last == "home", parts.count >= 2 else { return false }
    if parts[parts.count - 2] == "codex-runtime-home" { return true }
    return parts.count >= 3 && parts[parts.count - 3] == "codex-accounts" && (executionHostId ?? "local") == "local"
  }
}

extension CharacterSet {
  fileprivate static let encodeURIComponent = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
}

public enum ReopenChatFailure: Error, Sendable, Equatable {
  /// Nothing happened on the host, so the conversation may still be resumed in a terminal.
  case unsupported
  case gone, unreachable
  /// Its workspace is gone, or the whole project with it.
  case worktreeRemoved, folderRemoved, projectRemoved
}

extension HostAPI {
  /// Asks the host to write a new agent's first prompt from a past session (`aiVault.prepareSessionHandoffPrompt`).
  /// Nil when the session has nothing to hand off.
  public func sessionHandoffPrompts(_ session: AgentHistorySession) async throws -> SessionHandoffPrompts? {
    var params: [String: JSONValue] = [
      "agent": .string(session.agent), "filePath": .string(session.filePath), "title": .string(session.title),
      "cwd": session.cwd.map(JSONValue.string) ?? .null,
      "lastUserPrompt": session.lastUserPrompt.map(JSONValue.string) ?? .null,
      "previewMessages": .array(
        session.previewMessages.suffix(200).map { ["role": .string($0.role), "text": .string($0.text)] }),
    ]
    if !session.sessionId.isEmpty { params["sessionId"] = .string(session.sessionId) }
    let reply = try await connection.request(
      "aiVault.prepareSessionHandoffPrompt", .object(params), timeout: .seconds(35))
    guard let focused = reply["focused"]?.stringValue, !focused.isEmpty else { return nil }
    return SessionHandoffPrompts(focused: focused, full: reply["full"]?.stringValue)
  }

  /// The room a group member's chat is answered in, now or before it left; nil when no group has it.
  public func groupRoom(ofSession sessionId: String) async throws -> (group: BotGroup, threadId: String?)? {
    let reply = try await connection.request("bots.groups.list", [:])
    guard let room = Self.groupRoom(ofSession: sessionId, in: reply),
      let group = try BotGroupListing(reply).groups.first(where: { $0.id == room.groupId })
    else { return nil }
    return (group, room.threadId)
  }

  static func groupRoom(ofSession sessionId: String, in reply: JSONValue) -> BotGroupRoom? {
    let holds = { (room: JSONValue) -> Bool in
      (room["members"]?.arrayValue ?? []).contains { $0["sessionId"]?.stringValue == sessionId }
        || (room["formerSessionIds"]?.arrayValue ?? []).contains { $0.stringValue == sessionId }
    }
    for group in reply["groups"]?.arrayValue ?? [] {
      guard let id = group["id"]?.stringValue else { continue }
      if holds(group) { return BotGroupRoom(groupId: id) }
      if let thread = group["threads"]?.arrayValue?.first(where: holds) {
        return BotGroupRoom(groupId: id, threadId: thread["id"]?.stringValue)
      }
    }
    return nil
  }

  /// Brings a chat back as a tab, wherever it is on the host (`agentSession.reveal`). `link` is the thread a bot
  /// link named, which the host checks still leads to this chat.
  public func revealChat(sessionId: String, link: JSONValue? = nil) async throws -> (worktreeId: String, sessionId: String) {
    let failure = { (code: String?, details: JSONValue?) -> ReopenChatFailure in
      switch code {
      case "invalid_argument", "method_not_found", "forbidden", "structured_agent_session_unsupported",
        "runtime_compat_block":
        .unsupported
      case "agent_session_workspace_removed":
        switch details?["workspaceKind"]?.stringValue {
        case "project": .projectRemoved
        case "folder": .folderRemoved
        default: .worktreeRemoved
        }
      case "agent_session_identity_required": .gone
      default: .unreachable
      }
    }
    let reply: JSONValue
    do {
      var params: [String: JSONValue] = ["sessionId": .string(sessionId), "navigation": "caller"]
      if let link { params["botLinkTarget"] = link }
      reply = try await connection.request("agentSession.reveal", .object(params), timeout: .seconds(15))
    } catch let error as RPCError {
      throw failure(error.code, error.data)
    } catch is ConnectionError {
      throw ReopenChatFailure.unreachable
    }
    guard reply["ok"]?.boolValue == true, let worktreeId = reply["workspaceId"]?.stringValue else {
      throw failure(reply["refusal"]?["code"]?.stringValue, reply["refusal"]?["details"])
    }
    return (worktreeId, reply["sessionId"]?.stringValue ?? sessionId)
  }

  /// Continues a past session in a new terminal of `worktree` and returns the pane it runs in. The host is asked
  /// first: it refuses a conversation a chat holds, and readies a moved Codex home. `mutationId` stays the same
  /// across retries of one resume, so a lost reply doesn't open two terminals.
  public func resumeInTerminal(_ session: AgentHistorySession, worktree: Worktree, posix: Bool, mutationId: String)
    async throws -> String?
  {
    let timeout = Duration.seconds(30)
    var request: [String: JSONValue] = [
      "agent": .string(session.agent), "filePath": .string(session.filePath),
      "codexHome": session.needsCodexHome ? session.codexHome.map(JSONValue.string) ?? .null : .null,
    ]
    if !session.sessionId.isEmpty { request["sessionId"] = .string(session.sessionId) }
    if let host = session.executionHostId { request["executionHostId"] = .string(host) }
    var prepared = JSONValue.null
    do {
      prepared = try await connection.request("aiVault.prepareSessionResume", .object(request), timeout: timeout)
    } catch let error as RPCError
      where error.code == "method_not_found"
      || (error.code == "forbidden" && error.message.hasSuffix("is not available to mobile clients"))
    {
      // An older host has nothing to prepare.
    }
    let settings = (try? await connection.request("settings.get", nil, timeout: timeout))?["settings"]
    let realHome = prepared["useRealCodexHome"]?.boolValue == true
    let otherHome = prepared["substituteCodexHome"]?.stringValue
    let moves = session.needsCodexHome && (realHome || otherHome != nil)
    let home = moves ? (realHome ? nil : otherHome) : session.codexHome
    let line = session.resumeLine(
      posix: posix,
      command: settings?["agentCmdOverrides"]?[session.agent]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        ?? prepared["installedAgentCommand"]?.stringValue,
      arguments: settings?["agentDefaultArgs"]?[session.agent]?.stringValue, codexHome: home, movesCodexHome: moves)
    var create: [String: JSONValue] = [
      "worktree": .string(worktree.selector), "clientMutationId": .string(mutationId), "activate": false, "select": true,
      "navigation": "caller",
    ]
    if session.agent == "codex", home == nil { create["envToDelete"] = ["CODEX_HOME", "ORCA_CODEX_HOME"] }
    let tab = try await connection.request("session.tabs.createTerminal", .object(create), timeout: timeout)["tab"]
    guard let terminal = tab?["terminal"]?.stringValue else {
      throw RPCError(code: "terminal_create_failed", message: "", data: nil)
    }
    // No `client`: naming one asks for the terminal's input floor, which only a phone watching it holds.
    let sent = try await connection.request(
      "terminal.send", ["terminal": .string(terminal), "text": .string(line), "enter": true], timeout: timeout)
    if sent["send"]?["accepted"]?.boolValue == false {
      throw RPCError(code: "terminal_input_locked", message: "", data: nil)
    }
    return tab.flatMap { tab in
      guard let id = tab["parentTabId"]?.stringValue ?? tab["id"]?.stringValue else { return nil }
      return id + ":" + (tab["leafId"]?.stringValue ?? "")
    }
  }

  /// The chats a restart interrupted that this phone may resume; nil when the host has no such offer.
  public func restartOffer() async -> RestartOffer? {
    guard let reply = try? await connection.request("agentSession.restartResumable", [:]) else { return nil }
    return Self.restartOffer(reply)
  }

  /// Resumes every chat still offered; each one is rechecked by the host, so it can take minutes.
  public func resumeInterruptedChats() async throws -> RestartOffer? {
    let reply = try await connection.request("agentSession.restartContinue", [:], timeout: .seconds(600))
    if let offer = Self.restartOffer(reply) { return offer }
    return await restartOffer()
  }

  private static func restartOffer(_ reply: JSONValue) -> RestartOffer? {
    guard let sessions = reply["sessions"]?.arrayValue else { return nil }
    return RestartOffer(count: sessions.count, failedCount: reply["failed"]?.arrayValue?.count ?? 0)
  }
}
