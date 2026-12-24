import Foundation

/// What a `botsChanged` event is about (shared/bots/bot-change-scope.ts), so a page re-reads only for its own.
public struct BotChangeScope: Sendable, Equatable {
  /// A bot's work: its chats and Activity.
  public static let work: Set<String> = ["bot", "chats", "status", "workers", "automations", "threads", "lookAround"]
  /// Everything one bot's pages show.
  public static let all: Set<String> = work.union(["settings", "items", "access"])

  static let known = all.union(["groups"])

  /// Nil: every bot.
  var botIds: Set<String>?
  /// Empty: anything.
  var kinds: [String]
  /// A kind's own bots, when they differ from `botIds`.
  var kindBots: [String: Set<String>]?
  /// The counts an `items` change carries.
  public var needsYou: [String: Int]?
  public var needsYouStaleIn: Double?

  public init?(event: JSONValue) {
    guard event["type"]?.stringValue == "botsChanged" else { return nil }
    let ids = { (value: JSONValue?) in value?.arrayValue.map { Set($0.compactMap(\.stringValue)) } }
    botIds = ids(event["botIds"])
    kinds = (event["kinds"]?.arrayValue ?? []).compactMap(\.stringValue)
    kindBots = event["kindBots"]?.objectValue?.compactMapValues { ids($0) }
    if let counts = event["needsYou"]?["counts"]?.objectValue {
      needsYou = counts.compactMapValues(\.intValue)
      needsYouStaleIn = event["needsYou"]?["staleInMs"]?.doubleValue
    }
  }

  /// A kind this build doesn't know counts, so a newer desktop's change is never missed.
  public func concerns(botId: String?, _ interest: Set<String>) -> Bool {
    let mine = kinds.filter { !Self.known.contains($0) || interest.contains($0) }
    if !kinds.isEmpty, mine.isEmpty { return false }
    guard let botId else { return true }
    guard !kinds.isEmpty else { return botIds?.contains(botId) ?? true }
    return mine.contains { kind in
      let bots = kindBots.map { $0[kind] } ?? botIds
      return bots?.contains(botId) ?? true
    }
  }
}
