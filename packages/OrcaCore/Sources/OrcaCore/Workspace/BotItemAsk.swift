import Foundation

/// An agent's question to its owner on an item (shared/bots/bot-item-ask.ts): the words around it and its question
/// lines, each with the quick replies the agent offers.
public struct BotItemQuestionShape: Sendable, Equatable {
  public struct Reply: Sendable, Equatable {
    public var label: String
    public var detail: String?
    public var recommended: Bool
  }

  public struct Decision: Sendable, Equatable {
    public var question: String
    public var replies: [Reply]
    /// Takes several replies at once.
    public var multi: Bool
  }

  public var body: String
  public var decisions: [Decision]

  /// A `commented` event's data. One with no ask is all body.
  public init(_ data: JSONValue) {
    let questions = data["ask"]?["questions"]?.arrayValue ?? []
    let read = questions.compactMap { question -> Decision? in
      guard let prompt = question["prompt"]?.stringValue, !prompt.isEmpty else { return nil }
      let recommended = question["recommended"]?.intValue
      let options = (question["options"]?.arrayValue ?? []).enumerated().compactMap { index, option -> Reply? in
        guard let label = option["label"]?.stringValue, !label.isEmpty else { return nil }
        return Reply(label: label, detail: option["detail"]?.stringValue, recommended: recommended == index)
      }
      return Decision(question: prompt, replies: options, multi: question["multi"]?.boolValue == true)
    }
    if !questions.isEmpty, read.count == questions.count {
      body = data["ask"]?["context"]?.stringValue ?? ""
      decisions = read
    } else {
      body = data["text"]?.stringValue ?? ""
      decisions = []
    }
  }

  public init(body: String, decisions: [Decision]) {
    self.body = body
    self.decisions = decisions
  }

  /// The question lines a listed item carries.
  static func decisions(_ json: JSONValue?) -> [Decision] {
    (json?.arrayValue ?? []).compactMap { decision in
      guard let question = decision["question"]?.stringValue else { return nil }
      let replies = (decision["replies"]?.arrayValue ?? []).compactMap { reply -> Reply? in
        guard let label = reply["label"]?.stringValue else { return nil }
        return Reply(label: label, detail: reply["detail"]?.stringValue, recommended: reply["recommended"]?.boolValue == true)
      }
      return Decision(question: question, replies: replies, multi: decision["multi"]?.boolValue == true)
    }
  }
}

/// How answers to a question are written, which the host pairs back to its lines by their words. Every string here
/// must stay as the desktop writes it.
public enum BotItemAnswerText {
  /// A question's first line with words, without its Markdown: a row's line and the head of "Question → answer".
  public static func line(_ text: String) -> String {
    for line in text.components(separatedBy: "\n") {
      let plain = plainLine(line)
      if !plain.isEmpty { return plain }
    }
    return ""
  }

  private static let codeSpan = regex("`([^`]*)`")
  private static let mark = regex(#"^(#{1,6}|>|[-*+]|\d+[.)])(?:\s+|$)"#)
  private static let legacyMark = regex(#"^(#{1,6}|>|[-*+]|\d+[.)])\s+"#)
  private static let link = regex(#"!?\[([^\]]*)\]\([^)]*\)"#)
  private static let strong = regex(#"(\*\*|__)(.+?)\1"#)
  private static let emphasis = regex(#"(^|[^A-Za-z0-9_*])[*_]([^*_\s][^*_]*?)[*_](?=[^A-Za-z0-9_*]|$)"#)

  private static func regex(_ pattern: String) -> NSRegularExpression {
    // Fixed patterns; one that doesn't compile fails the first test.
    // swiftlint:disable:next force_try
    try! NSRegularExpression(pattern: pattern)
  }

  private static func replace(_ text: String, _ pattern: NSRegularExpression, _ template: String) -> String {
    pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
  }

  private static func inline(_ text: String) -> String {
    replace(replace(replace(text, link, "$1"), strong, "$2"), emphasis, "$1$2")
  }

  private static func plainLine(_ raw: String) -> String {
    let line = raw.replacingOccurrences(of: "\u{1}", with: "").replacingOccurrences(of: "\u{2}", with: "")
    // Code spans stand aside as numbered placeholders, so marks around them still pair.
    var spans: [String] = []
    var unmarked = ""
    var from = line.startIndex
    for match in codeSpan.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
      guard let whole = Range(match.range, in: line), let code = Range(match.range(at: 1), in: line) else { continue }
      unmarked += line[from..<whole.lowerBound] + "\u{1}\(spans.count)\u{2}"
      spans.append(String(line[code]))
      from = whole.upperBound
    }
    unmarked += line[from...]
    var plain = inline(replace(unmarked.trimmingCharacters(in: .whitespacesAndNewlines), mark, ""))
    for (index, code) in spans.enumerated() { plain = plain.replacingOccurrences(of: "\u{1}\(index)\u{2}", with: code) }
    return plain.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Every way a question's first line has been written in answers: this build's, then the one old builds wrote.
  static func leads(_ text: String) -> [String] {
    let first = text.components(separatedBy: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
    let legacy = replace(
      inline(replace(first.trimmingCharacters(in: .whitespacesAndNewlines), legacyMark, "")), codeSpan, "$1"
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    let line = line(text)
    return legacy.isEmpty || legacy == line ? [line] : [line, legacy]
  }

  /// Per question, the "Question →" head `line` starts with. An older build's head counts only when longer than every
  /// current head that matches, so one question's old head never takes a line another's current head names.
  static func heads(_ shape: BotItemQuestionShape, _ line: String) -> [String?] {
    let heads = shape.decisions.map { leads($0.question).map { "\($0) →" } }
    let current = heads.map { line.hasPrefix($0[0]) ? $0[0] : nil }
    let longest = current.compactMap { $0?.utf16.count }.max() ?? 0
    return zip(heads, current).map { all, now in
      now ?? all.dropFirst().first { $0.utf16.count > longest && line.hasPrefix($0) }
    }
  }

  struct Named {
    var line: Int
    var head: String
    var words: String
  }

  /// The comment line given to each question. A bare head holds the place of a question with no answer.
  static func named(_ shape: BotItemQuestionShape, _ text: String) -> [Named?] {
    var named = [Named?](repeating: nil, count: shape.decisions.count)
    for (at, raw) in text.components(separatedBy: "\n").enumerated() {
      let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      let heads = heads(shape, line)
      var best: Int?
      for (index, head) in heads.enumerated() {
        guard let head else { continue }
        let length = best.flatMap { heads[$0]?.utf16.count } ?? 0
        let longer = best == nil || head.utf16.count > length
        let free = best.map { head.utf16.count == length && named[$0] != nil && named[index] == nil } ?? false
        if longer || free { best = index }
      }
      if let best, let head = heads[best], named[best] == nil {
        named[best] = Named(line: at, head: head, words: String(line.dropFirst(head.count)).trimmingCharacters(in: .whitespacesAndNewlines))
      }
    }
    return named
  }

  static func namedAnswers(_ shape: BotItemQuestionShape, _ text: String) -> [String?] {
    named(shape, text).map { $0.flatMap { $0.words.isEmpty ? nil : $0.words } }
  }

  /// What a quick reply posts: its label, or with several questions which one it answers too.
  public static func quickReply(_ shape: BotItemQuestionShape, _ index: Int, _ label: String) -> String {
    shape.decisions.count > 1 ? "\(line(shape.decisions[index].question)) → \(label)" : label
  }

  static func isQuickReply(_ shape: BotItemQuestionShape, _ index: Int, _ label: String, _ text: String) -> Bool {
    if shape.decisions.count <= 1 { return text == label }
    guard text.hasSuffix(" \(label)") else { return false }
    let heads = heads(shape, text)
    guard let head = heads[index], text == "\(head) \(label)" else { return false }
    return !heads.contains { ($0?.utf16.count ?? 0) > head.utf16.count }
  }

  /// One comment for a set of answers, a line per question in the ask's order. A bare "Question →" holds an unanswered
  /// question's place when a later answered one has the same heading.
  public static func answers(_ shape: BotItemQuestionShape, _ answers: [String?]) -> String {
    let leads = shape.decisions.map { line($0.question) }
    let words = shape.decisions.indices.map { index in
      (answers.indices.contains(index) ? answers[index] ?? "" : "")
        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    return shape.decisions.indices.compactMap { index -> String? in
      let head = "\(leads[index]) →"
      guard !words[index].isEmpty else {
        let keeps = leads.indices.contains { $0 > index && leads[$0] == leads[index] && !words[$0].isEmpty }
        return keeps ? head : nil
      }
      if shape.decisions.count == 1, shape.decisions[0].replies.contains(where: { $0.label == words[index] }) { return words[index] }
      // Extra space defeats a longer heading without changing the answer read back.
      var separator = " "
      while heads(shape, head + separator + words[index]).contains(where: { ($0?.utf16.count ?? 0) > head.utf16.count }) {
        separator += " "
      }
      return head + separator + words[index]
    }.joined(separator: "\n")
  }

  /// Words as distinct option labels joined by ", ", in the agent's order first; nil when they aren't.
  static func pickedOptions(_ replies: [BotItemQuestionShape.Reply], _ words: String) -> [String]? {
    guard !words.isEmpty else { return nil }
    let labels = replies.map(\.label)
    if labels.contains(words) { return [words] }
    func match(_ rest: Substring, from: Int, used: Set<Int>, ordered: Bool) -> [String]? {
      for index in labels.indices where (ordered ? index >= from : !used.contains(index)) && rest.hasPrefix(labels[index]) {
        let after = rest.dropFirst(labels[index].count)
        if after.isEmpty { return [labels[index]] }
        if after.hasPrefix(", "),
          let more = match(after.dropFirst(2), from: index + 1, used: used.union([index]), ordered: ordered)
        {
          return [labels[index]] + more
        }
      }
      return nil
    }
    return match(words[...], from: 0, used: [], ordered: true) ?? match(words[...], from: 0, used: [], ordered: false)
  }

  /// What an owner's comment answered on one question line; nil for a recorded answer's own words.
  public static func answer(_ shape: BotItemQuestionShape, _ index: Int, _ data: JSONValue) -> String? {
    let decision = shape.decisions[index]
    if let recorded = data["decisions"]?.arrayValue {
      let picks = Set((recorded.indices.contains(index) ? recorded[index]["picks"]?.arrayValue ?? [] : []).compactMap(\.intValue))
      let labels = decision.replies.enumerated().filter { picks.contains($0.offset) }.map(\.element.label)
      return labels.isEmpty ? nil : labels.joined(separator: ", ")
    }
    let text = (data["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let own = named(shape, text)[index]
    let words = own.flatMap { $0.words.isEmpty ? nil : $0.words } ?? text
    guard !words.isEmpty else { return nil }
    let images = BotItemImage.list(data["images"]).count
    let bare = withoutImageMarks(words, images: images)
    return bare.isEmpty ? words : bare
  }

  /// "[Image #2]" a send wrote for its own images; the pictures show beside the words.
  public static func withoutImageMarks(_ text: String, images: Int) -> String {
    guard images > 0 else { return text }
    var text = text
    for number in 1...images { text = text.replacingOccurrences(of: "[Image #\(number)]", with: "") }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// A comment's own words beside the question lines it answered; nil when it has none or answers none by name.
  static func wordsBeside(_ shape: BotItemQuestionShape, _ text: String, answered: [Bool]) -> String? {
    let named = named(shape, text)
    var taken: Set<Int> = []
    for (index, line) in named.enumerated() {
      guard let line else { continue }
      let holdsPlace = line.words.isEmpty
        && named.enumerated().contains { $0.offset > index && answered[$0.offset] && $0.element?.head == line.head }
      if answered[index] || holdsPlace { taken.insert(line.line) }
    }
    guard !taken.isEmpty else { return nil }
    let rest = text.components(separatedBy: "\n").enumerated().filter { !taken.contains($0.offset) }.map(\.element)
      .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    return rest.isEmpty ? nil : rest
  }
}

/// Which owner comment answered each question line of an agent's asks (shared/bots/bot-item-question-answers.ts).
public struct BotItemAsks: Sendable, Equatable {
  public enum End: Sendable, Equatable { case replaced, skipped }

  public struct Ask: Sendable, Equatable {
    public var id: String
    public var shape: BotItemQuestionShape
    /// Per line, the comment that answered it.
    public var answers: [BotItemEvent?]
    /// Per line, answered only by a comment naming no line.
    public var byOrder: [Bool]
    /// Lines still open, and the agent waiting on them.
    public var waiting = false
    /// Why its open lines take no answer.
    public var ended: End?

    public var open: [Int] { answers.indices.filter { answers[$0] == nil } }
  }

  public private(set) var asks: [Ask] = []
  /// By the owner comment's event id: the ask and the line it answered.
  public private(set) var replies: [String: (askId: String, line: Int)] = [:]

  public static func == (a: Self, b: Self) -> Bool { a.asks == b.asks }

  public subscript(id: String) -> Ask? { asks.first { $0.id == id } }

  public init(status: BotItem.Status, events: [BotItemEvent]) {
    var open: Int?
    var asked: Set<String> = []
    for event in events {
      let to = event.data["to"]?.stringValue
      let byAnswer = event.data["cause"]?.stringValue == "answer"
      if event.kind == "status", to == "done" || to == "canceled" || (to != "needs_you" && !byAnswer) {
        open = nil
        continue
      }
      if event.kind == "status", byAnswer {
        // An answer moved the item on: an ask it left with no open line takes no later reply.
        if let at = open, asks[at].open.isEmpty { open = nil }
        continue
      }
      guard event.kind == "commented" else { continue }
      guard event.actor.isOwner else {
        let shape = BotItemQuestionShape(event.data)
        guard !shape.decisions.isEmpty else { continue }
        for decision in shape.decisions { asked.formUnion(BotItemAnswerText.leads(decision.question)) }
        // A new ask replaces the earlier one's open lines; its answers so far stand.
        if let at = open, !asks[at].open.isEmpty { asks[at].ended = .replaced }
        asks.append(
          Ask(
            id: event.id, shape: shape, answers: .init(repeating: nil, count: shape.decisions.count),
            byOrder: .init(repeating: false, count: shape.decisions.count)))
        open = asks.count - 1
        continue
      }
      guard let at = open else { continue }
      let (lines, guessed) = Self.answered(asks[at], event, asked)
      for line in lines {
        if let taken = asks[at].answers[line] {
          guard asks[at].byOrder[line] else { continue }
          // Named now: the comment read by order is a comment of its own again.
          replies[taken.id] = nil
        }
        asks[at].answers[line] = event
        asks[at].byOrder[line] = guessed
      }
      if !lines.isEmpty {
        let named = BotItemAnswerText.namedAnswers(asks[at].shape, event.data["text"]?.stringValue ?? "")
        let quoted = lines.first { named[$0]?.range(of: #"\[Image #\d+\]"#, options: .regularExpression) != nil } ?? lines.last!
        replies[event.id] = (asks[at].id, quoted)
      }
      if event.data["answers"]?.stringValue == asks[at].id, event.data["skipped"]?.arrayValue?.isEmpty == false {
        if !asks[at].open.isEmpty { asks[at].ended = .skipped }
        open = nil
      }
    }
    if let at = open, !asks[at].open.isEmpty, status.isOpen { asks[at].waiting = true }
  }

  private static func answered(_ ask: Ask, _ reply: BotItemEvent, _ asked: Set<String>) -> (lines: [Int], byOrder: Bool) {
    let names = reply.data["answers"]?.stringValue
    if let names, names != ask.id { return ([], false) }
    let shape = ask.shape
    if names == ask.id, let recorded = reply.data["decisions"]?.arrayValue {
      return (shape.decisions.indices.filter { recorded.indices.contains($0) && recorded[$0].objectValue != nil }, false)
    }
    // Sent as a comment of its own, with no question named in the box.
    if reply.data["plain"]?.boolValue == true { return ([], false) }
    let text = (reply.data["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let isOpen = { (index: Int) in ask.answers[index] == nil || ask.byOrder[index] }
    let picked = shape.decisions.indices.first { index in
      isOpen(index) && shape.decisions[index].replies.contains { BotItemAnswerText.isQuickReply(shape, index, $0.label, text) }
    }
    if let picked { return ([picked], false) }
    let words = BotItemAnswerText.namedAnswers(shape, text)
    let named = words.indices.filter { words[$0] != nil && isOpen($0) }
    if !named.isEmpty { return (named, false) }
    // The lines it names were answered meanwhile, or it answers an earlier ask: it takes no other line by order.
    if words.contains(where: { $0 != nil }) { return ([], false) }
    let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    if !lines.isEmpty, lines.allSatisfy({ line in asked.contains { line.hasPrefix("\($0) →") } }) { return ([], false) }
    return ask.open.first.map { ([$0], true) } ?? ([], false)
  }

  /// The ask the agent waits on. When the host's read names a newer one than the loaded events pair, the host's wins.
  public func waiting(for item: BotItem) -> Ask? {
    guard let paired = asks.first(where: \.waiting) else { return nil }
    let host = item.waitingAsk ?? (item.status == .needsYou ? item.question?.eventId : nil)
    guard let host, host != paired.id, BotItem.eventNumber(host) > BotItem.eventNumber(paired.id) else { return paired }
    guard var own = self[host] else { return nil }
    own.waiting = true
    return own
  }
}

/// A question the answer card asks: its ask and the lines still open.
public struct BotItemOpenAsk: Sendable, Equatable {
  public var askId: String
  public var shape: BotItemQuestionShape
  public var open: [Int]

  /// The waiting ask's open lines; the item's own copy of its question stands in until its event is read.
  public init?(_ item: BotItem, events: [BotItemEvent], asks: BotItemAsks) {
    if let waiting = asks.waiting(for: item) {
      guard !waiting.open.isEmpty else { return nil }
      (askId, shape, open) = (waiting.id, waiting.shape, waiting.open)
      return
    }
    guard item.status == .needsYou, let question = item.question, !question.decisions.isEmpty,
      !events.contains(where: { $0.id == question.eventId }),
      // Another ask waits, still on an earlier page.
      item.waitingAsk == nil || item.waitingAsk == question.eventId
    else { return nil }
    askId = question.eventId
    shape = .init(body: "", decisions: question.decisions)
    open = Array(question.decisions.indices)
  }

  /// The one comment the card's answers post as, by position in `open`, and the lines it leaves out.
  public func comment(_ answers: [String?]) -> (text: String, skipped: [Int]) {
    var all = [String?](repeating: nil, count: shape.decisions.count)
    for (at, index) in open.enumerated() where answers.indices.contains(at) {
      let words = answers[at]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      all[index] = words.isEmpty ? nil : words
    }
    let text = shape.decisions.count > 1 ? BotItemAnswerText.answers(shape, all) : all.first.flatMap { $0 } ?? ""
    return (text, open.filter { all[$0] == nil })
  }
}
