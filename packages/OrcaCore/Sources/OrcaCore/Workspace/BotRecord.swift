import Foundation

/// What the desktop alerts its owner about for one bot.
public struct BotNotifications: Sendable, Equatable {
  public var needsPermission: Bool
  public var taskComplete: Bool
  public var couldNotFinish: Bool

  init(_ json: JSONValue?) {
    needsPermission = json?["needsPermission"]?.boolValue ?? true
    taskComplete = json?["taskComplete"]?.boolValue ?? true
    couldNotFinish = json?["couldNotFinish"]?.boolValue ?? true
  }

  /// `bots.update` takes all three together.
  public var json: JSONValue {
    ["needsPermission": .bool(needsPermission), "taskComplete": .bool(taskComplete), "couldNotFinish": .bool(couldNotFinish)]
  }
}

/// Someone the owner lets ask the bot, by their id on one connector's service.
public struct BotMember: Sendable, Equatable, Identifiable {
  public var userId: String
  public var name: String
  /// `slack`, `linear`, `github`, `discord`…; entries from before sources are Slack's.
  public var source: String
  public var workspaceId: String?
  public var avatarUrl: String?
  /// `app`, `role` or `group`; nil for a person.
  public var kind: String?

  public var id: String { "\(source)\n\(workspaceId ?? "")\n\(userId)" }

  public init(userId: String, name: String, source: String, workspaceId: String?, avatarUrl: String? = nil, kind: String? = nil) {
    self.userId = userId
    self.name = name
    self.source = source
    self.workspaceId = workspaceId
    self.avatarUrl = avatarUrl
    self.kind = kind
  }

  init?(_ json: JSONValue) {
    guard let id = json["id"]?.stringValue, !id.isEmpty else { return nil }
    userId = id
    name = json["name"]?.stringValue ?? ""
    source = json["source"]?.stringValue ?? "slack"
    workspaceId = json["workspaceId"]?.stringValue
    avatarUrl = json["avatarUrl"]?.stringValue
    kind = json["kind"]?.stringValue
  }

  /// The `bots.update` that takes them off.
  public var removalUpdate: JSONValue {
    var value: [String: JSONValue] = ["id": .string(userId), "source": .string(source)]
    if let workspaceId { value["workspaceId"] = .string(workspaceId) }
    return ["removeMember": .object(value)]
  }

  public var json: JSONValue {
    var value: [String: JSONValue] = ["id": .string(userId), "name": .string(name), "source": .string(source)]
    if let workspaceId { value["workspaceId"] = .string(workspaceId) }
    if let avatarUrl { value["avatarUrl"] = .string(avatarUrl) }
    if let kind { value["kind"] = .string(kind) }
    return .object(value)
  }
}

/// How long an untouched item waits before it moves to Stale.
public enum BotItemsStale: Sendable, Hashable, CaseIterable {
  case days(Int)
  case never

  public static let allCases: [BotItemsStale] = [.days(3), .days(5), .days(7), .days(14), .never]
  public static let standard = BotItemsStale.days(5)

  init(_ json: JSONValue?) {
    if let days = json?.intValue { self = .days(days) } else { self = json?.stringValue == "never" ? .never : .standard }
  }

  public var days: Double? {
    if case .days(let days) = self { return Double(days) }
    return nil
  }

  public var json: JSONValue {
    if case .days(let days) = self { return .number(Double(days)) }
    return "never"
  }
}

extension Bot {
  public var itemsStale: BotItemsStale { BotItemsStale(raw["itemsStale"]) }
  /// The projects whose skills it loads.
  public var skillProjects: [String] { (raw["skillProjects"]?.arrayValue ?? []).compactMap(\.stringValue) }
  /// The link it was made from.
  public var sharedFromId: String? { raw["sharedFrom"]?["shareId"]?.stringValue }

  /// What can start its automations: the connectors it is in.
  public var connectorSources: Set<String> {
    var sources = Set<String>()
    if raw["slack"]?.objectValue != nil || raw["slackApps"]?.arrayValue?.isEmpty == false { sources.insert("slack") }
    if raw["linear"]?.objectValue != nil || raw["linearWorkspaces"]?.arrayValue?.isEmpty == false { sources.insert("linear") }
    if raw["github"]?.objectValue != nil { sources.insert("github") }
    if raw["discordServers"]?.arrayValue?.isEmpty == false { sources.insert("discord") }
    if raw["telegramBots"]?.arrayValue?.isEmpty == false { sources.insert("telegram") }
    if raw["larkApps"]?.arrayValue?.isEmpty == false { sources.insert("lark") }
    return sources
  }
}

/// The desktop's Bot options: how it lists its bots, followed here read-only.
public struct BotSidebarView: Sendable, Equatable {
  public enum Sort: String, Sendable { case manual, smart, recent, name }

  public var sort = Sort.manual
  public var hidePaused = false
  public var hideSleeping = false
  public var hideShared = false

  public init() {}

  init(_ json: JSONValue?) {
    sort = json?["sortBy"]?.stringValue.flatMap(Sort.init) ?? .manual
    hidePaused = json?["hidePausedBots"]?.boolValue == true
    hideSleeping = json?["hideSleepingBots"]?.boolValue == true
    hideShared = json?["hideSharedBots"]?.boolValue == true
  }
}

extension BotSidebarView {
  /// A bot or a room among the desktop's own rows.
  public struct Entry: Sendable, Equatable {
    public var id: String
    public var name: String
    public var isBot: Bool
    public var order: Double?
    public var createdAt: Double
    public var paused = false
    public var shared = false
    /// Nothing running, waiting or unread.
    public var asleep = false
    /// 0 needs the owner, 1 unread, 2 working, 3 quiet.
    public var priority = 3
    public var activityAt: Double

    public init(id: String, name: String, isBot: Bool, order: Double?, createdAt: Double, activityAt: Double) {
      self.id = id
      self.name = name
      self.isBot = isBot
      self.order = order
      self.createdAt = createdAt
      self.activityAt = activityAt
    }
  }

  /// The rows as the desktop lists them (shared/bots/bot-sidebar-view.ts). Rooms are never hidden.
  public func arranged(_ entries: [Entry]) -> [Entry] {
    // In the saved order, new ones on top.
    let placed = entries.enumerated().sorted { a, b in
      let (left, right) = (a.element.order ?? -.infinity, b.element.order ?? -.infinity)
      if left != right { return left < right }
      if a.element.createdAt != b.element.createdAt { return a.element.createdAt > b.element.createdAt }
      return a.offset < b.offset
    }.map(\.element).filter { entry in
      !entry.isBot || !((hidePaused && entry.paused) || (hideSleeping && entry.asleep) || (hideShared && entry.shared))
    }
    func sorted(_ before: (Entry, Entry) -> Bool?) -> [Entry] {
      placed.enumerated().sorted { a, b in before(a.element, b.element) ?? (a.offset < b.offset) }.map(\.element)
    }
    switch sort {
    case .manual: return placed
    case .name:
      return sorted { a, b in
        switch a.name.compare(b.name, options: [.caseInsensitive, .diacriticInsensitive], locale: .current) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: nil
        }
      }
    case .smart, .recent:
      return sorted { a, b in
        if sort == .smart, a.priority != b.priority { return a.priority < b.priority }
        let (left, right) = (max(a.activityAt, a.createdAt), max(b.activityAt, b.createdAt))
        return left == right ? nil : left > right
      }
    }
  }

  /// `entries` in the order of `ids`; a row not in it, made since, leads as a new row does.
  public static func ordered(_ entries: [Entry], by ids: [String]) -> [Entry] {
    let rank = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    return entries.enumerated().sorted {
      (rank[$0.element.id] ?? -1, $0.offset) < (rank[$1.element.id] ?? -1, $1.offset)
    }.map(\.element)
  }

  /// The places these rows may take, lowest first. The desktop numbers one list across every computer, so these
  /// rows trade the places they hold; rows never placed, or sharing a place, are numbered from 0.
  public static func places(_ entries: [Entry]) -> [Double] {
    let held = entries.compactMap(\.order)
    return held.count == entries.count && Set(held).count == held.count ? held.sorted() : entries.indices.map(Double.init)
  }

  /// A phone starts with three rows, and every one that needs the owner or works; it never hides a single row.
  public static func capped(_ entries: [Entry], limit: Int = 3) -> [Entry] {
    let shown = entries.enumerated().filter { $0.offset < limit || $0.element.priority == 0 || $0.element.priority == 2 }
      .map(\.element)
    return shown.count == entries.count - 1 ? entries : shown
  }
}

/// One of the desktop's sidebar folders for bots and rooms (shared/bots/bot-folder-mirror.ts).
public struct BotFolder: Sendable, Equatable, Identifiable {
  public enum Icon: Sendable, Equatable {
    case lucide(String)
    case text(String)
  }

  public var id: String
  public var name: String
  public var folded: Bool
  /// Bot ids, and `group:<id>` or a bare id for rooms.
  public var keys: [String]
  public var icon: Icon?
  public var color: String?

  static func list(_ json: JSONValue?) -> [BotFolder] {
    var ids = Set<String>()
    var claimed = Set<String>()
    return (json?["folders"]?.arrayValue ?? []).prefix(100).compactMap { folder in
      guard let id = folder["id"]?.stringValue, !id.isEmpty, ids.insert(id).inserted,
        let name = folder["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty
      else { return nil }
      var icon: Icon?
      if let lucide = folder["icon"]?.stringValue { icon = .lucide(lucide) }
      switch folder["icon"]?["type"]?.stringValue {
      case "lucide": icon = folder["icon"]?["name"]?.stringValue.map(Icon.lucide)
      case "emoji": icon = folder["icon"]?["emoji"]?.stringValue.map(Icon.text)
      case "letters": icon = folder["icon"]?["text"]?.stringValue.map(Icon.text)
      default: break
      }
      return BotFolder(
        id: id, name: name, folded: folder["folded"]?.boolValue == true,
        keys: (folder["keys"]?.arrayValue ?? []).compactMap(\.stringValue).filter { claimed.insert($0).inserted },
        icon: icon, color: folder["color"]?.stringValue)
    }
  }
}

/// Something a bot waits for before it goes on, by the name the bot gave it.
public struct BotWait: Sendable, Equatable {
  public var label: String
  /// Epoch milliseconds; nil waits without a deadline.
  public var by: Double?
}

/// The host's bots and their open asks.
public struct BotsListing: Sendable, Equatable {
  /// False when the host has bots turned off; its bot homes then list as ordinary folders.
  public var enabled: Bool
  public var bots: [Bot]
  /// Each bot's Needs you items that are not stale.
  public var needsYou: [String: Int]
  /// When `needsYou` changes on its own, in milliseconds: a snoozed item comes back without an event.
  public var needsYouStaleIn: Double?
  public var waits: [String: [BotWait]]
  /// Workspaces a bot made leave their project's section.
  public var hidesBotWorkspaces: Bool
  public var view: BotSidebarView
  public var folders: [BotFolder]
  /// The host's link to Orca's cloud for connectors; nil from an older host.
  public var connectorStatus: String?
  /// Its Orca Cloud answers an event in the event's own thread.
  public var threadReplies = false

  public init() {
    enabled = false
    bots = []
    needsYou = [:]
    waits = [:]
    hidesBotWorkspaces = false
    view = BotSidebarView()
    folders = []
  }

  init(_ json: JSONValue) {
    enabled = json["botsEnabled"]?.boolValue ?? false
    // One malformed bot is dropped, not the rest.
    bots = enabled ? (json["bots"]?.arrayValue ?? []).compactMap(Bot.init) : []
    needsYou = (json["needsYou"]?.objectValue ?? [:]).compactMapValues(\.intValue).filter { $0.value >= 0 }
    needsYouStaleIn = json["needsYouStaleInMs"]?.doubleValue
    waits = (json["waits"]?.objectValue ?? [:]).mapValues { list in
      (list.arrayValue ?? []).compactMap { wait in
        wait["label"]?.stringValue.map { BotWait(label: $0, by: wait["by"]?.doubleValue) }
      }
    }
    hidesBotWorkspaces = json["hideBotCreatedWorkspaces"]?.boolValue ?? false
    view = BotSidebarView(json["botSidebarView"])
    folders = BotFolder.list(json["botSidebarFolders"])
    connectorStatus = json["connectorStatus"]?.stringValue
    threadReplies = json["threadReplies"]?.boolValue ?? false
  }
}

/// Where a host stands with bots, for the lists' end lines.
public enum BotsAvailability: Sendable, Equatable {
  /// Not read yet on this connection.
  case loading
  case ready
  /// The owner turned bots off on the desktop.
  case off
  /// The desktop predates bots on phones.
  case unsupported
  case failed
}

extension BotAutomationRow {
  /// `skipped_needs_interactive_auth`: the last run stopped at a sign-in.
  public var needsSignIn: Bool { lastRunStatus == "skipped_needs_interactive_auth" }
  /// Events alone start an automation dated past the year 9999.
  public var hasSchedule: Bool { dtstart < AutomationSchedule.eventOnlyStart }

  /// The sources of its events the bot has no connector for, so they never start it. A host's list doesn't say
  /// whether its cloud takes webhooks, so those count as heard.
  public func unheardSources(_ bot: Bot) -> [String] {
    var heard = bot.connectorSources.union(["webhook"])
    if bot.google { heard.formUnion(["gmail", "calendar"]) }
    return on.map(\.source).reduce(into: []) { if !heard.contains($1), !$0.contains($1) { $0.append($1) } }
  }
}

extension HostAPI {
  public func setBotAutomation(id: String, enabled: Bool) async throws {
    _ = try await connection.request("automation.update", ["id": .string(id), "updates": ["enabled": .bool(enabled)]])
  }

  public func runBotAutomation(id: String) async throws {
    _ = try await connection.request("automation.runNow", ["id": .string(id)])
  }

  /// Also how a wait is cancelled, which never runs it.
  public func deleteBotAutomation(id: String) async throws {
    _ = try await connection.request("automation.delete", ["id": .string(id)])
  }
}

/// An automation or a wait of a bot, as `bots.activity` lists it.
public struct BotAutomationRow: Sendable, Equatable, Identifiable {
  public struct Event: Sendable, Equatable {
    public var source: String
    public var event: String?
  }

  public var id: String
  public var name: String
  public var enabled: Bool
  public var nextRunAt: Double
  public var updatedAt: Double
  public var dtstart: Double
  public var rrule: String
  public var on: [Event]
  /// A one-time wait; `by` is its deadline.
  public var once: Bool
  public var by: Double?
  public var failing: Bool
  public var lastRunStatus: String?
  public var lastRunAt: Double?

  init?(_ json: JSONValue) {
    guard let automation = json["automation"], let id = automation["id"]?.stringValue, !id.isEmpty else { return nil }
    self.id = id
    name = automation["name"]?.stringValue ?? ""
    enabled = automation["enabled"]?.boolValue ?? false
    nextRunAt = automation["nextRunAt"]?.doubleValue ?? 0
    updatedAt = automation["updatedAt"]?.doubleValue ?? 0
    dtstart = automation["dtstart"]?.doubleValue ?? 0
    rrule = automation["rrule"]?.stringValue ?? ""
    on = (automation["on"]?.arrayValue ?? []).compactMap { trigger in
      trigger["source"]?.stringValue.map { Event(source: $0, event: trigger["event"]?.stringValue) }
    }
    once = automation["once"]?.objectValue != nil
    by = automation["once"]?["by"]?.doubleValue
    failing = json["failing"]?.boolValue ?? false
    lastRunStatus = json["lastRun"]?["status"]?.stringValue
    lastRunAt = json["lastRun"]?["at"]?.doubleValue
  }
}

/// Something the bot suggests doing, from a look around.
public struct BotSuggestion: Sendable, Equatable, Identifiable {
  public var id: String
  public var title: String
  public var why: String
  public var link: String?
  /// `slack`, `linear` or `github`.
  public var source: String?
  public var createdAt: Double

  init?(_ json: JSONValue) {
    guard let id = json["id"]?.stringValue, let title = json["title"]?.stringValue else { return nil }
    self.id = id
    self.title = title
    why = json["why"]?.stringValue ?? ""
    link = json["link"]?.stringValue
    source = json["source"]?.stringValue
    createdAt = json["createdAt"]?.doubleValue ?? 0
  }
}

/// A bot's Look around as it stands: its last look and what it found.
public struct BotUpNext: Sendable, Equatable {
  public var lastLookedAt: Double?
  public var nextAt: Double?
  public var running: Bool
  public var seenAt: Double
  public var error: String?
  public var items: [BotSuggestion]

  init?(_ json: JSONValue?) {
    guard let json, let state = json["state"] else { return nil }
    lastLookedAt = state["lastLookedAt"]?.doubleValue
    nextAt = state["nextAt"]?.doubleValue
    running = state["running"]?.boolValue ?? false
    seenAt = state["seenAt"]?.doubleValue ?? 0
    error = state["error"]?.stringValue
    items = (json["items"]?.arrayValue ?? []).compactMap(BotSuggestion.init)
  }
}

/// A worker, automation run or connector thread around the bot (`bots.activity` rows).
public struct BotActivityRow: Sendable, Equatable, Identifiable {
  /// `worker`, `run` or `thread`.
  public var kind: String
  public var id: String
  public var title: String
  /// `working`, `permission`, `blocked`, `waiting`, `done`…
  public var dot: String
  public var sessionId: String?
  public var workspaceId: String?
  public var paneKey: String?
  public var automationId: String?
  public var hostId: String?
  public var dispatchId: String?

  init?(_ json: JSONValue) {
    guard let kind = json["kind"]?.stringValue, ["worker", "run", "thread"].contains(kind), let key = json["key"]?.stringValue
    else { return nil }
    self.kind = kind
    id = key
    title = json["title"]?.stringValue ?? json["automationName"]?.stringValue ?? ""
    dot = json["dot"]?.stringValue ?? "idle"
    sessionId = json["sessionId"]?.stringValue
    workspaceId = json["workspaceId"]?.stringValue
    paneKey = json["paneKey"]?.stringValue
    automationId = json["automationId"]?.stringValue
    hostId = json["hostId"]?.stringValue
    dispatchId = json["dispatchId"]?.stringValue
  }

  public var waitsOnOwner: Bool { ["blocked", "waiting", "permission"].contains(dot) }
}

public struct BotActivity: Sendable, Equatable {
  public var workers: [BotActivityRow]
  public var inProgress: [BotActivityRow]
  public var automations: [BotAutomationRow]
  public var waits: [BotAutomationRow]
  /// Nil while Look around is off.
  public var upNext: BotUpNext?

  init(_ json: JSONValue) {
    workers = (json["workers"]?.arrayValue ?? []).compactMap(BotActivityRow.init)
    inProgress = (json["inProgress"]?.arrayValue ?? []).compactMap(BotActivityRow.init)
    automations = (json["automations"]?.arrayValue ?? []).compactMap(BotAutomationRow.init)
    waits = (json["waits"]?.arrayValue ?? []).compactMap(BotAutomationRow.init)
    upNext = BotUpNext(json["upNext"])
  }

  /// Workers, runs and threads waiting on an approval or an answer.
  public var asks: [BotActivityRow] { (workers + inProgress).filter(\.waitsOnOwner) }
}

extension HostAPI {
  /// Opens the bot's Home Chat, starting it for a bot that never ran; the chat's session id.
  public func openBotHomeChat(botId: String) async throws -> String {
    let reply = try await connection.request("bots.chat.open", ["botId": .string(botId)])
    guard let id = reply["sessionId"]?.stringValue, !id.isEmpty else { throw Self.invalidBotReply }
    return id
  }

  /// A new side chat with the bot (`bots.session.start`). The same `newChatId` on a retry starts one chat.
  public func startBotChat(botId: String, agent: String? = nil, newChatId: String) async throws -> String {
    var params: [String: JSONValue] = ["botId": .string(botId), "newChatId": .string(newChatId)]
    if let agent { params["agent"] = .string(agent) }
    let reply = try await connection.request("bots.session.start", .object(params))
    guard let id = reply["sessionId"]?.stringValue, !id.isEmpty else { throw Self.invalidBotReply }
    return id
  }

  /// A fresh Home Chat; the old conversation stays in the bot's chats.
  public func resetBotHomeChat(botId: String) async throws -> String {
    let reply = try await connection.request("bots.chat.reset", ["botId": .string(botId)])
    guard let id = reply["sessionId"]?.stringValue, !id.isEmpty else { throw Self.invalidBotReply }
    return id
  }

  /// What the bot is doing; nil from a host without the read.
  public func botActivity(botId: String) async throws -> BotActivity? {
    let reply = try await connection.request("bots.activity", ["botId": .string(botId)])
    return reply["activity"].map(BotActivity.init)
  }

  /// Saves settings; the host answers with the whole bot.
  public func updateBot(botId: String, _ updates: JSONValue) async throws -> Bot {
    let reply = try await connection.request("bots.update", ["botId": .string(botId), "updates": updates])
    guard let bot = reply["bot"].flatMap(Bot.init) else { throw Self.invalidBotReply }
    return bot
  }

  public func removeBotMember(botId: String, _ member: BotMember) async throws -> Bot {
    try await updateBot(botId: botId, member.removalUpdate)
  }

  /// Its folder stays, with its soul and memory: `deleteFolder` is never sent.
  public func deleteBot(botId: String) async throws {
    let reply = try await connection.request("bots.delete", ["botId": .string(botId)])
    guard reply["deleted"]?.boolValue == true else { throw Self.invalidBotReply }
  }

  /// The words Start puts in Home Chat's composer.
  public func startBotSuggestion(botId: String, suggestionId: String) async throws -> String {
    let reply = try await connection.request(
      "bots.suggestions.start", ["botId": .string(botId), "suggestionId": .string(suggestionId)])
    return reply["ask"]?.stringValue ?? ""
  }

  public func dismissBotSuggestion(botId: String, suggestionId: String) async throws {
    _ = try await connection.request(
      "bots.suggestions.dismiss", ["botId": .string(botId), "suggestionId": .string(suggestionId)])
  }

  public func markBotSuggestionsSeen(botId: String) async {
    _ = try? await connection.request("bots.upNext.seen", ["botId": .string(botId)])
  }

  /// An uploaded picture as PNG; nil when the bot has none or the host can't be asked.
  public func botAvatar(botId: String) async -> Data? {
    let reply = try? await connection.request("bots.avatar.read", ["botId": .string(botId)])
    return reply?["png"]?.stringValue.flatMap { Data(base64Encoded: $0.split(separator: ",").last.map(String.init) ?? $0) }
  }

  public static var invalidBotReply: RPCError { RPCError(code: "invalid_reply", message: "", data: nil) }
}
