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
    var notes = [json["warning"]?.stringValue]
    let receipt = json["receipt"]
    if receipt?["mode"]?.stringValue == "terminal", receipt?["preferred"]?.stringValue == "structured",
      receipt?["reason"]?.stringValue != "agent_without_structured_session"
    {
      notes.append(receipt?["detail"]?.stringValue)
    }
    let text = notes.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
      .joined(separator: " ")
    notice = text.isEmpty ? nil : text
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

extension HostAPI {
  /// The agents a new tab in the workspace can start: installed there and not turned off, the host's default
  /// first, the rest in its catalog order. Nil when the host couldn't be asked.
  public func launchableAgents(worktreeId: String) async -> [String]? {
    async let found = try? detectAgents(worktreeId: worktreeId)
    async let policy = agentLaunchPolicy()
    let (detected, launch) = await (found, policy)
    return detected.map { Self.ordered($0, policy: launch) }
  }

  /// The detected agents that aren't turned off, the default first, the rest in catalog order.
  static func ordered(_ detected: [String], policy: (defaultAgent: String?, disabled: Set<String>)?) -> [String] {
    let order = Self.agentOrder
    var agents = detected.filter { policy?.disabled.contains($0) != true }
      .sorted { (order.firstIndex(of: $0) ?? order.count) < (order.firstIndex(of: $1) ?? order.count) }
    if let first = policy?.defaultAgent, let index = agents.firstIndex(of: first) {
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
