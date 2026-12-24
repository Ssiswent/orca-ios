import Foundation

/// A worker a bot's chat started, as `bots.chatTree` lists it under the chat.
public struct BotChatWorker: Sendable, Equatable, Identifiable {
  public enum State: String, Sendable {
    case running, done, failed, unreachable
    case needsYou = "needs-you"
    case askingBot = "asking-bot"
  }

  public var id: String
  public var title: String
  public var branch: String?
  public var state: State
  public var startedAt: Double
  public var settledAt: Double?
  /// `settledAt` only orders the list; the record has no completion time.
  public var settledUndated: Bool
  public var worktreeId: String?
  public var paneKey: String?
  /// `handed-over`, `from-closed-chat` or `automation-terminal`.
  public var note: String?
  public var waitsOnBackground: Bool
  public var idle: Bool
  public var agent: String?
  public var dispatchId: String?
  /// `runtime:<id>` when another paired computer runs it.
  public var hostId: String?

  init?(_ json: JSONValue) {
    guard let key = json["key"]?.stringValue, let state = json["state"]?.stringValue.flatMap(State.init) else { return nil }
    id = key
    self.state = state
    title = json["title"]?.stringValue ?? ""
    branch = json["branch"]?.stringValue
    startedAt = json["startedAt"]?.doubleValue ?? 0
    settledAt = json["settledAt"]?.doubleValue
    settledUndated = json["settledUndated"]?.boolValue == true
    worktreeId = json["worktreeId"]?.stringValue
    paneKey = json["paneKey"]?.stringValue
    note = json["note"]?.stringValue
    waitsOnBackground = json["waitsOnBackground"]?.boolValue == true
    idle = json["idle"]?.boolValue == true
    agent = json["agent"]?.stringValue
    dispatchId = json["dispatchId"]?.stringValue
    hostId = json["hostId"]?.stringValue
  }

  var isWorking: Bool { state == .running && !waitsOnBackground && !idle }
  var settled: Double { settledAt ?? startedAt }
}

/// One of a bot's chats with the workers it started (shared/bots/bot-chat-tree.ts).
public struct BotChat: Sendable, Equatable, Identifiable {
  public struct Run: Sendable, Equatable {
    public var automationId: String
    public var runId: String
    public var worktreeId: String?
    public var paneKey: String?
  }

  public var id: String
  public var title: String
  /// `home`, `side`, `automation` or a connector's source; a newer origin draws as a side chat.
  public var origin: String
  public var originLabel: String?
  public var homeOf: String?
  /// `replying`, `needs-you` or `idle`.
  public var live: String
  public var liveSessionId: String?
  public var lastActiveAt: Double
  public var closed: Bool
  /// A thread the bot started that the owner hasn't opened.
  public var unseen: Bool
  /// A terminal-only automation run: opening it shows its terminal.
  public var run: Run?
  public var foldableRunOf: String?
  public var preview: String?
  public var person: String?
  public var running: [BotChatWorker]
  public var runningTotal: Int
  public var finished: [BotChatWorker]
  public var finishedTotal: Int

  static let origins: Set<String> = [
    "home", "side", "automation", "slack", "linear", "github", "discord", "telegram", "lark", "imessage",
  ]

  init?(_ json: JSONValue) {
    guard let id = json["chatId"]?.stringValue else { return nil }
    self.id = id
    title = json["title"]?.stringValue ?? ""
    let origin = json["origin"]?.stringValue ?? "side"
    self.origin = Self.origins.contains(origin) ? origin : "side"
    originLabel = json["originLabel"]?.stringValue
    homeOf = json["homeOf"]?.stringValue
    live = json["live"]?.stringValue ?? "idle"
    liveSessionId = json["liveSessionId"]?.stringValue
    lastActiveAt = json["lastActiveAt"]?.doubleValue ?? 0
    closed = json["closed"]?.boolValue ?? false
    unseen = json["unseen"]?.boolValue ?? false
    if let run = json["run"], let automation = run["automationId"]?.stringValue, let runId = run["runId"]?.stringValue {
      self.run = Run(
        automationId: automation, runId: runId, worktreeId: run["worktreeId"]?.stringValue, paneKey: run["paneKey"]?.stringValue)
    }
    foldableRunOf = json["foldableRunOf"]?.stringValue
    preview = json["preview"]?.stringValue
    person = json["person"]?["name"]?.stringValue
    running = (json["running"]?.arrayValue ?? []).compactMap(BotChatWorker.init)
    runningTotal = json["runningTotal"]?.intValue ?? running.count
    finished = (json["finished"]?.arrayValue ?? []).compactMap(BotChatWorker.init)
    finishedTotal = json["finishedTotal"]?.intValue ?? finished.count
  }

  public var isHome: Bool { origin == "home" && !closed }
  public var hasWorkers: Bool { runningTotal + finishedTotal > 0 }
  public var isGoing: Bool { live != "idle" || runningTotal > 0 }
  public var waitingCount: Int { running.filter { $0.state == .needsYou }.count }
  public var runningCount: Int { max(0, runningTotal - running.filter { !$0.isWorking }.count) }
  var isRoomSeat: Bool { id.hasPrefix("bot-group-member-") }

  /// A terminal-only run has no chat, and a live Home stays: the bot's mail and connectors land there.
  public var offersDelete: Bool { run == nil && !((origin == "home" || homeOf != nil) && !closed) }

  /// The thread's place or the automation's name, else the service it came from.
  public var place: String? {
    if let originLabel, !originLabel.isEmpty, !title.hasPrefix(originLabel) { return originLabel }
    return BotConnectorName.names[origin]
  }
}

/// A bot's chats in the order its lists draw them, group seats folded into Home Chat.
public struct BotChatTree: Sendable, Equatable {
  public var chats: [BotChat]
  public var workers: [BotChatWorker] { chats.flatMap { $0.running + $0.finished } }

  init(_ json: JSONValue) {
    chats = Self.ordered(Self.own((json["chats"]?.arrayValue ?? []).compactMap(BotChat.init)))
  }

  /// A room's session belongs to its room: its row drops and its workers move under Home Chat.
  static func own(_ chats: [BotChat]) -> [BotChat] {
    let rooms = chats.filter(\.isRoomSeat)
    guard !rooms.isEmpty, let index = chats.firstIndex(where: \.isHome) else { return chats }
    var home = chats[index]
    let moved = rooms.flatMap(\.finished)
    home.running = needsYouFirst(home.running + rooms.flatMap(\.running))
    home.runningTotal += rooms.reduce(0) { $0 + $1.runningTotal }
    home.finished = (home.finished + moved).sorted { $0.settled > $1.settled }
    home.finishedTotal += moved.count
    return chats.compactMap { $0.isRoomSeat ? nil : $0.id == home.id ? home : $0 }
  }

  /// Home first, then what waits on the owner, then what is going, then newest; closed last.
  static func ordered(_ chats: [BotChat]) -> [BotChat] {
    func rank(_ chat: BotChat) -> Int {
      if chat.isHome { return 0 }
      if chat.closed { return 4 }
      if chat.live == "needs-you" || chat.waitingCount > 0 { return 1 }
      return chat.isGoing ? 2 : 3
    }
    return chats.enumerated().sorted {
      (rank($0.element), -$0.element.lastActiveAt, $0.offset) < (rank($1.element), -$1.element.lastActiveAt, $1.offset)
    }.map(\.element)
  }

  static func needsYouFirst(_ workers: [BotChatWorker]) -> [BotChatWorker] {
    workers.filter { $0.state == .needsYou } + workers.filter { $0.state != .needsYou }
  }

  /// Never cut a list to hide exactly one row: the line saying so takes its place.
  public static func shown(_ total: Int, limit: Int) -> Int { total - limit <= 1 ? total : limit }

  public static let step = 8

  /// A row of the list: a chat, or the newest of an automation's finished runs with the older ones folded in.
  public struct Row: Sendable, Equatable, Identifiable {
    public var chat: BotChat
    public var olderRuns: [BotChat]
    /// A search's matching workers; nil when the chat itself matched.
    public var matches: Set<String>?
    public var id: String { chat.id }
  }

  public static func rows(_ chats: [BotChat]) -> [Row] {
    var groups: [[BotChat]] = []
    for chat in chats {
      if let of = chat.foldableRunOf, let last = groups.last?.first, last.foldableRunOf == of, last.closed == chat.closed {
        groups[groups.count - 1].append(chat)
      } else {
        groups.append([chat])
      }
    }
    return groups.flatMap { group -> [Row] in
      // Two runs stay as they are: a fold never hides just one.
      group.count < 3
        ? group.map { Row(chat: $0, olderRuns: [], matches: nil) }
        : [Row(chat: group[0], olderRuns: Array(group.dropFirst()), matches: nil)]
    }
  }

  /// An open chat's workers as shown, and what a step would add.
  public struct Workers: Sendable, Equatable {
    public var running: [BotChatWorker]
    public var finished: [BotChatWorker]
    public var moreRunning: Int
    public var earlier: Int
  }

  public static func workers(_ chat: BotChat, running: Int = 5, finished: Int = 2, matches: Set<String>? = nil) -> Workers {
    let live = needsYouFirst(chat.running)
    if let matches {
      return Workers(
        running: live.filter { matches.contains($0.id) }, finished: chat.finished.filter { matches.contains($0.id) },
        moreRunning: 0, earlier: 0)
    }
    let shownRunning = Array(live.prefix(shown(chat.runningTotal, limit: running)))
    let shownFinished = Array(chat.finished.prefix(shown(chat.finishedTotal, limit: finished)))
    return Workers(
      running: shownRunning, finished: shownFinished, moreRunning: max(0, chat.runningTotal - shownRunning.count),
      earlier: max(0, chat.finishedTotal - shownFinished.count))
  }
}

/// `bots.chats.search`: chats and workers by name, on the host.
public struct BotChatSearch: Sendable, Equatable {
  public var rows: [BotChatTree.Row]
  /// Matches past the ones listed.
  public var more: Int

  init(_ json: JSONValue) {
    let chats = Dictionary((json["chats"]?.arrayValue ?? []).compactMap(BotChat.init).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    rows = (json["matches"]?.arrayValue ?? []).compactMap { match in
      guard let id = match["chatId"]?.stringValue, let chat = chats[id], !chat.isRoomSeat || match["workerKeys"]?.arrayValue != nil
      else { return nil }
      return .init(chat: chat, olderRuns: [], matches: match["workerKeys"]?.arrayValue.map { Set($0.compactMap(\.stringValue)) })
    }
    more = json["more"]?.intValue ?? 0
  }
}

extension HostAPI {
  public static let phoneChatDelete = "agent-session.delete.phone.v1"

  public func botChatTree(botId: String) async throws -> BotChatTree {
    BotChatTree(try await connection.request("bots.chatTree", ["botId": .string(botId)]))
  }

  /// Finds a worker by its Dispatch and opens its chat on the host (`orchestration.partyOpen`); nil when it isn't a
  /// chat, or is gone.
  public func openWorker(dispatch: String) async throws -> (sessionId: String, worktreeId: String)? {
    let reply = try await connection.request(
      "orchestration.partyOpen", ["address": .string("dispatch:\(dispatch)")], timeout: .seconds(15))
    guard reply["location"]?["kind"]?.stringValue == "chat", let sessionId = reply["location"]?["sessionId"]?.stringValue,
      let worktreeId = reply["location"]?["worktreeId"]?.stringValue
    else { return nil }
    return (sessionId, worktreeId)
  }

  /// The chat's finished workers after `last`.
  public func moreFinishedWorkers(botId: String, chatId: String, after last: BotChatWorker) async throws -> [BotChatWorker] {
    let reply = try await connection.request(
      "bots.chatTree",
      [
        "botId": .string(botId), "chatId": .string(chatId),
        "finishedAfter": ["at": .number(last.settled), "key": .string(last.id)],
      ])
    return (reply["chats"]?.arrayValue?.first?["finished"]?.arrayValue ?? []).compactMap(BotChatWorker.init)
  }

  public func searchBotChats(botId: String, query: String) async throws -> BotChatSearch {
    BotChatSearch(try await connection.request("bots.chats.search", ["botId": .string(botId), "query": .string(query)]))
  }

  /// Deletes a chat for good; the host stops it first when it runs. Nil once gone, else why not.
  public func deleteBotChat(sessionId: String) async throws -> String? {
    let reply = try await connection.request("agentSession.delete", ["sessionId": .string(sessionId)], timeout: .seconds(120))
    return reply["outcome"]?.stringValue == "deleted" ? nil : reply["reason"]?.stringValue ?? "refused"
  }
}
