import Foundation

/// What Orca itself writes into a chat about bots, automations and connectors: a row, or a card that waits on the
/// person. One this build can't read stays the host's own sentence.
public enum ChatCard: Sendable, Equatable {
  /// A message whose receipt is drawn elsewhere: an owner's press on a setup card, or mail about an item.
  case hidden
  case automationRun(AutomationRunMessage)
  case runNotStarted(AutomationRunFailure)
  case automationResult(AutomationResultNote)
  case automationSaved(AutomationSaved)
  case waitEnded(automation: AutomationFacts, ending: WaitEnding)
  case itemNote(BotItemNote)
  case request(BotRequest)
  /// An agent, not a bot, asked a bot: only what was asked and whom.
  case sentRequest(BotRequest)
  case memoryUpdated(BotMemoryUpdate)
  /// The bot's soul or memory changed under it; `soul`, `memory`.
  case contextChanged(botId: String, changed: Set<String>)
  case tidyUp(botId: String, changes: Int)
  case lookAroundOff(botId: String, count: Int)
  case tidyUpOff(botId: String, count: Int, error: String)
  case createOffer(BotCreateOffer)
  case connectorOffer(BotConnectorOffer)
  case importPlan(BotImportPlan)
  case importDone(BotImportDone)
  case toolAdded(BotToolAdded)
  case googleSetup(GoogleSetupCard)
  case composioSetup(ComposioSetupCard)
  case ciResult(CIResultEvent)
  case goalEvent(PiGoalEvent)
  /// A browser task Codex finished, by its title.
  case browserDone(String)
  /// A setup card newer than this build.
  case unknownSetup(composio: Bool)

  init?(itemId: String, _ body: JSONValue) {
    switch body["kind"]?.stringValue {
    case "message":
      if let title = codexBrowserCompletion(itemId: itemId, body) {
        self = .browserDone(title)
        return
      }
      switch body["origin"]?.stringValue {
      case "card-answer": self = .hidden
      case "automation-run":
        guard let run = body["automationRun"].flatMap(AutomationRunMessage.init) else { return nil }
        self = .automationRun(run)
      default:
        guard Self.isItemMail(body["from"]) else { return nil }
        self = .hidden
      }
    case "automation-run-not-started":
      guard let failure = AutomationRunFailure(body) else { return nil }
      self = .runNotStarted(failure)
    case "automation-saved":
      guard let saved = AutomationSaved(body) else { return nil }
      self = .automationSaved(saved)
    case "wait-ended":
      guard let automation = body["automation"].flatMap(AutomationFacts.init), let ending = body["ending"].flatMap(WaitEnding.init) else { return nil }
      self = .waitEnded(automation: automation, ending: ending)
    case "bot-item-note":
      guard let note = BotItemNote(body) else { return nil }
      self = .itemNote(note)
    case "tool-added":
      guard let added = BotToolAdded(body) else { return nil }
      self = .toolAdded(added)
    case "status":
      if let event = CIResultEvent(itemId: itemId, body) {
        self = .ciResult(event)
        return
      }
      if let event = PiGoalEvent(body) {
        self = .goalEvent(event)
        return
      }
      guard let card = Self.status(body) else { return nil }
      self = card
    default: return nil
    }
  }

  /// The first card with a row of its own wins, as the official phone reads them.
  private static func status(_ body: JSONValue) -> ChatCard? {
    if let card = body["botMemoryUpdated"].flatMap(BotMemoryUpdate.init) { return .memoryUpdated(card) }
    if let card = body["connectorOffer"].flatMap(BotConnectorOffer.init) { return .connectorOffer(card) }
    if let card = body["botImportPlan"].flatMap(BotImportPlan.init) { return .importPlan(card) }
    if let card = body["botImportDone"].flatMap(BotImportDone.init) { return .importDone(card) }
    if let card = body["botRequest"].flatMap({ BotRequest($0) }) { return .request(card) }
    if let card = body["sentSessionRequest"].flatMap({ BotRequest(sent: $0) }) { return .sentRequest(card) }
    if let setup = body["googleSetup"], !setup.isNull {
      return GoogleSetupCard(setup).map(ChatCard.googleSetup) ?? .unknownSetup(composio: false)
    }
    if let setup = body["composioSetup"], !setup.isNull {
      return ComposioSetupCard(setup).map(ChatCard.composioSetup) ?? .unknownSetup(composio: true)
    }
    if let offer = BotCreateOffer(body: body) { return .createOffer(offer) }
    if let note = body["automationResult"].flatMap(AutomationResultNote.init) { return .automationResult(note) }
    if let context = body["botContext"], let botId = context["botId"]?.stringValue {
      let changed = Set((context["changed"]?.arrayValue ?? []).compactMap(\.stringValue)).intersection(["soul", "memory"])
      if !changed.isEmpty { return .contextChanged(botId: botId, changed: changed) }
    }
    if let tidy = body["tidyUp"], let botId = tidy["botId"]?.stringValue, let changes = tidy["changes"]?.intValue {
      return .tidyUp(botId: botId, changes: changes)
    }
    if let off = body["lookAroundOff"], let botId = off["botId"]?.stringValue, let count = off["count"]?.intValue {
      return .lookAroundOff(botId: botId, count: count)
    }
    if let off = body["tidyUpOff"], let botId = off["botId"]?.stringValue, let count = off["count"]?.intValue {
      return .tidyUpOff(botId: botId, count: count, error: off["error"]?.stringValue ?? "")
    }
    return nil
  }

  /// Only Orca's item code mints these ids; the item's own note shows the change.
  private static func isItemMail(_ source: JSONValue?) -> Bool {
    let ids = Self.mailIds(source)
    return !ids.isEmpty && ids.allSatisfy { $0.hasPrefix("msg_item_") }
  }

  /// The orchestration messages a delivered mail brought; empty when any can't be told.
  static func mailIds(_ source: JSONValue?) -> [String] {
    guard source?["kind"]?.stringValue == "agent", source?["orchestration"]?["message"]?.stringValue == "mail-notice",
      let messages = source?["orchestration"]?["messages"]?.arrayValue
    else { return [] }
    let ids = messages.compactMap { $0["messageId"]?.stringValue }
    return ids.count == messages.count ? ids : []
  }

  /// The bot whose own card this is, when it names one.
  public var botId: String? {
    switch self {
    case .memoryUpdated(let card): card.botId
    case .contextChanged(let id, _), .tidyUp(let id, _), .lookAroundOff(let id, _), .tidyUpOff(let id, _, _): id
    case .createOffer(let card): card.botId
    case .connectorOffer(let card): card.botId
    case .importPlan(let card): card.botId
    case .importDone(let card): card.botId
    case .toolAdded(let card): card.botId
    case .googleSetup(let card): card.botId
    case .composioSetup(let card): card.botId
    default: nil
    }
  }
}

// MARK: Automations

/// What starts an automation, as a client words it (bot-automation-rows.ts BotAutomationTrigger).
public struct AutomationTriggerFacts: Sendable, Equatable {
  public var source: String
  public var event: String
  /// A webhook trigger's own id is its hook's.
  public var id: String
  /// Where it listens, by name where saved.
  public var places: [String]

  init?(_ json: JSONValue) {
    guard let source = json["source"]?.stringValue, let event = json["event"]?.stringValue else { return nil }
    self.source = source
    self.event = event
    id = json["id"]?.stringValue ?? ""
    let ids = (json["in"]?.arrayValue ?? []).compactMap(\.stringValue) + (json["subject"]?.stringValue.map { [$0] } ?? [])
    places = ids.map { json["names"]?[$0]?.stringValue ?? $0 }
  }

  /// Something a person says, so its wait ends with "replied".
  var isReply: Bool {
    ["slack.message", "slack.mentioned", "github.comment", "github.review_comment", "github.review", "linear.mentioned"]
      .contains("\(source).\(event)")
  }
}

/// What a chat says of an automation; never its prompt (bot-automation-rows.ts BotAutomationFacts).
public struct AutomationFacts: Sendable, Equatable {
  public var id: String
  public var name: String
  public var enabled: Bool
  public var rrule: String
  public var dtstart: Double?
  public var nextRunAt: Double?
  public var on: [AutomationTriggerFacts]
  public var botId: String?
  /// A wait: it runs at most once.
  public var isWait: Bool
  /// A wait's deadline.
  public var by: Double?

  init?(_ json: JSONValue) {
    guard let id = json["id"]?.stringValue, !id.isEmpty, let name = json["name"]?.stringValue else { return nil }
    self.id = id
    self.name = name
    enabled = json["enabled"]?.boolValue ?? true
    rrule = json["rrule"]?.stringValue ?? ""
    dtstart = json["dtstart"]?.doubleValue
    nextRunAt = json["nextRunAt"]?.doubleValue
    on = (json["on"]?.arrayValue ?? []).compactMap(AutomationTriggerFacts.init)
    botId = json["bot"]?["botId"]?.stringValue
    isWait = json["once"]?.objectValue != nil
    by = json["once"]?["by"]?.doubleValue
  }

  /// The webhook that starts it.
  public var hookId: String? { on.first { $0.source == "webhook" && $0.id.wholeMatch(of: /wh_[A-Za-z0-9]{16}/) != nil }?.id }
  public var isReminder: Bool { on.isEmpty }
  public var waitsForReply: Bool { on.contains(where: \.isReply) }
}

public struct WaitEnding: Sendable, Equatable {
  /// `event`, `deadline`, `expired`; a newer host's still ended it.
  public var kind: String
  public var at: Double
  public var actor: String?

  init?(_ json: JSONValue) {
    guard let kind = json["kind"]?.stringValue, let at = json["at"]?.doubleValue else { return nil }
    self.kind = kind
    self.at = at
    actor = json["actor"]?.stringValue?.nonEmpty
  }
}

/// A bot automation's run as Orca recorded it on the message it sent (automation-run-message.ts).
public struct AutomationRunMessage: Sendable, Equatable {
  public struct Event: Sendable, Equatable {
    public var source: String
    public var event: String
    public var occurredAt: Double
    public var place: String?
    public var url: URL?
    public var actor: String?
    public var replayed: Bool
    /// Exactly what was quoted to the bot.
    public var text: String?
    public var textShortened: Bool
    /// `owner`, `member`, `other`.
    public var asker: String?
    public var isSample: Bool

    init?(_ json: JSONValue) {
      guard let source = json["source"]?.stringValue, let event = json["event"]?.stringValue, let at = json["occurredAt"]?.doubleValue
      else { return nil }
      self.source = source
      self.event = event
      occurredAt = at
      place = json["place"]?.stringValue?.nonEmpty
      // Only a plain https page opens from it.
      url = json["url"]?.stringValue.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" && $0.user == nil && $0.password == nil ? $0 : nil }
      actor = json["actor"]?.stringValue?.nonEmpty
      replayed = json["replayed"]?.boolValue ?? false
      text = json["text"]?.stringValue?.nonEmpty
      textShortened = json["textShortened"]?.boolValue ?? false
      asker = json["asker"]?.stringValue
      isSample = json["webhook"]?["sample"]?.boolValue ?? false
    }

    /// "#41812" from "stablyai/orca#41812"; any other place as it is.
    public var shortPlace: String? {
      guard let place, let hash = place.lastIndex(of: "#") else { return place }
      let digits = place[place.index(after: hash)...]
      return !digits.isEmpty && digits.allSatisfy(\.isNumber) ? String(place[hash...]) : place
    }
  }

  public var runId: String
  public var automation: AutomationFacts
  /// `scheduled`, `event`, `manual`.
  public var trigger: String
  public var scheduledFor: Double?
  public var wait: WaitEnding?
  public var event: Event?
  /// UTF-16 length of the saved prompt at the head of the sent text.
  public var instructionsLength: Int

  init?(_ json: JSONValue) {
    guard let runId = json["runId"]?.stringValue, !runId.isEmpty, let automation = json["automation"].flatMap(AutomationFacts.init),
      let trigger = json["trigger"]?.stringValue
    else { return nil }
    self.runId = runId
    self.automation = automation
    self.trigger = trigger
    scheduledFor = json["scheduledFor"]?.doubleValue
    wait = json["wait"].flatMap(WaitEnding.init)
    event = json["event"].flatMap(Event.init)
    instructionsLength = json["instructionsLength"]?.intValue ?? 0
  }

  /// The saved prompt the sent text starts with.
  public func instructions(in text: String) -> String {
    let units = Array(text.utf16.prefix(max(0, instructionsLength)))
    return String(decoding: units, as: UTF16.self)
  }

  /// Later than its spread and one tick: the computer slept.
  public func ranLate(at ranAt: Double) -> Bool {
    guard event == nil, let scheduledFor else { return false }
    return ranAt - scheduledFor > Self.lateAfter
  }

  static let lateAfter = 4.0 * 60_000

  /// The connector whose event started it, else nil.
  public var source: String? { automation.on.first?.source ?? event?.source }

  /// The run already says how this wait ended, so its own card would repeat it.
  public func covers(_ id: String, _ ending: WaitEnding) -> Bool {
    guard automation.id == id, ending.kind != "expired", let wait else { return false }
    return wait.kind == ending.kind && wait.at == ending.at
  }
}

/// A run no chat took, kept with what was going to be sent.
public struct AutomationRunFailure: Sendable, Equatable {
  public var run: AutomationRunMessage
  public var error: String
  /// Why its chat was refused, when the send wasn't what failed.
  public var refusal: ChatWriteRefusal?
  public var text: String
  public var at: Double

  init?(_ json: JSONValue) {
    guard let run = json["run"].flatMap(AutomationRunMessage.init) else { return nil }
    self.run = run
    error = json["error"]?.stringValue ?? ""
    refusal = json["refusal"]?["code"]?.stringValue.map { .init(code: $0, message: "", details: json["refusal"]?["details"], write: .send) }
    text = json["text"]?.stringValue ?? ""
    at = json["at"]?.doubleValue ?? 0
  }
}

/// A run's result in its bot's Home Chat (bot-automation-result-note.ts).
public struct AutomationResultNote: Sendable, Equatable {
  public var automationId: String
  public var automationName: String
  public var botName: String
  public var runId: String
  public var sessionId: String?
  /// `schedule`, `event`.
  public var trigger: String
  public var finished: Bool
  public var result: String
  public var at: Double
  /// The person's message the agent read it with.
  public var isRead: Bool

  init?(_ json: JSONValue) {
    guard let id = json["automationId"]?.stringValue, let name = json["automationName"]?.stringValue,
      let bot = json["botName"]?.stringValue, let runId = json["runId"]?.stringValue, let result = json["result"]?.stringValue,
      let trigger = json["trigger"]?.stringValue, let outcome = json["outcome"]?.stringValue, let at = json["at"]?.doubleValue,
      ["schedule", "event"].contains(trigger), ["finished", "couldNotFinish"].contains(outcome)
    else { return nil }
    automationId = id
    automationName = name
    botName = bot
    self.runId = runId
    sessionId = json["sessionId"]?.stringValue
    self.trigger = trigger
    finished = outcome == "finished"
    self.result = result
    self.at = at
    isRead = json["readWith"]?.stringValue != nil
  }

  public var firstLine: String? { AgentMail.firstLine(result).nonEmpty }
}

public struct AutomationSaved: Sendable, Equatable {
  public var isNew: Bool
  public var automation: AutomationFacts

  init?(_ json: JSONValue) {
    guard let automation = json["automation"].flatMap(AutomationFacts.init) else { return nil }
    self.automation = automation
    isNew = json["change"]?.stringValue == "created"
  }

  /// A webhook automation's row is its setup card: the address to give the caller.
  public var hookId: String? { automation.isWait ? nil : automation.hookId }
}

// MARK: Bots

/// What the bot asked of another bot, or handed it (bot-request-card.ts).
public struct BotRequest: Sendable, Equatable {
  public var toBotId: String?
  public var toName: String
  public var isHandoff: Bool
  public var subject: String
  /// Reads its outcome.
  public var messageId: String?
  /// Why it never went: `bot_paused`, `bots_disabled`, another code.
  public var refusal: String?
  /// The other computer the bot is on.
  public var computer: String?
  public var isOnClient: Bool

  init?(_ json: JSONValue) {
    guard let botId = json["toBotId"]?.stringValue, let name = json["toBotName"]?.stringValue, let subject = json["subject"]?.stringValue
    else { return nil }
    toBotId = botId
    toName = name
    isHandoff = json["purpose"]?.stringValue == "handoff"
    self.subject = subject
    messageId = json["messageId"]?.stringValue
    refusal = json["refusal"]?.stringValue ?? json["refusal"]?["code"]?.stringValue
    isOnClient = json["client"]?.objectValue != nil
    computer = json["client"]?["computer"]?.stringValue?.nonEmpty
  }

  init?(sent json: JSONValue) {
    guard let recipient = json["recipient"]?.stringValue, let subject = json["subject"]?.stringValue
    else { return nil }
    toName = recipient
    isHandoff = json["purpose"]?.stringValue == "handoff"
    self.subject = subject
    isOnClient = false
  }
}

/// What came of a request (`bots.request.outcome`).
public struct BotRequestOutcome: Sendable, Equatable {
  /// `answered`, `posted`, `unanswered`, `dropped`; nil while it runs.
  public var outcome: String?
  public var answer: String?
  /// The mail that brought the answer back, which the card says instead.
  public var mailIds: [String]
  public var chatId: String?

  init(_ json: JSONValue) {
    outcome = json["outcome"]?.stringValue
    answer = json["answer"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    mailIds = (json["mailIds"]?.arrayValue ?? []).compactMap(\.stringValue)
    chatId = json["chatId"]?.stringValue
  }
}

/// What the bot wrote into its memory in a turn (bot-memory-updated.ts).
public struct BotMemoryUpdate: Sendable, Equatable {
  public var botId: String
  public var added: [String]
  public var removed: [String]
  public var topics: [String]
  public var otherChanges: Int

  init?(_ json: JSONValue) {
    guard let botId = json["botId"]?.stringValue else { return nil }
    self.botId = botId
    func texts(_ key: String) -> [String] {
      (json[key]?.arrayValue ?? []).compactMap { $0.stringValue ?? $0["name"]?.stringValue ?? $0["title"]?.stringValue }
    }
    added = texts("added")
    removed = texts("removed")
    topics = texts("topics")
    otherChanges = json["otherChanges"]?.intValue ?? 0
    guard count > 0 else { return nil }
  }

  public var count: Int { added.count + removed.count + topics.count + otherChanges }
  /// Only new things to remember.
  public var onlyAdded: Bool { !added.isEmpty && removed.isEmpty && topics.isEmpty && otherChanges == 0 }

  /// A line that looks like a password or key isn't repeated on the phone.
  public static func looksSecret(_ line: String) -> Bool {
    if line.contains("[redacted") { return true }
    return line.range(
      of: #"(?i)(sk-[a-z0-9_-]{16,}|gh[pousr]_[a-z0-9]{20,}|xox[abprs]-[a-z0-9-]{10,}|AKIA[0-9A-Z]{16}|eyJ[a-z0-9_-]{10,}\.[a-z0-9_-]{10,}|-----BEGIN [A-Z ]*PRIVATE KEY|(password|passwd|secret|token|api[ _-]?key)\s*[:=]\s*\S{6,})"#,
      options: .regularExpression) != nil
  }
}

/// A bot's proposal for another bot (bot-create-offer.ts).
public struct BotCreateOffer: Sendable, Equatable {
  public struct Handed: Sendable, Equatable {
    public var id: String
    public var name: String
  }

  public var botId: String
  public var offerId: String
  public var name: String
  public var purpose: String
  public var watches: [String]
  public var does: [String]
  public var reports: String?
  public var automations: [String]
  public var templateId: String?
  public var mascot: String?
  public var worktrees: [Handed]
  public var agent: String?
  public var model: String?
  public var effort: String?
  /// Meant for another computer; only a desktop can answer it.
  public var destination: String?
  public var offeredAt: Double
  /// The proposal as the host wrote it, whose fields go back unread.
  var proposal: JSONValue

  init?(body: JSONValue) {
    if let json = body["botCreateOffer"] ?? body["botCreateOfferWithAgent"], !json.isNull {
      self.init(json)
    } else if body["providerFrame"]?["provider"]?.stringValue == "orca",
      body["providerFrame"]?["kind"]?.stringValue == "bot-create-offer:destination.v1",
      let json = body["providerFrame"]?["payload"]?["head"]?.stringValue.flatMap(JSONValue.parse)
    {
      self.init(json)
    } else {
      return nil
    }
  }

  init?(_ json: JSONValue) {
    guard let botId = json["botId"]?.stringValue, let offerId = json["offerId"]?.stringValue, let proposal = json["proposal"],
      let name = proposal["name"]?.stringValue, !name.isEmpty
    else { return nil }
    func lines(_ key: String) -> [String] {
      proposal[key]?.arrayValue?.compactMap { $0.stringValue ?? $0["name"]?.stringValue } ?? proposal[key]?.stringValue.map { [$0] } ?? []
    }
    self.botId = botId
    self.offerId = offerId
    self.name = name
    self.proposal = proposal
    purpose = proposal["purpose"]?.stringValue ?? ""
    watches = lines("watches")
    does = lines("does")
    let reported = lines("reports")
    reports = reported.isEmpty ? nil : reported.joined(separator: "\n")
    automations = lines("automations")
    templateId = proposal["templateId"]?.stringValue
    mascot = proposal["mascot"]?.stringValue
    worktrees = (proposal["worktrees"]?.arrayValue ?? []).compactMap { entry in
      entry["id"]?.stringValue.map { Handed(id: $0, name: entry["name"]?.stringValue ?? $0) }
    }
    agent = proposal["agent"]?.stringValue
    model = proposal["launch"]?["model"]?.stringValue
    effort = proposal["launch"]?["options"]?["effort"]?.stringValue
    destination = proposal["destination"].flatMap { $0["label"]?.stringValue ?? $0["installationId"]?.stringValue }
    offeredAt = json["offeredAt"]?.doubleValue ?? 0
  }

  /// `bots.create`'s fields beside the name and agent. The launch belongs to the agent it was written for.
  public func seed(agent chosen: String?, templateSkills: [String]?) -> [String: JSONValue] {
    var extra: [String: JSONValue] = ["fromOffer": ["botId": .string(botId), "offerId": .string(offerId)]]
    if let launch = proposal["launch"], !launch.isNull, chosen == agent, agent != nil { extra["launch"] = launch }
    if !worktrees.isEmpty, let handed = proposal["worktrees"] { extra["handOff"] = handed }
    var seed: [String: JSONValue] = [:]
    for key in ["purpose", "watches", "does", "reports", "automations", "templateId"] {
      if let value = proposal[key], !value.isNull { seed[key] = value }
    }
    extra["seed"] = .object(seed)
    if let templateId, let templateSkills {
      extra["fromTemplate"] = ["id": .string(templateId), "skills": .array(templateSkills.map(JSONValue.string))]
    }
    return extra
  }
}

public struct BotConnectorOffer: Sendable, Equatable {
  public var botId: String
  /// `slack`, `linear`, `github`, `google`.
  public var source: String
  /// A GitHub organization its owner named; the others are never offered by place.
  public var workspace: String?
  /// The connector is there; this asks for more of it.
  public var addsAccess: Bool

  init?(_ json: JSONValue) {
    guard let botId = json["botId"]?.stringValue, let source = json["source"]?.stringValue,
      ["slack", "linear", "github", "google"].contains(source),
      // Signing a person in is done on the computer; the host's sentence says so.
      json["signIn"] == nil || json["signIn"]?.isNull == true || json["signIn"]?.boolValue == false
    else { return nil }
    self.botId = botId
    self.source = source
    workspace = source == "github" ? json["workspace"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } : nil
    addsAccess = json["addAccess"]?.boolValue ?? false
  }

  public var name: String {
    switch source {
    case "slack": "Slack"
    case "linear": "Linear"
    case "github": "GitHub"
    default: "Google"
    }
  }

  /// Which organizations a bot is in is read on the computer, so one named here never counts as connected.
  public func isConnected(_ bot: JSONValue) -> Bool { workspace == nil && isLinked(bot) }

  /// Whether the bot has the service at all, from its record.
  public func isLinked(_ bot: JSONValue) -> Bool {
    if source == "google" { return bot["google"]?.boolValue == true }
    let lists: [String]
    switch source {
    case "slack": lists = ["slack", "slackApps"]
    case "linear": lists = ["linear", "linearWorkspaces"]
    default: lists = ["github"]
    }
    return lists.contains { key in
      guard let value = bot[key], !value.isNull else { return false }
      if let list = value.arrayValue { return !list.isEmpty }
      return value.objectValue != nil || value.boolValue == true
    }
  }
}

/// What a bot can bring over from another app, before the person says yes (bot-import-plan.ts).
public struct BotImportPlan: Sendable, Equatable {
  public struct Item: Sendable, Equatable {
    public enum Group: String, Sendable, CaseIterable { case comes, changed, already, stays }
    public var group: Group
    public var what: String
    public var to: String?
    public var why: String?
    public var takesAnswer: Bool { group == .comes || group == .changed }
  }

  public var botId: String
  public var app: String
  public var name: String
  public var again: Bool
  public var items: [Item]

  init?(_ json: JSONValue) {
    guard let botId = json["botId"]?.stringValue, let app = json["app"]?.stringValue else { return nil }
    self.botId = botId
    self.app = app
    name = json["name"]?.stringValue ?? app
    again = json["again"]?.boolValue ?? false
    items = (json["items"]?.arrayValue ?? []).compactMap { item in
      guard let what = item["what"]?.stringValue, let group = item["group"]?.stringValue.flatMap(Item.Group.init) else { return nil }
      return Item(group: group, what: what, to: item["to"]?.stringValue, why: item["why"]?.stringValue)
    }
    guard !items.isEmpty else { return nil }
  }

  public var offered: [Int] { items.indices.filter { items[$0].takesAnswer } }

  /// The person's yes in words, which the bot reads.
  public func answer(_ chosen: Set<Int>) -> String {
    let out = offered.filter { !chosen.contains($0) }
    if out.isEmpty { return "Import all of it." }
    let kept = offered.count - out.count
    return "Import \(kept == 1 ? "it" : "these"), but leave out: \(out.map { items[$0].what }.joined(separator: "; "))."
  }
}

public struct BotImportDone: Sendable, Equatable {
  public struct Created: Sendable, Equatable {
    /// `soul`, `memory`, `abilities`, `automations`, `tools`, `other`.
    public var kind: String
    public var what: String
    public var detail: String?
  }

  public var botId: String
  public var app: String
  public var name: String
  public var created: [Created]
  public var stayed: [String]
  /// How many automations came over paused.
  public var paused: Int

  init?(_ json: JSONValue) {
    guard let botId = json["botId"]?.stringValue, let app = json["app"]?.stringValue else { return nil }
    self.botId = botId
    self.app = app
    name = json["name"]?.stringValue ?? app
    created = (json["created"]?.arrayValue ?? []).compactMap { entry in
      guard let what = entry["what"]?.stringValue else { return nil }
      return Created(kind: entry["kind"]?.stringValue ?? "", what: what, detail: entry["detail"]?.stringValue)
    }
    stayed = (json["stayed"]?.arrayValue ?? []).compactMap { $0.stringValue ?? $0["what"]?.stringValue }
    paused = max(0, json["paused"]?.intValue ?? 0)
  }
}

public struct BotToolAdded: Sendable, Equatable {
  public var botId: String
  public var name: String
  public var detail: String
  public var isRemote: Bool
  public var addedAt: Double

  init?(_ json: JSONValue) {
    guard let botId = json["botId"]?.stringValue, let name = json["tool"]?["name"]?.stringValue, !name.isEmpty else { return nil }
    self.botId = botId
    self.name = name
    detail = json["tool"]?["detail"]?.stringValue ?? ""
    isRemote = json["tool"]?["remote"]?.boolValue ?? false
    addedAt = json["addedAt"]?.doubleValue ?? 0
  }
}
