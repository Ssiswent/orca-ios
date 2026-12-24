import Foundation

/// The agents a host's own New bot offers (`bots.agentChoices`, src/shared/bots/bot-agent-choices.ts).
public struct BotAgentChoices: Sendable, Equatable {
  public struct NewChat: Sendable, Equatable {
    public var agent: String
    /// Why it can't start there as it is; nil when it can.
    public var unavailable: String?

    public init(agent: String, unavailable: String? = nil) {
      self.agent = agent
      self.unavailable = unavailable
    }
  }

  public var agents: [String]
  /// The agent the host picks first.
  public var preferred: String?
  public var unavailable: [String: String] = [:]
  /// What its + menu offers for a new chat. Older hosts don't say.
  public var newChat: [NewChat]?
  /// The host couldn't say; `agents` is then every agent.
  public var failed = false

  /// In the order pickers list them (src/shared/bots/bot-agents.ts).
  public static let known = [
    "claude", "codex", "antigravity", "grok", "opencode", "omp", "pi", "cursor", "hermes", "copilot", "opencode2", "kimi",
    "kiro", "aug", "goose", "kilo", "mimo-code", "gemini", "droid", "qwen-code", "cline", "devin", "codebuddy", "muse", "dsh", "qoder-cn",
  ]

  /// Picked first where a host names no default: the same order, with Antigravity after Pi.
  static let priority = known.flatMap { $0 == "antigravity" ? [] : $0 == "pi" ? ["pi", "antigravity"] : [$0] }

  public static let unanswered = BotAgentChoices(agents: known, failed: true)

  init(agents: [String], failed: Bool = false) {
    self.agents = agents
    self.failed = failed
  }

  public init(_ value: JSONValue) {
    newChat = value["newChatAgents"]?.arrayValue?.compactMap { entry in
      entry["agent"]?.stringValue.map { NewChat(agent: $0, unavailable: entry["unavailable"]?.stringValue) }
    }
    guard let listed = value["agents"]?.arrayValue?.compactMap(\.stringValue) else {
      agents = Self.known
      failed = true
      return
    }
    // A newer host's agent this build can't name or draw is left out.
    agents = Self.known.filter(listed.contains)
    let named = value["defaultAgent"]?.stringValue
    preferred = agents.first { $0 == named } ?? Self.priority.first(where: agents.contains)
    unavailable = (value["unavailable"]?.objectValue ?? [:]).compactMapValues(\.stringValue)
  }

  /// The agents a side chat with a bot on `own` can start with; nil when the host can't say.
  public func chatAgents(own: String) -> [NewChat]? {
    if let newChat { return newChat }
    if failed { return nil }
    let startable = agents.filter { unavailable[$0] == nil }.map { NewChat(agent: $0) }
    return unavailable[own] == "off" || startable.contains { $0.agent == own } ? startable : [NewChat(agent: own)] + startable
  }
}

public enum BotDraft {
  public static let nameLimit = 64
  public static let purposeLimit = 1000

  /// An older host takes 200 characters of purpose and refuses more by saying so.
  public static func refusedForLength(_ error: Error, purpose: String) -> Bool {
    guard let refusal = error as? RPCError else { return false }
    return refusal.code == "invalid_argument" && purpose.utf16.count > 200 && refusal.message.contains("<=200")
  }

  /// A name free among `taken`: "Pull request review 2".
  public static func freeName(_ name: String, among taken: [String]) -> String {
    let used = Set(taken.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
    guard used.contains(name.lowercased()) else { return name }
    var index = 2
    while true {
      let candidate = "\(name.prefix(nameLimit - " \(index)".count)) \(index)"
      if !used.contains(candidate.lowercased()) { return candidate }
      index += 1
    }
  }
}

extension HostAPI {
  /// A host that can't say keeps every agent choosable. `proposedName` has it also say whether it knows the name.
  public func botAgentChoices() async -> BotAgentChoices {
    guard let result = try? await connection.request("bots.agentChoices", [:]) else { return .unanswered }
    return BotAgentChoices(result)
  }
}
