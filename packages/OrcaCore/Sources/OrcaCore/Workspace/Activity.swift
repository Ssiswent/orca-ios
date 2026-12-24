import Foundation

/// Someone waiting for the owner to let them ask a bot (`bots.access.list`), as an Activity row shows it.
public struct ActivityAccessRequest: Sendable, Equatable, Identifiable {
  public var id: String
  public var botId: String
  /// `Slack` or `Linear`.
  public var service: String
  public var workspaceName: String
  /// The best name their connector vouched for.
  public var person: String
  /// What else tells them apart: a handle, a real name or a verified email.
  public var identity: String
  public var createdAt: Double
  public var expiresAt: Double

  init?(_ json: JSONValue) {
    guard let id = json["requestId"]?.stringValue, let botId = json["botId"]?.stringValue, let asker = json["requester"],
      let askerId = asker["id"]?.stringValue
    else { return nil }
    self.id = id
    self.botId = botId
    service = json["source"]?.stringValue == "linear" ? "Linear" : "Slack"
    workspaceName = json["workspaceName"]?.stringValue ?? ""
    let names = ["name", "handle"].compactMap { asker[$0]?.stringValue }.filter { !$0.isEmpty }
    person = names.first ?? askerId
    identity = (names.dropFirst() + [asker["detail"]?.stringValue ?? "", askerId])
      .filter { !$0.isEmpty && $0 != names.first }.prefix(2).joined(separator: " · ")
    createdAt = json["createdAt"]?.doubleValue ?? 0
    expiresAt = json["expiresAt"]?.doubleValue ?? 0
  }
}

/// How far a bot's items were cleared from Activity, by event number; the bot's host shares it between devices.
public struct ActivityItemMarks: Sendable, Equatable {
  /// Everything up to this event.
  public var all = 0
  public var byItem: [String: Int] = [:]

  public init() {}

  init(_ bot: JSONValue) {
    all = bot["itemsCleared"]?.intValue ?? 0
    byItem = (bot["itemActivityMarks"]?.objectValue ?? [:]).compactMapValues { $0["cleared"]?.intValue }
  }

  /// Someone else moving the item past the mark brings it back.
  public func clears(_ item: BotItem, local: Int?) -> Bool {
    let through = max(local ?? -1, byItem[item.uid] ?? -1)
    return Self.event(item.othersLastEventId) <= through || (all > 0 && Self.event(item.lastEventId) <= all)
  }

  /// `e123` or a bare number.
  public static func event(_ id: String) -> Int { Int(id.hasPrefix("e") ? id.dropFirst() : id[...]) ?? 0 }
}

/// A bot with what waits on its owner.
public struct ActivityBot: Sendable {
  public var hostId: UUID
  public var hostName: String
  public var computer: AgentListHost.Computer?
  public var bot: Bot
  /// Needs you items not cleared from Activity.
  public var items: [BotItem]
  public var access: [ActivityAccessRequest]

  public init(
    hostId: UUID, hostName: String, computer: AgentListHost.Computer? = nil, bot: Bot, items: [BotItem],
    access: [ActivityAccessRequest]
  ) {
    self.hostId = hostId
    self.hostName = hostName
    self.computer = computer
    self.bot = bot
    self.items = items
    self.access = access
  }
}

public struct ActivityEntry: Sendable, Equatable, Identifiable {
  public enum Content: Sendable, Equatable {
    case agent(AgentListRow)
    case item(BotItem, bot: Bot)
    case access(ActivityAccessRequest, bot: Bot)
  }

  public var id: String
  public var hostId: UUID
  public var hostName: String
  /// The computer its server is behind.
  public var computer: AgentListHost.Computer? = nil
  /// Epoch milliseconds.
  public var at: Double
  public var content: Content

  /// The paired computer it is listed under.
  public var computerId: UUID { computer?.id ?? hostId }

  /// The server it is on, always, and its computer once a list holds more than one.
  public func host(namingComputer: Bool) -> String? {
    AgentListHost.place(hostName, behind: computer, namingComputer: namingComputer)
  }

  /// Items and access requests leave when answered, so each one listed still waits.
  public var needsYou: Bool {
    if case .agent(let row) = content { return row.needsYou }
    return true
  }

  public var unread: Bool {
    if case .agent(let row) = content { return row.needsYou || row.unread == true }
    return true
  }
}

/// What waits on the owner and the turns that finished, across every computer (mobile/src/activity/activity-entries.ts).
public struct ActivityList: Sendable {
  /// Newest first.
  public private(set) var entries: [ActivityEntry] = []
  /// Some computer answered, so an empty list means nothing is waiting.
  public private(set) var anyLive = false

  public init(
    hosts: [AgentListHost], bots: [ActivityBot], now: Double, pending: [String: AgentActivityChange] = [:],
    typeLabel: (String?) -> String, isBotHome: (UUID, String) -> Bool
  ) {
    for host in hosts where host.live {
      anyLive = true
      for row in AgentList.read(host, now: now, pending: pending, typeLabel: typeLabel).roots.flatMap(AgentList.withWorkers)
      where row.needsYou || Self.isUpdate(row, ofBot: isBotHome(host.id, row.worktreeId)) {
        entries.append(
          ActivityEntry(id: row.id, hostId: host.id, hostName: host.name, computer: host.computer, at: row.timeAt, content: .agent(row.alone)))
      }
    }
    for bot in bots {
      let key = "\(bot.hostId.uuidString):bot:\(bot.bot.id)"
      for item in bot.items where item.status == .needsYou && !item.isSnoozed(now: now) {
        entries.append(
          ActivityEntry(
            id: "\(key):item:\(item.uid)", hostId: bot.hostId, hostName: bot.hostName, computer: bot.computer, at: item.activityAt(now: now),
            content: .item(item, bot: bot.bot)))
      }
      for request in bot.access where request.expiresAt > now {
        entries.append(
          ActivityEntry(
            id: "\(key):access:\(request.id)", hostId: bot.hostId, hostName: bot.hostName, computer: bot.computer, at: request.createdAt,
            content: .access(request, bot: bot.bot)))
      }
    }
    entries.sort { $0.at != $1.at ? $0.at > $1.at : $0.id < $1.id }
  }

  /// A finished turn the desktop lists: never a worker's, and a bot's own only when it failed.
  private static func isUpdate(_ row: AgentListRow, ofBot: Bool) -> Bool {
    // Clearing a coordinator makes its workers roots for a moment.
    guard row.agent.listed == true, row.agent.listParentPaneKey == nil, !row.agent.foldedChild, row.depth == 0 else { return false }
    return row.state.group == .failed || (row.state.group == .done && !ofBot)
  }
}

/// Feed's Needs you: one line per bot, whatever it asks, so a busy one can't fill the list; an agent chat that isn't a
/// bot's keeps its own (mobile/src/home/feed-ask-rows.ts).
public struct FeedAsks: Sendable {
  public struct Line: Sendable, Identifiable {
    public var id: String
    /// The newest.
    public var first: ActivityEntry
    public var bot: Bot?
    /// The bot's asks behind the first.
    public var more = 0
  }

  public private(set) var lines: [Line] = []
  public private(set) var total = 0

  public init(_ entries: [ActivityEntry], bot: (AgentListRow) -> Bot?) {
    var indexes: [String: Int] = [:]
    for entry in entries where entry.needsYou {
      total += 1
      let owner: Bot? =
        switch entry.content {
        case .agent(let row): bot(row)
        case .item(_, let bot), .access(_, let bot): bot
        }
      guard let owner else {
        lines.append(Line(id: entry.id, first: entry))
        continue
      }
      let key = "\(entry.hostId.uuidString):bot:\(owner.id)"
      if let index = indexes[key] {
        lines[index].more += 1
      } else {
        indexes[key] = lines.count
        lines.append(Line(id: key, first: entry, bot: owner))
      }
    }
  }
}

/// The inbox's order: unread above read, newest first in each. A row keeps the half it was first listed in for the
/// visit, so reading it never moves it from under a thumb; new activity ranks it afresh.
public struct ActivityOrder: Sendable {
  private var ranks: [String: (at: Double, top: Bool)] = [:]

  public init() {}

  public mutating func startVisit() { ranks = [:] }

  public mutating func order(_ entries: [ActivityEntry]) -> [ActivityEntry] {
    ranks = Dictionary(uniqueKeysWithValues: entries.map { entry in
      let kept = ranks[entry.id]
      return (entry.id, kept?.at == entry.at ? kept! : (entry.at, entry.unread))
    })
    return entries.filter { ranks[$0.id]!.top } + entries.filter { !ranks[$0.id]!.top }
  }
}

extension HostAPI {
  /// A bot's Needs you items alone (`bots.items.owner.list` with `summary`).
  public func botItemsNeedingYou(botId: String) async throws -> [BotItem] {
    let reply = try await connection.request(
      "bots.items.owner.list", ["botId": .string(botId), "summary": true, "needsYouOnly": true])
    return (reply["items"]?.arrayValue ?? []).compactMap(BotItem.init).filter { $0.status == .needsYou }
  }

  /// Each bot's Activity marks, by bot id.
  public func activityItemMarks() async throws -> [String: ActivityItemMarks] {
    let reply = try await connection.request("bots.list", [:])
    return Dictionary(
      (reply["bots"]?.arrayValue ?? []).compactMap { bot in bot["id"]?.stringValue.map { ($0, ActivityItemMarks(bot)) } },
      uniquingKeysWith: { $1 })
  }

  /// Clears an item from every device's Activity; false when the host didn't confirm it.
  public func clearBotItem(botId: String, uid: String, event: Int) async -> Bool {
    let reply = try? await connection.request(
      "bots.items.owner.mark", ["botId": .string(botId), "marks": .object([uid: ["cleared": .number(Double(event))]])])
    return (reply?["marks"]?[uid]?["cleared"]?.intValue ?? 0) >= event
  }

  /// People waiting for access to this host's bots.
  public func activityAccessRequests() async throws -> [ActivityAccessRequest] {
    let reply = try await connection.request("bots.access.list", [:])
    return (reply["value"]?.arrayValue ?? []).compactMap(ActivityAccessRequest.init)
  }

  /// Grants or declines one; false when the host refused.
  public func decideActivityAccess(_ requestId: String, granted: Bool) async -> Bool {
    let reply = try? await connection.request(
      "bots.access.decide", ["requestId": .string(requestId), "decision": granted ? "granted" : "declined"])
    return reply?["ok"]?.boolValue == true
  }
}
