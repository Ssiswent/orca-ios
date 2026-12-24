import Foundation

/// The bot an automation runs as, where it runs and where its results go (shared/automation-bot-target.ts).
public struct AutomationBotTarget: Sendable, Equatable {
  public enum ResultsTo: Sendable, Equatable {
    case chat, thread, owner, nowhere
    /// `ref` and `label` are what the host saved for a place; a newly typed one has neither.
    case channel(String, ref: String? = nil, label: String? = nil)
    case linear(String, ref: String? = nil, label: String? = nil)

    /// The place as people see it.
    public var place: String? {
      switch self {
      case .channel(let id, _, let label), .linear(let id, _, let label): label ?? id
      case .chat, .thread, .owner, .nowhere: nil
      }
    }

    /// The same kind of post to a typed place; the host looks it up again on save.
    public func at(_ typed: String) -> ResultsTo {
      guard typed != place else { return self }
      return switch self {
      case .channel: .channel(typed)
      case .linear: .linear(typed)
      case .chat, .thread, .owner, .nowhere: self
      }
    }

    fileprivate var key: String {
      switch self {
      case .chat: "chat"
      case .thread: "thread"
      case .owner: "owner"
      case .nowhere: "none"
      case .channel(let id, _, _): "channel:\(id)"
      case .linear(let id, _, _): "linear:\(id)"
      }
    }

    fileprivate var json: JSONValue {
      func post(_ kind: String, _ id: String, _ ref: String?, _ label: String?) -> JSONValue {
        var fields: [String: JSONValue] = [kind: .string(id)]
        if let ref { fields["ref"] = .string(ref) }
        if let label { fields["label"] = .string(label) }
        return .object(fields)
      }
      return switch self {
      case .channel(let id, let ref, let label): post("channel", id, ref, label)
      case .linear(let id, let ref, let label): post("linearIssue", id, ref, label)
      case .chat, .thread, .owner, .nowhere: .string(key)
      }
    }
  }

  /// One of the bot's chats that its runs continue, picked outside the phone.
  public struct Chat: Sendable, Equatable {
    public var sessionId: String
    public var title: String?
  }

  public var botId: String
  /// Continues a chat instead of starting a conversation each run.
  public var inChat: Bool
  public var chat: Chat?
  public var resultsTo: ResultsTo
  public var letBotReact: Bool
  /// Its own agent, with the launch that belongs to it; nil for the bot's.
  public var agent: String?
  var launch: JSONValue?

  /// Nil for a target this build can't read; an edit then leaves it as it is.
  init?(_ json: JSONValue?) {
    guard let json, let botId = json["botId"]?.stringValue, !botId.isEmpty, let runsIn = json["runsIn"]?.stringValue,
      ["new", "chat"].contains(runsIn), let results = json["resultsTo"]
    else { return nil }
    self.botId = botId
    inChat = runsIn == "chat"
    if let chat = json["chat"], chat != .null {
      guard let id = chat["sessionId"]?.stringValue, !id.isEmpty else { return nil }
      self.chat = Chat(sessionId: id, title: chat["title"]?.stringValue)
    }
    switch results.stringValue {
    case "chat": resultsTo = .chat
    case "thread": resultsTo = .thread
    case "owner": resultsTo = .owner
    case "none": resultsTo = .nowhere
    default:
      let ref = results["ref"]?.stringValue
      let label = results["label"]?.stringValue
      if let id = results["channel"]?.stringValue, !id.isEmpty {
        resultsTo = .channel(id, ref: ref, label: label)
      } else if let id = results["linearIssue"]?.stringValue, !id.isEmpty {
        resultsTo = .linear(id, ref: ref, label: label)
      } else {
        return nil
      }
    }
    letBotReact = json["letBotReact"]?.boolValue ?? false
    if let setup = json["agentSetup"], setup != .null {
      guard let agent = setup["agent"]?.stringValue, BotAgentChoices.known.contains(agent) else { return nil }
      self.agent = agent
      launch = setup["launch"].flatMap { $0 == .null ? nil : $0 }
    }
  }

  /// Another bot brings its own agent and chats, so only where it runs and where results go carry over.
  public func moved(to botId: String) -> AutomationBotTarget {
    var next = self
    next.botId = botId
    next.chat = nil
    next.agent = nil
    next.launch = nil
    return next
  }

  /// A run in a chat stays on that chat's agent, so its own agent goes.
  public mutating func run(inChat: Bool) {
    self.inChat = inChat
    chat = nil
    if inChat { set(agent: nil) }
  }

  public mutating func set(agent next: String?) {
    guard next != agent else { return }
    agent = next
    launch = nil
  }

  func same(as other: AutomationBotTarget) -> Bool {
    botId == other.botId && inChat == other.inChat && chat?.sessionId == other.chat?.sessionId && resultsTo.key == other.resultsTo.key
      && letBotReact == other.letBotReact && agent == other.agent && launch == other.launch
  }

  var json: JSONValue {
    var fields: [String: JSONValue] = [
      "botId": .string(botId), "runsIn": inChat ? "chat" : "new", "resultsTo": resultsTo.json,
    ]
    if let chat {
      var value: [String: JSONValue] = ["sessionId": .string(chat.sessionId)]
      if let title = chat.title { value["title"] = .string(title) }
      fields["chat"] = .object(value)
    }
    if letBotReact { fields["letBotReact"] = true }
    if let agent {
      var setup: [String: JSONValue] = ["agent": .string(agent)]
      if let launch { setup["launch"] = launch }
      fields["agentSetup"] = .object(setup)
    }
    return .object(fields)
  }
}

/// A bot's automation as its editor holds it, and what a save sends (bot-automation-edit-draft.ts).
public struct BotAutomationDraft: Sendable, Equatable {
  public enum Missing: Sendable, Equatable { case prompt, channel, linearIssue }

  public var name: String
  public var prompt: String
  /// Nil when this build can't read the saved one; the save then leaves it as it is.
  public var target: AutomationBotTarget?
  /// No schedule: only its events start it.
  public var eventsOnly: Bool
  public var rrule: String

  public init(_ saved: Automation) {
    name = saved.name
    prompt = saved.prompt
    target = saved.bot
    eventsOnly = !saved.hasSchedule
    rrule = saved.hasSchedule ? saved.rrule : "0 9 * * 1-5"
  }

  public var missing: Missing? {
    if Self.trimmed(prompt).isEmpty { return .prompt }
    switch target?.resultsTo {
    case .channel(let id, _, _)? where Self.trimmed(id).isEmpty: return .channel
    case .linear(let id, _, _)? where Self.trimmed(id).isEmpty: return .linearIssue
    default: return nil
    }
  }

  private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

  public func changed(from saved: Automation) -> Bool { !updates(from: saved, now: 0).isEmpty }

  /// Only what changed, so a deleted bot's automation can still be renamed.
  func updates(from saved: Automation, now: Double) -> [String: JSONValue] {
    var updates: [String: JSONValue] = [:]
    if Self.trimmed(name) != Self.trimmed(saved.name) { updates["name"] = .string(Self.trimmed(name)) }
    if Self.trimmed(prompt) != Self.trimmed(saved.prompt) { updates["prompt"] = .string(Self.trimmed(prompt)) }
    if var target {
      if let place = target.resultsTo.place { target.resultsTo = target.resultsTo.at(Self.trimmed(place)) }
      if saved.bot.map(target.same) != true { updates["bot"] = target.json }
    }
    if eventsOnly {
      if saved.hasSchedule {
        updates["rrule"] = .string(AutomationSchedule.eventOnlyRule)
        updates["dtstart"] = .number(AutomationSchedule.eventOnlyStart)
      }
    } else if !saved.hasSchedule || saved.rrule != rrule {
      // A picked schedule is new even when its rule matches the never-reached one.
      updates["rrule"] = .string(rrule)
      updates["dtstart"] = .number(now)
    }
    return updates
  }
}

extension Automation {
  /// Events alone start it, and each has a thread to answer in; webhooks and Google's have none.
  public func eventsHaveThreads(eventsOnly: Bool) -> Bool {
    eventsOnly && !on.isEmpty && on.allSatisfy { ["slack", "github", "linear"].contains($0.source) }
  }

  /// When it next runs: its schedule's time, or a wait's; nil when only events start it.
  public var runsNextAt: Double? {
    guard !hasSchedule else { return nextRunAt }
    // A bot's wait without a deadline runs when it expires, seven days on.
    return onceBy ?? (once && isBot ? createdAt.map { $0 + 7 * 86_400_000 } : nil)
  }
}

extension HostAPI {
  /// The automation's whole record as saved now.
  public func savedAutomation(_ automation: Automation) async throws -> Automation {
    var params: [String: JSONValue] = ["id": .string(automation.id)]
    if let owner = automation.expectedOwner { params["expectedOwner"] = owner }
    let reply = try await connection.request("automation.show", .object(params))
    guard let json = reply["automation"], var saved = Automation(json, owner: nil) else { throw Self.invalidBotReply }
    saved.owner = automation.owner
    return saved
  }

  public func updateAutomation(_ saved: Automation, draft: BotAutomationDraft) async throws {
    let updates = draft.updates(from: saved, now: (Date().timeIntervalSince1970 * 1000).rounded())
    guard !updates.isEmpty else { return }
    var params: [String: JSONValue] = ["id": .string(saved.id), "updates": .object(updates)]
    if let owner = saved.expectedOwner { params["expectedOwner"] = owner }
    _ = try await connection.request("automation.update", .object(params))
  }
}
