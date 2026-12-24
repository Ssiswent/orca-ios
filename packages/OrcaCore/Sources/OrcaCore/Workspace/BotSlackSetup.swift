import Foundation

/// Slack's page to approve something on, and when its link ends (milliseconds since 1970).
public struct SlackApprovalLink: Sendable, Equatable {
  public var authorizeUrl: String
  public var expiresAt: Double?

  init?(_ json: JSONValue) {
    guard let url = json["authorizeUrl"]?.stringValue else { return nil }
    authorizeUrl = url
    expiresAt = json["expiresAt"]?.doubleValue
  }

  public init(authorizeUrl: String, expiresAt: Double?) {
    self.authorizeUrl = authorizeUrl
    self.expiresAt = expiresAt
  }

  public func expired(at now: Date = Date()) -> Bool { expiresAt.map { now.timeIntervalSince1970 * 1000 >= $0 } ?? false }
}

/// Where one approval of Orca serves a whole workspace, what a setup does next (shared/bots/slack-orca-setup.ts).
public enum SlackOrcaStep: Sendable, Equatable {
  /// Slack asks about Orca, once for the workspace. `already`: someone of theirs allowed it.
  case allow(teamId: String, teamName: String?, already: Bool)
  /// Orca adds the bot, with nothing to press in Slack.
  case adding(teamId: String)
  /// Slack's answer to adding the bot got lost.
  case lost(teamId: String)
  /// Orca is allowed there, yet Slack wants this bot approved by itself.
  case ownApproval(teamId: String)
}

extension BotSlackStates {
  /// The bot's place in that workspace, or with none named the one its setup was left in.
  public func orcaWorkspace(_ teamId: String? = nil) -> ViaOrca? {
    viaOrca.first { entry in
      let app = team(entry.teamId).state
      // A bot with its own app goes on with that one, unless Orca is adding it right now.
      let open = app == "not_created" || (app == "created" && entry.step == "adding")
      return open && (teamId.map { entry.teamId == $0 } ?? (entry.step == "waiting" || entry.step == "adding"))
    }
  }

  /// Workspaces to offer: `known` ones first, then any other where Orca is allowed.
  public func setupTeamIds(known: [String]) -> [String] {
    var seen = Set<String>()
    return (known + viaOrca.map(\.teamId).filter { orcaWorkspace($0) != nil }).filter { seen.insert($0).inserted }
  }

  /// Where a setup opened now begins; nil: the bot's own app.
  public func orcaStart(_ teamId: String) -> SlackOrcaStep? {
    // While Orca still adds the bot it reads the same way, so only once that ended.
    let ended = viaOrca.contains { $0.teamId == teamId && $0.step == "ready" }
    if ended, ["uncertain", "grant_expired"].contains(team(teamId).state) { return .lost(teamId: teamId) }
    guard let orca = orcaWorkspace(teamId) else { return nil }
    return orca.step == "ready" || orca.step == "adding"
      ? .adding(teamId: orca.teamId) : .allow(teamId: orca.teamId, teamName: orca.teamName, already: orca.step == "allow")
  }

  /// What a setup waiting for Orca's approval moves on to; nil while it still waits.
  public func orcaNext(_ teamId: String) -> SlackOrcaStep? {
    if let next = orcaStart(teamId) {
      if case .allow = next {} else { return next }
    }
    return team(teamId).state == "created" ? .ownApproval(teamId: teamId) : nil
  }
}

extension ConnectorFailure {
  /// Orca's own limit on bots it adds; connecting only this one still works.
  public var isSlackOrcaLimit: Bool { detail == "too_many_new_bots" || detail == "too_many_bots" }
}

public enum SlackConfigToken: Sendable, Equatable {
  case refresh, access

  public init?(_ text: String) {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.wholeMatch(of: /[\w.\-]+/) != nil else { return nil }
    if text.hasPrefix("xoxe.xoxp-") { self = .access } else if text.hasPrefix("xoxe-") { self = .refresh } else { return nil }
  }
}

/// What `bots.slack.setUpApp` answers.
public enum SlackSetUpReply: Sendable, Equatable {
  case allow(SlackApprovalLink)
  /// Orca adds this bot, or another one before it: ask again.
  case adding
  case installed
  /// The bot's own app is made; Slack asks about it.
  case app(SlackApprovalLink)

  init?(_ json: JSONValue) {
    switch json["state"]?.stringValue {
    case "installed"?: self = .installed
    case "allow"?:
      guard let link = SlackApprovalLink(json) else { return nil }
      self = .allow(link)
    case .some: self = .adding
    case nil:
      guard let link = SlackApprovalLink(json) else { return nil }
      self = .app(link)
    }
  }
}

extension HostAPI {
  public func setUpBotSlack(botId: String, teamId: String, viaOrca: Bool) async throws -> SlackSetUpReply {
    var params: [String: JSONValue] = ["botId": .string(botId), "teamId": .string(teamId)]
    if viaOrca { params["viaOrca"] = true }
    guard let reply = SlackSetUpReply(try await connector("bots.slack.setUpApp", .object(params), timeout: .seconds(60))) else {
      throw Self.invalidBotReply
    }
    return reply
  }

  /// Hands Orca Cloud the workspace's token, which names the workspace.
  public func saveSlackGrant(refreshToken: String) async throws -> String {
    guard let teamId = try await connector("bots.slack.saveGrant", ["refreshToken": .string(refreshToken)], timeout: .seconds(60))["teamId"]?.stringValue
    else { throw Self.invalidBotReply }
    return teamId
  }

  /// Without a workspace an older host removes every one.
  public func removeBotSlack(botId: String, teamId: String) async throws {
    try await connector("bots.slack.remove", ["botId": .string(botId), "teamId": .string(teamId)], timeout: .seconds(45))
  }

  /// `postAs` nil cancels a waiting change. The page whoever set the bot up approves it on, when it needs that.
  public func setBotSlackPostAs(botId: String, teamId: String, postAs: String?) async throws -> SlackApprovalLink? {
    var params: [String: JSONValue] = ["botId": .string(botId), "teamId": .string(teamId)]
    if let postAs { params["postAs"] = .string(postAs) } else { params["cancel"] = true }
    return SlackApprovalLink(try await connector("bots.slack.setPostAs", .object(params)))
  }
}
