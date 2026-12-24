import Foundation

/// A shared bot as its review shows it: the version the link serves now, read on the desktop it will live on
/// (shared/bots/bot-share-received.ts). Create names only `reviewId`.
public struct BotShareReview: Sendable, Equatable {
  /// What the bot may call out to: ids are positional, so a later version can give an old id another tool.
  public struct Tool: Sendable, Equatable {
    public var id: String
    public var name: String
    public var url: String
    var facts: [String: JSONValue]

    /// What the bot contacts.
    public var host: String { URLComponents(string: url).flatMap(BotShareReview.host) ?? url }
  }

  public struct Schedule: Sendable, Equatable {
    public var id: String
    public var name: String
    public var prompt: String
    public var rrule: String
  }

  public struct Event: Sendable, Equatable {
    public var id: String
    public var name: String
    public var prompt: String
    public var source: String
    public var event: String
  }

  public var reviewId: String
  public var shareId: String
  public var versionId: String
  public var publisher: String?
  public var publishedAt: Date?
  public var name: String
  public var purpose: String
  public var mascot: String?
  public var avatarColor: String?
  public var avatarOutfit: String?
  /// The archive's own picture.
  public var picture: Data?
  public var skills: [String]
  public var tools: [Tool]
  public var connectors: [String]
  public var schedules: [Schedule]
  public var events: [Event]
  public var memory: [String]
  public var setupNote: String?
  /// Every file Create writes, exactly as written.
  public var files: [BotShareFile]
  public var flags: [BotShareFlag]
  /// What the package had that Create doesn't write.
  public var leftOut: [String]

  init?(_ json: JSONValue) {
    guard let reviewId = json["reviewId"]?.stringValue, !reviewId.isEmpty, let shareId = json["shareId"]?.stringValue,
      let versionId = json["versionId"]?.stringValue, let bot = json["bot"]
    else { return nil }
    func names(_ key: String, _ field: String) -> [String] {
      (bot[key]?.arrayValue ?? []).compactMap { $0[field]?.stringValue }
    }
    self.reviewId = reviewId
    self.shareId = shareId
    self.versionId = versionId
    publisher = json["publisher"]?.stringValue
    publishedAt = json["publishedAt"]?.stringValue.flatMap(BotOwnedShare.parseDate)
    name = bot["name"]?.stringValue ?? ""
    purpose = bot["purpose"]?.stringValue ?? ""
    mascot = bot["avatar"]?["mascot"]?.stringValue
    avatarColor = bot["avatar"]?["color"]?.stringValue
    avatarOutfit = bot["avatar"]?["outfit"]?.stringValue
    picture = json["avatarDataUrl"]?.stringValue.flatMap { url in
      url.range(of: ";base64,").flatMap { Data(base64Encoded: String(url[$0.upperBound...])) }
    }
    skills = names("skills", "name")
    tools = (bot["tools"]?.arrayValue ?? []).compactMap { tool in
      guard let id = tool["id"]?.stringValue, var facts = tool.objectValue else { return nil }
      facts["id"] = nil
      return Tool(id: id, name: tool["name"]?.stringValue ?? id, url: tool["url"]?.stringValue ?? "", facts: facts)
    }
    connectors = names("connectors", "kind")
    schedules = (bot["schedules"]?.arrayValue ?? []).compactMap { entry in
      guard let id = entry["id"]?.stringValue, let name = entry["name"]?.stringValue else { return nil }
      return Schedule(id: id, name: name, prompt: entry["prompt"]?.stringValue ?? "", rrule: entry["rrule"]?.stringValue ?? "")
    }
    events = (bot["eventSuggestions"]?.arrayValue ?? []).compactMap { entry in
      guard let id = entry["id"]?.stringValue, let name = entry["name"]?.stringValue else { return nil }
      return Event(
        id: id, name: name, prompt: entry["prompt"]?.stringValue ?? "", source: entry["source"]?.stringValue ?? "",
        event: entry["event"]?.stringValue ?? "")
    }
    memory = names("memory", "topic")
    setupNote = bot["setupNote"]?.stringValue
    files = (json["files"]?.arrayValue ?? []).compactMap(BotShareFile.init)
    flags = (json["flags"]?.arrayValue ?? []).compactMap(BotShareFlag.init)
    leftOut = (json["leftOut"]?.arrayValue ?? []).compactMap(\.stringValue)
  }

  static let memoryIndex = "MEMORY.md"

  private static func host(_ url: URLComponents) -> String? {
    guard let host = url.host, !host.isEmpty else { return nil }
    let standard = url.scheme == "https" ? 443 : url.scheme == "http" ? 80 : nil
    return url.port.map { $0 == standard ? host : "\(host):\($0)" } ?? host
  }

  /// Where each flag shows, as the sharer's Share bot places them.
  public var spots: [BotShareFlagSpot] {
    let source = BotShareFlagSource(
      tools: tools.map(\.name), schedules: schedules.map { ($0.id, $0.name) }, events: events.map { ($0.id, $0.name) },
      skills: Set(skills))
    return flags.map { BotShareFlagSpot($0, in: source) }
  }

  /// The files a page shows: `soul`, `skill:<name>`, `memory:<topic>`, `memory-index`, `schedule:<id>`,
  /// `event:<id>` or `note` (bot-share-review-files.ts).
  public func files(of part: String) -> [BotShareFile] {
    let pieces = part.split(separator: ":", maxSplits: 1).map(String.init)
    let name = pieces.count > 1 ? pieces[1] : ""
    switch pieces.first {
    case "soul": return files.filter { $0.path == "SOUL.md" }
    case "skill":
      let folder = "skills/\(name)/"
      return files.filter { $0.path.hasPrefix(folder) }.map {
        BotShareFile(path: String($0.path.dropFirst(folder.count)), text: $0.text, flags: $0.flags)
      }
    case "memory": return files.filter { $0.path == "memory/\(name).md" }
    case "memory-index": return files.filter { $0.path == Self.memoryIndex }
    case "schedule":
      return schedules.firstIndex { $0.id == name }.map {
        [manifestText("schedules.\($0).prompt", path: schedules[$0].name, text: schedules[$0].prompt)]
      } ?? []
    case "event":
      return events.firstIndex { $0.id == name }.map {
        [manifestText("eventSuggestions.\($0).prompt", path: events[$0].name, text: events[$0].prompt)]
      } ?? []
    case "note":
      guard let setupNote, !setupNote.isEmpty else { return [] }
      return [manifestText("setupNote", path: "note", text: setupNote)]
    default: return []
    }
  }

  /// A bot.json text as a file: its flagged lines are the review's flags on that field.
  private func manifestText(_ field: String, path: String, text: String) -> BotShareFile {
    BotShareFile(
      path: path, text: text,
      flags: flags.compactMap { flag in
        guard flag.place == "bot.json#\(field)", let line = flag.line, flag.kind != .runnable else { return nil }
        return .init(kind: flag.kind, line: line)
      })
  }

  /// The ticks that still hold on this review, given they were made on `shown`: reading the same link again keeps one
  /// only where it still has the same tool; none carry over from another link.
  public func keptTicks(_ ticked: Set<String>, shownOn shown: BotShareReview?) -> Set<String> {
    guard let shown, shown.shareId == shareId else { return [] }
    return ticked.filter { id in
      guard let before = shown.tools.first(where: { $0.id == id }), let after = tools.first(where: { $0.id == id }) else { return false }
      return before.facts == after.facts
    }
  }

  /// A link's share id: a bare id, `orca://bots/share/<id>`, or an Orca share page (skill-share-link.ts).
  public static func shareId(in text: String) -> String? {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let idPattern = "^[A-Za-z0-9_-]{1,128}$"
    if value.range(of: idPattern, options: .regularExpression) != nil { return value }
    guard let url = URL(string: value), let scheme = url.scheme else { return nil }
    var path: String
    switch scheme {
    case "orca": path = (url.host ?? "") + url.path
    case "https" where ["app.orca.dev", "share.orca.dev", "share.onorca.dev"].contains(url.host ?? ""): path = url.path
    default: return nil
    }
    if path.hasPrefix("/") { path.removeFirst() }
    if path.hasSuffix("/") { path.removeLast() }
    let parts = path.split(separator: "/").map(String.init)
    guard parts.count == 3, parts[0] == "bots", parts[1] == "share",
      parts[2].range(of: idPattern, options: .regularExpression) != nil
    else { return nil }
    return parts[2]
  }
}

/// Why Create refused a reviewed link (BOT_SHARE_RECEIVE_ERRORS).
public enum BotShareMoved: String, CaseIterable, Sendable {
  /// The link serves a newer version than the one reviewed.
  case updated = "bot_share_updated"
  /// The link was stopped, or never existed.
  case stopped = "bot_share_stopped"
  /// The review is gone: it expired, or Orca restarted.
  case expired = "bot_share_review_expired"

  public init?(_ error: Error) {
    guard let error = error as? RPCError else { return nil }
    guard let code = Self.allCases.first(where: { error.message.contains($0.rawValue) || error.code == $0.rawValue }) else { return nil }
    self = code
  }
}

/// The link a bot was made from.
public struct BotSharedFrom: Sendable, Equatable {
  public var shareId: String
  public var versionId: String?
  /// The sharer's account name.
  public var sharedBy: String?
  public var sharedAt: Date?
}

extension Bot {
  public var sharedFrom: BotSharedFrom? {
    guard let from = raw["sharedFrom"], let shareId = from["shareId"]?.stringValue else { return nil }
    return BotSharedFrom(
      shareId: shareId, versionId: from["versionId"]?.stringValue, sharedBy: from["sharedBy"]?.stringValue,
      sharedAt: from["sharedAt"]?.stringValue.flatMap(BotOwnedShare.parseDate)
        ?? from["sharedAt"]?.doubleValue.map { Date(timeIntervalSince1970: $0 / 1000) })
  }
}

extension HostAPI {
  /// The version a share link serves now, or `versionId` while it still serves that; nil once its sharer stopped it.
  public func botShareReview(shareId: String, versionId: String? = nil) async throws -> BotShareReview? {
    var params: [String: JSONValue] = ["shareId": .string(shareId)]
    if let versionId { params["versionId"] = .string(versionId) }
    let result = try await connection.request("bots.share.review", .object(params))
    guard let review = result["review"], !review.isNull else { return nil }
    guard let read = BotShareReview(review) else { throw HostAPI.invalidBotReply }
    return read
  }
}
