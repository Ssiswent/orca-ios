import Foundation

// MARK: Composio

/// One card of a Composio setup (shared/composio/composio-setup-card.ts); it draws from the host's Composio state.
public struct ComposioSetupCard: Sendable, Equatable {
  public struct App: Sendable, Equatable {
    public var slug: String
    public var name: String

    public var logo: URL? { URL(string: "https://logos.composio.dev/api/\(slug)") }
    /// How to make the developer app it signs in through.
    public var guide: URL? { URL(string: "https://docs.composio.dev/toolkits/\(slug)") }
  }

  public struct Trigger: Sendable, Equatable {
    public var slug: String
    public var name: String
    public var config: String?
  }

  /// `key`, `connect`, `ready`, `events`.
  public var card: String
  public var botId: String
  public var app: App?
  public var hookId: String?
  public var trigger: Trigger?
  public var reason: String?

  init?(_ json: JSONValue) {
    guard let botId = json["botId"]?.stringValue, let card = json["card"]?.stringValue, ["key", "connect", "ready", "events"].contains(card)
    else { return nil }
    self.botId = botId
    self.card = card
    if let slug = json["app"]?["slug"]?.stringValue, let name = json["app"]?["name"]?.stringValue,
      !slug.isEmpty, slug.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "_" || $0 == "-") })
    {
      app = App(slug: slug, name: name)
    }
    hookId = json["hookId"]?.stringValue
    if let slug = json["trigger"]?["slug"]?.stringValue, let name = json["trigger"]?["name"]?.stringValue {
      trigger = Trigger(slug: slug, name: name, config: json["trigger"]?["config"]?.stringValue)
    }
    reason = json["reason"]?.stringValue
    switch card {
    case "connect", "ready": if app == nil { return nil }
    case "events": if hookId == nil || trigger == nil { return nil }
    default: break
    }
  }

  private static let project = "https://dashboard.composio.dev/~/project"
  public static let keysPage = URL(string: project + "/settings/api-keys")!
  public static let settingsPage = URL(string: project + "/settings")!
  public static let authConfigsPage = URL(string: project + "/auth-configs")!
}

/// The key's state and the bot's sign-ins at Composio.
public struct ComposioState: Sendable, Equatable {
  public struct Connection: Sendable, Equatable {
    public var app: String
    public var isActive: Bool
    public var label: String?
  }

  /// `ok`, `none`, `rejected`, `unreadable`; a newer state reads as not ok.
  public var key: String
  /// The bot has its Composio tool.
  public var added: Bool
  /// Nil until read, and while no key is saved.
  public var connections: [Connection]?
  /// Sign-ins the host waits for, with the page to finish them on.
  public var pending: [String: URL] = [:]
}

public struct ComposioEvents: Sendable, Equatable {
  /// `none`, `ours`, `other`: where the project sends its events.
  public var target: String
  public var isOn: Bool
  public var hookId: String?
  public var isSigned: Bool
}

extension HostAPI {
  /// `known` keeps the sign-ins last read when only they can't be read again.
  public func composioState(botId: String, known: ComposioState?) async throws -> ComposioState {
    let status = try await connection.request("bots.composio.status", ["botId": .string(botId)])
    var state = ComposioState(key: status["key"]?.stringValue ?? "none", added: status["added"]?.boolValue ?? false)
    guard state.key != "none" else { return state }
    state.connections = known?.connections
    state.pending = known?.pending ?? [:]
    guard state.key == "ok", let read = try? await connection.request("bots.composio.connections", ["botId": .string(botId)]) else { return state }
    state.connections = (read["connections"]?.arrayValue ?? []).compactMap { entry in
      guard let app = entry["app"]?.stringValue else { return nil }
      return .init(
        app: app, isActive: entry["status"]?.stringValue == "active",
        label: entry["label"]?.stringValue?.trimmingCharacters(in: .whitespaces).nonEmpty)
    }
    state.pending = Dictionary(
      (read["pending"]?.arrayValue ?? []).compactMap { entry in
        guard let app = entry["app"]?.stringValue, let url = entry["url"]?.stringValue.flatMap(URL.init(string:)), url.scheme == "https" else { return nil }
        return (app, url)
      }, uniquingKeysWith: { $1 })
    return state
  }

  /// `own` when the owner has to set the app up at Composio first.
  public func composioSignIn(botId: String, app: String) async throws -> String {
    try await connection.request("bots.composio.app", ["botId": .string(botId), "app": .string(app)])["signIn"]?.stringValue ?? ""
  }

  /// Checks the key with Composio and saves it on the host. From a setup card it also moves its bot's chat on.
  public func setComposioKey(_ key: String, card: ComposioSetupCard?) async throws {
    var params: [String: JSONValue] = ["key": .string(key)]
    if let card {
      params["botId"] = .string(card.botId)
      if let app = card.app { params["app"] = ["slug": .string(app.slug), "name": .string(app.name)] }
    }
    _ = try await connection.request("bots.composio.setKey", .object(params), timeout: .seconds(40))
  }

  public func declineComposioKey(botId: String) async throws {
    _ = try await connection.request("bots.composio.declineKey", ["botId": .string(botId)])
  }

  /// Starts the app's sign-in; the host waits for it and the phone opens the page.
  public func connectComposio(_ card: ComposioSetupCard) async throws -> URL? {
    guard let app = card.app else { return nil }
    var shown: [String: JSONValue] = ["name": .string(app.name)]
    if let reason = card.reason { shown["reason"] = .string(reason) }
    let reply = try await connection.request(
      "bots.composio.connect", ["botId": .string(card.botId), "app": .string(app.slug), "card": .object(shown)], timeout: .seconds(40))
    return reply["url"]?.stringValue.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
  }

  public func cancelComposioConnect(botId: String, app: String) async throws {
    _ = try await connection.request("bots.composio.cancelConnect", ["botId": .string(botId), "app": .string(app)])
  }

  public func composioEvents(_ card: ComposioSetupCard) async throws -> ComposioEvents {
    let reply = try await connection.request(
      "bots.composio.eventsStatus",
      ["botId": .string(card.botId), "hookId": .string(card.hookId ?? ""), "trigger": .string(card.trigger?.slug ?? "")], timeout: .seconds(40))
    return ComposioEvents(
      target: reply["target"]?.stringValue ?? "none", isOn: reply["on"]?.boolValue ?? false,
      hookId: reply["ingress"]?["hookId"]?.stringValue, isSigned: reply["ingress"]?["signed"]?.boolValue ?? true)
  }

  public func setUpComposioEvents(_ card: ComposioSetupCard, replace: Bool = false, byHand: String? = nil) async throws {
    var params: [String: JSONValue] = [
      "botId": .string(card.botId), "hookId": .string(card.hookId ?? ""), "trigger": .string(card.trigger?.slug ?? ""),
    ]
    if let config = card.trigger?.config { params["config"] = .string(config) }
    if replace { params["replace"] = true }
    if let byHand { params["byHand"] = .string(byHand) }
    _ = try await connection.request("bots.composio.setUpEvents", .object(params), timeout: .seconds(40))
  }

  /// Makes the project's events hook, whose address the by-hand steps copy.
  public func composioEventsByHand(_ card: ComposioSetupCard) async throws {
    _ = try await connection.request("bots.composio.eventsByHand", ["botId": .string(card.botId), "hookId": .string(card.hookId ?? "")], timeout: .seconds(40))
  }
}

// MARK: Webhooks

public struct BotWebhook: Sendable, Equatable {
  public var hookId: String
  public var botId: String
  /// `pending`, `live`, `paused`, `orphaned`.
  public var state: String
  /// Without its key.
  public var url: String
  public var automationName: String
  /// Whose signature it checks.
  public var adapter: String?
  public var lastCallAt: Double?

  init?(_ json: JSONValue) {
    guard let botId = json["botId"]?.stringValue, let state = json["state"]?.stringValue else { return nil }
    hookId = json["hookId"]?.stringValue ?? ""
    self.botId = botId
    self.state = state
    url = json["url"]?.stringValue ?? ""
    automationName = json["automationName"]?.stringValue ?? ""
    adapter = json["adapter"]?.stringValue
    lastCallAt = json["lastCall"]?["at"]?.doubleValue
  }
}

extension HostAPI {
  public func botWebhook(hookId: String) async throws -> BotWebhook {
    guard let hook = BotWebhook(try await connection.request("webhooks.card", ["hookId": .string(hookId)])) else {
      throw RPCError(code: "invalid_reply", message: "", data: nil)
    }
    return hook
  }

  /// The address with its key, and the header key alone: copied on the owner's tap, never shown.
  public func revealWebhook(hookId: String) async throws -> (url: String?, key: String?) {
    let reply = try await connection.request("webhooks.reveal", ["hookId": .string(hookId)], timeout: .seconds(40))
    return (reply["url"]?.stringValue, reply["key"]?.stringValue)
  }

  /// Sends the hook a sample call, which starts a real run.
  public func sampleWebhook(hookId: String) async throws {
    _ = try await connection.request(
      "webhooks.sample", ["hookId": .string(hookId), "operationId": .string(UUID().uuidString.lowercased())], timeout: .seconds(40))
  }
}

// MARK: Tools

/// A tool the bot has of its own, as its host lists it now.
public struct BotOwnTool: Sendable, Equatable {
  public var name: String
  public var detail: String
  /// Orca signs in to it: `signed-in`, `signed-out`, `lost`.
  public var signIn: String?
  /// `unsupported`, `unreachable`.
  public var problem: String?

  init?(_ json: JSONValue) {
    guard let name = json["name"]?.stringValue else { return nil }
    self.name = name
    detail = json["detail"]?.stringValue ?? ""
    if let own = json["signIn"], !own.isNull { signIn = own["state"]?.stringValue ?? "signed-out" }
    problem = json["signIn"]?["problem"]?.stringValue
  }
}

/// A sign-in the host runs for this phone.
public struct ToolSignInAttempt: Sendable, Equatable {
  public var flowId: String
  public var revision: Int
  public var expiresAt: Double
  /// `waiting`, `finishing`, `done`, `failed`.
  public var state: String
  public var url: URL?
  public var redirect: String?
  public var code: String?

  init?(_ json: JSONValue) {
    guard let flowId = json["flowId"]?.stringValue, let state = json["state"]?.stringValue else { return nil }
    self.flowId = flowId
    self.state = state
    revision = json["revision"]?.intValue ?? 0
    expiresAt = json["expiresAt"]?.doubleValue ?? 0
    url = json["authorizationUrl"]?.stringValue.flatMap(URL.init(string:)).flatMap { ["https", "http"].contains($0.scheme ?? "") ? $0 : nil }
    redirect = json["redirectUri"]?.stringValue
    code = json["code"]?.stringValue
  }

  /// The query of the address a browser ended on, or of one pasted whole; nil when it isn't this sign-in's.
  public func query(in pasted: String) -> String? {
    let text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let mark = text.firstIndex(of: "?") else { return nil }
    if let redirect, let expected = URLComponents(string: redirect), let got = URLComponents(string: text), got.host != nil,
      got.path != expected.path || got.port != expected.port
    { return nil }
    let query = text[text.index(after: mark)...].prefix { $0 != "#" }
    let names = Set((URLComponents(string: "x://x?" + query)?.queryItems ?? []).map(\.name))
    return names.contains("code") || names.contains("error") ? String(query) : nil
  }
}

extension BotToolAdded {
  /// notion → Notion, globex-metrics → Globex metrics.
  public var title: String {
    let words = name.split { $0 == "-" || $0 == "_" }.joined(separator: " ")
    return words.isEmpty ? name : words.prefix(1).uppercased() + words.dropFirst()
  }

  /// A remote server's host, or the package or program a command runs.
  public var subtitle: String {
    if isRemote || detail.lowercased().hasPrefix("http") { return URL(string: detail)?.host ?? detail }
    let words = detail.split(whereSeparator: \.isWhitespace)
    let runs = words.dropFirst().first { !$0.hasPrefix("-") } ?? words.first ?? ""
    let path = runs.split { $0 == "/" || $0 == "\\" }
    guard let last = path.last else { return detail }
    if path.count > 1, ["index.js", "index.ts", "index.mjs", "index.cjs"].contains(String(last)) { return String(path[path.count - 2]) }
    return String(last.lastIndex(of: "@").map { $0 == last.startIndex ? last : last[..<$0] } ?? last)
  }
}

extension HostAPI {
  public func botOwnTools(botId: String) async throws -> [BotOwnTool] {
    (try await connection.request("bots.tools.list", ["botId": .string(botId)])["own"]?.arrayValue ?? []).compactMap(BotOwnTool.init)
  }

  public func removeBotTool(botId: String, name: String) async throws {
    _ = try await connection.request("bots.tools.remove", ["botId": .string(botId), "name": .string(name)])
  }

  public func startToolSignIn(botId: String, name: String) async throws -> ToolSignInAttempt? {
    ToolSignInAttempt(
      try await connection.request(
        "bots.tools.signIn.start", ["botId": .string(botId), "name": .string(name), "mode": "paste"], timeout: .seconds(40)))
  }

  /// Answers when the attempt moves past `after`, or after a while with nothing new.
  public func waitToolSignIn(_ attempt: ToolSignInAttempt, after revision: Int) async throws -> ToolSignInAttempt? {
    ToolSignInAttempt(
      try await connection.request(
        "bots.tools.signIn.wait", ["flowId": .string(attempt.flowId), "afterRevision": .number(Double(revision))], timeout: .seconds(60)))
  }

  public func finishToolSignIn(_ attempt: ToolSignInAttempt, query: String) async throws -> ToolSignInAttempt? {
    ToolSignInAttempt(
      try await connection.request(
        "bots.tools.signIn.finish", ["flowId": .string(attempt.flowId), "query": .string(query)], timeout: .seconds(40)))
  }

  public func cancelToolSignIn(_ attempt: ToolSignInAttempt) async {
    _ = try? await connection.request("bots.tools.signIn.cancel", ["flowId": .string(attempt.flowId)])
  }
}

// MARK: Answers to a bot's cards

extension HostCapability {
  /// An offer card's answer reaches the bot as a card answer rather than a message.
  public static let botOfferAnswer = "bots.offer-answer.v1"
}

/// What the person answered on one offer card, as the bot's record keeps it.
public struct BotOfferAnswer: Sendable, Equatable {
  public var dismissed: Bool
  public var chosen: [String]?

  public static func find(_ cardId: String, in bot: JSONValue) -> BotOfferAnswer? {
    bot["offerAnswers"]?.arrayValue?.first { $0["cardId"]?.stringValue == cardId }.map { entry in
      BotOfferAnswer(
        dismissed: entry["dismissed"]?.boolValue ?? false, chosen: entry["sent"]?["chosen"]?.arrayValue?.compactMap(\.stringValue))
    }
  }
}

public enum BotOfferOutcome: Sendable, Equatable { case sent, alreadyAnswered, refused }

extension HostAPI {
  /// One press on an offer card (shared/bots/bot-offer-answers.ts): the answer is claimed on the host first, so only one
  /// device tells the bot. A refused send gives the claim back; one that may have arrived keeps it.
  public func answerBotOffer(
    botId: String, cardId: String, chosen: [String]?, tell: @Sendable () async throws -> Bool
  ) async -> BotOfferOutcome {
    func update(_ fields: [String: JSONValue]) async throws {
      var answer = fields
      answer["cardId"] = .string(cardId)
      _ = try await connection.request("bots.update", ["botId": .string(botId), "updates": ["offerAnswer": .object(answer)]])
    }
    let field: String
    do {
      if let chosen {
        field = "sent"
        try await update(["sent": ["chosen": .array(chosen.map(JSONValue.string))], "claim": true])
      } else {
        field = "dismissed"
        try await update(["dismissed": true, "claim": true])
      }
    } catch {
      let said = (error as? RPCError).map { $0.code + $0.message } ?? ""
      return said.contains("bot_offer_already_answered") ? .alreadyAnswered : .refused
    }
    do {
      if try await tell() { return .sent }
    } catch let error where !(error is RPCError) {
      return .sent
    } catch {}
    try? await update(["release": .string(field)])
    return .refused
  }

  /// The bot hears it as an answer queued behind its running turn, not as a message.
  public func tellBotOfferAnswer(botId: String, sessionId: String, text: String) async throws -> Bool {
    let reply = try await connection.request(
      "bots.offer.answer", ["botId": .string(botId), "sessionId": .string(sessionId), "text": .string(text)])
    return reply["sent"]?.boolValue ?? true
  }
}

// MARK: Requests, runs and the first turn

extension HostAPI {
  /// `onClient`: the bot asked is on another computer paired to this host.
  public func botRequestOutcome(messageId: String, onClient: Bool) async throws -> BotRequestOutcome {
    var params: [String: JSONValue] = ["messageId": .string(messageId)]
    if onClient { params["onClient"] = true }
    return BotRequestOutcome(try await connection.request("bots.request.outcome", .object(params)))
  }

  /// Sends a run no chat took again; the chat it went to.
  public func sendBotRunAgain(botId: String, sessionId: String, runId: String) async throws -> String? {
    let reply = try await connection.request(
      "bots.sendRunAgain", ["botId": .string(botId), "sessionId": .string(sessionId), "runId": .string(runId)])
    return reply["sessionId"]?.stringValue
  }

  /// Starts a new bot's first turn over after it failed.
  public func retryBotKickoff(botId: String) async throws {
    _ = try await connection.request("bots.kickoff.retry", ["botId": .string(botId)])
  }

  /// Answers one question of an item by name, so words meant for it never answer another.
  public func answerBotItemQuestion(uid: String, questionId: String, text: String, requestId: String?) async throws {
    var params: [String: JSONValue] = ["item": .string(uid), "text": .string(text), "questionId": .string(questionId)]
    if let requestId { params["requestId"] = .string(requestId) }
    _ = try await connection.request("bots.items.owner.comment", .object(params))
  }
}

// MARK: Questions

/// Where a question the bot asked on an item stands now (mobile-bot-question-state.ts).
public struct BotQuestionState: Sendable, Equatable {
  public struct Reply: Sendable, Equatable {
    public var label: String
    public var hasDetail: Bool
    public var isRecommended: Bool
  }

  public enum Kind: Sendable, Equatable {
    case open
    case answered([String])
    case closed
  }

  public var kind: Kind
  /// Ready answers, when it asks one thing to pick one answer from.
  public var replies: [Reply] = []
  /// One question to answer here; several, or many picks, are answered on the item's page.
  public var isSingle = false
  /// The item's page says more around it.
  public var hasMore = false

  public static func read(_ item: BotItem, _ events: [BotItemEvent], questionId: String?) -> BotQuestionState? {
    guard let questionId else { return BotQuestionState(kind: item.status == .needsYou ? .open : .closed) }
    guard let at = events.firstIndex(where: { $0.id == questionId }) else { return nil }
    let asked = events[at].data
    let questions = asked["ask"]?["questions"]?.arrayValue ?? []
    var state = BotQuestionState(kind: .open)
    if questions.count == 1, let question = questions.first, question["multi"]?.boolValue != true {
      let recommended = question["recommended"]?.intValue
      state.isSingle = true
      state.replies = (question["options"]?.arrayValue ?? []).enumerated().compactMap { index, option in
        option["label"]?.stringValue?.nonEmpty.map {
          Reply(label: $0, hasDetail: option["detail"]?.stringValue?.isEmpty == false, isRecommended: recommended == index)
        }
      }
    }
    let prompt = questions.first?["prompt"]?.stringValue ?? asked["text"]?.stringValue ?? ""
    state.hasMore = asked["ask"]?["context"]?.stringValue?.nonEmpty != nil || prompt.trimmingCharacters(in: .whitespacesAndNewlines).contains("\n")
      || state.replies.contains(where: \.hasDetail)
    var answers: [String] = []
    for event in events[(at + 1)...] {
      if event.kind == "commented" {
        if event.actor == .owner {
          if let named = event.data["questionId"]?.stringValue, named != questionId { continue }
          answers.append(event.data["text"]?.stringValue ?? "")
        } else if event.data["ask"]?["questions"]?.arrayValue?.isEmpty == false, answers.isEmpty {
          state.kind = .closed
          return state
        }
      } else if event.kind == "status", answers.isEmpty, event.data["to"]?.stringValue != "needs_you", event.data["cause"]?.stringValue != "answer" {
        state.kind = .closed
        return state
      }
    }
    // Several questions can take several comments before the last is answered.
    if !answers.isEmpty, questions.count <= 1 || item.status != .needsYou {
      state.kind = .answered(answers.map { answer in
        questions.count == 1 && answer.contains(" → ") ? String(answer[answer.range(of: " → ")!.upperBound...]) : answer
      })
    } else if item.status != .needsYou {
      state.kind = .closed
    }
    return state
  }
}

extension HostAPI {
  /// Reads the item back to the question, a few pages at most; nil when it isn't there to read.
  public func botQuestion(uid: String, questionId: String?) async throws -> BotQuestionState? {
    guard var page = try await botItem(uid: uid) else { return BotQuestionState(kind: .closed) }
    var events = page.events
    for _ in 0..<4 {
      if let state = BotQuestionState.read(page.item, events, questionId: questionId) { return state }
      guard let earlier = page.earlierCursor, let more = try await botItem(uid: uid, before: earlier) else { break }
      events = more.events + events
      page = more
    }
    return BotQuestionState(kind: page.item.status == .needsYou ? .open : .closed)
  }
}
