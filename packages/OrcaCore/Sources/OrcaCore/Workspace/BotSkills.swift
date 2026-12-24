import Foundation

public struct BotSkill: Sendable, Equatable, Identifiable {
  /// Two skills of one name are told apart by their folder.
  public var id: String
  public var name: String
  public var description: String?

  init?(_ json: JSONValue) {
    guard let name = json["name"]?.stringValue else { return nil }
    id = json["folder"]?.stringValue ?? name
    self.name = name
    description = json["description"]?.stringValue
  }
}

/// A linked project's skills as Settings shows them (shared/bots/bot-skill-projects.ts).
public struct BotSkillProject: Sendable, Equatable, Identifiable {
  /// `remote`: on another host, which a bot can't load yet; `missing`: no longer a project.
  public enum Status: String, Sendable { case local, remote, missing }
  public var id: String
  public var name: String
  public var status: Status
  public var skills: [BotSkill]

  init?(_ json: JSONValue) {
    guard let id = json["repoId"]?.stringValue, let status = json["status"]?.stringValue.flatMap(Status.init) else { return nil }
    self.id = id
    self.status = status
    name = json["name"]?.stringValue ?? id
    let list = json["skills"]?.arrayValue ?? []
    skills = status == .local && json["skillsDir"]?.stringValue != nil ? list.compactMap(BotSkill.init) : []
  }
}

public struct BotSkillScan: Sendable, Equatable {
  public var projects: [BotSkillProject]
  /// The bot's own skills; nil from a host too old to send them.
  public var own: [BotSkill]?

  public static let empty = BotSkillScan(projects: [])
  /// How many projects one bot links.
  public static let maxProjects = 20
  /// Agents that skip linked skill folders, so their bots get a list instead.
  public static let listingAgents: Set<String> = [
    "grok", "antigravity", "cursor", "hermes", "kimi", "kiro", "goose", "kilo", "mimo-code", "gemini", "droid", "qwen-code",
    "cline", "devin", "codebuddy", "muse", "dsh", "qoder-cn",
  ]

  init(projects: [BotSkillProject], own: [BotSkill]? = nil) {
    self.projects = projects
    self.own = own
  }

  init(_ json: JSONValue) {
    projects = (json["projects"]?.arrayValue ?? []).compactMap(BotSkillProject.init)
    own = json["own"].flatMap { own in
      own.objectValue == nil
        ? nil : ((own["skills"]?.arrayValue ?? []) + (own["agentOnly"]?.arrayValue ?? [])).compactMap(BotSkill.init)
    }
  }

  /// Its own skills count once, then each project still in Orca.
  public var sourceCount: Int { (own?.isEmpty == false ? 1 : 0) + projects.filter { $0.status != .missing }.count }

  public func project(_ id: String) -> BotSkillProject? { projects.first { $0.id == id } }
}

extension HostAPI {
  public func botSkills(botId: String, repoIds: [String]) async throws -> BotSkillScan {
    BotSkillScan(
      try await connection.request(
        "bots.skillProjects.scan", ["repoIds": .array(repoIds.map(JSONValue.string)), "botId": .string(botId)]))
  }
}
