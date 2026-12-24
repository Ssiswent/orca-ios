import Foundation

/// A live bot link the desktop's Orca account published (shared/bots/bot-share-status.ts BotOwnedShare).
public struct BotOwnedShare: Sendable, Equatable, Identifiable {
  public var id: String
  public var url: String
  /// The package name, `bot-<id>`.
  public var name: String
  public var createdAt: Date?
  /// The link the desktop shows for its bot; older builds' links stay listed after it.
  public var canonical: Bool
  public var pinnedVersionId: String?
  /// For a link whose bot isn't on this desktop: the bot's name as the link serves it.
  public var displayName: String?
  /// When what it serves was published, and that package's digest.
  public var pinnedPublishedAt: Date?
  public var pinnedDigest: String?

  init?(_ json: JSONValue) {
    guard let id = json["id"]?.stringValue, let url = json["url"]?.stringValue, let name = json["name"]?.stringValue else {
      return nil
    }
    self.id = id
    self.url = url
    self.name = name
    createdAt = json["createdAt"]?.stringValue.flatMap(Self.parseDate)
    canonical = json["canonical"]?.boolValue ?? false
    pinnedVersionId = json["pinnedVersionId"]?.stringValue
    displayName = json["displayName"]?.stringValue
    pinnedPublishedAt = json["pinnedPublishedAt"]?.stringValue.flatMap(Self.parseDate)
    pinnedDigest = json["pinnedDigest"]?.stringValue
  }

  /// The link without its scheme, as the desktop shows it.
  public var urlText: String {
    url.hasPrefix("https://") ? String(url.dropFirst("https://".count)) : url
  }

  /// The package name a bot's links carry (botPackageName).
  public static func packageName(botId: String) -> String {
    "bot-" + botId.replacingOccurrences(of: "-", with: "").lowercased()
  }

  static func parseDate(_ text: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: text) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: text)
  }
}

/// A bot's live link: what it serves and since when (bots/sharing/use-phone-bot-share-link.ts).
public struct BotShareLink: Sendable, Equatable {
  public var shareId: String
  public var url: String
  public var versionId: String
  public var updatedAt: Date?
  /// The digest of what it serves; nil when unread, so the bot reads as changed.
  public var digest: String?

  public init(shareId: String, url: String, versionId: String, updatedAt: Date?, digest: String?) {
    self.shareId = shareId
    self.url = url
    self.versionId = versionId
    self.updatedAt = updatedAt
    self.digest = digest
  }

  public init(_ share: BotOwnedShare) {
    self.init(
      shareId: share.id, url: share.url, versionId: share.pinnedVersionId ?? "",
      updatedAt: share.pinnedPublishedAt ?? share.createdAt, digest: share.pinnedDigest)
  }

  /// The link the desktop shows for this bot; nil while it isn't shared.
  public static func of(botId: String, among shares: [BotOwnedShare]) -> BotShareLink? {
    let name = BotOwnedShare.packageName(botId: botId)
    return shares.first { $0.canonical && $0.name == name && $0.pinnedVersionId != nil }.map(BotShareLink.init)
  }

  public var urlText: String { url.hasPrefix("https://") ? String(url.dropFirst("https://".count)) : url }
}

/// Why sharing failed, by the codes the desktop throws (shared/bots/bot-share-errors.ts).
public enum BotShareError: String, Error, Sendable, CaseIterable {
  case blocked = "bot_share_secret_found"
  case noteSecret = "bot_share_note_secret"
  case expired = "bot_share_preview_expired"
  case prepareAgain = "bot_share_prepare_again"
  case stopped = "bot_share_link_stopped"
  case moved = "bot_share_link_moved"
  case unavailable = "bot_share_unavailable"
  case avatarRefused = "bot_share_avatar_refused"
  case tooLarge = "bot_share_too_large"
  /// The desktop is signed out of Orca.
  case signIn = "bot_share_sign_in"
  /// The desktop's Orca sign-in needs renewing.
  case reconnect = "bot_share_reconnect"
  case unreachable = "bot_share_unreachable"
  case newerSchema = "bot-package-newer-schema"
  case packageInvalid = "bot_share_package_invalid"

  /// The code a failure carries, whichever wrapper it came through (botShareErrorCode).
  public static func code(of error: Error) -> BotShareError? {
    let message: String =
      switch error {
      case let error as BotShareError: error.rawValue
      case let error as RPCError: error.message + " " + error.code
      default: "\(error)"
      }
    return allCases.first { message.contains($0.rawValue) }
  }
}

extension HostAPI {
  /// Every live bot link the desktop's account has (`bots.share.status`, oldest builds' links included);
  /// with `botId`, that bot's link carries its digest.
  public func botShares(botId: String? = nil) async throws -> [BotOwnedShare] {
    try Self.botShares(from: try await connection.request("bots.share.status", botId.map { ["botId": .string($0)] } ?? [:]))
  }

  /// Orca Cloud's answer: the links, or why the desktop's account can't list them.
  static func botShares(from reply: JSONValue) throws -> [BotOwnedShare] {
    // One malformed link is dropped, not the rest (salvagingArray).
    try cloudValue(reply).arrayValue?.compactMap(BotOwnedShare.init) ?? []
  }

  /// Stops a link (`bots.share.stop`); with `botId`, the desktop forgets that bot's last published picks too.
  public func stopBotShare(_ shareId: String, botId: String?) async throws {
    var params: [String: JSONValue] = ["shareId": .string(shareId)]
    if let botId { params["botId"] = .string(botId) }
    _ = try Self.cloudValue(try await connection.request("bots.share.stop", .object(params)))
  }

  /// `{ status: 'ok', value }`, else the sign-in code a signed-out desktop stands for.
  static func cloudValue(_ reply: JSONValue) throws -> JSONValue {
    switch reply["status"]?.stringValue {
    case "ok": return reply["value"] ?? .null
    case "reconnect-required": throw BotShareError.reconnect
    default: throw BotShareError.signIn
    }
  }
}
