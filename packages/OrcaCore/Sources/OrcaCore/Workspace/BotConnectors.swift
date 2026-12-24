import Foundation

/// Where a bot takes requests, off its record (shared/bot-types.ts).
extension Bot {
  public struct SlackApp: Sendable, Equatable {
    public var appId: String
    public var teamId: String
    let json: JSONValue
  }

  public struct LinearWorkspace: Sendable, Equatable {
    public var workspaceId: String
    public var name: String
    public var urlKey: String?
    let json: JSONValue
  }

  public struct ChatApp: Sendable, Equatable {
    /// `discord`, `telegram` or `lark`.
    public var source: String
    /// The server, Telegram bot or app its people are kept under.
    public var workspaceId: String
    /// "Discord", "Telegram", "Feishu" or "Lark".
    public var service: String
    /// The server's name, the bot's handle or the organization.
    public var place: String?
    public var ownerId: String?
    /// The Lark bot's own name.
    public var botName: String?
  }

  private func list(_ key: String, or single: String? = nil) -> [JSONValue] {
    if let list = raw[key]?.arrayValue { return list }
    guard let single, let one = raw[single], one.objectValue != nil else { return [] }
    return [one]
  }

  public var slackApps: [SlackApp] {
    list("slackApps", or: "slack").compactMap { app in
      guard let teamId = app["teamId"]?.stringValue else { return nil }
      return SlackApp(appId: app["appId"]?.stringValue ?? "", teamId: teamId, json: app)
    }
  }

  /// The workspace whose Slack setup began and hasn't finished.
  public var slackPending: String? { raw["slackPending"]?.stringValue }

  public var linearWorkspaces: [LinearWorkspace] {
    list("linearWorkspaces", or: "linear").compactMap { link in
      link["workspaceId"]?.stringValue.map {
        LinearWorkspace(workspaceId: $0, name: link["workspaceName"]?.stringValue ?? "", urlKey: link["urlKey"]?.stringValue, json: link)
      }
    }
  }

  public var onGitHub: Bool { raw["github"]?.objectValue != nil }
  public var removedGitHubInstallations: [String] {
    (raw["github"]?["removedInstallationIds"]?.arrayValue ?? []).compactMap(\.stringValue)
  }

  public var google: Bool { raw["google"]?.boolValue == true }
  public var googleAccounts: [String] { (raw["googleAccounts"]?.arrayValue ?? []).compactMap(\.stringValue) }

  public var chatApps: [ChatApp] {
    list("discordServers").compactMap { server in
      server["guildId"]?.stringValue.map { id in
        let name = server["guildName"]?.stringValue ?? ""
        return ChatApp(source: "discord", workspaceId: id, service: "Discord", place: name.isEmpty ? id : name)
      }
    }
      + list("telegramBots").compactMap { link in
        guard let id = link["telegramBotId"]?.stringValue, let name = link["botUsername"]?.stringValue else { return nil }
        let bare = name.drop { $0 == "@" }
        return ChatApp(
          source: "telegram", workspaceId: id, service: "Telegram", place: "@\(bare)", ownerId: link["ownerTelegramUserId"]?.stringValue)
      }
      + list("larkApps").compactMap { app in
        app["appId"]?.stringValue.map {
          ChatApp(
            source: "lark", workspaceId: $0, service: app["region"] == "feishu" ? "Feishu" : "Lark",
            place: app["tenantName"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }, ownerId: app["ownerOpenId"]?.stringValue,
            botName: app["botName"]?.stringValue)
        }
      }
  }

  /// The people one place lets ask. Slack's saved before workspaces belong to its first; GitHub's to every org.
  public func members(from source: String, in workspaceId: String) -> [BotMember] {
    members.filter { member in
      guard member.source == source else { return false }
      if let own = member.workspaceId { return own == workspaceId }
      return source == "github" || (source == "slack" && workspaceId == slackApps.first?.teamId)
    }
  }

  // MARK: What `bots.update` takes

  public func linear(adding workspaceId: String, name: String, urlKey: String?) -> JSONValue {
    var link: [String: JSONValue] = ["workspaceId": .string(workspaceId), "workspaceName": .string(name)]
    if let urlKey, !urlKey.isEmpty { link["urlKey"] = .string(urlKey) }
    return ["linearWorkspaces": .array(linearWorkspaces.filter { $0.workspaceId != workspaceId }.map(\.json) + [.object(link)])]
  }

  public func linear(removing workspaceId: String) -> JSONValue {
    ["linearWorkspaces": .array(linearWorkspaces.filter { $0.workspaceId != workspaceId }.map(\.json))]
  }

  /// Off one org; the last one takes the bot off GitHub.
  public func gitHub(removing installationId: String, of installations: [String]) -> JSONValue {
    let removed = removedGitHubInstallations.filter { $0 != installationId } + [installationId]
    if installations.allSatisfy(removed.contains) { return ["github": .null] }
    return ["github": ["removedInstallationIds": .array(removed.map(JSONValue.string))]]
  }

  public func gitHub(addingBack installationId: String) -> JSONValue {
    ["github": ["removedInstallationIds": .array(removedGitHubInstallations.filter { $0 != installationId }.map(JSONValue.string))]]
  }
}

/// Why a connector call didn't work: Orca Cloud's code, and the service's own words when it gave any.
public struct ConnectorFailure: Error, Sendable, Equatable {
  public var code: String
  public var detail: String?

  public init(code: String, detail: String? = nil) {
    self.code = code
    self.detail = detail
  }
}

/// `bots.slack.state`: one Slack workspace of the bot, as Orca Cloud knows it.
public struct BotSlackState: Sendable, Equatable {
  public struct Poster: Sendable, Equatable {
    public var name: String
    public var avatarUrl: String?
  }

  /// `not_created`, `uncertain`, `grant_expired`, `created` or `installed`.
  public var state: String
  public var teamId: String?
  public var appId: String?
  public var oauthFailure: String?
  public var installerUserId: String?
  public var teamName: String?
  public var installerName: String?
  public var updateNeeded = false
  public var updateAvailable = false
  public var postAs: String?
  public var postAsPending: String?
  public var poster: Poster?
  public var computerName: String?

  public var installed: Bool { state == "installed" }

  init(state: String) { self.state = state }

  init(_ json: JSONValue) {
    state = json["state"]?.stringValue ?? "not_created"
    teamId = json["teamId"]?.stringValue
    appId = json["appId"]?.stringValue
    oauthFailure = json["oauthFailure"]?.stringValue
    installerUserId = json["installerUserId"]?.stringValue
    teamName = json["teamName"]?.stringValue
    installerName = json["installerName"]?.stringValue
    updateNeeded = json["updateNeeded"]?.boolValue ?? false
    updateAvailable = json["updateAvailable"]?.boolValue ?? false
    postAs = json["postAs"]?.stringValue
    postAsPending = json["postAsPending"]?.stringValue
    poster = json["poster"].flatMap { poster in
      poster["name"]?.stringValue.map { Poster(name: $0, avatarUrl: poster["avatarUrl"]?.stringValue) }
    }
    computerName = json["computerName"]?.stringValue
  }
}

public struct BotSlackStates: Sendable, Equatable {
  /// A workspace that already allows Orca: `allow`, `waiting`, `adding` or `ready`.
  public struct ViaOrca: Sendable, Equatable {
    public var teamId: String
    public var teamName: String?
    public var step: String
  }

  public var first: BotSlackState
  public var teams: [BotSlackState]?
  public var viaOrca: [ViaOrca]

  init(_ json: JSONValue) {
    first = BotSlackState(json)
    teams = json["teams"]?.arrayValue?.map(BotSlackState.init)
    viaOrca = (json["viaOrca"]?.arrayValue ?? []).compactMap { entry in
      guard let teamId = entry["teamId"]?.stringValue, let step = entry["step"]?.stringValue else { return nil }
      return ViaOrca(teamId: teamId, teamName: entry["teamName"]?.stringValue, step: step)
    }
  }

  public func team(_ teamId: String?) -> BotSlackState {
    guard let teamId else { return first }
    return teams?.first { $0.teamId == teamId } ?? (first.teamId == teamId ? first : BotSlackState(state: "not_created"))
  }
}

/// `bots.linear.state`: the owner's Linear accounts, one per workspace.
public struct BotLinearState: Sendable, Equatable {
  public struct Workspace: Sendable, Equatable {
    public var workspaceId: String
    public var name: String
    public var urlKey: String
    public var installed: Bool
    public var userId: String
    public var userName: String
    public var defaultBotId: String?
  }

  public var installUrl: String
  public var workspaces: [Workspace]

  init(_ json: JSONValue) {
    installUrl = json["installUrl"]?.stringValue ?? ""
    workspaces = (json["workspaces"]?.arrayValue ?? []).compactMap { entry in
      guard let id = entry["workspaceId"]?.stringValue, let userId = entry["userId"]?.stringValue else { return nil }
      return Workspace(
        workspaceId: id, name: entry["name"]?.stringValue ?? "", urlKey: entry["urlKey"]?.stringValue ?? "",
        installed: entry["installed"]?.boolValue ?? false, userId: userId, userName: entry["userName"]?.stringValue ?? "",
        defaultBotId: entry["defaultBotId"]?.stringValue)
    }
  }

  public func workspace(_ id: String) -> Workspace? { workspaces.first { $0.workspaceId == id } }
}

/// `bots.github.state`: the owner's GitHub accounts and where Orca is installed.
public struct BotGitHubState: Sendable, Equatable {
  public struct Account: Sendable, Equatable {
    public var userId: String
    public var login: String
    public var installations: [String]
    public var defaultBotId: String?
  }

  public struct Installation: Sendable, Equatable {
    public var installationId: String
    public var login: String
    /// Nil when it is on every repository.
    public var repositories: [String]?
  }

  public var installUrl: String
  public var linked: Bool
  public var accounts: [Account]
  public var installations: [Installation]
  /// Its cloud links more than one login.
  public var severalAccounts: Bool
  public var ipAllowListBlocked: Bool
  /// The computer's `gh`: `signed-in`, `signed-out` or `missing`.
  public var gh: String?

  init(_ json: JSONValue) {
    installUrl = json["installUrl"]?.stringValue ?? ""
    installations = (json["installations"]?.arrayValue ?? []).compactMap { entry in
      guard let id = entry["installationId"]?.stringValue, let login = entry["accountLogin"]?.stringValue else { return nil }
      return Installation(
        installationId: id, login: login, repositories: entry["repositories"]?.arrayValue?.compactMap { $0["fullName"]?.stringValue })
    }
    severalAccounts = json["accounts"]?.arrayValue != nil
    accounts = (json["accounts"]?.arrayValue ?? []).compactMap { entry in
      guard let userId = entry["userId"]?.stringValue, let login = entry["login"]?.stringValue else { return nil }
      return Account(
        userId: userId, login: login, installations: (entry["installations"]?.arrayValue ?? []).compactMap(\.stringValue),
        defaultBotId: entry["defaultBotId"]?.stringValue)
    }
    let account = json["account"]
    linked = account?["userId"]?.stringValue != nil
    if accounts.isEmpty, let userId = account?["userId"]?.stringValue, let login = account?["login"]?.stringValue {
      accounts = [
        Account(
          userId: userId, login: login, installations: installations.map(\.installationId), defaultBotId: json["defaultBotId"]?.stringValue)
      ]
    }
    ipAllowListBlocked = json["ipAllowListBlocked"]?.boolValue ?? false
    gh = json["gh"]?.stringValue
  }

  /// The account that sees one org.
  public func account(for installationId: String) -> Account? {
    accounts.first { $0.installations.contains(installationId) } ?? accounts.first
  }

  /// The orgs a bot answers in: every one Orca is on, less those it was taken off.
  public func installations(of bot: Bot) -> [Installation] {
    let removed = bot.removedGitHubInstallations
    return linked ? installations.filter { !removed.contains($0.installationId) } : []
  }
}

/// What a connector finds to add to Who can ask (shared/bots/bot-people-found.ts).
public struct BotPeopleFound: Sendable, Equatable {
  public struct Person: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var handle: String?
    public var avatarUrl: String?
    /// `app`, `role` or `group`; nil for a person.
    public var kind: String?

    public func member(source: String, workspaceId: String?) -> BotMember {
      BotMember(userId: id, name: name, source: source, workspaceId: workspaceId, avatarUrl: avatarUrl, kind: kind)
    }
  }

  public var people: [Person]
  /// False when the service cut the list short.
  public var complete: Bool

  static func members(_ json: JSONValue) -> BotPeopleFound {
    BotPeopleFound(
      people: (json["members"]?.arrayValue ?? []).compactMap { entry in
        guard let id = entry["id"]?.stringValue else { return nil }
        return Person(
          id: id, name: entry["name"]?.stringValue ?? id, handle: entry["handle"]?.stringValue, avatarUrl: entry["avatarUrl"]?.stringValue,
          kind: entry["app"]?.boolValue == true ? "app" : nil)
      }, complete: json["complete"]?.boolValue ?? true)
  }

  static func discord(_ json: JSONValue, guildId: String) -> BotPeopleFound {
    let roles = (json["roles"]?.arrayValue ?? []).compactMap { role -> (Person, Int)? in
      guard let id = role["id"]?.stringValue, let name = role["name"]?.stringValue, id != guildId, id != "&\(guildId)",
        name.trimmingCharacters(in: .whitespaces).lowercased() != "@everyone"
      else { return nil }
      return (
        Person(id: id.hasPrefix("&") ? id : "&\(id)", name: name.hasPrefix("@") ? name : "@\(name)", kind: "role"),
        role["position"]?.intValue ?? 0
      )
    }.sorted { $0.1 > $1.1 }.map(\.0)
    let people = (json["people"]?.arrayValue ?? []).compactMap { person -> Person? in
      guard let id = person["id"]?.stringValue else { return nil }
      let handle = person["handle"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
      let name = person["name"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
      return Person(id: id, name: name ?? handle ?? id, handle: handle, avatarUrl: person["avatarUrl"]?.stringValue)
    }
    return BotPeopleFound(people: roles + people, complete: json["complete"]?.boolValue ?? true)
  }

  static func telegram(_ json: JSONValue) -> BotPeopleFound {
    BotPeopleFound(
      people: (json["people"]?.arrayValue ?? []).compactMap { person in
        person["userId"]?.stringValue.map { id in
          Person(
            id: id, name: person["name"]?.stringValue ?? id,
            handle: person["username"]?.stringValue.map { "@\($0.drop { $0 == "@" })" })
        }
      }, complete: true)
  }

  static func lark(_ json: JSONValue) -> BotPeopleFound {
    func name(_ entry: JSONValue, _ id: String) -> String { entry["name"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? id }
    let groups = (json["groups"]?.arrayValue ?? []).compactMap { group in
      group["chatId"]?.stringValue.map { Person(id: $0, name: name(group, $0), kind: "group") }
    }
    let people = (json["people"]?.arrayValue ?? []).compactMap { person in
      person["openId"]?.stringValue.map {
        Person(id: $0, name: name(person, $0), kind: person["app"]?.boolValue == true ? "app" : nil)
      }
    }
    return BotPeopleFound(people: groups + people, complete: json["complete"]?.boolValue ?? true)
  }
}

/// How many people a bot takes (shared/bots/bot-member-capacity.ts).
public struct BotMembersFull: Sendable, Equatable {
  public static let botLimit = 200
  public static let workspaceLimit = 50
  private static let prefix = "bot_members_full:"

  /// `bot` or `workspace`.
  public var scope: String
  public var limit: Int
  public var names: [String]

  public init?(_ error: Error) {
    guard let message = (error as? RPCError)?.message, message.hasPrefix(Self.prefix),
      let json = try? JSONDecoder().decode(JSONValue.self, from: Data(message.dropFirst(Self.prefix.count).utf8)),
      let scope = json["scope"]?.stringValue, let limit = json["limit"]?.intValue
    else { return nil }
    self.scope = scope
    self.limit = limit
    names = (json["names"]?.arrayValue ?? []).compactMap(\.stringValue)
  }
}

extension HostAPI {
  /// A call Orca Cloud answers through the host: `{ok:true,value}` or `{ok:false,error,detail}`.
  @discardableResult
  func connector(_ method: String, _ params: JSONValue = [:], timeout: Duration? = nil) async throws -> JSONValue {
    let reply = try await connection.request(method, params, timeout: timeout)
    if reply["ok"]?.boolValue == false {
      throw ConnectorFailure(code: reply["error"]?.stringValue ?? "failed", detail: reply["detail"]?.stringValue)
    }
    guard reply["ok"]?.boolValue == true else { throw Self.invalidBotReply }
    return reply["value"] ?? .null
  }

  public func botSlack(botId: String) async throws -> BotSlackStates {
    BotSlackStates(try await connector("bots.slack.state", ["botId": .string(botId)]))
  }

  public func botLinear() async throws -> BotLinearState { BotLinearState(try await connector("bots.linear.state")) }
  public func botGitHub() async throws -> BotGitHubState { BotGitHubState(try await connector("bots.github.state")) }

  /// The owner's own Discord accounts, never offered to add.
  public func botDiscordOwners() async -> [String] {
    let state = try? await connector("bots.discord.state")
    return (state?["accounts"]?.arrayValue ?? []).compactMap { $0["userId"]?.stringValue }
  }

  /// Who one place finds for `query`; empty lists whom it can.
  public func botPeople(botId: String, source: String, workspaceId: String, query: String) async throws -> BotPeopleFound {
    let query = JSONValue.string(query)
    let id = JSONValue.string(workspaceId)
    switch source {
    case "slack": return .members(try await connector("bots.slack.members", ["botId": .string(botId), "query": query, "teamId": id]))
    case "linear": return .members(try await connector("bots.linear.members", ["workspaceId": id, "query": query]))
    case "github": return .members(try await connector("bots.github.users", ["query": query]))
    case "discord": return .discord(try await connector("bots.discord.people", ["guildId": id, "query": query]), guildId: workspaceId)
    case "telegram": return .telegram(try await connector("bots.telegram.people", ["telegramBotId": id, "query": query]))
    case "lark": return .lark(try await connector("bots.lark.people", ["appId": id, "query": query]))
    default: throw Self.invalidBotReply
    }
  }

  public func uploadBotAvatar(botId: String, png: Data) async throws -> Bot {
    let reply = try await connection.request(
      "bots.avatar.upload", ["botId": .string(botId), "png": .string(png.base64EncodedString())], timeout: .seconds(60))
    guard let bot = reply["bot"].flatMap(Bot.init) else { throw Self.invalidBotReply }
    return bot
  }
}
