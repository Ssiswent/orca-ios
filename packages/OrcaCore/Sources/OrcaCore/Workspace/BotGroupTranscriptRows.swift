import Foundation

/// The posts, replies and typed activity the room can display, in history order.
public struct BotGroupTranscriptRow: Equatable, Identifiable, Sendable {
  public enum Delivery: Equatable, Sendable {
    case sending, failed
  }

  public enum Activity: Equatable, Sendable {
    case asked(from: String, to: String)
    case told(from: String, to: String)
    case readReply(bot: String, peer: String)
    case readItems(bot: String)
    case followedUp(bot: String)
    case paused(count: Int)
    /// An automation's run posted it; its words are the automation's, not the owner's.
    case automation(name: String)
  }

  /// Whose words follow, and where they stand.
  public struct Head: Equatable, Sendable {
    public enum Verdict: Equatable, Sendable { case worked, interrupted, failed }

    public enum State: Equatable, Sendable {
      case removed, queued, starting, notStarted, ended
      case working(since: Double?)
      case worked(seconds: Double, Verdict)
      case remote(BotGroupMessage.RemoteAsk.Status, computer: String)
    }

    public var operationId: String
    public var botId: String?
    public var face: Bot
    public var state: State
    /// What a turn that went through did.
    public var summary: TurnSummary?
    public var canStop = false
    public var canExpand = false
    public var isExpanded = false
    /// Reply to it from here when no words of its own are drawn under it.
    public var canReply = false
  }

  public enum Note: Equatable, Sendable {
    case error(String, BotFailure?)
    case ending(BotGroupMessage.Turn.Ending)
    case nothingToReport
    case usageLimit(sessionId: String?, turnItemId: String, resetUnknown: Bool)
    /// `mayAnswer`: that computer may still send one.
    case remote(mayAnswer: Bool, computer: String, error: String?, BotFailure?)
    case shortened(computer: String)
  }

  public enum Content: Equatable, Sendable {
    case owner(text: String, images: [BotGroupMessage.Image], time: Double?)
    case reply(text: String, name: String?, botId: String?, time: Double?, remote: Bool)
    case activity(Activity)
    case head(Head)
    case note(Note)
    case tools([TranscriptItem.ToolCall], running: Bool, open: Bool)
    case call(TranscriptItem.ToolCall)
    case thoughts(running: Bool, open: Bool)
    case thoughtText(String)
    case prompt(TranscriptItem)
  }

  public let id: String
  public let content: Content
  public let delivery: Delivery?
  /// The turn it is part of.
  public private(set) var turn: String?
  /// Words still being written, or followed by more of the same turn: no time or actions under them.
  public private(set) var isOpen = false

  fileprivate init(id: String, content: Content, delivery: Delivery? = nil, turn: String? = nil, isOpen: Bool = false) {
    self.id = id
    self.content = content
    self.delivery = delivery
    self.turn = turn
    self.isOpen = isOpen
  }

  /// It needs no name of its own under the row before it.
  public func continues(_ previous: Self?) -> Bool {
    if turn != nil { return true }
    switch (content, previous?.content) {
    case (.owner, .owner?): return true
    case let (.reply(_, name, id, _, remote), .reply(_, priorName, priorID, _, priorRemote)?):
      return previous?.turn == nil && remote == priorRemote && name == priorName && id != nil && id == priorID
    default: return false
    }
  }

  /// What the phone knows beyond the room's own record: each turn's rows from its member's chat, the rows
  /// read for an old turn, and what the reader opened.
  public struct Reading {
    public var live: [String: BotGroupLiveTurn] = [:]
    public var fetched: [String: [TranscriptItem]] = [:]
    public var expanded: Set<String> = []
    public var open: Set<String> = []

    public init() {}
  }

  public static func rows(messages: [BotGroupMessage], replies: [BotGroupReply], reading: Reading = Reading()) -> [Self] {
    let detached = Dictionary(grouping: replies, by: \.order.after)
    let detachedIDs = Set(replies.map(\.turn.operationId))
    return messages.flatMap { message in
      var rows: [Self] = []
      let text = message.images?.isEmpty == false ? withoutImageMarkers(message.text) : message.text
      let line = activity(for: message)
      if let line {
        rows.append(Self(id: "post:\(message.id)", content: .activity(line)))
      } else if message.author.kind == "owner" {
        if !text.isEmpty || message.images?.isEmpty == false {
          rows.append(Self(id: "post:\(message.id)", content: .owner(text: text, images: message.images ?? [], time: message.createdAt)))
        }
      } else if !text.isEmpty {
        rows.append(Self(id: "post:\(message.id)", content: .reply(
          text: text, name: message.author.name, botId: message.author.id, time: message.createdAt, remote: false)))
      }
      // A line for its items' news goes with the turn it started: a wake that says nothing shows neither.
      let wakes = message.fromItems == true && message.turns.count == 1
      for turn in message.turns where !detachedIDs.contains(turn.operationId) {
        guard let turnRows = turnRows(turn, reading: reading, canHide: wakes, detached: false) else {
          if wakes { rows.removeAll() }
          continue
        }
        rows += turnRows
      }
      rows += (message.remoteAsks ?? []).flatMap(remoteRows)
      rows += (detached[message.sequence] ?? []).flatMap { turnRows($0.turn, reading: reading, canHide: true, detached: true) ?? [] }
      return rows
    }
  }

  private static func withoutImageMarkers(_ text: String) -> String {
    text.replacing(/\s*\[Image #\d+\]/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func remoteRows(_ ask: BotGroupMessage.RemoteAsk) -> [Self] {
    let key = "remote:\(ask.requestId)"
    let bot = ask.environmentId.flatMap { host in ask.botId.map { "\(host):\($0)" } }
    var rows = [Self(id: key, content: .head(Head(
      operationId: ask.requestId, botId: nil, face: ask.face, state: .remote(ask.status, computer: ask.computer))), turn: nil)]
    if let answer = ask.answer {
      rows.append(Self(
        id: key + ":answer", content: .reply(text: answer, name: ask.name, botId: bot, time: nil, remote: true), turn: key))
      if ask.truncated { rows.append(Self(id: key + ":cut", content: .note(.shortened(computer: ask.computer)), turn: key)) }
    } else if [.notSent, .unknown, .stopped].contains(ask.status) {
      let mayAnswer = ask.status != .notSent
      if mayAnswer || ask.error?.isEmpty == false {
        rows.append(Self(id: key + ":note", content: .note(.remote(
          mayAnswer: mayAnswer, computer: ask.computer, error: ask.status == .stopped ? nil : ask.error, ask.failure)), turn: key))
      }
    }
    return rows
  }

  /// Nil: a wake that said and did nothing.
  private static func turnRows(_ turn: BotGroupMessage.Turn, reading: Reading, canHide: Bool, detached: Bool) -> [Self]? {
    let live = reading.live[turn.operationId] ?? BotGroupLiveTurn()
    let settledLive = live.clock.map { !$0.turn.isRunning } ?? false
    let fetched = reading.fetched[turn.operationId] ?? []
    let items = turn.frozenItems ?? (settledLive || fetched.isEmpty ? live.items : fetched)
    let clock = BotGroupLiveTurn(items: items).clock
    if canHide, isQuiet(turn, items: items, clock: clock, detached: detached) { return nil }

    let continued = live.isContinued && !turn.replied
    let finished = turn.hasEnded || continued
    let settledClock = clock.flatMap { $0.turn.isRunning ? nil : $0 }
    let working = !finished && clock?.turn.isRunning == true && !turn.revoked
    if turn.openerKeepsTurn || live.openerKeepsTurn { return [] }

    let settled = finished || (clock != nil && !working)
    let state: Head.State =
      if turn.revoked, !finished, clock?.turn.state != "completed" { .removed }
      else if !finished, clock == nil, turn.error == nil { live.isQueued ? .queued : .starting }
      else if turn.error != nil { .notStarted }
      else if let settledClock { .worked(seconds: settledClock.turn.workedSeconds ?? 0, verdict(settledClock.turn)) }
      else if finished { turn.durationMs.map { .worked(seconds: $0 / 1000, verdict(turn.outcome)) } ?? .ended }
      else { .working(since: clock?.turn.startedAt) }

    let expanded = reading.expanded.contains(turn.operationId)
    let key = "turn:\(turn.operationId)"
    var shown = Shown(turn: turn, key: key, open: reading.open, working: working)
    let drawn = items.filter(draws)
    let last = drawn.lastIndex { prose($0).map { !BotQuietResult.strip($0).words.isEmpty } ?? false }
    if !settled || expanded {
      for (index, item) in drawn.enumerated() { shown.add(item, isLast: index == drawn.count - 1) }
    } else {
      for (index, item) in drawn.enumerated() where index == last || waits(item) { shown.add(item, isLast: true) }
    }
    shown.close(saved: drawn.contains { prose($0) != nil } ? nil : turn.reply)

    var head = Head(operationId: turn.operationId, botId: turn.botId, face: turn.face, state: state)
    if settled, case .worked(_, .worked) = state { head.summary = TurnSummary(items) }
    head.canStop = !settled && !turn.revoked && turn.error == nil
    let foldable = settled && drawn.indices.contains { $0 != last && !waits(drawn[$0]) }
    head.canExpand = foldable || ((finished && settledClock == nil && turn.error == nil || turn.revoked) && turn.frozenItems == nil)
    head.isExpanded = expanded
    var rows = [Self(id: key, content: .head(head))]
    if let error = turn.error { rows.append(Self(id: key + ":error", content: .note(.error(error, turn.failure)), turn: key)) }
    if shown.rows.isEmpty, turn.error == nil, settledClock == nil || continued || turn.continuedBy != nil,
      let ending = continued ? .continued : turn.ending
    {
      rows.append(Self(id: key + ":ending", content: .note(.ending(ending)), turn: key))
    } else if shown.rows.isEmpty, settled, drawn.contains(where: { prose($0) != nil }) {
      rows.append(Self(id: key + ":quiet", content: .note(.nothingToReport), turn: key))
    }
    rows += shown.rows
    if let clock = settledClock, let limit = items.last(where: { $0.usageLimit != nil })?.usageLimit {
      rows.append(Self(id: key + ":limit", content: .note(.usageLimit(
        sessionId: turn.sessionId, turnItemId: clock.id, resetUnknown: limit.resetsAt == nil)), turn: key))
    }
    let ended = !working && (settled || turn.error != nil)
    if ended, let at = rows.lastIndex(where: { if case .reply = $0.content { true } else { false } }) {
      rows[at].isOpen = false
    } else if ended {
      head.canReply = true
      rows[0] = Self(id: key, content: .head(head))
    }
    return rows
  }

  /// A turn's own rows in order, consecutive calls and thoughts as one line each.
  private struct Shown {
    let turn: BotGroupMessage.Turn
    let key: String
    let open: Set<String>
    let working: Bool
    var rows: [BotGroupTranscriptRow] = []
    private var calls: (id: String, calls: [TranscriptItem.ToolCall], running: Bool)?
    private var thoughts: (id: String, texts: [String], running: Bool)?
    private var words: [String] = []

    init(turn: BotGroupMessage.Turn, key: String, open: Set<String>, working: Bool) {
      self.turn = turn
      self.key = key
      self.open = open
      self.working = working
    }

    private mutating func append(_ id: String, _ content: Content, isOpen: Bool = false) {
      rows.append(BotGroupTranscriptRow(id: id, content: content, turn: key, isOpen: isOpen))
    }

    private mutating func flush() {
      if let calls {
        let isOpen = open.contains(calls.id)
        append(calls.id, .tools(calls.calls, running: calls.running, open: isOpen))
        if isOpen { for (index, call) in calls.calls.enumerated() { append("\(calls.id):\(index)", .call(call)) } }
      }
      if let thoughts {
        let isOpen = open.contains(thoughts.id)
        append(thoughts.id, .thoughts(running: thoughts.running, open: isOpen))
        if isOpen { append(thoughts.id + ":text", .thoughtText(thoughts.texts.joined(separator: "\n\n"))) }
      }
      calls = nil
      thoughts = nil
    }

    mutating func add(_ item: TranscriptItem, isLast: Bool) {
      let id = "\(key):\(item.id)"
      func call(_ call: TranscriptItem.ToolCall) {
        if calls == nil { flush() }
        calls = (calls?.id ?? id, (calls?.calls ?? []) + [call], working && isLast)
      }
      switch item.body {
      case .toolCall(let value): call(value)
      case .diff(let diff): call(diff.call)
      case .message(let message) where message.role == "reasoning":
        if thoughts == nil { flush() }
        thoughts = (thoughts?.id ?? id, (thoughts?.texts ?? []) + [message.text], working && isLast)
      case .approval, .question:
        flush()
        append(id, .prompt(item))
      default:
        guard let text = BotGroupTranscriptRow.prose(item) else { return }
        let said = BotQuietResult.strip(text).words
        guard !said.isEmpty else { return }
        flush()
        words.append(said)
        append(
          id, .reply(text: said, name: turn.botName, botId: turn.botId, time: item.observedAt, remote: false), isOpen: true)
      }
    }

    /// The saved reply when no words are loaded, then its answer to another member unless already said.
    mutating func close(saved: String?) {
      flush()
      let reply = saved.map { BotQuietResult.strip($0).words } ?? ""
      let parts = [("reply", reply), ("answer", turn.answer ?? "")]
      for (name, text) in parts where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        guard !BotGroupTranscriptRow.holds(words.joined(separator: "\n"), text) else { continue }
        words.append(text)
        append(
          "\(key):\(name)", .reply(text: text, name: turn.botName, botId: turn.botId, time: nil, remote: false), isOpen: true)
      }
    }
  }

  /// Whether `words` already say `answer` as whole words: `42` is not said by `142 files`.
  static func holds(_ words: String, _ answer: String) -> Bool {
    let said = answer.trimmingCharacters(in: .whitespacesAndNewlines)
    var from = words.startIndex
    while !said.isEmpty, let found = words.range(of: said, range: from..<words.endIndex) {
      let before = found.lowerBound > words.startIndex ? words[words.index(before: found.lowerBound)] : " "
      let after = found.upperBound < words.endIndex ? words[found.upperBound] : " "
      if !before.isLetter, !before.isNumber, !after.isLetter, !after.isNumber { return true }
      from = words.index(after: found.lowerBound)
    }
    return false
  }

  private static func verdict(_ turn: TranscriptItem.Turn) -> Head.Verdict {
    turn.outcome == nil && turn.state == "interrupted" ? .interrupted : verdict(turn.outcome)
  }

  private static func verdict(_ outcome: String?) -> Head.Verdict {
    switch outcome {
    case "failure": .failed
    case "cancellation", "interruption", "superseded": .interrupted
    default: .worked
    }
  }

  private static func prose(_ item: TranscriptItem) -> String? {
    guard case .message(let message) = item.body, message.role == "assistant", message.agentSenders == nil,
      !message.isImageOperation, !message.text.isEmpty else { return nil }
    return message.text
  }

  private static func waits(_ item: TranscriptItem) -> Bool {
    switch item.body {
    case .approval(let prompt), .question(let prompt): prompt.isPending
    default: false
    }
  }

  private static func draws(_ item: TranscriptItem) -> Bool {
    switch item.body {
    case .message(let message): message.role != "user" && !message.text.isEmpty
    case .toolCall, .diff, .approval, .question: true
    default: false
    }
  }

  /// isQuietBotGroupWake: it ended well with nothing said, changed or sent.
  private static func isQuiet(
    _ turn: BotGroupMessage.Turn, items: [TranscriptItem], clock: (id: String, turn: TranscriptItem.Turn)?, detached: Bool
  ) -> Bool {
    let said = turn.reply.map { BotQuietResult.strip($0).words } ?? ""
    guard turn.answer == nil, turn.error == nil, !turn.revoked, !turn.reachedOthers, !(detached && !said.isEmpty),
      let clock, clock.turn.state == "completed", clock.turn.outcome == "success", !clock.turn.steered
    else { return false }
    return items.allSatisfy { item in
      switch item.body {
      case .turn: true
      case .message(let message):
        message.role == "user" || message.role == "reasoning"
          || (message.role == "assistant" && !item.shortened && message.imagePaths.isEmpty && message.subagents.isEmpty
            && BotQuietResult.strip(message.text).words.isEmpty)
      case .toolCall(let call):
        call.state == "completed" && [.read, .search, .webSearch].contains(TranscriptItem.ToolCall.activityKind(name: call.name))
      default: false
      }
    }
  }

  private static func activity(for message: BotGroupMessage) -> Activity? {
    if let count = message.pausedAfter { return .paused(count: count) }
    if let run = message.automationRun { return .automation(name: run) }
    guard message.author.kind == "bot" else { return nil }
    let name = message.author.name ?? message.turns.first?.botName ?? ""
    if let requester = message.requester {
      let recipient = message.turns.first?.botName ?? name
      return requester.told == true ? .told(from: requester.name, to: recipient) : .asked(from: requester.name, to: recipient)
    }
    if let peer = message.answeredBy { return .readReply(bot: name, peer: peer.name) }
    if message.fromItems == true { return .readItems(bot: name) }
    if message.fromReports == true || message.mentioned == true || message.rootRequestId.map({ $0 != message.id }) == true {
      return .followedUp(bot: name)
    }
    return nil
  }
}

/// Local sends for one room controller. Read and pagination state stay in the authoritative history.
public struct BotGroupOutgoing {
  public struct Send: Sendable {
    public let id: UUID
    public let post: BotGroupPost
    fileprivate var delivery: BotGroupTranscriptRow.Delivery = .sending

    fileprivate var key: String { id.uuidString.lowercased() }
  }

  private var pending: Send?
  private var acknowledged: [String: BotGroupMessage] = [:]

  public init() {}

  public var isSending: Bool { pending?.delivery == .sending }

  public mutating func begin(_ post: BotGroupPost) -> Send? {
    guard !post.preview.isEmpty, !isSending else { return nil }
    let id = pending.flatMap { $0.post == post ? $0.id : nil } ?? UUID()
    let send = Send(id: id, post: post)
    pending = send
    return send
  }

  public mutating func fail(_ id: UUID) -> Bool {
    guard pending?.id == id else { return false }
    pending?.delivery = .failed
    return true
  }

  public mutating func acknowledge(_ message: BotGroupMessage) -> BotGroupPost? {
    guard let pending, pending.key == message.id else { return nil }
    self.pending = nil
    acknowledged[message.id] = message
    return pending.post
  }

  public mutating func reconcile(_ history: BotGroupHistory) -> BotGroupPost? {
    for message in history.messages { acknowledged.removeValue(forKey: message.id) }
    guard let pending, history.messages.contains(where: { $0.id == pending.key }) else { return nil }
    self.pending = nil
    return pending.post
  }

  public func rows(in history: BotGroupHistory, reading: BotGroupTranscriptRow.Reading = .init()) -> [BotGroupTranscriptRow] {
    let messages = acknowledged.isEmpty
      ? history.messages : (history.messages + Array(acknowledged.values)).sorted { $0.sequence < $1.sequence }
    var rows = BotGroupTranscriptRow.rows(messages: messages, replies: history.replies, reading: reading)
    if let pending {
      rows.append(BotGroupTranscriptRow(id: "post:\(pending.key)", content: .owner(text: pending.post.text, images: pending.post.images, time: nil), delivery: pending.delivery))
    }
    return rows
  }
}
