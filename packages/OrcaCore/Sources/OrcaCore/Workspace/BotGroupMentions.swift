import Foundation

/// Who a draft in a group room reaches (bots/bot-group-mentions.ts).
public struct BotGroupAudience: Sendable, Equatable {
  public enum Words: Sendable, Equatable {
    /// A mention names nobody, or two members at once.
    case correctMention
    case all
    case allCount(Int)
    case onlyMentioned
    case one(String)
    case left
    case mentioned(Int)
  }

  public struct Member: Sendable, Equatable {
    public let id: String
    public let name: String
  }

  /// This computer's members, then those on paired computers, whose ids are only theirs.
  public static func members(of group: BotGroup, bots: [Bot]) -> [Member] {
    let ids = Set(group.members.map(\.botId))
    return bots.filter { ids.contains($0.id) }.map { Member(id: $0.id, name: $0.name) }
      + (group.remoteMembers ?? []).map { Member(id: "remote:\($0.environmentId ?? ""):\($0.botId ?? $0.name)", name: $0.name) }
  }

  private enum Match: Equatable { case members([String]), everyone, none }
  private struct Mention { var match: Match; var leading: Bool; var start: String.Index; var end: String.Index }

  private static func mentions(_ draft: String, _ members: [Member]) -> [Mention] {
    // Code, quotes and file paths address no one; blanked in place so words keep their positions.
    let text = draft.replacing(/```[\s\S]*?(?:```|$)|`[^`\n]*`|"[^"\n]*"|“[^”]*”|@(?:[\\\/~]|[a-zA-Z]:[\\\/])\S*/) {
      String(repeating: " ", count: $0.output.count)
    }
    func word(_ character: Character) -> Bool { character.isLetter || character.isNumber || character == "_" }
    func ends(_ index: String.Index, glued: Bool) -> Bool {
      guard index < text.endIndex else { return true }
      let next = text[index]
      if next.isWhitespace || ",:;!?)，、。：；！？）".contains(next) { return true }
      if next == "." { return text.index(after: index) == text.endIndex || text[text.index(after: index)].isWhitespace }
      return glued && next.unicodeScalars.first.map { $0.value >= 0x2E80 } == true
    }
    var found: [Mention] = []
    var leadingEnd: String.Index? = text.startIndex
    var at = text.startIndex
    while let start = text[at...].firstIndex(of: "@") {
      let after = text.index(after: start)
      at = after
      if start > text.startIndex {
        let before = text[text.index(before: start)]
        if word(before) || ".@/=#".contains(before), found.last?.end != start { continue }
      }
      let leading = leadingEnd.map { text[$0..<start].allSatisfy { $0.isWhitespace || ",:!?，、：！？".contains($0) } } ?? false
      var longest = 0
      var ids: [String] = []
      for member in members where !member.name.isEmpty && member.name.count >= longest {
        guard let range = text.range(of: member.name, options: [.anchored, .caseInsensitive], range: after..<text.endIndex),
          ends(range.upperBound, glued: true)
        else { continue }
        ids = member.name.count > longest ? [member.id] : ids + [member.id]
        longest = member.name.count
      }
      var mention: Mention
      if longest > 0 {
        mention = Mention(match: .members(ids), leading: leading, start: start, end: text.index(after, offsetBy: longest))
      } else if let everyone = text.range(of: "everyone", options: [.anchored, .caseInsensitive], range: after..<text.endIndex),
        ends(everyone.upperBound, glued: true)
      {
        mention = Mention(match: .everyone, leading: leading, start: start, end: everyone.upperBound)
      } else {
        mention = Mention(
          match: .none, leading: leading, start: start, end: text[after...].firstIndex { $0.isWhitespace || $0 == "@" } ?? text.endIndex)
      }
      found.append(mention)
      leadingEnd = leading ? mention.end : nil
      at = mention.end
    }
    // One still being typed at the end reaches no one yet.
    if let last = found.last, last.match == .none, last.end == text.endIndex { found.removeLast() }
    return found
  }

  /// Where a `/compact` past the names the draft opens with starts; what follows it steers the summary and
  /// addresses no one (bot-group-compact-command.ts).
  private static func compactStart(_ text: String, _ mentions: [Mention]) -> String.Index? {
    func skip(_ from: String.Index) -> String.Index {
      text[from...].firstIndex { !$0.isWhitespace && !",:!?，、：！？".contains($0) } ?? text.endIndex
    }
    var at = skip(text.startIndex)
    var addressed = false
    for mention in mentions where mention.start == at && mention.match != .none {
      at = skip(mention.end)
      addressed = true
    }
    if !addressed, !text[..<at].allSatisfy(\.isWhitespace) { return nil }
    return text[at...].wholeMatch(of: /\/compact(?:\s[\s\S]*)?/.ignoresCase()) == nil ? nil : at
  }

  /// Everyone the draft names, nil when a name fits nobody or two members.
  private static func named(_ draft: String, _ members: [Member], runsCompact: Bool) -> [String]? {
    var ids: [String] = []
    let all = mentions(draft, members)
    let compact = runsCompact ? compactStart(draft, all) : nil
    for mention in all where compact.map({ mention.start < $0 }) ?? true {
      switch mention.match {
      case .members(let named) where named.count == 1: ids += named
      case .members: return nil
      case .everyone: ids += members.map(\.id)
      case .none: if mention.leading { return nil }
      }
    }
    return ids.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
  }

  /// The one member that would answer, whose agent the commands follow.
  public static func recipient(_ draft: String, group: BotGroup, bots: [Bot], runsCompact: Bool = false) -> String? {
    let members = members(of: group, bots: bots)
    guard let ids = named(draft, members, runsCompact: runsCompact) else { return nil }
    if ids.count == 1 { return ids[0] }
    guard ids.isEmpty else { return nil }
    switch group.replyMode {
    case .all: return members.count == 1 ? members[0].id : nil
    case .bot(let id): return members.contains { $0.id == id } ? id : nil
    case .mentions, nil: return nil
    }
  }

  /// `runsCompact`: the desktop takes `/compact` in a room, and the draft has no attachments.
  public static func words(_ draft: String, group: BotGroup, bots: [Bot], runsCompact: Bool = false) -> Words {
    let members = members(of: group, bots: bots)
    guard let ids = named(draft, members, runsCompact: runsCompact) else { return .correctMention }
    let total = group.members.count + (group.remoteMembers?.count ?? 0)
    if ids.isEmpty {
      switch group.replyMode {
      case .all: return .all
      case .bot(let id): return members.first { $0.id == id }.map { .one($0.name) } ?? .onlyMentioned
      case .mentions, nil: return .onlyMentioned
      }
    }
    if ids.count == 1 { return members.first { $0.id == ids[0] }.map { .one($0.name) } ?? .left }
    return ids.count == total ? .allCount(total) : .mentioned(ids.count)
  }

  /// The draft addressed to one bot; as it was once that bot left the room.
  public static func replying(to botId: String, draft: String, group: BotGroup, bots: [Bot]) -> String {
    let members = members(of: group, bots: bots)
    guard let name = members.first(where: { $0.id == botId })?.name else { return draft }
    func continues(_ mark: String) -> Bool { members.contains { $0.name.lowercased().hasPrefix((name + mark).lowercased()) } }
    guard continues(" ") else { return "@\(name) \(draft)" }
    // A longer name opens the same way, so something has to end this one.
    return "@\(name)" + (continues(",") ? "\n" : ", ") + draft
  }
}
