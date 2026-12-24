import Foundation

/// A group the desktop files projects under (`projectGroup.list`); one with a folder also makes folder workspaces.
public struct ProjectGroup: Sendable, Equatable, Identifiable {
  public var id: String
  public var name: String
  public var parentPath: String?
  public var parentId: String?
  /// The SSH connection of a group imported from a remote folder.
  public var connectionId: String?
  /// Its place among its siblings, and among the projects at the root.
  var tabOrder: Double
  var rootOrder: Double?

  public init?(_ json: JSONValue) {
    guard let id = json["id"]?.stringValue, let name = json["name"]?.stringValue else { return nil }
    self.id = id
    self.name = name
    parentPath = json["parentPath"]?.stringValue
    parentId = json["parentGroupId"]?.stringValue
    connectionId = json["connectionId"]?.stringValue
    tabOrder = json["tabOrder"]?.doubleValue ?? 0
    rootOrder = json["rootProjectOrder"]?.doubleValue
  }

  /// The synthetic project its folder workspaces carry (folder-workspace-worktree.ts).
  public var folderRepoId: String { "folder-workspace:" + id }
}

/// The group tree over one desktop's projects (sidebar-list/sections/project-group-tree.ts).
struct ProjectGroupTree {
  enum Entry: Equatable {
    /// `count`: the projects and folder workspaces anywhere under it.
    case group(ProjectGroup, depth: Int, count: Int)
    case project(id: String, depth: Int)
  }

  private let groups: [ProjectGroup]
  private let ids: Set<String>
  private let repos: [String: Repo]
  /// Listed projects by group; "" holds those in none, or in one this desktop doesn't list.
  private var projects: [String: [String]] = [:]
  private let folderCounts: [String: Int]
  private let ranks: [String: Double]
  private let recent: Bool

  /// `listed`: the projects with a section, in their order. `folderCounts`: folder workspaces by group.
  init(groups: [ProjectGroup], repos: [Repo], listed: [String], folderCounts: [String: Int], recent: Bool) {
    var seen = Set<String>()
    self.groups = groups.filter { seen.insert($0.id).inserted }
    ids = seen
    self.repos = Dictionary(repos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    self.folderCounts = folderCounts
    self.recent = recent
    var ranks: [String: Double] = [:]
    for (index, repo) in repos.enumerated() where ranks[repo.id] == nil { ranks[repo.id] = repo.groupOrder ?? Double(index) * 1000 }
    self.ranks = ranks
    for id in listed {
      let group = self.repos[id]?.groupId.flatMap { ids.contains($0) ? $0 : nil } ?? ""
      projects[group, default: []].append(id)
    }
  }

  /// `narrowed`: a search or a project filter leaves empty groups out.
  func entries(narrowed: Bool) -> [Entry] {
    var roots: [(rank: Double, entries: [Entry])] = children(of: nil).map { ($0.rootOrder ?? -.infinity, walk($0, 0, narrowed, [])) }
    roots += ordered("").map { (ranks[$0] ?? .infinity, [.project(id: $0, depth: 0)]) }
    guard !recent else { return roots.flatMap(\.entries) }
    return roots.enumerated().sorted { $0.element.rank == $1.element.rank ? $0.offset < $1.offset : $0.element.rank < $1.element.rank }
      .flatMap(\.element.entries)
  }

  /// The groups `query` names, and all below them.
  static func named(_ query: String, in groups: [ProjectGroup]) -> Set<String> {
    var found = Set(
      groups.filter { $0.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil }.map(\.id))
    while true {
      let below = groups.filter { !found.contains($0.id) && $0.parentId.map(found.contains) == true }
      guard !below.isEmpty else { return found }
      found.formUnion(below.map(\.id))
    }
  }

  private func children(of parent: String?) -> [ProjectGroup] {
    groups.filter { group in (group.parentId.flatMap { ids.contains($0) && $0 != group.id ? $0 : nil }) == parent }.sorted {
      if $0.tabOrder != $1.tabOrder { return $0.tabOrder < $1.tabOrder }
      let names = $0.name.localizedStandardCompare($1.name)
      return names == .orderedSame ? $0.id < $1.id : names == .orderedAscending
    }
  }

  private func ordered(_ group: String) -> [String] {
    let listed = projects[group] ?? []
    guard !recent else { return listed }
    return listed.enumerated().sorted {
      let (a, b) = (ranks[$0.element] ?? .infinity, ranks[$1.element] ?? .infinity)
      return a == b ? $0.offset < $1.offset : a < b
    }.map(\.element)
  }

  // `path` stops a malformed parent cycle.
  private func count(_ group: ProjectGroup, _ path: Set<String>) -> Int {
    guard !path.contains(group.id) else { return 0 }
    return children(of: group.id).reduce((projects[group.id]?.count ?? 0) + (folderCounts[group.id] ?? 0)) {
      $0 + count($1, path.union([group.id]))
    }
  }

  private func walk(_ group: ProjectGroup, _ depth: Int, _ narrowed: Bool, _ path: Set<String>) -> [Entry] {
    guard !path.contains(group.id) else { return [] }
    let count = count(group, [])
    guard count > 0 || !(narrowed || isFullyHidden(group, [])) else { return [] }
    let path = path.union([group.id])
    return [.group(group, depth: depth, count: count)] + ordered(group.id).map { .project(id: $0, depth: depth + 1) }
      + children(of: group.id).flatMap { walk($0, depth + 1, narrowed, path) }
  }

  /// Every project in it is hidden on the desktop (hidden-projects.ts).
  private func isFullyHidden(_ group: ProjectGroup, _ path: Set<String>) -> Bool {
    guard !path.contains(group.id) else { return false }
    let own = repos.values.filter { $0.groupId == group.id }
    let below = children(of: group.id)
    return own.allSatisfy(\.isHidden) && !(own.isEmpty && below.isEmpty) && below.allSatisfy { isFullyHidden($0, path.union([group.id])) }
  }
}
