import Foundation

/// Why `agentSession.create` opened no chat (agent-session-definitive-refusal.ts).
public enum ChatCreateFailure: Error, Sendable, Equatable {
  /// It may have opened, so it must not be asked for again unseen; the host's words, if any.
  case unconfirmed(String?)
  /// Nothing opened; the host's words, its reason code and the refusal itself.
  case refused(message: String, reason: String?, ChatWriteRefusal? = nil)

  init(code: String, message: String, reason: String?, details: JSONValue? = nil, beforeCommit: Bool) {
    let admission =
      switch code {
      case "agent_session_conflict", "agent_session_ownership_unknown": reason == "conversationHeldElsewhere"
      case "agent_session_identity_required":
        ["transcriptNotFound", "transcriptUnreadable", "recordMissing"].contains(reason)
      case "agent_session_operation_invalid":
        [
          "workerTaskOpen", "savedConversationMissing", "conversationCleared", "rewindUnconfirmed", "turnActive",
          "launchFolderMissing",
        ].contains(reason)
      default: false
      }
    let definitive = ["structured_agent_session_unsupported", "method_not_found"].contains(code) || (admission && beforeCommit)
    self = definitive || !message.isEmpty && code == "invalid_argument" ? 
      .refused(message: message, reason: reason, details.map { ChatWriteRefusal(code: code, message: message, details: $0, write: .send) })
      : .unconfirmed(message.isEmpty ? nil : message)
  }
}

/// The conversation a terminal's agent CLI holds, as the host's status names it.
public struct TerminalConversation: Sendable, Equatable {
  public let handle: String
  public let agent: String
  public let sessionId: String
  public let paneKey: String

  /// The chat agents that can take over each CLI's conversations, best first
  /// (structured-agent-cli-conversation-adoption.ts).
  static let adopters: [String: [String]] = [
    "antigravity": ["antigravity"], "claude": ["claude"], "codex": ["codex"], "copilot": ["copilot"], "droid": ["droid"],
    "dsh": ["dsh"], "grok": ["grok"], "hermes": ["hermes"], "kimi": ["kimi"], "omp": ["omp"], "opencode": ["opencode"],
    "opencode2": ["opencode2", "opencode"], "pi": ["pi"],
  ]

  init?(tab: JSONValue) {
    let status = tab["agentStatus"]
    // A worker still owing its task keeps its terminal.
    if let dispatch = status?["orchestration"], dispatch != .null,
      !["completed", "failed", "circuit_broken"].contains(dispatch["dispatchStatus"]?.stringValue)
    {
      return nil
    }
    guard let handle = tab["terminal"]?.stringValue, !handle.isEmpty, let agent = status?["agentType"]?.stringValue,
      Self.adopters[agent] != nil, let id = status?["providerSession"]?["id"]?.stringValue, !id.isEmpty,
      let paneKey = status?["paneKey"]?.stringValue, !paneKey.isEmpty
    else { return nil }
    self.handle = handle
    self.agent = agent
    sessionId = id
    self.paneKey = paneKey
  }

  /// The host lets a phone move this conversation into a chat.
  public func canContinueInChat(_ status: HostStatus?) -> Bool {
    guard let status, status.supports(HostCapability.terminalToChat), status.supports(HostCapability.resumeConversation) else {
      return false
    }
    return agent != "copilot" || status.supports(HostCapability.resumeCopilot)
  }

  enum Holder: Equatable {
    /// The agent quit: the terminal is only a shell and stays.
    case shell
    /// Continuing stops the pane's agent.
    case agent
    case other(String)
    case unknown
  }

  /// What `terminal.inspectProcess` proves the pane runs. Work the host can't name closes nothing.
  func holder(_ inspection: JSONValue) -> Holder {
    if inspection["verdict"]?.stringValue == "unverifiable" { return .unknown }
    let evidence =
      inspection["childProcessEvidence"]?.stringValue
      ?? (inspection["hasChildProcesses"]?.boolValue == true ? "children" : "no-children")
    if evidence == "unverifiable" { return .unknown }
    guard evidence == "children" else { return .shell }
    guard let process = inspection["foregroundProcess"]?.stringValue, !process.isEmpty else { return .unknown }
    let running = Self.agent(process: process)
    let shares = running.map { running in
      running == agent || Self.adopters.values.contains { $0.contains(running) && $0.contains(agent) }
    }
    return shares == true ? .agent : .other(process)
  }

  /// The agent a process name belongs to, among those whose conversations move (agent-process-recognition.ts).
  static func agent(process: String) -> String? {
    var name = process.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map { $0.lowercased() } ?? ""
    for suffix in [".exe", ".cmd", ".bat", ".ps1"] where name.hasSuffix(suffix) { name.removeLast(suffix.count) }
    if name.hasPrefix("codex-") { return "codex" }
    let aliases = ["agy": "antigravity", "claude-agent-teams": "claude"]
    return aliases[name] ?? (adopters[name] != nil ? name : nil)
  }
}

public enum ContinueInChatFailure: Error, Sendable, Equatable {
  case uncheckable
  case otherJob(String)
  case terminalChanged
  case agentUnavailable
  case workerTaskOpen
  case unconfirmed
  /// The host's words or its refusal, if any. `closed`: the terminal is gone and its conversation is in the agent history.
  case failed(String, closed: Bool, ChatWriteRefusal? = nil)
}

extension HostAPI {
  /// "Continue in chat" (mobile-terminal-chat-continuation.ts): the terminal's conversation as a chat, whose session id
  /// it returns. A pane running only that agent closes first; one whose agent quit stays.
  /// `current` reads the tab again right before it would be closed; `close` closes it and says whether it went.
  public func continueInChat(
    _ source: TerminalConversation, tab: SessionTab, worktreeId: String, status: HostStatus?,
    current: () async -> SessionTab?, close: () async -> Bool
  ) async throws -> String {
    let selector = "id:\(worktreeId)"
    switch await holder(of: source) {
    case .unknown: throw ContinueInChatFailure.uncheckable
    case .other(let process): throw ContinueInChatFailure.otherJob(process)
    case .shell:
      let agent = try await admittedAgent(source, worktree: selector, closes: false)
      return try await adopt(source, agent: agent, tab: tab, worktreeId: worktreeId, status: status, closed: false)
    case .agent:
      let agent = try await admittedAgent(source, worktree: selector, closes: true)
      // That took a round trip: only this conversation's agent may be stopped.
      guard await holder(of: source) == .agent, await current()?.conversation == source else {
        throw ContinueInChatFailure.terminalChanged
      }
      // Asked before the close, so the host is already watching when the pane goes.
      async let exited: JSONValue? = try? await connection.request(
        "terminal.wait", ["terminal": .string(source.handle), "for": "exit", "timeoutMs": 10_000], timeout: .seconds(12))
      guard await close() else { throw ContinueInChatFailure.failed("", closed: false) }
      _ = await exited
      return try await adopt(source, agent: agent, tab: tab, worktreeId: worktreeId, status: status, closed: true)
    }
  }

  private func holder(of source: TerminalConversation) async -> TerminalConversation.Holder {
    let inspection = try? await connection.request(
      "terminal.inspectProcess", ["terminal": .string(source.handle), "scanChildProcesses": true], timeout: .seconds(5))
    guard let inspection, inspection.objectValue != nil else { return .unknown }
    return source.holder(inspection["process"] ?? inspection)
  }

  /// The first chat agent the host admits for the conversation, asked before anything closes.
  private func admittedAgent(_ source: TerminalConversation, worktree selector: String, closes: Bool) async throws -> String {
    var resume: [String: JSONValue] = ["providerSessionId": .string(source.sessionId)]
    if closes { resume["closingPaneKeys"] = [.string(source.paneKey)] }
    for agent in TerminalConversation.adopters[source.agent] ?? [] {
      do {
        let support = try await connection.request(
          "agentSession.createSupport",
          ["worktree": .string(selector), "agent": .string(agent), "resumeFrom": .object(resume)], timeout: .seconds(35))
        if support["supported"]?.boolValue == true { return agent }
      } catch let error as RPCError {
        let refusal = error.data?["refusal"]
        guard let code = refusal?["code"]?.stringValue else { throw ContinueInChatFailure.failed(error.message, closed: false) }
        // About this agent, not the conversation: the next may do.
        if code == "structured_agent_session_unsupported" { continue }
        if refusal?["details"]?["reason"]?.stringValue == "workerTaskOpen" { throw ContinueInChatFailure.workerTaskOpen }
        throw ContinueInChatFailure.failed(error.message, closed: false, ChatWriteRefusal(named: error))
      } catch {
        throw ContinueInChatFailure.failed("", closed: false)
      }
    }
    throw ContinueInChatFailure.agentUnavailable
  }

  private func adopt(
    _ source: TerminalConversation, agent: String, tab: SessionTab, worktreeId: String, status: HostStatus?, closed: Bool
  ) async throws -> String {
    var resume: [String: JSONValue] = ["providerSessionId": .string(source.sessionId)]
    if !closed, status?.supports(HostCapability.terminalSource) == true {
      resume["cliSource"] = ["workspaceId": .string(worktreeId), "paneKey": .string(source.paneKey)]
    }
    let after = status?.supports(HostCapability.chatPlacement) == true ? tab.parentTabId : nil
    let selector = "id:\(worktreeId)"
    do {
      do {
        return try await createChat(agent: agent, worktree: selector, resumeFrom: .object(resume), after: after)
      } catch ChatCreateFailure.refused(_, reason: "transcriptNotFound", _) where closed {
        // The terminal never saved anything to take over: a fresh chat rather than neither.
        do {
          return try await createChat(agent: agent, worktree: selector, after: after)
        } catch ChatCreateFailure.refused(let message, _, let refusal) {
          throw ContinueInChatFailure.failed(message, closed: false, refusal)
        }
      }
    } catch ChatCreateFailure.refused(let message, let reason, let refusal) {
      throw reason == "workerTaskOpen" ? ContinueInChatFailure.workerTaskOpen : .failed(message, closed: closed, refusal)
    } catch ChatCreateFailure.unconfirmed {
      throw ContinueInChatFailure.unconfirmed
    }
  }

  /// "Continue in terminal": the chat's agent CLI in a new terminal, on a copy of the conversation. The chat stays.
  /// Returns the new tab's pane key, and whether the desktop failed to show the tab.
  public func continueInTerminal(sessionId: String, tabId: String, worktree selector: String) async throws -> (
    paneKey: String?, hidden: Bool
  ) {
    let reply = try await connection.request(
      "session.tabs.createTerminal",
      [
        "worktree": .string(selector), "sourceChatFork": ["sessionId": .string(sessionId)], "afterTabId": .string(tabId),
        "clientMutationId": .string("chat-fork:" + UUID().uuidString.lowercased()),
      ], timeout: .seconds(35))
    let tab = reply["tab"]
    let parent = tab?["parentTabId"]?.stringValue
    let leaf = tab?["leafId"]?.stringValue
    return (
      parent.flatMap { parent in leaf.map { "\(parent):\($0)" } } ?? tab?["id"]?.stringValue.map { "\($0):" },
      reply["warning"]?.stringValue == "desktop-tab-not-shown"
    )
  }

  /// The agents whose conversations can be copied into a CLI (agent-resume-argv.ts).
  public static let forkingAgents: Set<String> = ["claude", "codex", "grok", "pi", "opencode", "opencode2", "omp"]
}
