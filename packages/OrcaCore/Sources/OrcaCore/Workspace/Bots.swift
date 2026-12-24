import Foundation

/// A bot as `bots.list` lists it: the parts a phone draws and opens.
public struct Bot: Sendable, Equatable, Identifiable {
  public var id: String
  public var name: String
  /// Its handle, as people type it: `@Orca <folder>`.
  public var folder: String
  /// The folder workspace the bot lives in.
  public var folderWorkspaceId: String
  /// `mascot:<id>`, an uploaded picture's version, or an emoji or letter; nil draws the initial.
  public var avatar: String?
  /// The mascot's tile colour, `#rrggbb`.
  public var avatarColor: String?
  public var paused: Bool
  public var agent: String
  /// The bot's Home Chat session, when it has one.
  public var chatSessionId: String?
  public var createdAt: Double?
  /// Its place in the desktop's Bots list, once dragged.
  public var sidebarOrder: Double?
  /// When its Home Chat began, so its row leaves out what finished before.
  public var chatStartedAt: Double?
  /// What its mascot wears, as the host stored it.
  public var avatarOutfit: String?
  /// The owner's override (`ask`, `accept-edits`, `auto`, `full-access`); nil starts chats like any other.
  public var permissionMode: String?
  public var launchModel: String?
  public var launchOptions: [String: String]
  public var notifications: BotNotifications
  /// People let to ask it, on the connectors it is in.
  public var members: [BotMember]
  /// The record as the host sent it, for the connector fields each connector page reads itself.
  public var raw: JSONValue

  init?(_ json: JSONValue) {
    guard let id = json["id"]?.stringValue, !id.isEmpty, let workspace = json["folderWorkspaceId"]?.stringValue else {
      return nil
    }
    self.id = id
    name = json["name"]?.stringValue ?? ""
    folder = json["folder"]?.stringValue ?? ""
    folderWorkspaceId = workspace
    avatar = json["avatar"]?.stringValue
    avatarColor = json["avatarColor"]?.stringValue
    paused = json["paused"]?.boolValue ?? false
    agent = json["agent"]?.stringValue ?? ""
    chatSessionId = json["chatSessionId"]?.stringValue
    createdAt = json["createdAt"]?.doubleValue
    sidebarOrder = json["sidebarOrder"]?.doubleValue
    chatStartedAt = json["chatStartedAt"]?.doubleValue
    avatarOutfit = json["avatarOutfit"]?.stringValue
    permissionMode = json["permissionMode"]?.stringValue
    launchModel = json["launch"]?["model"]?.stringValue
    launchOptions = (json["launch"]?["options"]?.objectValue ?? [:]).compactMapValues(\.stringValue)
    notifications = BotNotifications(json["notifications"])
    members = (json["members"]?.arrayValue ?? []).compactMap(BotMember.init)
    raw = json
  }

  /// A face for a bot this host doesn't list any more, from the look saved with what it said.
  init(face json: JSONValue, id: String?, name: String) {
    var fields = (json.objectValue ?? [:]).filter { $0.key.hasPrefix("avatar") }
    fields["id"] = .string(id ?? "?")
    fields["name"] = .string(name)
    fields["folderWorkspaceId"] = ""
    self.init(.object(fields))!
  }

  /// The bot's home as the workspace list names it: folder workspaces are listed as `folder:<id>`.
  public var homeWorktreeId: String { "folder:\(folderWorkspaceId)" }

  /// The bundled mascot's id, when the avatar is one.
  public var mascotId: String? {
    guard let avatar, avatar.hasPrefix("mascot:") else { return nil }
    return String(avatar.dropFirst("mascot:".count))
  }
}

extension HostAPI {
  /// `bots.list`; an empty listing from a host without bots.
  public func bots() async throws -> BotsListing {
    try await botsReply().bots
  }

  /// The bots and the reply they came from, for caching.
  public func botsReply() async throws -> (bots: BotsListing, raw: JSONValue) {
    let reply = try await connection.request("bots.list", [:])
    return (BotsListing(reply), reply)
  }
}

extension HostAPI {
  /// Makes a bot (`bots.create`); the host speaks first in its Home Chat.
  /// `extra` carries a typed purpose (`seed`) or a template's fields (`seed`, `fromTemplate`, `templateNameShown`).
  public func createBot(name: String, agent: String, mascotId: String?, extra: [String: JSONValue] = [:]) async throws -> Bot? {
    var params: [String: JSONValue] = extra.merging(["name": .string(name), "agent": .string(agent)]) { $1 }
    if let mascotId { params["avatar"] = .string("mascot:\(mascotId)") }
    let result = try await connection.request("bots.create", .object(params))
    return Bot(result["bot"] ?? result)
  }
}

/// Another app's bots found on the desktop (`bots.import.sources`): OpenClaw, Hermes, OpenBot.
public struct BotImportSource: Sendable, Equatable {
  public struct Candidate: Sendable, Equatable {
    /// The old bot's id in its app.
    public var agent: String
    public var name: String
    /// Its folder, with the home folder as `~`.
    public var path: String
    /// The folder as the host reads it.
    public var absolutePath: String
    /// The Orca bot an earlier import made from it.
    public var importedAs: String?
    /// That bot's id, to update it instead of making a second one.
    public var importedAsId: String?
  }

  public var app: String
  public var bots: [Candidate]

  public static let appNames = ["openclaw": "OpenClaw", "hermes": "Hermes", "openbot": "OpenBot"]
}

extension HostAPI {
  public func botImportSources() async throws -> [BotImportSource] {
    let result = try await connection.request("bots.import.sources", [:])
    return (result["sources"]?.arrayValue ?? []).compactMap { source in
      // A newer host's app this build can't name is left out.
      guard let app = source["app"]?.stringValue, BotImportSource.appNames[app] != nil else { return nil }
      let bots = (source["bots"]?.arrayValue ?? []).compactMap { bot -> BotImportSource.Candidate? in
        guard let agent = bot["agent"]?.stringValue, let absolute = bot["absolutePath"]?.stringValue else { return nil }
        return .init(
          agent: agent, name: bot["name"]?.stringValue ?? agent, path: bot["path"]?.stringValue ?? absolute,
          absolutePath: absolute, importedAs: bot["importedAs"]?["name"]?.stringValue,
          importedAsId: bot["importedAs"]?["botId"]?.stringValue)
      }
      return BotImportSource(app: app, bots: bots)
    }
  }
}

/// A shared bot as its link serves it now (`bots.share.review`), read on the desktop it will live on.
public struct BotShareReview: Sendable, Equatable {
  public var reviewId: String
  public var publisher: String?
  public var name: String
  public var purpose: String
  public var mascot: String?
  public var skills: [String]
  /// Tools it calls out to: each is ticked or not by the owner before Create.
  public var tools: [(id: String, name: String, url: String)]
  public var connectors: [String]
  public var schedules: [String]
  public var memory: [String]
  public var setupNote: String?

  public static func == (a: BotShareReview, b: BotShareReview) -> Bool { a.reviewId == b.reviewId }

  init?(_ json: JSONValue) {
    guard let reviewId = json["reviewId"]?.stringValue, let bot = json["bot"] else { return nil }
    self.reviewId = reviewId
    publisher = json["publisher"]?.stringValue
    name = bot["name"]?.stringValue ?? ""
    purpose = bot["purpose"]?.stringValue ?? ""
    mascot = bot["avatar"]?["mascot"]?.stringValue
    skills = (bot["skills"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }
    tools = (bot["tools"]?.arrayValue ?? []).compactMap { tool in
      guard let id = tool["id"]?.stringValue else { return nil }
      return (id, tool["name"]?.stringValue ?? id, tool["url"]?.stringValue ?? "")
    }
    connectors = (bot["connectors"]?.arrayValue ?? []).compactMap { $0["kind"]?.stringValue }
    schedules = (bot["schedules"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }
    memory = (bot["memory"]?.arrayValue ?? []).compactMap { $0["topic"]?.stringValue }
    setupNote = bot["setupNote"]?.stringValue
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

extension HostAPI {
  /// A new side chat with a bot; its id.
  public func startBotSideChat(botId: String) async throws -> String {
    let reply = try await connection.request("bots.session.start", ["botId": .string(botId)])
    guard let id = reply["sessionId"]?.stringValue, !id.isEmpty else {
      throw RPCError(code: "invalid_response", message: "bots.session.start returned no chat", data: nil)
    }
    return id
  }
}

extension HostAPI {
  /// The version a share link serves now; nil once its sharer stopped it.
  public func botShareReview(shareId: String) async throws -> BotShareReview? {
    let result = try await connection.request("bots.share.review", ["shareId": .string(shareId)])
    return result["review"].flatMap(BotShareReview.init)
  }
}

/// One folder on the desktop (`files.browseServerDir`); `~` is the home folder there.
public struct HostDirectory: Sendable, Equatable {
  public var path: String
  public var folders: [String]
  /// Everything in it that isn't hidden.
  public var itemCount: Int
  public var windows: Bool
  /// The folders that are Git repositories, and whether this one is; only when asked for.
  public var gitFolders: Set<String> = []
  public var isGitRepo = false

  public func child(_ name: String) -> String {
    let separator = windows ? "\\" : "/"
    return path.hasSuffix(separator) ? path + name : path + separator + name
  }
}

extension HostAPI {
  public func browseDirectory(_ path: String, markGitRepos: Bool = false) async throws -> HostDirectory {
    var params: [String: JSONValue] = ["path": .string(path)]
    if markGitRepos { params["markGitRepos"] = true }
    let result = try await connection.request("files.browseServerDir", .object(params))
    let entries = (result["entries"]?.arrayValue ?? []).compactMap { entry -> (String, Bool)? in
      guard let name = entry["name"]?.stringValue, !name.hasPrefix(".") else { return nil }
      return (name, entry["isDirectory"]?.boolValue ?? false)
    }
    return HostDirectory(
      path: result["resolvedPath"]?.stringValue ?? path,
      folders: entries.filter(\.1).map(\.0).sorted { $0.localizedStandardCompare($1) == .orderedAscending },
      itemCount: entries.count, windows: result["pathFlavor"]?.stringValue == "win32",
      gitFolders: Set(
        (result["entries"]?.arrayValue ?? []).filter { $0["isGitRepo"]?.boolValue == true }.compactMap { $0["name"]?.stringValue }),
      isGitRepo: result["isGitRepo"]?.boolValue == true)
  }
}
