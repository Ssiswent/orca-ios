import CryptoKit
import Foundation

/// A chat's pane address: it follows the conversation, not the tab (agent-session/view/chat-pane-address.ts).
public enum ChatPane {
  private static let prefix = "structured-agent-session-"

  public static func key(_ sessionId: String) -> String {
    let hex = SHA256.hash(data: Data(sessionId.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    let c = Array(hex)
    let part = { (range: Range<Int>) in String(c[range]) }
    return "\(prefix)\(sessionId):\(part(0..<8))-\(part(8..<12))-4\(part(13..<16))-a\(part(17..<20))-\(part(20..<32))"
  }

  /// The session a chat's pane key addresses; nil for a terminal's pane.
  public static func sessionId(of paneKey: String) -> String? {
    guard paneKey.hasPrefix(prefix), let colon = paneKey.lastIndex(of: ":") else { return nil }
    let id = String(paneKey[paneKey.index(paneKey.startIndex, offsetBy: prefix.count)..<colon])
    return key(id) == paneKey ? id : nil
  }
}

/// A connector thread or a chat of the bot, as `folderWorkspace.list` and `bots.chats.own` name its pane.
public struct BotPaneLink: Sendable, Equatable {
  public var paneKey: String
  public var sessionId: String
  /// `slack`, `linear`, `github`…
  public var source: String
  public var externalId: String?
  public var title: String?
  public var place: String?
  /// The thread, not Orca, began the latest turn.
  public var fromConversation: Bool

  init?(_ json: JSONValue) {
    guard let paneKey = json["paneKey"]?.stringValue, let sessionId = json["sessionId"]?.stringValue,
      let source = json["source"]?.stringValue
    else { return nil }
    self.paneKey = paneKey
    self.sessionId = sessionId
    self.source = source
    externalId = json["externalId"]?.stringValue
    title = json["title"]?.stringValue
    place = json["place"]?.stringValue
    fromConversation = json["lastTurn"]?.stringValue == "conversation"
  }
}

/// Someone asking the owner for access to a bot (`bots.access.list`).
public struct BotAccessRequest: Sendable, Equatable, Identifiable {
  public var id: String
  public var botId: String
  /// `slack` or `linear`.
  public var source: String
  public var workspaceId: String
  public var workspaceName: String
  public var personId: String
  public var name: String
  public var handle: String
  /// A real name (Slack) or a verified email (Linear).
  public var detail: String
  public var avatarUrl: String?
  public var createdAt: Double
  public var expiresAt: Double

  init?(_ json: JSONValue) {
    guard let id = json["requestId"]?.stringValue, let botId = json["botId"]?.stringValue, let person = json["requester"],
      let personId = person["id"]?.stringValue
    else { return nil }
    self.id = id
    self.botId = botId
    self.personId = personId
    source = json["source"]?.stringValue ?? "slack"
    workspaceId = json["workspaceId"]?.stringValue ?? ""
    workspaceName = json["workspaceName"]?.stringValue ?? ""
    name = person["name"]?.stringValue ?? ""
    handle = person["handle"]?.stringValue ?? ""
    detail = person["detail"]?.stringValue ?? ""
    avatarUrl = person["avatarUrl"]?.stringValue
    createdAt = json["createdAt"]?.doubleValue ?? 0
    expiresAt = json["expiresAt"]?.doubleValue ?? .infinity
  }

  /// Who it is, by the best name their connector vouched for.
  public var person: String { [name, handle, detail, personId].first { !$0.isEmpty } ?? personId }
}

/// What a bot's row reads beside its record: its own chats, its threads, its count of new suggestions.
public struct BotRowReads: Sendable, Equatable {
  public struct Chat: Sendable, Equatable {
    public var paneKey: String
    public var title: String
  }

  /// Side chats and group seats, by bot.
  public var chats: [String: [Chat]] = [:]
  /// Panes and workspaces that are a teammate's work, by bot; they never speak for it here.
  public var othersPanes: [String: Set<String>] = [:]
  public var othersWorkspaces: [String: Set<String>] = [:]
  /// Their chats and workers: listed with the rest, left out of what is counted.
  public var othersChats: [String: Set<String>] = [:]
  public var othersDispatches: [String: Set<String>] = [:]
  /// Threads by folder workspace id.
  public var links: [String: [BotPaneLink]] = [:]
  public var newSuggestions: [String: Int] = [:]
  public var access: [BotAccessRequest] = []

  public init() {}
}

/// A bot row's second line (shared/bots/bot-row-line.ts): what needs the owner, else what it is doing, else
/// what it did last or waits for.
public enum BotRowLine: Sendable, Equatable {
  /// A thread's service and place, or (no source) a group's room.
  public struct Place: Sendable, Equatable {
    public var source: String?
    public var label: String
  }

  case paused
  case replying(Place?, paneKey: String)
  case activity(Place?, text: String, at: Double?, paneKey: String)
  /// The agent watches background work; it says so instead of its last tool.
  case monitoring(Place?, paneKey: String)
  case stopping(Place?, paneKey: String)
  case needYouElsewhere(Int)
  case workingElsewhere(Int)
  case wait(BotWait, more: Int)

  public var paneKey: String? {
    switch self {
    case .replying(_, let key), .activity(_, _, _, let key), .monitoring(_, let key), .stopping(_, let key): key
    default: nil
    }
  }

  public var at: Double? {
    if case .activity(_, _, let at, _) = self { return at }
    return nil
  }
}

/// A chat stopped on its provider's usage limit.
public struct UsageLimitStop: Sendable, Equatable {
  public var sessionId: String
  public var workspaceId: String
  public var name: String?
  /// When Orca goes on with it, else when the limit resets.
  public var at: Double
  public var continues: Bool
}

/// One bot row as its desktop would draw it.
public struct BotRowFacts: Sendable, Equatable {
  public enum Face: Sendable, Equatable { case ask, working, asleep, unread, idle, limited }

  public var line: BotRowLine?
  public var face: Face
  /// Its own chats still asking, newest first.
  public var asking: [Worktree.Agent]
  public var askingWorkers: Int
  public var itemsNeedingYou: Int
  public var access: [BotAccessRequest]
  public var newSuggestions: Int
  public var limit: UsageLimitStop?
  /// The newest thing its own chats did.
  public var activityAt: Double

  public var needsYou: Int { asking.count + askingWorkers + itemsNeedingYou + access.count }

  /// The chat whose words the row shows, when it isn't the Home Chat: a tap opens it.
  public var paneKey: String? {
    let home = homePane
    if let first = asking.first { return first.paneKey == home ? nil : first.paneKey }
    if let limit { return ChatPane.key(limit.sessionId) == home ? nil : ChatPane.key(limit.sessionId) }
    guard let key = line?.paneKey else { return nil }
    return key == home ? nil : key
  }

  var homePane: String?

  public init(
    bot: Bot, listing: BotsListing, reads: BotRowReads, worktrees: [Worktree], online: Bool, stops: [UsageLimitStop], now: Double
  ) {
    let home = worktrees.first { $0.id == bot.homeWorktreeId }
    let others = reads.othersPanes[bot.id] ?? []
    let rows = (home?.agents ?? []).filter { !others.contains($0.paneKey) }
    homePane = bot.chatSessionId.map(ChatPane.key)
    let workers = Self.workers(of: bot, in: worktrees).filter {
      !(reads.othersWorkspaces[bot.id]?.contains($0.id) ?? false)
    }
    asking = online ? rows.filter { $0.asksOwner(now: now) }.sorted { ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0) } : []
    askingWorkers = online ? workers.filter { $0.displayStatus == "permission" }.count : 0
    itemsNeedingYou = online ? listing.needsYou[bot.id] ?? 0 : 0
    access = online ? reads.access.filter { $0.botId == bot.id && $0.expiresAt > now } : []
    newSuggestions = online ? reads.newSuggestions[bot.id] ?? 0 : 0
    activityAt = rows.map { $0.stateStartedAt ?? $0.updatedAt ?? 0 }.max() ?? 0
    let workingWorkers = online ? workers.filter { ["working", "monitoring"].contains($0.displayStatus) }.count : 0
    line = online
      ? Self.line(
        bot: bot, rows: rows, homePane: homePane, links: reads.links[bot.folderWorkspaceId] ?? [],
        chats: reads.chats[bot.id] ?? [], waits: listing.waits[bot.id] ?? [],
        needsYou: asking.count + askingWorkers + itemsNeedingYou + access.count, workingWorkers: workingWorkers, now: now)
      : bot.paused ? .paused : nil

    let working = online && (rows.contains { $0.isBusy(now: now) } || home?.displayStatus == "working")
    let needs = asking.count + askingWorkers + itemsNeedingYou + access.count > 0
    let quiet: Bool = switch line {
    case nil, .activity, .monitoring, .stopping, .wait: true
    case .paused, .replying, .needYouElsewhere, .workingElsewhere: false
    }
    if online, !working, asking.isEmpty, askingWorkers == 0, workingWorkers == 0, quiet {
      let places = Set([bot.homeWorktreeId] + workers.map(\.id))
      limit = stops.first { places.contains($0.workspaceId) }
    }
    face =
      !online || bot.paused ? .asleep
      : needs ? .ask : limit != nil ? .limited : working ? .working : home?.unread == true ? .unread : .idle
  }

  /// The workspaces made for the bot, and the ones made for those.
  public static func workers(of bot: Bot, in worktrees: [Worktree]) -> [Worktree] {
    var found: [Worktree] = []
    var parents: Set<String> = []
    for worktree in worktrees where worktree.parentWorkspaceKey == bot.homeWorktreeId && !worktree.isArchived {
      if parents.insert(worktree.id).inserted { found.append(worktree) }
    }
    var index = 0
    while index < found.count {
      let parent = found[index].id
      for child in worktrees where child.parentWorktreeId == parent && !child.isArchived && parents.insert(child.id).inserted {
        found.append(child)
      }
      index += 1
    }
    return found
  }

  private static func line(
    bot: Bot, rows: [Worktree.Agent], homePane: String?, links: [BotPaneLink], chats: [BotRowReads.Chat], waits: [BotWait],
    needsYou: Int, workingWorkers: Int, now: Double
  ) -> BotRowLine? {
    if bot.paused { return .paused }
    typealias Candidate = (row: Worktree.Agent, place: BotRowLine.Place?)
    let linkOf = Dictionary(links.map { ($0.paneKey, $0) }, uniquingKeysWith: { $1 })
    let chatOf = Dictionary(chats.map { ($0.paneKey, $0) }, uniquingKeysWith: { $1 })
    var own: [Candidate] = []
    var rest: [Worktree.Agent] = []
    for row in rows {
      if row.paneKey == homePane {
        // First, so Home Chat wins a tie.
        own.insert((row, nil), at: 0)
      } else if let link = linkOf[row.paneKey] {
        let label = link.place ?? linearKey(link) ?? BotConnectorName.of(link.source)
        own.append((row, link.fromConversation ? .init(source: link.source, label: label) : nil))
      } else if let chat = chatOf[row.paneKey] {
        let room = ChatPane.sessionId(of: chat.paneKey)?.hasPrefix("bot-group-member-") == true
        own.append((row, room ? .init(source: nil, label: chat.title) : nil))
      } else {
        rest.append(row)
      }
    }
    func newest(_ only: (Worktree.Agent) -> Bool) -> Candidate? {
      own.filter { only($0.row) }.reduce(nil as Candidate?) { best, next in
        best.map { ($0.row.updatedAt ?? 0) >= (next.row.updatedAt ?? 0) } == true ? best : next
      }
    }
    func say(_ pick: Candidate) -> BotRowLine {
      let row = pick.row
      if row.isStopping, row.state == "working" { return .stopping(pick.place, paneKey: row.paneKey) }
      if row.state == "working", row.isMonitoring { return .monitoring(pick.place, paneKey: row.paneKey) }
      guard let text = row.compactLine else { return .replying(pick.place, paneKey: row.paneKey) }
      return .activity(pick.place, text: text, at: row.stateStartedAt ?? row.updatedAt, paneKey: row.paneKey)
    }
    if let asking = newest({ $0.state == "blocked" || $0.state == "waiting" }) { return say(asking) }
    if needsYou > 0 { return .needYouElsewhere(needsYou) }
    if let working = newest({ $0.state == "working" }) { return say(working) }
    let elsewhere = rest.filter { $0.state == "working" }.count + workingWorkers
    if elsewhere > 0 { return .workingElsewhere(elsewhere) }
    let since = bot.chatStartedAt ?? 0
    let said = newest { row in
      row.compactLine != nil && (row.paneKey == homePane || (row.stateStartedAt ?? row.updatedAt ?? 0) > since)
    }
    if let said { return say(said) }
    let left = waits.filter { ($0.by ?? .infinity) > now }
    return left.first.map { .wait($0, more: left.count - 1) }
  }

  /// "ENG-42 · …": a Linear thread's title starts with its issue, for links from before places were kept.
  private static func linearKey(_ link: BotPaneLink) -> String? {
    guard link.source == "linear", let title = link.title,
      let range = title.range(of: "^[A-Z][A-Z0-9]*-\\d+\\b", options: .regularExpression)
    else { return nil }
    return String(title[range])
  }
}

/// The connectors' own names, the same in every language.
public enum BotConnectorName {
  public static let names = [
    "slack": "Slack", "linear": "Linear", "github": "GitHub", "discord": "Discord", "telegram": "Telegram",
    "lark": "Feishu/Lark", "imessage": "iMessage", "google": "Google", "webhook": "Webhook",
  ]

  public static func of(_ source: String) -> String { names[source] ?? source.capitalized }
}

extension Worktree.Agent {
  /// Asking still: a silent terminal's ask goes stale after 30 minutes, a chat the host owns doesn't.
  public func asksOwner(now: Double) -> Bool {
    (state == "blocked" || state == "waiting") && isFresh(now: now)
  }

  func isBusy(now: Double) -> Bool { state == "working" && isFresh(now: now) }

  /// What the agent itself last reported; nil when it has said nothing yet.
  public var compactLine: String? {
    if state == "working" || state == "blocked" || state == "waiting", let toolName, !toolName.isEmpty {
      return [toolName, toolInput].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ": ")
    }
    let said = lastAssistantMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return said.isEmpty ? nil : said
  }
}

extension HostAPI {
  /// The four small reads a bot row needs; each is skipped on a host without it.
  public func botRowReads() async -> BotRowReads {
    async let ownReply = try? connection.request("bots.chats.own", [:])
    async let folderReply = try? connection.request("folderWorkspace.list", [:])
    async let unseenReply = try? connection.request("bots.upNext.unseen", [:])
    async let accessReply = botAccessRequests()
    var reads = BotRowReads()
    let own = await ownReply
    reads.chats = (own?["chats"]?.objectValue ?? [:]).mapValues { list in
      (list.arrayValue ?? []).compactMap { chat in
        guard let key = chat["paneKey"]?.stringValue, let title = chat["title"]?.stringValue else { return nil }
        return .init(paneKey: key, title: title)
      }
    }
    for (botId, work) in own?["othersWork"]?.objectValue ?? [:] {
      reads.othersPanes[botId] = Set((work["paneKeys"]?.arrayValue ?? []).compactMap(\.stringValue))
      reads.othersChats[botId] = Set((work["chatIds"]?.arrayValue ?? []).compactMap(\.stringValue))
      reads.othersDispatches[botId] = Set((work["dispatchIds"]?.arrayValue ?? []).compactMap(\.stringValue))
      reads.othersWorkspaces[botId] = Set(
        (work["workspaces"]?.arrayValue ?? []).compactMap { workspace in
          guard workspace["environmentId"]?.stringValue == nil else { return nil }
          let key = workspace["key"]?.stringValue
          return key.map { $0.hasPrefix("worktree:") ? String($0.dropFirst("worktree:".count)) : $0 }
        })
    }
    for folder in await folderReply?["folderWorkspaces"]?.arrayValue ?? [] {
      let links = (folder["externalConversations"]?.arrayValue ?? []).compactMap(BotPaneLink.init)
      if let id = folder["id"]?.stringValue, !links.isEmpty { reads.links[id] = links }
    }
    reads.newSuggestions = (await unseenReply?["unseen"]?.objectValue ?? [:]).compactMapValues(\.intValue)
    reads.access = await accessReply ?? []
    return reads
  }

  /// People waiting for access to this host's bots; nil when the host can't say.
  public func botAccessRequests() async -> [BotAccessRequest]? {
    guard let reply = try? await connection.request("bots.access.list", [:]), reply["ok"]?.boolValue == true else { return nil }
    return (reply["value"]?.arrayValue ?? []).compactMap(BotAccessRequest.init)
  }

  /// Grants or declines an access request; the host's error code when it refuses, nil once done.
  public func decideBotAccess(requestId: String, granted: Bool) async -> String? {
    do {
      let reply = try await connection.request(
        "bots.access.decide", ["requestId": .string(requestId), "decision": granted ? "granted" : "declined"])
      return reply["ok"]?.boolValue == true ? nil : reply["error"]?.stringValue ?? "failed"
    } catch {
      return "failed"
    }
  }
}
