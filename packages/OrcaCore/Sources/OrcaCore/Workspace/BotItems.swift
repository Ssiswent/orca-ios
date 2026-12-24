import Foundation

/// Something a bot has taken on for its owner (`bots.items.owner.list` / `.show` rows).
public struct BotItem: Sendable, Equatable, Identifiable {
  public enum Status: String, Sendable, CaseIterable {
    case planned, working, waiting
    case needsYou = "needs_you"
    case done, canceled

    public var isOpen: Bool { self != .done && self != .canceled }
  }

  /// Needs you: the agent's comment asking the owner, as a list row carries it.
  public struct Question: Sendable, Equatable {
    public var eventId: String
    public var text: String
    public var decisions: [BotItemQuestionShape.Decision]
    public var images: [BotItemImage]
    public var partiallyAnswered: Bool

    /// The row's one line: the first question, else its first words; `count` when it asks several.
    public var line: (text: String, count: Int) {
      if let first = decisions.first { return (BotItemAnswerText.line(first.question), decisions.count) }
      let words = text.replacingOccurrences(of: #"\[Image #\d+\]"#, with: "", options: .regularExpression)
      return (BotItemAnswerText.line(words), 1)
    }
  }

  public struct Person: Sendable, Equatable {
    public var accountId: String
    public var name: String
  }

  /// The chat the owner's newest comment went to, while it is unanswered.
  public struct CommentMail: Sendable, Equatable {
    public var eventId: String
    public var sessionId: String
    public var read: Bool
  }

  public var uid: String
  public var id: String { uid }
  public var number: Int
  public var ownerBotId: String
  public var ownerName: String?
  public var title: String
  public var description: String?
  public var doneMeans: String?
  public var status: Status
  public var chatId: String
  public var chatKind: String
  public var chatTitle: String?
  /// Its chat's record is deleted, so its comments take no attachments.
  public var chatGone: Bool
  public var madeByBotId: String?
  public var madeByName: String?
  public var madeByChatId: String?
  /// The teammates it is for; empty for the owner's own.
  public var people: [Person]
  public var question: Question?
  /// The ask that waits, which can be older than `question`; only in the item's own read.
  public var waitingAsk: String?
  public var commentMail: CommentMail?
  public var closeNote: String?
  public var waitText: String?
  public var links: [Link]
  public var lastEventId: String
  public var othersLastEventId: String
  /// Epoch milliseconds.
  public var snoozedUntil: Double?
  public var lastActivityAt: Double
  public var createdAt: Double
  public var closedAt: Double?

  init?(_ json: JSONValue) {
    guard let uid = json["uid"]?.stringValue, let number = json["number"]?.intValue,
      let title = json["title"]?.stringValue,
      let status = json["status"]?.stringValue.flatMap(Status.init(rawValue:))
    else { return nil }
    self.uid = uid
    self.number = number
    self.title = title
    self.status = status
    ownerBotId = json["owner"]?["botId"]?.stringValue ?? ""
    ownerName = json["owner"]?["name"]?.stringValue
    description = json["description"]?.stringValue
    doneMeans = json["doneMeans"]?.stringValue
    chatId = json["chat"]?["id"]?.stringValue ?? ""
    chatKind = json["chat"]?["kind"]?.stringValue ?? "chat"
    chatTitle = json["chat"]?["title"]?.stringValue
    chatGone = json["chat"]?["gone"]?.boolValue == true
    madeByBotId = json["madeBy"]?["botId"]?.stringValue
    madeByName = json["madeBy"]?["name"]?.stringValue
    madeByChatId = json["madeBy"]?["chatId"]?.stringValue
    people = (json["people"]?.arrayValue ?? []).compactMap { person in
      guard let id = person["accountId"]?.stringValue, let name = person["name"]?.stringValue else { return nil }
      return Person(accountId: id, name: name)
    }
    if let asked = json["question"], let eventId = asked["eventId"]?.stringValue {
      question = Question(
        eventId: eventId, text: asked["text"]?.stringValue ?? "", decisions: BotItemQuestionShape.decisions(asked["decisions"]),
        images: BotItemImage.list(asked["images"]), partiallyAnswered: asked["partiallyAnswered"]?.boolValue == true)
    }
    waitingAsk = json["waitingAsk"]?.stringValue
    if let mail = json["commentMail"], let event = mail["eventId"]?.stringValue, let session = mail["sessionId"]?.stringValue {
      commentMail = CommentMail(eventId: event, sessionId: session, read: mail["read"]?.boolValue == true)
    }
    closeNote = json["closeNote"]?.stringValue
    waitText = json["wait"]?["text"]?.stringValue
    links = (json["links"]?.arrayValue ?? []).compactMap(Link.init)
    othersLastEventId = json["othersLastEventId"]?.stringValue ?? ""
    lastEventId = json["lastEventId"]?.stringValue ?? othersLastEventId
    snoozedUntil = json["snoozedUntil"]?.doubleValue
    lastActivityAt = json["lastActivityAt"]?.doubleValue ?? 0
    createdAt = json["createdAt"]?.doubleValue ?? 0
    closedAt = json["closedAt"]?.doubleValue
  }

  /// The chat it belongs to: the one it was handed over from, for one a Home Chat was given.
  public var originChatId: String { chatKind == "home" ? madeByChatId ?? chatId : chatId }

  public func isIn(chats: Set<String>) -> Bool { chats.contains(chatId) || chats.contains(originChatId) }

  /// Several bots' loaded closed items, newest first. Each bot pages its own, so only what every bot's reading has
  /// passed shows; the rest waits for its place (bot-item-groups.ts botItemsClosedInTimeOrder).
  public static func closedInTimeOrder(_ bots: [(closed: [BotItem], more: Bool)]) -> [BotItem] {
    let cutoff = bots.compactMap { $0.more ? $0.closed.map(\.lastActivityAt).min() : nil }.max() ?? -.infinity
    return bots.flatMap(\.closed).filter { $0.lastActivityAt >= cutoff }.sorted {
      ($0.lastActivityAt, $0.number) > ($1.lastActivityAt, $1.number)
    }
  }

  /// `e41` or `41`; 0 for anything else.
  public static func eventNumber(_ id: String) -> Int {
    let digits = id.trimmingCharacters(in: .whitespaces)
    return Int(digits.hasPrefix("e") ? String(digits.dropFirst()) : digits) ?? 0
  }

  /// An open item whose wake time hasn't come.
  public func isSnoozed(now: Double) -> Bool {
    status.isOpen && (snoozedUntil ?? 0) > now
  }

  /// Its last activity, or when it came back from a snooze if that is later.
  public func activityAt(now: Double) -> Double {
    if let snoozedUntil, snoozedUntil <= now { return max(lastActivityAt, snoozedUntil) }
    return lastActivityAt
  }

  /// A linked worker that may still be working: the In progress glyph spins.
  public var isLive: Bool { links.contains(where: \.isLiveWorker) }

  /// A live worker, an active wait, or an open or draft pull request.
  public var hasOpenWork: Bool {
    links.contains { link in
      link.isLiveWorker || (link.kind == "automation" && link.active) || ["open", "draft"].contains(link.pullRequest?.state)
    }
  }

  /// Planned, In progress or Waiting with no open work, untouched for the bot's stale days. Needs you never is.
  public func isStale(days: Double?, now: Double) -> Bool {
    guard let days, !isSnoozed(now: now), [.planned, .working, .waiting].contains(status) else { return false }
    return now - activityAt(now: now) >= days * 86_400_000 && !hasOpenWork
  }

  /// Whole days since its last activity, at least one.
  public func idleDays(now: Double) -> Int { max(1, Int((now - activityAt(now: now)) / 86_400_000)) }
}

/// A picture on a comment: a file in the bot's attachment store on its host.
public struct BotItemImage: Sendable, Equatable, Hashable {
  public var path: String
  public var name: String
  public var bytes: Int

  static func list(_ json: JSONValue?) -> [BotItemImage] {
    (json?.arrayValue ?? []).compactMap { image in
      guard let path = image["path"]?.stringValue, let name = image["name"]?.stringValue else { return nil }
      return BotItemImage(path: path, name: name, bytes: image["bytes"]?.intValue ?? 0)
    }
  }
}

/// One entry of an item's Activity: a comment, a status move, an edit, a link…
public struct BotItemEvent: Sendable, Equatable, Identifiable {
  public enum Actor: Sendable, Equatable {
    /// The owner, or with `person` a teammate on a shared bot.
    case owner(person: BotItem.Person?)
    case orca
    case bot(id: String)

    public var isOwner: Bool { if case .owner = self { true } else { false } }
  }

  public var id: String
  /// `made`, `edited`, `status`, `commented`, `linked`, `reassigned`, `snoozed`, `unsnoozed`, `wait_ended`.
  public var kind: String
  public var actor: Actor
  public var data: JSONValue
  /// Epoch milliseconds.
  public var at: Double

  init?(_ json: JSONValue) {
    guard let id = json["id"]?.stringValue, let kind = json["kind"]?.stringValue else { return nil }
    self.id = id
    self.kind = kind
    switch json["actor"]?["kind"]?.stringValue {
    case "owner":
      let person = json["actor"]?["person"]
      actor = .owner(
        person: person?["accountId"]?.stringValue.map { BotItem.Person(accountId: $0, name: person?["name"]?.stringValue ?? "") })
    case "bot": actor = .bot(id: json["actor"]?["botId"]?.stringValue ?? "")
    default: actor = .orca
    }
    data = json["data"] ?? [:]
    at = json["at"]?.doubleValue ?? 0
  }

  public init(id: String, kind: String, actor: Actor, data: JSONValue, at: Double) {
    self.id = id
    self.kind = kind
    self.actor = actor
    self.data = data
    self.at = at
  }

  public var images: [BotItemImage] { BotItemImage.list(data["images"]) }
}

/// A bot's items as its Items tab reads them: every open one and the newest page of closed ones.
public struct BotItemsListing: Sendable, Equatable {
  public var items: [BotItem]
  public var counts: [BotItem.Status: Int]
  public var seenEventId: String
  public var nextClosedCursor: String?
}

/// One item with a page of its Activity.
public struct BotItemPage: Sendable, Equatable {
  public var item: BotItem
  public var events: [BotItemEvent]
  /// More came since `after` than one page holds.
  public var nextCursor: String?
  /// Passed as `before` to read the page before this one.
  public var earlierCursor: String?
}

/// The owner's comment as it goes to the host. The optional fields go only to a host that reads them.
public struct BotItemComment: Sendable, Equatable {
  public var text: String
  /// Committed attachments on the bot's host, in their [Image #N] order.
  public var images: [String] = []
  public var questionId: String?
  /// The ask's lines this answer leaves out.
  public var skipped: [Int] = []
  /// Answers no question, though one waits.
  public var plain = false
  /// Skills picked in the box, each by its file on the bot's host.
  public var skills: [PickedSkill] = []
  /// Resent as is on a retry, so a comment whose reply was lost lands once.
  public var requestId = UUID().uuidString.lowercased()

  public static let textLimit = 8000

  public init(text: String) { self.text = text }
}

/// How a write went; `unknown`: the connection dropped after sending, so it may have landed.
public enum BotItemWriteFailure: Error, Sendable, Equatable {
  case refused(code: String, message: String)
  case unknown
  case notSent

  init(_ error: Error) {
    switch error {
    case let error as RPCError: self = .refused(code: error.code, message: error.message)
    case ConnectionError.interrupted, ConnectionError.timedOut: self = .unknown
    default: self = .notSent
    }
  }
}

extension HostAPI {
  /// The bot's items (`bots.items.owner.list`); with `closedCursor`, the next page of closed ones.
  /// `chatIds` keeps to those chats and what a Home Chat was handed from them.
  public func botItems(botId: String, chatIds: [String]? = nil, closedCursor: String? = nil) async throws -> BotItemsListing {
    var params: [String: JSONValue] = ["botId": .string(botId), "summary": true]
    if let chatIds {
      // An older desktop knows only one.
      params[chatIds.count == 1 ? "chatId" : "chatIds"] = chatIds.count == 1 ? .string(chatIds[0]) : .array(chatIds.map(JSONValue.string))
    }
    if let closedCursor { params["closedCursor"] = .string(closedCursor) }
    let reply = try await connection.request("bots.items.owner.list", .object(params))
    var counts: [BotItem.Status: Int] = [:]
    for (key, value) in reply["counts"]?.objectValue ?? [:] {
      if let status = BotItem.Status(rawValue: key), let count = value.intValue { counts[status] = count }
    }
    return BotItemsListing(
      items: (reply["items"]?.arrayValue ?? []).compactMap(BotItem.init),
      counts: counts,
      seenEventId: reply["seenEventId"]?.stringValue ?? "",
      nextClosedCursor: reply["nextClosedCursor"]?.stringValue)
  }

  /// One item by uid or number and its newest Activity page (`bots.items.owner.show`), or the page before `before`.
  public func botItem(uid: String, before: String? = nil) async throws -> BotItemPage? {
    var params: [String: JSONValue] = ["item": .string(uid), "newest": true]
    if let before { params["before"] = .string(before) }
    return try await showBotItem(params)
  }

  /// The item and what happened after `eventId`.
  public func botItem(uid: String, after eventId: String) async throws -> BotItemPage? {
    try await showBotItem(["item": .string(uid), "after": .string(eventId)])
  }

  private func showBotItem(_ params: [String: JSONValue]) async throws -> BotItemPage? {
    let reply = try await connection.request("bots.items.owner.show", .object(params))
    guard let item = reply["item"].flatMap(BotItem.init) else { return nil }
    return BotItemPage(
      item: item, events: (reply["events"]?.arrayValue ?? []).compactMap(BotItemEvent.init),
      nextCursor: reply["nextCursor"]?.stringValue, earlierCursor: reply["earlierCursor"]?.stringValue)
  }

  /// Moves the owner's seen mark, so the desktop and the phone agree on what is new; the mark it moved to.
  @discardableResult
  public func markBotItemsOpened(botId: String) async -> String? {
    (try? await connection.request("bots.items.owner.opened", ["botId": .string(botId)]))?["seenEventId"]?.stringValue
  }

  /// Clears an item from every device's Activity through event number `event`.
  public func clearBotItem(botId: String, uid: String, through event: Int) async -> Bool {
    let reply = try? await connection.request(
      "bots.items.owner.mark", ["botId": .string(botId), "marks": .object([uid: ["cleared": .number(Double(event))]])])
    return (reply?["marks"]?[uid]?["cleared"]?.intValue ?? 0) >= event
  }

  /// The owner's comment on an item (`bots.items.owner.comment`), its event's id back; `status` says which fields the
  /// host reads.
  @discardableResult
  public func commentOnBotItem(uid: String, _ comment: BotItemComment, status: HostStatus?)
    async throws(BotItemWriteFailure) -> String?
  {
    let has = { (capability: String) in status?.supports(capability) == true }
    var params: [String: JSONValue] = ["item": .string(uid), "text": .string(comment.text)]
    if !comment.images.isEmpty { params["images"] = .array(comment.images.map(JSONValue.string)) }
    if has(HostCapability.botItemRequestId) { params["requestId"] = .string(comment.requestId) }
    if let id = comment.questionId, has(HostCapability.botItemQuestionId) { params["questionId"] = .string(id) }
    if comment.plain, has(HostCapability.botItemPlain) { params["plain"] = true }
    if !comment.skills.isEmpty, has(HostCapability.botItemSkills) { params["skills"] = .array(comment.skills.map(\.json)) }
    if !comment.skipped.isEmpty, has(HostCapability.botItemSkipped) {
      params["skipped"] = .array(comment.skipped.map { .number(Double($0)) })
    }
    do {
      return try await connection.request("bots.items.owner.comment", .object(params))["eventId"]?.stringValue
    } catch { throw BotItemWriteFailure(error) }
  }

  /// Moves items to a status (`bots.items.owner.status`), one turn for the bot. `note` is what Waiting waits on, or a
  /// cancel's reason.
  public func setBotItems(_ uids: [String], status: BotItem.Status, note: String? = nil, host: HostStatus?)
    async throws(BotItemWriteFailure)
  {
    var params: [String: JSONValue] = ["items": .array(uids.map(JSONValue.string)), "status": .string(status.rawValue)]
    let note = note.flatMap { $0.isEmpty ? nil : $0 }
    if status == .waiting {
      params["note"] = note.map(JSONValue.string)
    } else if let note {
      params["reason"] = .string(note)
    } else if status == .canceled, host?.supports(HostCapability.botItemCancelNoReason) != true {
      // An older host refuses a cancel with no reason; the bot reads this one.
      params["reason"] = "Canceled"
    }
    do { _ = try await connection.request("bots.items.owner.status", .object(params)) } catch { throw BotItemWriteFailure(error) }
  }

  /// Snoozes items until `until`, or brings them back with nil. Each names the newest change by the bot this phone
  /// showed, so the host refuses a snooze over something new.
  public func snoozeBotItems(_ items: [BotItem], until: Double?) async throws(BotItemWriteFailure) {
    let rows = items.map { JSONValue.object(["item": .string($0.uid), "othersLastEventId": .string($0.othersLastEventId)]) }
    do {
      _ = try await connection.request(
        "bots.items.owner.snooze", ["items": .array(rows), "until": until.map(JSONValue.number) ?? .null])
    } catch { throw BotItemWriteFailure(error) }
  }
}

/// Snooze times (shared/bots/bot-item-snooze.ts), in this phone's own time zone.
public enum BotItemSnooze {
  public enum Preset: Sendable, Equatable { case later(inHours: Int?), tomorrow, monday }

  /// Later today, Tomorrow 9 AM and Monday 9 AM; a Monday that is tomorrow shows once.
  public static func presets(now: Date, calendar: Calendar = .current) -> [(preset: Preset, at: Date)] {
    let today = calendar.startOfDay(for: now)
    let at = { (days: Int, hour: Int) in
      calendar.date(bySettingHour: hour, minute: 0, second: 0, of: calendar.date(byAdding: .day, value: days, to: today)!)!
    }
    let hour = calendar.component(.hour, from: now), minute = calendar.component(.minute, from: now)
    var presets: [(preset: Preset, at: Date)] = []
    // Past five, 6 PM is too close to be "later".
    if hour < 17 {
      presets.append((.later(inHours: nil), at(0, 18)))
    } else {
      let whole = calendar.date(byAdding: .hour, value: hour, to: today)!
      presets.append((.later(inHours: 3), calendar.date(byAdding: .hour, value: 3 + (minute > 0 ? 1 : 0), to: whole)!))
    }
    presets.append((.tomorrow, at(1, 9)))
    // weekday: 1 is Sunday.
    let days = (9 - calendar.component(.weekday, from: now)) % 7
    if days != 1 { presets.append((.monday, at(days == 0 ? 7 : days, 9))) }
    return presets
  }

  /// The next 14 days, less a day whose last hour has passed.
  public static func days(now: Date, calendar: Calendar = .current) -> [Date] {
    let today = calendar.startOfDay(for: now)
    return (0..<14).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }.filter { !hours(on: $0, now: now, calendar: calendar).isEmpty }
  }

  public static func hours(on day: Date, now: Date, calendar: Calendar = .current) -> [Date] {
    (6...23).compactMap { calendar.date(bySettingHour: $0, minute: 0, second: 0, of: day) }.filter { $0 > now }
  }
}
