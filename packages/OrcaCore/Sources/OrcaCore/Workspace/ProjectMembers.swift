import Foundation

/// One git repository of a multi-repo project (`project.list` members), as a new workspace may check it out.
public struct ProjectMember: Sendable, Equatable, Identifiable {
  public var id: String
  public var name: String
  public var defaultBase: String?
  /// The picked project's own repository, which every workspace takes.
  public var isAnchor: Bool

  /// The members of the project `repo` belongs to on the host itself, its own first; empty when there is nothing to
  /// choose (use-workspace-repos in WorkspaceRepoPicker.tsx).
  static func list(projects: JSONValue, setups: JSONValue, repo: Repo) -> [ProjectMember] {
    let here = (setups["setups"]?.arrayValue ?? []).filter { setup in
      setup["repoId"]?.stringValue == repo.id && ["", "local"].contains(setup["hostId"]?.stringValue ?? "")
    }
    let setup = here.first { $0["hostId"]?.stringValue == "local" } ?? here.first
    guard let projectId = setup?["projectId"]?.stringValue else { return [] }
    let project = projects["projects"]?.arrayValue?.first { $0["id"]?.stringValue == projectId }
    let path = repo.path.map(AgentHistoryScope.comparable)
    let members = (project?["members"]?.arrayValue ?? []).compactMap { row -> ProjectMember? in
      guard row["kind"]?.stringValue == "git", let id = row["id"]?.stringValue, let name = row["displayName"]?.stringValue
      else { return nil }
      let source = row["sourcePath"]?.stringValue.flatMap { $0.isEmpty ? nil : AgentHistoryScope.comparable($0) }
      return ProjectMember(
        id: id, name: name, defaultBase: row["defaultBaseBranch"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
        isAnchor: row["repoId"]?.stringValue == repo.id || (source != nil && source == path))
    }
    guard members.count > 1 || (repo.isFolder && !members.isEmpty) else { return [] }
    let ordered = members.filter(\.isAnchor) + members.filter { !$0.isAnchor }
    return repo.isFolder || ordered[0].isAnchor ? ordered : []
  }
}

/// Which members a new workspace takes, and where each one's branch starts. Untouched, the host's defaults stand.
public struct ProjectMemberChoices: Sendable, Equatable {
  public private(set) var members: [ProjectMember]
  private var left: Set<String> = []
  private var bases: [String: String] = [:]
  private var isEdited = false

  public init(_ members: [ProjectMember]) { self.members = members }

  public var count: Int { members.count - left.count }
  public func includes(_ member: ProjectMember) -> Bool { !left.contains(member.id) }
  public func base(of member: ProjectMember) -> String { bases[member.id] ?? "" }
  /// The project's own repository and the last one left can't be dropped.
  public func canLeave(_ member: ProjectMember) -> Bool { !member.isAnchor && !(includes(member) && count == 1) }

  public mutating func include(_ member: ProjectMember, _ on: Bool) {
    guard on || canLeave(member) else { return }
    isEdited = true
    if on { left.remove(member.id) } else { left.insert(member.id) }
  }

  public mutating func setBase(_ base: String, of member: ProjectMember) {
    isEdited = true
    bases[member.id] = base
  }

  /// What a create sends; nil leaves it to the project. `anchorHasBase`: the source already fixes where it starts.
  public func request(anchorHasBase: Bool) -> (ids: [String], bases: [String: String])? {
    guard isEdited else { return nil }
    let picked = members.filter(includes)
    var starts: [String: String] = [:]
    for member in picked where !(member.isAnchor && anchorHasBase) {
      let base = base(of: member).trimmingCharacters(in: .whitespacesAndNewlines)
      if !base.isEmpty { starts[member.id] = base }
    }
    return (picked.map(\.id), starts)
  }
}

extension HostCapability {
  /// Projects of several repositories: workspaces that check out each one, and reviews across them.
  public static let taskFolders = "mobile.task-folders.v1"
}

extension HostAPI {
  public func projectMembers(of repo: Repo) async throws -> [ProjectMember] {
    async let projects = connection.request("project.list", ["deferInlineIcons": true])
    async let setups = connection.request("projectHostSetup.list", [:])
    return try await ProjectMember.list(projects: projects, setups: setups, repo: repo)
  }
}
