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

  /// Who is looking at a teammate's shared bot; nil on the owner's own.
  public struct Viewer: Sendable, Equatable {
    public var accountId: String
    /// Nil while the owner is signed out.
    public var ownerName: String?

    init?(_ json: JSONValue?) {
      guard let accountId = json?["accountId"]?.stringValue else { return nil }
      self.accountId = accountId
      let name = json?["ownerName"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      ownerName = name.isEmpty ? nil : name
    }
  }

  public var viewer: Viewer? { Viewer(raw["shareViewer"]) }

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
