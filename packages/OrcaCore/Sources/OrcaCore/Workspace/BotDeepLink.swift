import Foundation

/// An `orca://bot/…` link (src/shared/bot-deep-link.ts).
public enum BotDeepLink: Sendable, Equatable {
  /// The connector thread a link was posted in.
  public struct Conversation: Sendable, Equatable {
    public var source: String
    public var externalId: String
  }

  /// A bot's Home, one of its items, or the chat of a connector thread, a worker's chat in it and a row of that chat.
  case bot(id: String, item: Int?, conversation: Conversation?, sessionId: String?, entry: String? = nil)
  /// "Review in Orca" on a request for access; `token` is good once.
  case accessRequest(token: String)

  static let sources: Set<String> = ["slack", "github", "linear", "discord", "telegram", "lark", "imessage"]

  public init?(_ url: URL) {
    guard url.scheme?.lowercased() == "orca", url.host() == "bot",
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return nil }
    let query = { (name: String) in parts.queryItems?.first { $0.name == name }?.value }
    let path = url.path(percentEncoded: true).split(separator: "/", omittingEmptySubsequences: false).dropFirst()
    guard let id = path.first.map(String.init), path.count == 1 || (path.count == 2 && path.last == "") else { return nil }
    if id == "access-request" {
      guard path.count == 1, let token = query("t"), Self.matches(token, "[A-Za-z0-9_-]{43}") else { return nil }
      self = .accessRequest(token: token)
      return
    }
    guard Self.matches(id, "[A-Za-z0-9_-]{1,128}") else { return nil }
    var item: Int?
    if let text = query("botItem") {
      guard Self.matches(text, "[1-9][0-9]{0,9}") else { return nil }
      item = Int(text)
    }
    guard let place = query("conversation") else {
      self = .bot(id: id, item: item, conversation: nil, sessionId: nil)
      return
    }
    guard let colon = place.firstIndex(of: ":") else { return nil }
    let source = String(place[..<colon]), external = String(place[place.index(after: colon)...])
    guard Self.sources.contains(source), Self.matches(external, "[\\x21-\\x7e]{1,512}") else { return nil }
    let session = query("session")
    if let session, !Self.matches(session, "[A-Za-z0-9_-]{1,128}") { return nil }
    let entry = query("item")
    if let entry, session == nil || !Self.matches(entry, "[\\x21-\\x7e]{1,128}") { return nil }
    self = .bot(id: id, item: item, conversation: .init(source: source, externalId: external), sessionId: session, entry: entry)
  }

  private static func matches(_ text: String, _ pattern: String) -> Bool {
    text.range(of: "^(?:\(pattern))$", options: .regularExpression) == text.startIndex..<text.endIndex
  }
}

/// Where a bot link opens, from every paired desktop's answer (shared/bots/bot-link-resolution.ts).
public enum BotLinkResolution: Sendable, Equatable {
  public enum Answer: Sendable, Equatable {
    case bots([String])
    case tooOld
    case unreachable
  }

  case open(UUID)
  case pick([UUID])
  /// A silent desktop may be the one with the bot, so this outranks asking an old one to update.
  case unreachable([UUID])
  case updateNeeded([UUID])
  case missing

  public init(botId: String, answers: [(host: UUID, answer: Answer)]) {
    let having = answers.filter { if case .bots(let ids) = $0.answer { ids.contains(botId) } else { false } }.map(\.host)
    let silent = answers.filter { $0.answer == .unreachable }.map(\.host)
    let old = answers.filter { $0.answer == .tooOld }.map(\.host)
    self = having.count == 1 ? .open(having[0])
      : having.count > 1 ? .pick(having) : !silent.isEmpty ? .unreachable(silent) : !old.isEmpty ? .updateNeeded(old) : .missing
  }
}

/// The chat a thread link leads to on its bot's desktop.
public enum BotLinkChat: Sendable, Equatable {
  /// `entry`: the row to land on, when that is the chat the link named.
  case chat(worktreeId: String, sessionId: String, entry: String?, authority: JSONValue)
  /// The desktop has no chat for the thread any more.
  case home
  case tooOld
}

public enum BotAccessRedemption: Sendable, Equatable {
  case redeemed(BotAccessRequest)
  /// Neither spends the token, so the next desktop may try.
  case notHere, notOwner
  case expired, unsupported, failed
}

extension HostAPI {
  static let botSessionLinks = "bots.session-links.v1"

  /// Finds the chat of the thread `conversation`, or of `sessionId` when it is a worker of that chat.
  public func locateBotLink(
    bot: Bot, conversation: BotDeepLink.Conversation, sessionId wanted: String?, entry: String? = nil, capabilities: Set<String>
  ) async throws -> BotLinkChat {
    guard capabilities.contains(Self.botSessionLinks) else { return .tooOld }
    let timeout = Duration.seconds(5)
    let folders = try await connection.request("folderWorkspace.list", [:], timeout: timeout)
    let folder = folders["folderWorkspaces"]?.arrayValue?.first { $0["id"]?.stringValue == bot.folderWorkspaceId }
    let link = folder?["externalConversations"]?.arrayValue?.first {
      $0["source"]?.stringValue == conversation.source && $0["externalId"]?.stringValue == conversation.externalId
        && $0["bot"]?["botId"]?.stringValue == bot.id
    }
    guard let lead = link?["sessionId"]?.stringValue else { return .home }
    var sessionId = lead
    var dispatchId: String?
    if let wanted, wanted != lead {
      let reply = try await connection.request("orchestration.sessionWorkers", ["session": .string(lead)], timeout: timeout)
      let worker = reply["workers"]?.arrayValue?.first {
        $0["host"]?.stringValue == "local" && $0["chatSessionId"]?.stringValue == wanted && $0["worktreeId"]?.stringValue != nil
      }
      if let worker {
        sessionId = wanted
        dispatchId = worker["dispatchId"]?.stringValue
      }
    }
    let located = try await connection.request(
      "orchestration.partyLocation", ["address": .string("orca_session_id:" + sessionId)], timeout: timeout)
    guard let place = located["location"], place["kind"]?.stringValue == "chat", place["sessionId"]?.stringValue == sessionId,
      let worktreeId = place["worktreeId"]?.stringValue
    else { return .home }
    var authority: [String: JSONValue] = [
      "botId": .string(bot.id), "leadSessionId": .string(lead), "sessionId": .string(sessionId), "worktreeId": .string(worktreeId),
      "conversation": ["source": .string(conversation.source), "externalId": .string(conversation.externalId)],
    ]
    if let dispatchId { authority["workerDispatchId"] = .string(dispatchId) }
    let entry = wanted == sessionId ? entry : nil
    if let entry { authority["itemId"] = .string(entry) }
    return .chat(worktreeId: worktreeId, sessionId: sessionId, entry: entry, authority: .object(authority))
  }

  /// Spends an access request's link on this host (`bots.access.redeem`).
  public func redeemBotAccess(token: String) async -> BotAccessRedemption {
    do {
      let reply = try await connection.request("bots.access.redeem", ["token": .string(token)])
      switch reply["kind"]?.stringValue {
      case "redeemed":
        guard let request = reply["request"].flatMap(BotAccessRequest.init) else { return .failed }
        return .redeemed(request)
      case "not-here": return .notHere
      case "not-owner": return .notOwner
      case "expired": return .expired
      case "unsupported": return .unsupported
      default: return .failed
      }
    } catch let error as RPCError where ["method_not_found", "forbidden"].contains(error.code) {
      return .unsupported
    } catch {
      return .failed
    }
  }
}
