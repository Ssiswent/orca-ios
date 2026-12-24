import Foundation

/// An item's Activity in time order (shared/bots/bot-item-activity.ts): its events, and each linked worker's start and
/// finish read from the worker's own record.
public struct BotItemActivity: Sendable, Equatable {
  public struct Comment: Sendable, Equatable {
    public var event: BotItemEvent
    /// The agent waits on this question.
    public var waiting: Bool
    public var ask: BotItemAsks.Ask?
    /// On an owner's reply: the question it answers, by its first line.
    public var replyTo: Quote?
    /// The owner's words beside answers that already read on the ask's lines.
    public var beside: String?
  }

  public struct Quote: Sendable, Equatable {
    public var eventId: String
    public var text: String
  }

  public enum Entry: Sendable, Equatable, Identifiable {
    case event(BotItemEvent)
    case comment(Comment)
    case worker(BotItem.Link, finished: Bool, at: Double)

    public var id: String {
      switch self {
      case .event(let event): event.id
      case .comment(let comment): comment.event.id
      case .worker(let link, let finished, _): "\(link.ref):\(finished ? "finished" : "started")"
      }
    }

    public var at: Double {
      switch self {
      case .event(let event): event.at
      case .comment(let comment): comment.event.at
      case .worker(_, _, let at): at
      }
    }
  }

  /// Entries before the question that waits, folded behind "Show N earlier".
  public var earlier: [Entry] = []
  public var recent: [Entry]
  public var liveAskId: String?
  public var asks: BotItemAsks

  public init(item: BotItem, events: [BotItemEvent]) {
    asks = BotItemAsks(status: item.status, events: events)
    var entries = Self.entries(item, events, asks)
    for link in BotItem.Link.onePerChain(item.links) where link.kind == "dispatch" {
      if let at = link.startedAt { entries.append(.worker(link, finished: false, at: at)) }
      if let at = link.settledAt { entries.append(.worker(link, finished: true, at: at)) }
    }
    // Stable: entries of one instant keep the order the host wrote them in.
    entries = entries.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
    // While the item waits, its Status row says what on; the move that set it isn't repeated here.
    if item.status == .waiting, item.waitText != nil,
      let last = entries.lastIndex(where: { if case .event(let event) = $0 { event.kind == "status" } else { false } }),
      case .event(let event) = entries[last], event.data["to"]?.stringValue == "waiting"
    {
      entries.remove(at: last)
    }
    let live = entries.firstIndex { if case .comment(let comment) = $0 { comment.waiting } else { false } }
    liveAskId = live.map { entries[$0].id }
    guard let live, live > 0, case .comment(let ask) = entries[live] else {
      recent = entries
      return
    }
    // An ask with no words of its own keeps the agent's comment just before it in view.
    var cut = live
    let bare = BotItemQuestionShape(ask.event.data).body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && BotItemImage.list(ask.event.data["images"]).isEmpty
    if bare, case .comment(let before) = entries[live - 1], !before.event.actor.isOwner,
      BotItemQuestionShape(before.event.data).decisions.isEmpty
    {
      cut = live - 1
    }
    earlier = Array(entries[..<cut])
    recent = Array(entries[cut...])
  }

  private static func entries(_ item: BotItem, _ events: [BotItemEvent], _ asks: BotItemAsks) -> [Entry] {
    let comments = Dictionary(events.filter { $0.kind == "commented" }.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    let askWaiting = asks.asks.contains(where: \.waiting) || (item.waitingAsk.map { asks[$0] == nil } ?? false)
    // A snooze ending is written between a comment and the move it came with.
    let isSnooze = { (event: BotItemEvent) in event.kind == "snoozed" || event.kind == "unsnoozed" }
    var previous: BotItemEvent?
    var entries: [Entry] = []
    for event in events {
      let before = previous
      if !isSnooze(event) { previous = event }
      switch event.kind {
      case "linked":
        let links = (event.data["links"]?.arrayValue ?? []).compactMap(\.stringValue)
        if !links.isEmpty, links.allSatisfy({ $0.hasPrefix("dispatch:") }) { continue }
        entries.append(.event(event))
      case "wait_ended":
        if BotItemWaitEnded(event.data) != nil { entries.append(.event(event)) }
      case "status":
        // A question and its move come in one write: the comment carries both.
        if event.data["to"]?.stringValue == "needs_you", event.data["note"]?.stringValue?.isEmpty != false,
          let before, before.kind == "commented", before.at == event.at, before.actor == event.actor
        {
          continue
        }
        if event.data["cause"]?.stringValue == "answer", let before, before.at == event.at, before.actor.isOwner,
          let answers = before.data["answers"]?.stringValue, comments[answers] != nil
        {
          continue
        }
        entries.append(.event(event))
      case "commented":
        let beside = beside(event, asks)
        let ask = asks[event.id]
        entries.append(
          .comment(
            Comment(
              event: event,
              waiting: ask?.waiting ?? (event.id == item.question?.eventId && !event.actor.isOwner && !askWaiting), ask: ask,
              replyTo: beside == nil ? quote(event, comments, asks) : nil, beside: beside)))
      // Kinds this build has no words for, `reassigned` among them, stay out as on the official phone.
      case "made", "edited", "snoozed", "unsnoozed": entries.append(.event(event))
      default: continue
      }
    }
    return entries
  }

  private static func beside(_ event: BotItemEvent, _ asks: BotItemAsks) -> String? {
    guard let reply = asks.replies[event.id], let ask = asks[reply.askId], ask.shape.decisions.count > 1,
      let text = event.data["text"]?.stringValue, event.data["decisions"]?.arrayValue == nil
    else { return nil }
    return BotItemAnswerText.wordsBeside(
      ask.shape, text, answered: ask.answers.indices.map { ask.answers[$0]?.id == event.id && !ask.byOrder[$0] })
  }

  private static func quote(_ event: BotItemEvent, _ comments: [String: BotItemEvent], _ asks: BotItemAsks) -> Quote? {
    if let reply = asks.replies[event.id], let ask = asks[reply.askId] {
      return Quote(eventId: reply.askId, text: BotItemAnswerText.line(ask.shape.decisions[reply.line].question))
    }
    guard event.actor.isOwner, let id = event.data["answers"]?.stringValue else { return nil }
    let asked = comments[id]?.data["text"]?.stringValue ?? event.data["asked"]?.stringValue
    let text = asked.map(BotItemAnswerText.line) ?? ""
    return text.isEmpty ? nil : Quote(eventId: id, text: text)
  }
}

/// A resolved ask as one row (mobile/src/bots/items/bot-item-activity-fold.ts).
public struct BotItemFoldedAsk: Sendable, Equatable {
  public var total: Int
  public var answered: Int
  public var question: String
  public var answer: String?
  public var ended: BotItemAsks.End?

  public init?(_ ask: BotItemAsks.Ask) {
    guard !ask.waiting, !ask.shape.decisions.isEmpty else { return nil }
    let several = ask.shape.decisions.count > 1
    let words = ask.shape.decisions.indices.map { index -> String? in
      guard let reply = ask.answers[index], !(several && ask.byOrder[index]) else { return nil }
      return BotItemAnswerText.answer(ask.shape, index, reply.data)
    }
    let lead = words.firstIndex { $0 != nil }
    total = words.count
    answered = words.compactMap { $0 }.count
    question = BotItemAnswerText.line(ask.shape.decisions[lead ?? 0].question)
    answer = lead.flatMap { words[$0] }
    ended = ask.ended
  }
}

/// An automation as an item keeps it (shared/automations/item-wait-events.ts).
public struct BotItemWait: Sendable, Equatable {
  public struct Trigger: Sendable, Equatable {
    public var source: String
    public var event: String
    public var subject: String?
  }

  public var name: String
  public var on: [Trigger]

  init?(_ json: JSONValue) {
    guard json["id"]?.stringValue != nil, let name = json["name"]?.stringValue else { return nil }
    self.name = name
    on = Self.triggers(json["on"])
  }

  static func triggers(_ json: JSONValue?) -> [Trigger] {
    (json?.arrayValue ?? []).compactMap { trigger in
      guard let source = trigger["source"]?.stringValue, let event = trigger["event"]?.stringValue else { return nil }
      return Trigger(source: source, event: event, subject: trigger["subject"]?.stringValue)
    }
  }

  /// A `linked` event's automations, when it links nothing else and the host kept their names.
  public static func linked(_ data: JSONValue) -> [BotItemWait]? {
    let links = (data["links"]?.arrayValue ?? []).compactMap(\.stringValue)
    let waits = (data["automations"]?.arrayValue ?? []).compactMap(BotItemWait.init)
    return !links.isEmpty && links.allSatisfy { $0.hasPrefix("automation:") } && waits.count == links.count ? waits : nil
  }

  /// The one PR every trigger listens on, when the name is still the watch's default "PR owner/repo#n".
  public static func watchedPullRequest(name: String, on: [Trigger]) -> String? {
    guard let subject = on.first?.subject, name.lowercased() == "pr \(subject)".lowercased(),
      subject.range(of: #"^[\w.-]+/[\w.-]+#[1-9]\d*$"#, options: .regularExpression) != nil,
      on.allSatisfy({ $0.source == "github" && $0.subject == subject })
    else { return nil }
    return subject.split(separator: "#").last.map(String.init)
  }
}

/// How a linked automation ended (`wait_ended`), and the chat its run woke.
public struct BotItemWaitEnded: Sendable, Equatable {
  public enum Ending: Sendable, Equatable {
    case event(source: String, event: String)
    case woke, deadline, expired, cancelled
  }

  public var wait: BotItemWait
  public var ending: Ending
  public var chatId: String?

  public init?(_ data: JSONValue) {
    guard let wait = BotItemWait(data) else { return nil }
    switch data["ending"]?["kind"]?.stringValue {
    case "event":
      let event = data["ending"]?["event"]
      if let source = event?["source"]?.stringValue, let name = event?["event"]?.stringValue {
        ending = .event(source: source, event: name)
      } else {
        ending = .woke
      }
    case "deadline": ending = .deadline
    case "expired": ending = .expired
    case "cancelled": ending = .cancelled
    default: return nil
    }
    self.wait = wait
    chatId = data["chatId"]?.stringValue
  }
}

/// A comment's words without the marks its send wrote for its pictures and files (shared/bots/bot-item-comment-files.ts).
public enum BotItemCommentWords {
  private static let token = try! NSRegularExpression(pattern: #"@"(?:\\"|[^"])*"|@'[^']*'|@[^\s]+"#)

  /// The words, and the files in the chat attachment store they name as `@path`.
  public static func split(_ text: String, images: Int) -> (words: String, files: [String]) {
    let text = BotItemAnswerText.withoutImageMarks(text, images: images)
    var words = ""
    var files: [String] = []
    var from = text.startIndex
    for match in token.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
      guard let range = Range(match.range, in: text) else { continue }
      var path = String(text[range].dropFirst())
      if let quote = path.first, quote == "\"" || quote == "'" {
        path = String(path.dropFirst().dropLast())
        if quote == "\"" { path = path.replacingOccurrences(of: "\\\"", with: "\"") }
      }
      guard isStored(path) else { continue }
      words += text[from..<range.lowerBound]
      from = range.upperBound
      if !files.contains(path) { files.append(path) }
    }
    guard !files.isEmpty else { return (text, []) }
    words += text[from...]
    words = words.replacingOccurrences(of: #"[ \t]+\n"#, with: "\n", options: .regularExpression)
      .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return (words, files)
  }

  static func isStored(_ path: String) -> Bool {
    path.range(
      of: #"^(?:/|[a-z]:[\\/]|\\\\)(?:.*[\\/])?agent-session-attachments[\\/][0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}[\\/][^\\/]+$"#,
      options: [.regularExpression, .caseInsensitive]) != nil && !path.hasSuffix(".upload.part")
  }
}
