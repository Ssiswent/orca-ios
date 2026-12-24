import Foundation

/// What `agent.launchReplay` answered: where the agent runs, and what became of its prompt.
public struct AgentLaunchResult: Sendable, Equatable {
  public var worktreeId: String
  /// The chat it opened; nil for a terminal.
  public var sessionId: String?
  public var paneKey: String?
  /// False when the agent runs without its prompt. A missing receipt counts as not delivered.
  public var promptDelivered: Bool
  /// What the user should read first: a partial failure, or why a terminal opened instead of a chat.
  public var notice: String?

  init(_ json: JSONValue) throws {
    guard let outcome = json["outcome"], let worktreeId = json["worktreeId"]?.stringValue else {
      throw AgentLaunchFailure.unconfirmed(nil)
    }
    self.worktreeId = worktreeId
    sessionId = outcome["kind"]?.stringValue == "structured" ? outcome["sessionId"]?.stringValue : nil
    paneKey = outcome["paneKey"]?.stringValue
    let delivery = json["prompt"]?["outcome"]?.stringValue
    promptDelivered = delivery != nil && delivery != "not-delivered"
    let text = [json["warning"]?.stringValue, Self.chatFallbackReason(json)].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
      .joined(separator: " ")
    notice = text.isEmpty ? nil : text
  }

  /// Why a terminal opened where a chat was asked for.
  static func chatFallbackReason(_ json: JSONValue) -> String? {
    let receipt = json["receipt"]
    guard receipt?["mode"]?.stringValue == "terminal", receipt?["preferred"]?.stringValue == "structured",
      receipt?["reason"]?.stringValue != "agent_without_structured_session"
    else { return nil }
    return receipt?["detail"]?.stringValue
  }
}

public enum AgentLaunchFailure: Error, Sendable, Equatable {
  /// The host is too old to start an agent from a phone.
  case unsupported
  /// The agent may be running, so the launch must not be repeated; the host's words, if any.
  case unconfirmed(String?)
  case tabClosed
  /// Nothing started; the host's words.
  case refused(String)

  /// agent-launch-replay-refusal.ts: after a replay, a refusal no longer proves that nothing started.
  init(_ error: RPCError, replayed: Bool) {
    switch error.code {
    case "method_not_found", "forbidden", "agent_launch_replay_unsupported":
      self = replayed ? .unconfirmed(nil) : .unsupported
    case "agent_session_operation_unknown", "agent_session_operation_expired": self = .unconfirmed(nil)
    case "invalid_argument": self = replayed ? .unconfirmed(error.message) : .refused(error.message)
    case "agent_launch_tab_closed": self = .tabClosed
    default: self = .refused(error.message)
    }
  }
}

/// The ids a launch asks its tab to take, so the tab is known the moment the host lists it, before it answers.
public struct AgentLaunchReservation: Sendable, Equatable {
  public var tabId = UUID().uuidString.lowercased()
  public var leafId = UUID().uuidString.lowercased()
  public var sessionId: String

  public init(agent: String, capabilities: Set<String>) {
    let id = UUID().uuidString.lowercased()
    // Hosts before `launchPlainSessionId` refuse any other spelling.
    sessionId = capabilities.contains(HostCapability.launchPlainSessionId)
      ? id : "\(agent)_\(id.replacingOccurrences(of: "-", with: "_"))"
  }

  public var paneKey: String { "\(tabId):\(leafId)" }

  /// The tab it became, chat or terminal.
  public func tab(in tabs: SessionTabs) -> SessionTab? { tabs.agentTab(sessionId: sessionId, paneKey: paneKey) }
}

extension HostAPI {
  /// Starts an agent in an existing workspace. A lost reply is replayed once under the same operation id, which the
  /// host answers with the first launch's result; still lost, the launch is `unconfirmed` and must not be repeated.
  /// `cwd` outside the workspace makes the host start a terminal rather than a chat. `asChat` is a preference; nil
  /// starts the agent the way its host would. `chatOnly`: refuse rather than start a CLI that isn't installed.
  public func launchAgent(
    _ agent: String, worktree selector: String, prompt: String? = nil, cwd: String? = nil, asChat: Bool? = nil,
    chatOnly: Bool = false, choices: AgentLaunchChoices? = nil, reservation: AgentLaunchReservation? = nil,
    after tabId: String? = nil, source: String = "mobile"
  ) async throws -> AgentLaunchResult {
    var params: [String: JSONValue] = [
      "agent": .string(agent),
      "operationId": .string(AgentSessionMutation.newOperationId()),
      "target": ["kind": "existing", "worktree": .string(selector)],
      "launchSource": .string(source),
    ]
    if let asChat = asChat ?? (choices?.prefersChat == true ? true : nil) {
      params["nativeChatDefault"] = .bool(asChat)
    } else if case .unset = await chatDefaults() {
      // A host with no window has no choice of its own and leaves it to its clients, which open chats.
      params["nativeChatDefault"] = true
    }
    if chatOnly { params["surface"] = "chat" } else if choices?.terminalOnly == true { params["surface"] = "terminal" }
    if let arguments = choices?.arguments { params["agentArgs"] = .string(arguments) }
    if let options = choices?.options, !options.isEmpty { params["chatOptions"] = .object(options.mapValues(JSONValue.string)) }
    if let reservation {
      params["paneKey"] = .string(reservation.paneKey)
      params["sessionId"] = .string(reservation.sessionId)
    }
    if let tabId { params["placement"] = ["afterTabId": .string(tabId)] }
    if let cwd, !cwd.isEmpty { params["cwd"] = .string(cwd) }
    if let prompt, !prompt.isEmpty {
      params["prompt"] = ["text": .string(prompt), "delivery": "submit"]
    }
    // The host waits up to a minute for a terminal agent to be ready before it pastes the prompt.
    let timeout: Duration? = prompt == nil ? nil : .seconds(90)
    var replayed = false
    while true {
      do {
        return try AgentLaunchResult(await connection.request("agent.launchReplay", .object(params), timeout: timeout))
      } catch let error as RPCError {
        throw AgentLaunchFailure(error, replayed: replayed)
      } catch is CancellationError {
        throw CancellationError()
      } catch let error as ConnectionError where !replayed && (error == .interrupted || error == .notSent || error == .closed) {
        replayed = true
      } catch {
        throw AgentLaunchFailure.unconfirmed(nil)
      }
    }
  }

  /// The agents a new tab in the workspace can start: installed there and not turned off, the host's default
  /// first, the rest in its catalog order. Nil when the host couldn't be asked.
  public func launchableAgents(worktreeId: String) async -> [String]? {
    async let found = try? detectAgents(worktreeId: worktreeId)
    async let policy = agentLaunchPolicy()
    let (detected, launch) = await (found, policy)
    guard let detected else { return nil }
    return Self.listed(detected, defaultAgent: launch?.defaultAgent, disabled: launch?.disabled ?? [])
  }

  static func listed(_ detected: [String], defaultAgent: String?, disabled: Set<String>) -> [String] {
    let order = agentOrder
    var agents = detected.filter { !disabled.contains($0) }
      .sorted { (order.firstIndex(of: $0) ?? order.count) < (order.firstIndex(of: $1) ?? order.count) }
    if let first = defaultAgent, let index = agents.firstIndex(of: first) {
      agents.insert(agents.remove(at: index), at: 0)
    }
    return agents
  }

  /// The desktop's catalog order (tui-agent-selection.ts TUI_AGENT_AUTO_PICK_ORDER).
  private static let agentOrder = [
    "claude", "claude-agent-teams", "openclaude", "codex", "grok", "copilot", "opencode2", "opencode", "mimo-code", "ante",
    "trae", "muse", "dsh", "qoder", "qoder-cn", "zcode", "pi", "omp", "prime-agent", "gemini", "antigravity", "aider",
    "goose", "amp", "kilo", "kiro", "crush", "aug", "autohand", "cline", "codebuff", "freebuff", "command-code", "continue",
    "cursor", "droid", "kimi", "mistral-vibe", "qwen-code", "rovo", "hermes", "devin", "openclaw", "codebuddy", "jcode",
  ]
}
