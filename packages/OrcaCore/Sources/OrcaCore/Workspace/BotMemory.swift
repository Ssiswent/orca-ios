import Foundation

/// One fact of MEMORY.md, as its owner sees it (shared/bot-memory-lines.ts).
public struct BotMemoryFact: Sendable, Hashable {
  /// Index into the file's lines.
  public var line: Int
  /// `YYYY-MM-DD`, when the line starts with one.
  public var date: String?
  public var text: String
  /// Where Orca saw it come from; nil for the owner's own.
  public var source: String?

  /// The source's words, without the link Orca writes after them.
  public var sourceText: String? {
    guard let source else { return nil }
    return source.wholeMatch(of: /(.*?)\s*<https:\/\/[^\s<>]+>/).map { String($0.1) } ?? source
  }

  public init(line: Int, date: String?, text: String, source: String?) {
    self.line = line
    self.date = date
    self.text = text
    self.source = source
  }
}

/// MEMORY.md read as facts: one per list line or line of prose, code fences and headings aside.
public struct BotMemoryFile: Sendable, Equatable {
  /// Lines a session loads at start.
  public static let lineCap = 200
  static let intro = "One line per fact, newest first. Longer notes go in memory/<topic>.md."

  public let text: String
  public let facts: [BotMemoryFact]
  private let lines: [String]

  public init(_ text: String) {
    self.text = text
    lines = Self.split(text)
    facts = Self.facts(in: lines)
  }

  private static func split(_ text: String) -> [String] {
    text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
  }

  /// Counted as the session loader counts them.
  public var lineCount: Int {
    var end = lines[...]
    while let last = end.last, last.allSatisfy(\.isWhitespace) { end.removeLast() }
    return end.count
  }

  /// The whole line a fact was read from: Forget is sent this, since words that open with a date of their own
  /// would read as a line with that date.
  public func line(of fact: BotMemoryFact) -> String { lines.indices.contains(fact.line) ? lines[fact.line] : fact.text }

  /// Where a fact is now, matched by content, since other writes move line numbers.
  public func find(_ fact: BotMemoryFact) -> BotMemoryFact? {
    let same = facts.filter { $0.text == fact.text && $0.date == fact.date }
    return same.first { $0.line == fact.line } ?? same.first
  }

  /// Whether `text` leaves a fact once written: not blank, and not only a bullet or separator.
  public static func hasWords(_ text: String) -> Bool {
    let line = text.split { $0.isWhitespace }.joined(separator: " ")
    guard !line.isEmpty else { return false }
    return fact("- 2000-01-01 \(line)").map { !$0.text.isEmpty } ?? false
  }

  static func facts(in lines: [String]) -> [BotMemoryFact] {
    var facts: [BotMemoryFact] = []
    var open: Substring?
    for (index, raw) in lines.enumerated() {
      let plain = raw.trimmingCharacters(in: .whitespaces)
      let fence = fence(plain)
      if let opener = open {
        // It closes on the same character, at least as many times, with nothing after it.
        if let fence, fence.first == opener.first, fence.count >= opener.count, plain == fence { open = nil }
        continue
      }
      if let fence {
        open = fence
        continue
      }
      if var fact = fact(raw) {
        fact.line = index
        facts.append(fact)
      }
    }
    return facts
  }

  /// A backtick fence's info string has no backtick, so ```x``` is an inline span.
  private static func fence(_ plain: String) -> Substring? {
    guard let mark = plain.first, mark == "`" || mark == "~" else { return nil }
    let run = plain.prefix { $0 == mark }
    guard run.count >= 3, mark == "~" || !plain.dropFirst(run.count).contains("`") else { return nil }
    return run
  }

  private static func fact(_ raw: String) -> BotMemoryFact? {
    let plain = raw.trimmingCharacters(in: .whitespaces)
    // Headings ("# x", never "#123"), table rows, HTML comments and rules.
    if plain == intro || plain.prefixMatch(of: /#{1,6}(\s|$)|\||<!--/) != nil || plain.allSatisfy({ " \t*_=:-".contains($0) }) {
      return nil
    }
    let body = plain.wholeMatch(of: /[-*]\s+(.*)/).map { String($0.1).trimmingCharacters(in: .whitespaces) } ?? plain
    guard !body.isEmpty else { return nil }
    let dated = body.wholeMatch(of: /(\d{4}-\d{2}-\d{2})(?:\s*[:–—\-]\s*|\s+)(.*)/)
    let text = dated.map { String($0.2).trimmingCharacters(in: .whitespaces) } ?? body
    let separator = text.range(of: " · from: ", options: .backwards).flatMap { $0.lowerBound > text.startIndex ? $0 : nil }
    let source = separator.map { text[$0.upperBound...].trimmingCharacters(in: .whitespaces) }
    return BotMemoryFact(
      line: 0, date: dated.map { String($0.1) },
      text: separator.map { text[..<$0.lowerBound].trimmingCharacters(in: .whitespaces) } ?? text,
      source: source.flatMap { $0.isEmpty ? nil : $0 })
  }
}

/// One change to a bot's MEMORY.md, kept by its desktop (shared/bots/bot-memory-history.ts).
public struct BotMemoryChange: Sendable, Equatable, Identifiable {
  public enum Author: Sendable, Equatable {
    /// A chat's turn; `source` is who outside spoke, nil the owner.
    case chat(source: String?)
    /// Orca put back what a chat's write dropped.
    case kept
    case owner
    /// The owner, through the Orca CLI.
    case cli
    /// The bot's own Forget.
    case bot
    case undo
    case tidyUp
  }

  public enum Kind: Sendable { case tidyUp, undo, edit, forget, add }

  public var id: String
  public var at: Double
  public var by: Author
  /// The chat it came from.
  public var chat: String?
  public var added: [String]
  public var removed: [String]
  /// False when a line held something secret-looking.
  public var undoable: Bool

  public init?(_ json: JSONValue) {
    guard let id = json["id"]?.stringValue, let at = json["at"]?.doubleValue else { return nil }
    self.id = id
    self.at = at
    switch json["by"]?["kind"]?.stringValue {
    case "chat"?: by = .chat(source: json["by"]?["source"]?.stringValue)
    case "kept"?: by = .kept
    case "owner"?: by = json["by"]?["via"]?.stringValue == "cli" ? .cli : .owner
    case "bot"?: by = .bot
    case "undo"?: by = .undo
    case "tidy-up"?: by = .tidyUp
    default: return nil
    }
    chat = json["chat"]?.stringValue
    added = (json["change"]?["added"]?.arrayValue ?? []).compactMap { $0["line"]?.stringValue }
    removed = (json["change"]?["removed"]?.arrayValue ?? []).compactMap { $0["line"]?.stringValue }
    undoable = json["undoable"]?.boolValue ?? false
  }

  public var kind: Kind {
    switch by {
    case .tidyUp: .tidyUp
    case .undo, .kept: .undo
    default: !added.isEmpty && !removed.isEmpty ? .edit : removed.isEmpty ? .add : .forget
    }
  }

  /// The line without its bullet.
  public static func plain(_ line: String) -> String {
    let line = line.trimmingCharacters(in: .whitespaces)
    return line.wholeMatch(of: /[-*]\s+(.*)/).map { String($0.1) } ?? line
  }

  /// The fact a line states, its date and source aside.
  public static func words(_ line: String) -> String { BotMemoryFile.facts(in: [line]).first?.text ?? plain(line) }
}

/// memory/ in a bot's home: its topic files, and the archive.
public struct BotMemoryTopics: Sendable, Equatable {
  public static let archiveName = "archive.md"
  public var names: [String]
  public var hasArchive: Bool { names.contains(Self.archiveName) }
  public var topics: [String] { names.filter { $0 != Self.archiveName } }

  public init(names: [String]) { self.names = names.sorted() }
}

extension HostAPI {
  /// A file in a bot's home; one the bot deleted reads as empty.
  public func botHomeFile(_ bot: Bot, path: String) async throws -> String {
    do {
      guard case .text(let text, _, _) = try await readFilePreview(worktreeId: bot.homeWorktreeId, path: path, asImage: false) else {
        return ""
      }
      return text
    } catch let error as RPCError where error.saysFileIsMissing {
      return ""
    }
  }

  public func botMemoryTopics(_ bot: Bot) async throws -> BotMemoryTopics {
    do {
      let page = try await readDirectory(worktreeId: bot.homeWorktreeId, path: "memory")
      return BotMemoryTopics(names: page.entries.filter { !$0.isDirectory && $0.name.hasSuffix(".md") }.map(\.name))
    } catch let error as RPCError where error.saysFileIsMissing {
      return BotMemoryTopics(names: [])
    }
  }

  /// Adds a fact, or rewords `fact`; true when memory already says it. Throws `bot_memory_no_fact` for no words.
  public func editBotMemory(botId: String, text: String, fact: String? = nil) async throws -> Bool {
    var params: [String: JSONValue] = ["botId": .string(botId), "text": .string(text)]
    if let fact { params["fact"] = .string(fact) }
    return try await connection.request("bots.memory.edit", .object(params))["alreadyInMemory"]?.boolValue ?? false
  }

  public func forgetBotMemory(botId: String, line: String) async throws {
    _ = try await connection.request("bots.memory.forget", ["botId": .string(botId), "fact": .string(line)])
  }

  public func botMemoryHistory(botId: String) async throws -> [BotMemoryChange] {
    try await connection.request("bots.memory.history", ["botId": .string(botId)])["rows"]?.arrayValue?.compactMap(BotMemoryChange.init) ?? []
  }

  /// False when nothing was left to undo.
  public func undoBotMemory(botId: String, id: String) async throws -> Bool {
    try await connection.request("bots.memory.undo", ["botId": .string(botId), "id": .string(id)])["undone"]?.boolValue ?? false
  }
}

extension RPCError {
  /// Other codes carry no errno, so the wording decides (shared/file-write/file-write-disk-precondition.ts).
  var saysFileIsMissing: Bool {
    let text = message.lowercased()
    return code == "ENOENT" || text.hasPrefix("enoent: no such file or directory") || text == "no such file" || text == "no such file or directory"
  }
}
