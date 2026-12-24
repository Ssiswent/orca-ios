import Foundation

/// The desktop labels its own records `local`. The paired connection supplies their real host identity.
public struct BotGroup: Decodable, Sendable, Equatable, Identifiable {
  public struct Member: Decodable, Sendable, Equatable {
    public let botId: String
    let sessionId: String?

    /// Its own session in the room, once it has taken a turn there.
    public var seat: String? { sessionId?.hasPrefix("bot-group-member-") == true ? sessionId : nil }
  }

  public struct RemoteMember: Decodable, Sendable, Equatable {
    public let name: String
    public let computer: String
    public let environmentId: String?
    public let botId: String?
    public let avatar: String?
    public let avatarColor: String?
    public let avatarOutfit: String?

    public var face: Bot {
      let look = ["avatar": avatar, "avatarColor": avatarColor, "avatarOutfit": avatarOutfit]
      return Bot(face: .object(look.compactMapValues { $0.map(JSONValue.string) }), id: botId, name: name)
    }
  }

  /// Who answers a post that names nobody.
  public enum ReplyMode: Sendable, Equatable, Decodable {
    case bot(String)
    case all
    case mentions

    public init(from decoder: Decoder) throws {
      let mode = try JSONValue(from: decoder)
      switch mode["kind"]?.stringValue {
      case "bot": self = mode["botId"]?.stringValue.map(ReplyMode.bot) ?? .mentions
      case "all": self = .all
      default: self = .mentions
      }
    }

    var json: JSONValue {
      switch self {
      case .bot(let id): ["kind": "bot", "botId": .string(id)]
      case .all: ["kind": "all"]
      case .mentions: ["kind": "mentions"]
      }
    }
  }

  public struct Thread: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String?
    let members: [Member]?
    let formerSessionIds: [String]?
  }

  public struct Latest: Decodable, Sendable, Equatable {
    /// The bot that posted it; nil for the owner.
    public let authorName: String?
    public let text: String
    public let at: Double
  }

  public let id: String
  public let name: String
  public let folderWorkspaceId: String?
  let hostId: String
  public let revision: Int
  public let createdAt: Double
  public let members: [Member]
  public let remoteMembers: [RemoteMember]?
  public let threads: [Thread]?
  public let latest: Latest?
  public let replyMode: ReplyMode?
  public let sidebarOrder: Double?
  let formerSessionIds: [String]?
}

extension BotGroup {
  private var rooms: [(threadId: String?, sessions: [String])] {
    [(nil, members.compactMap(\.sessionId) + (formerSessionIds ?? []))]
      + (threads ?? []).map { ($0.id, ($0.members ?? []).compactMap(\.sessionId) + ($0.formerSessionIds ?? [])) }
  }

  /// The members' sessions in every room of the group, those that left included.
  public var sessionIds: [String] { Set(rooms.flatMap(\.sessions)).sorted() }

  /// The room a member's session belongs to: `.some(nil)` is the group's first one.
  public func room(ofSession id: String) -> String?? {
    rooms.first { $0.sessions.contains(id) }.map(\.threadId)
  }
}

/// The words a new group's sheet offers (bot-group-name-suggestion.ts).
public enum BotGroupDraft {
  public static let nameLimit = 64

  public enum Missing: Sendable, Equatable { case pickTwo, pickOne, nameIt }

  /// What stops a save; a group already made may be down to one.
  public static func missing(picked: Int, name: String, existing: Bool) -> Missing? {
    if !existing, picked < 2 { return .pickTwo }
    if picked < 1 { return .pickOne }
    return name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .nameIt : nil
  }

  /// Members keep the group's order; new ones follow in the order they were picked.
  public static func order(saved: [String], selected: [String]) -> [String] {
    saved.filter(selected.contains) + selected.filter { !saved.contains($0) }
  }
}

public enum BotGroupListingState: Equatable, Sendable {
  case loading
  case unavailable
  case ready(incomplete: Bool)
  case failed
}

struct BotGroupListing {
  let groups: [BotGroup]
  let incomplete: Bool

  init(_ value: JSONValue) throws {
    guard let rows = value["groups"]?.arrayValue else { throw BotGroupReadError.inconsistentPage }
    var groups: [BotGroup] = []
    var skipped = false
    for row in rows {
      var fields = row.objectValue ?? [:]
      // A malformed optional remote roster or thread entry must not hide a usable group.
      for key in ["members", "remoteMembers", "threads"] {
        if let entries = fields[key]?.arrayValue {
          let usable = entries.filter { entry in
            switch key {
            case "members": return (try? entry.decode(BotGroup.Member.self)) != nil
            case "remoteMembers": return (try? entry.decode(BotGroup.RemoteMember.self)) != nil
            default: return (try? entry.decode(BotGroup.Thread.self)) != nil
            }
          }
          if usable.count != entries.count { skipped = true }
          fields[key] = .array(usable)
        } else if key != "members", let entry = fields[key], !entry.isNull {
          skipped = true
          fields[key] = nil
        }
      }
      guard let group = try? JSONValue.object(fields).decode(BotGroup.self), group.hostId == "local", !group.id.isEmpty else {
        skipped = true
        continue
      }
      groups.append(group)
    }
    guard !groups.isEmpty || rows.isEmpty else { throw BotGroupReadError.inconsistentPage }
    self.groups = groups
    incomplete = skipped
  }
}

public struct BotGroupRoom: Sendable, Equatable {
  public let groupId: String
  public let threadId: String?

  public init(groupId: String, threadId: String? = nil) {
    self.groupId = groupId
    self.threadId = threadId
  }

  var params: [String: JSONValue] {
    var params: [String: JSONValue] = ["groupId": .string(groupId)]
    if let threadId { params["threadId"] = .string(threadId) }
    return params
  }

  func contains(_ message: BotGroupMessage) -> Bool {
    message.groupId == groupId && message.threadId == threadId
  }
}

public struct BotGroupMessage: Decodable, Sendable, Equatable, Identifiable {
  public struct Author: Decodable, Sendable, Equatable {
    public let kind: String
    public let name: String?
    public let id: String?
  }

  /// One member's answer to a post, as the room saved it (bot-group-schema.ts BotGroupTurnSchema).
  public struct Turn: Decodable, Sendable, Equatable {
    public enum Ending: Sendable, Equatable { case stopped, noReply, continued }

    public let operationId: String
    public let sessionId: String?
    public let botName: String
    public let botId: String?
    public let agent: String?
    public let face: Bot
    /// Its finished words. `replied` tells one that ended without any from one that hasn't ended.
    public let reply: String?
    public let replied: Bool
    public let answer: String?
    public let error: String?
    public let failure: BotFailure?
    /// Its member left the group before it answered.
    public let revoked: Bool
    public let outcome: String?
    public let durationMs: Double?
    /// The later post that joined it and took its reply from there on.
    public let continuedBy: String?
    /// Joined a turn an earlier post opened and keeps, so it shows none of its own.
    public let openerKeepsTurn: Bool
    /// It named or wrote to other members, so its silence isn't nothing.
    public let reachedOthers: Bool
    /// The rows saved with it, on a turn whose own chat is gone.
    public let frozenItems: [TranscriptItem]?

    public init(from decoder: Decoder) throws {
      let json = try JSONValue(from: decoder)
      guard let operationId = json["operationId"]?.stringValue, let botName = json["botName"]?.stringValue else {
        throw BotGroupReadError.inconsistentPage
      }
      self.operationId = operationId
      self.botName = botName
      sessionId = json["sessionId"]?.stringValue
      botId = json["botId"]?.stringValue
      agent = json["agent"]?.stringValue
      face = Bot(face: json, id: botId, name: botName)
      reply = json["reply"]?.stringValue
      replied = json["reply"] != nil
      answer = json["answer"]?.stringValue
      error = json["error"]?.stringValue
      failure = BotFailure(json["failure"])
      revoked = json["revoked"]?.boolValue ?? false
      let known = ["success", "failure", "cancellation", "interruption", "superseded"]
      outcome = json["outcome"]?.stringValue.flatMap { known.contains($0) ? $0 : nil }
      durationMs = json["durationMs"]?.doubleValue.flatMap { $0 >= 0 ? $0 : nil }
      continuedBy = json["continuedBy"]?.stringValue
      openerKeepsTurn = json["openerKeepsTurn"]?.boolValue ?? false
      reachedOthers = ["handedOff", "mailed"].contains { json[$0]?.arrayValue?.isEmpty == false }
      frozenItems = json["frozenItems"]?.arrayValue.map { $0.compactMap(TranscriptItem.init) }
    }

    public var hasEnded: Bool { replied || outcome != nil }

    /// Why it ended with no words.
    public var ending: Ending? {
      guard replied, reply == nil else { return nil }
      if continuedBy != nil { return .continued }
      return ["cancellation", "superseded", "interruption"].contains(outcome) ? .stopped : .noReply
    }
  }

  public struct Peer: Decodable, Sendable, Equatable {
    public let name: String
    public let told: Bool?
  }

  /// A post's question to a member on a paired computer.
  public struct RemoteAsk: Decodable, Sendable, Equatable {
    public enum Status: Sendable, Equatable { case replied, notice, notSent, unknown, stopped, sending, asked }

    public let requestId: String
    public let name: String
    public let computer: String
    public let environmentId: String?
    public let botId: String?
    public let face: Bot
    public let error: String?
    public let failure: BotFailure?
    public let status: Status
    public let answer: String?
    /// The whole answer is on that computer.
    public let truncated: Bool

    public init(from decoder: Decoder) throws {
      let json = try JSONValue(from: decoder)
      guard let requestId = json["requestId"]?.stringValue, let name = json["name"]?.stringValue else {
        throw BotGroupReadError.inconsistentPage
      }
      self.requestId = requestId
      self.name = name
      computer = json["computer"]?.stringValue ?? ""
      environmentId = json["environmentId"]?.stringValue
      botId = json["botId"]?.stringValue
      face = Bot(face: json, id: botId, name: name)
      error = json["error"]?.stringValue
      failure = BotFailure(json["failure"])
      let reply = json["reply"]
      answer = reply?["kind"]?.stringValue == "notice" ? nil : reply?["text"]?.stringValue
      truncated = reply?["truncated"]?.boolValue ?? false
      status =
        if answer != nil { .replied }
        else if reply?["kind"]?.stringValue == "notice" { .notice }
        else if json["state"]?.stringValue == "failed" { .notSent }
        else if json["state"]?.stringValue == "unknown" { .unknown }
        else if json["stopped"]?.boolValue == true { .stopped }
        else if json["state"]?.stringValue == "sending" { .sending }
        else { .asked }
    }
  }

  public struct Image: Decodable, Sendable, Equatable {
    public let name: String
    public let path: String?
  }

  public let id: String
  let groupId: String
  let threadId: String?
  public let sequence: Int
  public let createdAt: Double?
  public let author: Author
  public let text: String
  public let turns: [Turn]
  public let remoteAsks: [RemoteAsk]?
  public let images: [Image]?
  public let requester: Peer?
  public let answeredBy: Peer?
  public let fromItems: Bool?
  public let fromReports: Bool?
  public let mentioned: Bool?
  public let pausedAfter: Int?
  public let rootRequestId: String?
  let run: Run?

  /// The automation's record of the run that made the post.
  struct Run: Decodable, Sendable, Equatable {
    struct Automation: Decodable, Sendable, Equatable { let name: String? }
    let automation: Automation?
  }

  private enum CodingKeys: String, CodingKey {
    case id, groupId, threadId, sequence, createdAt, author, text, turns, remoteAsks, images, requester, answeredBy, fromItems
    case fromReports, mentioned, pausedAfter, rootRequestId
    case run = "automationRun"
  }

  /// The automation whose run made the post.
  public var automationRun: String? { run?.automation?.name }

  /// A person's own words in the room.
  public var isPersonPost: Bool { author.kind == "owner" && run == nil && fromItems != true && fromReports != true }
}

public struct BotGroupReply: Decodable, Sendable, Equatable {
  public struct Order: Decodable, Sendable, Equatable {
    public let after: Int
    public let reply: Int
    public let tie: Int?
  }

  public let order: Order
  public let turn: BotGroupMessage.Turn
}

struct BotGroupReplyPosition: Codable, Sendable, Equatable {
  let anchor: Int
  let id: Int

  func follows(_ previous: Self) -> Bool {
    (anchor, id) > (previous.anchor, previous.id)
  }
}

struct BotGroupReplyRange: Encodable, Sendable {
  let first: Int
  let last: Int
  let throughId: Int
  var after: BotGroupReplyPosition? = nil
}

struct BotGroupPage: Decodable, Sendable {
  let group: BotGroup
  let messages: [BotGroupMessage]
  let hasEarlier: Bool
  let replyCursor: Int?
  let replies: [BotGroupReply]?
  let nextReply: BotGroupReplyPosition?

  func validate(room: BotGroupRoom, before: Int?) throws {
    guard group.id == room.groupId, group.hostId == "local",
      messages.allSatisfy({ room.contains($0) && $0.sequence < (before ?? .max) }),
      !hasEarlier || !messages.isEmpty
    else { throw BotGroupReadError.inconsistentPage }
  }
}

enum BotGroupReadError: Error {
  case inconsistentPage
}

public struct BotGroupHistory: Sendable {
  public let group: BotGroup
  public let messages: [BotGroupMessage]
  public let replies: [BotGroupReply]
  public let hasEarlier: Bool

  /// A room read supplies that room's own sessions, including when it is a thread.
  public var attachmentSessionId: String? {
    group.members.lazy.compactMap(\.sessionId).first { $0.hasPrefix("bot-group-member-") && $0 != "bot-group-member-" }
  }

  public static func supportsAttachments(on host: HostStatus?) -> Bool {
    host?.supports(HostCapability.botGroupAttachments) == true && host?.supports(HostCapability.phoneAttachments) == true
  }

  typealias Read = (Int?, BotGroupReplyRange?) async throws -> BotGroupPage

  /// Re-read the visible window from the newest page back. This also bridges a reconnect with
  /// more than one page of new posts and refreshes older posts whose replies arrived in the gap.
  static func recent(retaining previous: Self?, read: Read) async throws -> Self {
    try await recent(retainingThrough: previous?.messages.first?.sequence, read: read)
  }

  private static func recent(retainingThrough retainedFirst: Int?, read: Read) async throws -> Self {
    let firstPage = try await read(nil, nil)
    var page = firstPage
    var byId = Dictionary(firstPage.messages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var skippedEarlier = false
    while let retainedFirst, let before = page.messages.map(\.sequence).min(), before > retainedFirst, page.hasEarlier {
      try Task.checkCancellation()
      page = try await read(before, nil)
      guard page.group.revision == firstPage.group.revision else { throw BotGroupReadError.inconsistentPage }
      for message in page.messages where byId[message.id] == nil {
        if message.sequence < retainedFirst {
          skippedEarlier = true
        } else {
          byId[message.id] = message
        }
      }
    }
    let messages = byId.values.sorted { $0.sequence < $1.sequence }
    return Self(
      group: firstPage.group, messages: messages,
      replies: try await readReplies(firstPage, messages: messages, read: read), hasEarlier: page.hasEarlier || skippedEarlier)
  }

  func earlier(read: Read) async throws -> Self {
    guard hasEarlier, let before = messages.first?.sequence else { return self }
    let page = try await read(before, nil)
    guard page.group.revision == group.revision else {
      // A roster change can rewrite old turns. Reload through the requested older page as well.
      let boundary = page.messages.map(\.sequence).min() ?? before
      return try await Self.recent(retainingThrough: boundary, read: read)
    }
    let known = Set(messages.map(\.id))
    let loaded = page.messages.filter { !known.contains($0.id) }.sorted { $0.sequence < $1.sequence } + messages
    return Self(
      group: page.group, messages: loaded,
      replies: try await Self.readReplies(page, messages: loaded, read: read), hasEarlier: page.hasEarlier)
  }

  private static func readReplies(_ page: BotGroupPage, messages: [BotGroupMessage], read: Read) async throws -> [BotGroupReply] {
    guard let first = messages.first?.sequence, first > 0, let last = messages.last?.sequence,
      let throughId = page.replyCursor, throughId > 0
    else { return page.replies ?? [] }
    var range = BotGroupReplyRange(first: first, last: last, throughId: throughId)
    var replies: [String: BotGroupReply] = [:]
    while true {
      try Task.checkCancellation()
      let batch = try await read(nil, range)
      guard batch.group.revision == page.group.revision else { throw BotGroupReadError.inconsistentPage }
      for reply in batch.replies ?? [] where (first...last).contains(reply.order.after) {
        replies[reply.turn.operationId] = reply
      }
      guard let next = batch.nextReply else { break }
      if let after = range.after, !next.follows(after) { throw BotGroupReadError.inconsistentPage }
      range.after = next
    }
    return replies.values.sorted {
      ($0.order.after, $0.order.reply, $0.order.tie ?? 0) < ($1.order.after, $1.order.reply, $1.order.tie ?? 0)
    }
  }
}

/// Events are invalidations from one connection. Older hosts send events without a scope.
struct BotGroupChange {
  let groupIds: Set<String>?

  init?(event: JSONValue) {
    if event["type"] == "ready" {
      groupIds = nil
      return
    }
    guard event["type"] == "botsChanged" else { return nil }
    let known: Set<String> = ["bot", "chats", "status", "workers", "automations", "threads", "lookAround", "access", "settings", "items"]
    let kinds = Set(event["kinds"]?.arrayValue?.compactMap(\.stringValue) ?? [])
    guard kinds.isEmpty || !kinds.isSubset(of: known) else { return nil }
    let ids = Set((event["groupIds"] ?? event["receivedGroupIds"])?.arrayValue?.compactMap(\.stringValue) ?? [])
    groupIds = ids.isEmpty ? nil : ids
  }
}

extension HostAPI {
  func botGroups() async throws -> BotGroupListing {
    let result = try await connection.request("bots.groups.list", [:])
    return try BotGroupListing(result)
  }

  public func botGroupHistory(_ room: BotGroupRoom, retaining history: BotGroupHistory?) async throws -> BotGroupHistory {
    try await BotGroupHistory.recent(retaining: history) { before, range in
      try await botGroupPage(room, before: before, range: range)
    }
  }

  public func earlierBotGroupHistory(_ room: BotGroupRoom, history: BotGroupHistory) async throws -> BotGroupHistory {
    try await history.earlier { before, range in
      try await botGroupPage(room, before: before, range: range)
    }
  }

  private func botGroupPage(_ room: BotGroupRoom, before: Int?, range: BotGroupReplyRange?) async throws -> BotGroupPage {
    var params = room.params
    params["includeReplies"] = true
    if let before { params["beforeSequence"] = .number(Double(before)) }
    if let range { params["replyRange"] = try JSONValue.encoding(range) }
    let page: BotGroupPage = try await connection.request("bots.groups.read", .object(params)).decode()
    try page.validate(room: room, before: before)
    return page
  }

  private func group(_ reply: JSONValue) throws -> BotGroup {
    guard let group = try? reply["group"]?.decode(BotGroup.self) else { throw BotGroupReadError.inconsistentPage }
    return group
  }

  public func createBotGroup(name: String, botIds: [String]) async throws -> BotGroup {
    try group(
      await connection.request("bots.groups.create", ["name": .string(name), "botIds": .array(botIds.map(JSONValue.string))]))
  }

  /// A change made elsewhere since `group` was read is refused.
  public func updateBotGroup(
    _ group: BotGroup, name: String? = nil, botIds: [String]? = nil, replyMode: BotGroup.ReplyMode? = nil
  ) async throws -> BotGroup {
    var params: [String: JSONValue] = ["groupId": .string(group.id), "revision": .number(Double(group.revision))]
    if let name { params["name"] = .string(name) }
    if let botIds { params["botIds"] = .array(botIds.map(JSONValue.string)) }
    if let replyMode { params["replyMode"] = replyMode.json }
    return try self.group(await connection.request("bots.groups.update", .object(params)))
  }

  public func reorderBotGroup(id: String, sidebarOrder: Double) async throws {
    _ = try await connection.request("bots.groups.reorder", ["groupId": .string(id), "sidebarOrder": .number(sidebarOrder)])
  }

  /// Its bots are not deleted.
  public func deleteBotGroup(id: String) async throws {
    _ = try await connection.request("bots.groups.delete", ["groupId": .string(id)])
  }

  /// A thread that starts fresh with the same bots; the group and the thread's id.
  public func newBotGroupThread(groupId: String) async throws -> (group: BotGroup, threadId: String) {
    let reply = try await connection.request("bots.groups.newThread", ["groupId": .string(groupId)])
    guard let threadId = reply["threadId"]?.stringValue else { throw BotGroupReadError.inconsistentPage }
    return (try group(reply), threadId)
  }

  /// Stops the room, or one bot in it; the first refusal, nil when everything stopped.
  public func stopBotGroup(_ room: BotGroupRoom, botId: String? = nil) async throws -> ChatWriteRefusal? {
    var params = room.params
    if let botId { params["botId"] = .string(botId) }
    let reply = try await connection.request("bots.groups.stop", .object(params))
    let refused = (reply["results"]?.arrayValue ?? []).first { $0["ok"]?.boolValue == false }
    return refused.map {
      ChatWriteRefusal(
        code: $0["refusal"]?["code"]?.stringValue ?? "", message: $0["refusal"]?["message"]?.stringValue ?? "",
        details: $0["refusal"]?["details"], write: .stop)
    }
  }

  public func sendToBotGroup(
    _ room: BotGroupRoom, revision: Int, messageId: UUID, text: String, images: [String] = []
  ) async throws -> BotGroupMessage {
    struct Result: Decodable { let message: BotGroupMessage }
    var params = room.params
    params["revision"] = .number(Double(revision))
    params["messageId"] = .string(messageId.uuidString.lowercased())
    // The desktop parses @Name and @everyone out of the post's text against its current roster.
    params["text"] = .string(text)
    if !images.isEmpty { params["images"] = .array(images.map(JSONValue.string)) }
    let result: Result = try await connection.request("bots.groups.send", .object(params)).decode()
    guard room.contains(result.message), result.message.id == messageId.uuidString.lowercased(),
      result.message.author.kind == "owner"
    else {
      throw BotGroupReadError.inconsistentPage
    }
    return result.message
  }
}
