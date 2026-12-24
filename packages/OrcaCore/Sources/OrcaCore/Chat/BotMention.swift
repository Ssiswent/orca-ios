import Foundation

/// A bot picked under `@`, as its token in a message holds it (shared/bots/bot-mention-context.ts).
public struct BotMention: Sendable, Equatable {
  public var name: String
  public var id: String
  /// Set when one of its chats was picked.
  public var chatId: String?
  /// The paired server it runs on.
  public var server: String?
  /// The installation of the paired computer it runs on.
  public var client: String?

  public init(name: String, id: String, chatId: String? = nil, server: String? = nil, client: String? = nil) {
    self.name = name
    self.id = id
    self.chatId = chatId
    self.server = server
    self.client = client
  }

  /// What the agent's host reads: the name is escaped as link text is, so it can't close the token early.
  public var token: String {
    let shown = name.replacing(/[\\\[\]]/) { "\\" + $0.output }
    let target =
      if let chatId { "bot-chat:\(id)/\(chatId)" } else if let client { "bot:\(id)@client:\(client)" } else if let server {
        "bot:\(id)@\(Self.encode(server))"
      } else { "bot:\(id)" }
    return "[Bot: \(shown)](\(target))"
  }

  /// What a person reads.
  public var label: String { chatId.map { "@\(name) › chat \($0.prefix(6))" } ?? "@\(name)" }

  // encodeURIComponent, with the marks that would end the link escaped too.
  private static func encode(_ server: String) -> String {
    server.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "a"..."z").union(.init(charactersIn: "A"..."Z"))
      .union(.init(charactersIn: "0"..."9")).union(.init(charactersIn: "-_.~"))) ?? server
  }

  /// Each token in `text`, and where it is.
  public static func all(in text: String) -> [(mention: BotMention, range: Range<String.Index>)] {
    guard text.contains("[Bot: ") else { return [] }
    let pattern =
      /\[Bot: ((?:\\[\\\[\]]|[^\\\[\]\n])+)\]\((?:bot:([A-Za-z0-9_\-]+)(?:@client:([A-Za-z0-9_\-]+)|@([A-Za-z0-9_.~%\-]+))?|bot-chat:([A-Za-z0-9_\-]+)\/([A-Za-z0-9_\-]+))\)/
    return text.matches(of: pattern).compactMap { found in
      let name = String(found.1).replacing(/\\(.)/) { $0.output.1 }
      if let chatBot = found.5, let chat = found.6 {
        return (BotMention(name: name, id: String(chatBot), chatId: String(chat)), found.range)
      }
      guard let id = found.2 else { return nil }
      if let client = found.3 { return (BotMention(name: name, id: String(id), client: String(client)), found.range) }
      guard let written = found.4 else { return (BotMention(name: name, id: String(id)), found.range) }
      // Only an id written as we write it is a mention, so it always reads back as the same text.
      guard let server = String(written).removingPercentEncoding, encode(server) == written else { return nil }
      return (BotMention(name: name, id: String(id), server: server), found.range)
    }
  }

  /// The token `text` opens with, and its length in characters.
  public static func first(of text: Substring) -> (mention: BotMention, length: Int)? {
    let line = String(text.prefix { $0 != "\n" })
    guard let (mention, range) = all(in: line).first, range.lowerBound == line.startIndex else { return nil }
    return (mention, line.distance(from: range.lowerBound, to: range.upperBound))
  }

  /// `text` with each token as people read it.
  public static func plain(_ text: String) -> String {
    var shown = ""
    var at = text.startIndex
    for (mention, range) in all(in: text) {
      shown += text[at..<range.lowerBound] + mention.label
      at = range.upperBound
    }
    return at == text.startIndex ? text : shown + text[at...]
  }
}

/// One of a bot's chats, as `bots.chats` lists it (shared/bots/bot-chat-row.ts).
public struct BotMentionChat: Sendable, Equatable, Identifiable {
  public var id: String
  public var title: String?
  public var lastActivityAt: Double
  public var isHome: Bool
  /// The bot's last words there, else what it was last asked.
  public var line: String?

  init?(_ json: JSONValue) {
    // One that takes no mail, the asking chat, and a group's aren't offered.
    guard let id = json["id"]?.stringValue, json["closed"]?.boolValue != true, json["self"]?.boolValue != true,
      !id.hasPrefix("bot-group-member-")
    else { return nil }
    self.id = id
    title = json["title"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    lastActivityAt = json["lastActivityAt"]?.doubleValue ?? 0
    isHome = json["home"]?.boolValue ?? false
    line = json["lastSaid"]?.stringValue ?? json["lastAsked"]?.stringValue
  }

  /// Chats whose `text` holds every word typed.
  public static func matching(_ filter: String, in chats: [BotMentionChat], text: (BotMentionChat) -> String) -> [BotMentionChat] {
    let words = filter.lowercased().split(whereSeparator: \.isWhitespace)
    guard !words.isEmpty else { return chats }
    return chats.filter { chat in
      let text = (text(chat) + "\n" + (chat.line ?? "")).lowercased()
      return words.allSatisfy { text.contains($0) }
    }
  }
}

extension HostAPI {
  /// The chats a message can name, the Home Chat first and then the newest.
  public func botMentionChats(botId: String, from sessionId: String?) async throws -> [BotMentionChat] {
    var request: [String: JSONValue] = ["botId": .string(botId)]
    if let sessionId { request["callerSessionId"] = .string(sessionId) }
    let rows = try await connection.request("bots.chats", .object(request))["chats"]?.arrayValue ?? []
    return rows.compactMap(BotMentionChat.init).sorted {
      $0.isHome != $1.isHome ? $0.isHome : $0.lastActivityAt > $1.lastActivityAt
    }
  }
}

/// Which bots an `@` query lists, best first (native-chat-room-mentions.ts).
///
/// Names match by word starts: `@eng n`, `@eng-n` and `@engn` all find "Eng - Neil". A name equal to the query leads,
/// then one starting with it, then one with a later word that does; what a bot is for counts only when no name matches.
public struct MentionRanking: Sendable {
  public struct Member: Sendable, Equatable {
    public var key: String
    public var name: String
    /// What it is for.
    public var detail: String?
    public var isAvailable: Bool

    public init(key: String, name: String, detail: String? = nil, isAvailable: Bool = true) {
      self.key = key
      self.name = name
      self.detail = detail
      self.isAvailable = isAvailable
    }
  }

  static let recentShown = 3
  private var members: [(member: Member, words: [String], folded: String)]

  public init(_ members: [Member]) {
    self.members = members.map { ($0, Self.words($0.name), Self.fold($0.name)) }
  }

  /// Whether a query with a space in it still names a bot that can be picked. A finished name plus a space is the
  /// message's own words.
  public func keepsOpen(_ query: String) -> Bool {
    let raw = Self.fold(query.trimmingCharacters(in: .whitespaces))
    let words = Self.words(query)
    guard !words.isEmpty, !Self.isPath(query) else { return false }
    let open = members.filter(\.member.isAvailable)
    if query.last?.isWhitespace == true, open.contains(where: { $0.folded == raw }) { return false }
    return open.contains { Self.tier($0.words, $0.folded, words, raw) != nil }
  }

  /// The keys to list, and how many of them lead as "Recent".
  public func matches(_ query: String, recent: [String] = []) -> (keys: [String], recentCount: Int) {
    guard !Self.isPath(query) else { return ([], 0) }
    let raw = Self.fold(query.trimmingCharacters(in: .whitespaces))
    func byName(_ a: Int, _ b: Int) -> Bool {
      members[a].words.joined(separator: " ").localizedStandardCompare(members[b].words.joined(separator: " ")) == .orderedAscending
    }
    if raw.isEmpty {
      let leading = recent.compactMap { key in members.firstIndex { $0.member.key == key && $0.member.isAvailable } }.prefix(Self.recentShown)
      let rest = members.indices.filter { !leading.contains($0) }.sorted {
        members[$0].member.isAvailable != members[$1].member.isAvailable ? members[$0].member.isAvailable : byName($0, $1)
      }
      return ((leading + rest).map { members[$0].member.key }, leading.count)
    }
    let words = Self.words(query)
    guard !words.isEmpty else { return ([], 0) }
    var tiers: [Int: Int] = [:]
    for index in members.indices { tiers[index] = Self.tier(members[index].words, members[index].folded, words, raw) }
    // A paused bot can't be picked, so its name doesn't hide what the others are for.
    if !tiers.keys.contains(where: { members[$0].member.isAvailable }) {
      // One or two letters must be a whole word: `@pr` finds "(PR)", not "product".
      let whole = words.joined().count < 3
      for index in members.indices where tiers[index] == nil {
        guard let detail = members[index].member.detail else { continue }
        if Self.describes(Self.words(detail), words, whole: whole) || (Self.isUnspaced(raw) && Self.fold(detail).contains(raw)) {
          tiers[index] = 4
        }
      }
    }
    let sorted = tiers.keys.sorted { a, b in
      let (one, two) = (members[a], members[b])
      if one.member.isAvailable != two.member.isAvailable { return one.member.isAvailable }
      if tiers[a] != tiers[b] { return tiers[a]! < tiers[b]! }
      let literal = (tiers[a] == 1 && one.folded == raw, tiers[b] == 1 && two.folded == raw)
      if literal.0 != literal.1 { return literal.0 }
      let place = (recent.firstIndex(of: one.member.key) ?? .max, recent.firstIndex(of: two.member.key) ?? .max)
      return place.0 != place.1 ? place.0 < place.1 : byName(a, b)
    }
    return (sorted.map { members[$0].member.key }, 0)
  }

  /// `/`, `./`, `../` and `\` ask for a file.
  public static func isPath(_ query: String) -> Bool { query.prefixMatch(of: /\.\.?\/|\/|\\/) != nil }

  private static func fold(_ text: String) -> String { text.lowercased().replacing("ς", with: "σ") }

  private static func words(_ text: String) -> [String] {
    text.matches(of: /[\p{L}\p{N}\p{M}]+/).map { fold(String($0.output)) }
  }

  /// Scripts written without spaces can't be cut into words.
  private static func isUnspaced(_ text: String) -> Bool {
    text.contains(/[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}]/)
  }

  /// 1 for the whole name, 2 for its start, 3 for a later word.
  private static func tier(_ name: [String], _ folded: String, _ query: [String], _ raw: String) -> Int? {
    let isWhole = name.joined() == query.joined()
    var from = 0
    var first: Int?
    var found = true
    for part in query {
      guard let at = name.indices.first(where: { $0 >= from && name[$0].hasPrefix(part) }) else {
        found = false
        break
      }
      first = first ?? at
      from = at + 1
    }
    if found { return isWhole ? 1 : first == 0 ? 2 : 3 }
    // Only one word typed may run several of the name's together.
    if query.count == 1, query[0].count <= 64 {
      for start in name.indices where joins(name[start...], query[0][...]) { return isWhole ? 1 : start == 0 ? 2 : 3 }
    }
    guard isUnspaced(raw), let hit = folded.range(of: raw) else { return nil }
    return hit.lowerBound == folded.startIndex ? (hit.upperBound == folded.endIndex ? 1 : 2) : 3
  }

  /// `text` is a start of each of the words in turn.
  private static func joins(_ words: ArraySlice<String>, _ text: Substring) -> Bool {
    guard !text.isEmpty else { return true }
    guard let word = words.first else { return false }
    var shared = zip(word, text).prefix { $0 == $1 }.count
    while shared > 0 {
      if joins(words.dropFirst(), text.dropFirst(shared)) { return true }
      shared -= 1
    }
    return false
  }

  /// Each query word starts a word of its own, in any order.
  private static func describes(_ words: [String], _ query: [String], whole: Bool) -> Bool {
    var holder: [Int: Int] = [:]
    func assign(_ part: Int, _ seen: inout Set<Int>) -> Bool {
      for index in words.indices where !seen.contains(index) {
        guard whole ? words[index] == query[part] : words[index].hasPrefix(query[part]) else { continue }
        seen.insert(index)
        if let other = holder[index], !assign(other, &seen) { continue }
        holder[index] = part
        return true
      }
      return false
    }
    return query.indices.allSatisfy { part in
      var seen = Set<Int>()
      return assign(part, &seen)
    }
  }
}
