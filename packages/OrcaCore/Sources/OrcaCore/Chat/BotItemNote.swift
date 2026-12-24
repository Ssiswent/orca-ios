import Foundation

/// The quiet line a chat shows for item changes (shared/bots/bot-item-note.ts).
public struct BotItemNote: Sendable, Equatable {
  public enum Author: Sendable, Equatable {
    case bot, owner, otherAgent
    /// Another of the bot's chats; its id is nil when the note was written before notes named it.
    case chat(id: String?, title: String?, isHome: Bool)
  }

  public struct Entry: Sendable, Equatable {
    public var uid: String
    public var number: Int
    public var title: String
    public var status: BotItem.Status?
    /// `made`, `status`, `edited`, `commented`, `linked`.
    public var event: String
    public var from: BotItem.Status?
    public var text: String
    public var questionId: String?
    public var question: String?
    public var refs: [String]
    public var names: [String: String]
    public var imageCount: Int
  }

  public var by: Author
  public var entries: [Entry]
  public var ownerBotId: String?
  public var ownerName: String?

  init?(_ json: JSONValue) {
    entries = (json["entries"]?.arrayValue ?? []).compactMap { entry in
      guard let uid = entry["uid"]?.stringValue, let title = entry["title"]?.stringValue, let event = entry["event"]?.stringValue
      else { return nil }
      return Entry(
        uid: uid, number: entry["number"]?.intValue ?? 0, title: title,
        status: entry["status"]?.stringValue.flatMap(BotItem.Status.init), event: event,
        from: entry["from"]?.stringValue.flatMap(BotItem.Status.init), text: entry["text"]?.stringValue ?? "",
        questionId: entry["question"]?["id"]?.stringValue, question: entry["question"]?["text"]?.stringValue,
        refs: (entry["refs"]?.arrayValue ?? []).compactMap(\.stringValue),
        names: (entry["names"]?.objectValue ?? [:]).compactMapValues(\.stringValue),
        imageCount: entry["images"]?.arrayValue?.count ?? 0)
    }
    guard !entries.isEmpty else { return nil }
    switch json["by"]?.stringValue {
    case "bot": by = .bot
    case "owner": by = .owner
    case "other-agent": by = .otherAgent
    default:
      by = .chat(
        id: json["by"]?["chatId"]?.stringValue, title: json["by"]?["title"]?.stringValue?.nonEmpty,
        isHome: json["by"]?["home"]?.boolValue ?? false)
    }
    ownerBotId = json["owner"]?["botId"]?.stringValue
    ownerName = json["owner"]?["name"]?.stringValue?.nonEmpty
  }

  // MARK: What stays in the chat

  /// Only a question, or the agent's own new item or move, keeps a row; what the owner did they know.
  public var isKept: Bool {
    if by == .owner { return false }
    return rows.contains { $0.act == .ask } || (by == .bot && entries.contains { $0.event == "made" || $0.event == "status" })
  }

  /// Dispatches this note links, when linking them is all it does: their Started rows say it.
  public var linkedDispatches: [String]? {
    guard by == .bot else { return nil }
    var ids: [String] = []
    for entry in entries {
      guard entry.event == "linked", !entry.refs.isEmpty, entry.refs.allSatisfy({ $0.hasPrefix("dispatch:") }) else { return nil }
      ids += entry.refs.map { String($0.dropFirst("dispatch:".count)) }
    }
    return ids
  }

  /// A turn's later notes join its first, each item once as it ended.
  public func joined(with later: [BotItemNote]) -> BotItemNote {
    var note = self
    for other in later { note.entries += other.entries }
    return note
  }

  // MARK: Rows

  public enum Act: Sendable, Equatable {
    case added, moved, ask, done, canceled, commented, updated
    /// The one link's name, when it is one.
    case linked(String?)
  }

  public struct Row: Sendable, Equatable {
    public var uid: String
    public var number: Int
    public var title: String
    public var status: BotItem.Status?
    public var act: Act
    public var question: String?
    public var questionId: String?

    /// The question still waits on the owner.
    public var waits: Bool { act == .ask && status == .needsYou }
  }

  /// One per item, as it ended; every question its own.
  public var rows: [Row] {
    var order: [String] = []
    var byItem: [String: [Entry]] = [:]
    for entry in entries {
      if byItem[entry.uid] == nil { order.append(entry.uid) }
      byItem[entry.uid, default: []].append(entry)
    }
    return order.flatMap { uid -> [Row] in
      let entries = byItem[uid] ?? []
      guard let last = entries.last else { return [] }
      let act = Self.act(entries)
      let base = Row(uid: uid, number: last.number, title: last.title, status: last.status, act: act)
      let asked = entries.filter { $0.event == "commented" && $0.question != nil }
      if by != .owner, !asked.isEmpty {
        return asked.map { entry in
          var row = base
          row.act = .ask
          row.question = Self.firstLine(entry.question ?? entry.text)
          row.questionId = entry.questionId
          return row
        }
      }
      guard act == .ask else { return [base] }
      var row = base
      row.question = entries.last { $0.event == "commented" }.map { Self.firstLine($0.text) }
      return [row]
    }
  }

  private static func firstLine(_ text: String) -> String {
    text.split(separator: "\n").lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
  }

  /// What one item ended at in a run of writes (bot-item-note-acts.ts botAct): a round trip back to where it
  /// started isn't a move, and an ask is Needs you with its comment just before the move or after it.
  static func act(_ entries: [Entry]) -> Act {
    let made = entries.first { $0.event == "made" }
    let moves = entries.indices.filter { entries[$0].event == "status" }
    let start = made?.status ?? moves.first.flatMap { entries[$0].from } ?? entries.last?.status
    let last = moves.last
    let final = last.map { entries[$0].status } ?? start
    let settledAt = last ?? (made == nil ? -1 : entries.firstIndex { $0.event == "made" } ?? -1)
    let asked = final == .needsYou && entries.indices.contains { index in
      entries[index].event == "commented" && (index > settledAt || (last != nil && index == last! - 1))
    }
    if asked, made != nil || last != nil { return .ask }
    if made != nil { return .added }
    if final != start {
      switch final {
      case .done: return .done
      case .canceled: return .canceled
      default: return .moved
      }
    }
    if entries.contains(where: { $0.event == "commented" }) { return .commented }
    var names: [String: String?] = [:]
    for entry in entries where entry.event == "linked" {
      for ref in entry.refs { names[ref] = entry.names[ref] ?? pullNumber(ref) }
    }
    guard !names.isEmpty else { return .updated }
    return .linked(names.count == 1 ? names.values.first ?? nil : nil)
  }

  /// "#41812" for a pull request an older note left unnamed.
  private static func pullNumber(_ ref: String) -> String? {
    guard let hash = ref.lastIndex(of: "#"), ref[ref.index(after: hash)...].allSatisfy(\.isNumber) else { return nil }
    return String(ref[hash...])
  }
}
