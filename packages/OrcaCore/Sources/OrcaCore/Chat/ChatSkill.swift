import Foundation

/// A skill the chat's agent can be asked to use, from its own report or from the folders it reads.
public struct ChatSkill: Sendable, Equatable, Identifiable {
  public var name: String
  /// What it says in the message: `/name`, or `$name` for Codex.
  public var token: String
  public var displayName: String?
  public var description: String?
  public var argumentHint: String?
  /// Listed but not pickable, and why.
  public var unavailableReason: String?
  /// The file its agent picked it by; two skills may share a name.
  public var path: String?
  /// repo, home, bundled, plugin; nil when no folder is known.
  var scope: String?

  public var id: String { path ?? name }

  private static let scopes = ["repo", "home", "bundled", "plugin"]
  fileprivate var order: Int { (unavailableReason != nil ? 10 : 0) + (scope.flatMap(Self.scopes.firstIndex) ?? Self.scopes.count) }

  /// A name goes into the message as one word.
  static func isWord(_ name: String) -> Bool {
    !name.isEmpty && name.utf16.count <= 200 && !name.contains(where: \.isWhitespace) && HiddenCharacters.strip(name).removed == nil
  }

  // MARK: What each agent reads (native-chat-agent-profiles.ts)

  public static func sigil(for agent: String?) -> String { agent == "codex" ? "$" : "/" }
  /// These expand only `/skill:<name>`.
  static let prefixed: Set<String> = ["pi", "aug", "omp"]
  /// They report their skills themselves, or can't use one from a chat, so no folder is read for them.
  static let unscanned: Set<String> = ["kimi", "goose", "kilo", "mimo-code", "gemini", "cline", "qoder-cn"]
  /// Their report leaves skills out, so the folders count beside it.
  static let keepsScan: Set<String> = ["opencode", "opencode2", "antigravity", "hermes", "dsh"]

  /// The skills to offer: what the session reported, else what its folders hold.
  static func menu(reported commands: [ChatCommand]?, scanned: [ChatSkill], agent: String?) -> [ChatSkill] {
    let agent = agent ?? ""
    let sigil = sigil(for: agent)
    let own = (commands ?? []).filter { $0.kind == "skill" && isWord($0.name) }
    var folders: [ChatSkill] = []
    for skill in scanned {
      var skill = skill
      if prefixed.contains(agent), !skill.name.hasPrefix("skill:") { skill.name = "skill:" + skill.name }
      skill.token = sigil + skill.name
      if let at = folders.firstIndex(where: { $0.name == skill.name }) {
        if skill.order < folders[at].order { folders[at] = skill }
      } else {
        folders.append(skill)
      }
    }
    var skills = own.map { command in
      let found = scanned.first { command.path != nil ? $0.path == command.path : $0.name == command.name }
      return ChatSkill(
        name: command.name, token: sigil + command.name, displayName: command.displayName == command.name ? nil : command.displayName,
        description: command.description ?? found?.description, argumentHint: command.argumentHint,
        unavailableReason: command.unavailableReason, path: command.path, scope: found?.scope)
    }
    if commands == nil || keepsScan.contains(agent) {
      // A folder's own path doesn't name a pick to the agent; only a reported one does.
      skills += folders.filter { folder in !skills.contains { $0.name == folder.name } }.map {
        var skill = $0
        skill.path = nil
        return skill
      }
    }
    return skills.sorted { ($0.order, $0.name.lowercased(), $0.path ?? "") < ($1.order, $1.name.lowercased(), $1.path ?? "") }
  }

  /// `$` looks at names only, so a shell word like `$HOME` never meets a description.
  public static func matching(_ query: String, in skills: [ChatSkill], descriptions: Bool) -> [ChatSkill] {
    let needle = query.lowercased()
    guard !needle.isEmpty else { return skills }
    func rank(_ skill: ChatSkill) -> Int? {
      let names = [skill.name.lowercased(), skill.displayName?.lowercased()].compactMap { $0 }
      if names.contains(where: { $0.hasPrefix(needle) }) { return 0 }
      if names.contains(where: { $0.contains(needle) }) { return 1 }
      return descriptions && skill.description?.lowercased().contains(needle) == true ? 2 : nil
    }
    return skills.enumerated().compactMap { index, skill in rank(skill).map { (skill, $0 + (skill.unavailableReason == nil ? 0 : 10), index) } }
      .sorted { ($0.1, $0.2) < ($1.1, $1.2) }.map(\.0)
  }

  /// A `skills.discover` reply in its compact form: paths share roots.
  static func list(_ reply: JSONValue) -> [ChatSkill] {
    let roots = (reply["roots"]?.arrayValue ?? []).map { $0.stringValue ?? "" }
    return (reply["skills"]?.arrayValue ?? []).compactMap { row in
      guard let given = row["name"]?.stringValue, let file = row["skillFilePath"]?.stringValue else { return nil }
      var path = file
      if let index = row["rootIndex"]?.intValue {
        guard roots.indices.contains(index) else { return nil }
        path = roots[index] + file
      }
      let folder = row["directoryPath"]?.stringValue?.split(whereSeparator: { "/\\".contains($0) }).last.map(String.init) ?? ""
      guard let name = [given, folder].first(where: isWord) else { return nil }
      return ChatSkill(
        name: name, token: "", description: row["description"]?.stringValue, path: path, scope: row["sourceKind"]?.stringValue)
    }
  }
}

extension HostAPI {
  /// The skills in a bot's folders, each with the file a comment names it by; none on a host that can't list them.
  public func folderSkills(worktreeId: String, agent: String, capabilities: Set<String>) async -> [ChatSkill] {
    guard !ChatSkill.unscanned.contains(agent), capabilities.contains(HostCapability.discoverWorkspaceSkills),
      capabilities.contains(HostCapability.compactSkills),
      let reply = try? await connection.request(
        "skills.discover", ["worktreeId": .string(worktreeId), "agent": .string(agent), "compact": true, "afterSnapshotId": .null])
    else { return [] }
    let found = ChatSkill.list(reply)
    return ChatSkill.menu(reported: nil, scanned: found, agent: agent).map { skill in
      var skill = skill
      let name = skill.name.hasPrefix("skill:") ? String(skill.name.dropFirst(6)) : skill.name
      skill.path = found.filter { $0.name == skill.name || $0.name == name }.min { $0.order < $1.order }?.path
      return skill
    }
  }
}

extension ChatSessionModel {
  /// The skills to offer in the composer, best scope first.
  public var skills: [ChatSkill] { ChatSkill.menu(reported: reportsCommands ? commands : nil, scanned: scannedSkills, agent: agent) }

  /// What its agent writes before a skill's name.
  public var skillSigil: String { ChatSkill.sigil(for: agent) }

  /// Whether a pick goes with the message as a file, beyond its word in the text.
  public var sendsSkillFiles: Bool { capabilities.contains(HostCapability.sendSkills) && skillSigil == "$" }

  /// The computer can list the skills in the agent's folders.
  public var findsSkills: Bool {
    guard let agent, !isTerminalChat else { return false }
    return !ChatSkill.unscanned.contains(agent) && capabilities.contains(HostCapability.discoverWorkspaceSkills)
      && capabilities.contains(HostCapability.compactSkills)
  }

  /// Reads the folders the agent takes skills from, at most once a minute; what was read before stays meanwhile.
  public func loadSkills(worktreeId: String) async {
    guard findsSkills, let agent,
      skillScan?.agent != agent || (skillScan?.at.timeIntervalSinceNow ?? -.infinity) < -60
    else { return }
    let held = skillScan?.agent == agent ? skillScan?.snapshot : nil
    guard let reply = try? await api.connection.request(
      "skills.discover",
      [
        "worktreeId": .string(worktreeId), "agent": .string(agent), "compact": true, "afterSnapshotId": held.map(JSONValue.string) ?? .null,
      ]), self.agent == agent
    else { return }
    if reply["compact"]?.boolValue == true {
      skillScan = (agent, Date(), reply["snapshotId"]?.stringValue)
      scannedSkills = ChatSkill.list(reply)
    } else if reply["unchanged"]?.boolValue == true, held != nil {
      skillScan = (agent, Date(), held)
    }
  }
}
