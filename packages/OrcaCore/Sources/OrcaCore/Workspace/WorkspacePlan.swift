import Foundation

/// A workspace list's sections (mobile/src/worktree/workspace-list/workspace-list-sections.ts), over one computer's rows
/// or several's.
public struct WorkspacePlan: Sendable {
  /// One computer's rows, in its own order. `id` is empty on a list that shows a single one.
  public struct Source: Sendable {
    public var id: String
    public var rows: [Worktree]
    /// Its projects, for the ones hidden on the desktop, and the groups they are filed under.
    public var repos: [Repo]
    public var groups: [ProjectGroup]
    /// The source whose section these rows join when a list is grouped by computer: a WSL distro's, its computer.
    public var computer: String?

    public init(
      id: String = "", rows: [Worktree], repos: [Repo] = [], groups: [ProjectGroup] = [], computer: String? = nil
    ) {
      self.id = id
      self.rows = rows
      self.repos = repos
      self.groups = groups
      self.computer = computer
    }

    /// Rows that `query` finds by their own names or by a group above their project.
    public func matching(_ query: String) -> [Worktree] {
      let named = ProjectGroupTree.named(query, in: groups)
      let projects = Set(repos.filter { $0.groupId.map(named.contains) == true }.map(\.id))
        .union(groups.filter { named.contains($0.id) }.map(\.folderRepoId))
      return rows.filter { projects.contains($0.repoId) || WorkspacePlan.matches($0, query) }
    }
  }

  public struct Row: Sendable, Identifiable {
    public var source: String
    public var worktree: Worktree
    public var depth: Int
    public var childCount: Int
    public var childrenNeedingYou: Int
    public var childrenCollapsed: Bool
    public var id: String { WorkspacePlan.key(worktree.id, in: source) }
    /// Where a parent's fold is kept.
    public var foldKey: String { WorkspacePlan.key(worktree.lineageGroupKey, in: source) }
  }

  public struct Section: Sendable, Identifiable {
    /// `pinned`, `all`, `status:<id>`, `pr:<state>`, `repo:<id>`, `project-group:<id>` or `computer:<id>`.
    public var id: String
    public var collapsed: Bool
    /// How many project groups it sits in.
    public var depth = 0
    /// A project group's name and what is under it; its rows are its folder workspaces.
    public var group: (name: String, count: Int)?
    public var rows: [Row] = []
    /// The quiet ones behind "N more", and how many that is with their children.
    public var folded: [Row] = []
    public var foldedCount = 0
    /// Where the desktop keeps the section's fold (group-keys.ts).
    public var foldKey: String { WorkspacePlan.foldKey(id) }
  }

  public private(set) var sections: [Section] = []

  /// Two computers may hold the same workspace or project id.
  public static func key(_ id: String, in source: String) -> String { source.isEmpty ? id : "\(source)|\(id)" }

  public static func foldKey(_ section: String) -> String {
    for lane in ["status:", "pr:"] where section.hasPrefix(lane) { return String(section.dropFirst(lane.count)) }
    return section
  }

  public static func matches(_ row: Worktree, _ query: String) -> Bool {
    [row.displayName, row.branch, row.repo].contains {
      $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
    }
  }

  private struct Root {
    var source: String
    var branch: LineageBranch<Worktree>
    var row: Worktree { branch.entry }
  }

  /// `sources` hold only rows the filters keep. A search looks inside folded sections and parents, and folds nothing.
  /// `flat` lists every workspace on its own, the latest first, whatever the view groups and sorts by.
  public init(
    _ sources: [Source], view: WorkspaceView, searching: Bool = false, groupBySource: Bool = false, flat: Bool = false,
    now: Double = Date().timeIntervalSince1970 * 1000
  ) {
    var view = view
    if flat { view.sortBy = "recent" }
    let sorted = view.sorted(sources.flatMap { source in source.rows.map { (source.id, $0) } }, row: \.1, now: now)
    var rank: [String: Int] = [:]
    for (index, item) in sorted.enumerated() { rank[Self.key(item.1.id, in: item.0)] = index }
    // By activity, a parent stands where the latest of its family does; by name or hand, where it does itself.
    let byActivity = view.sortBy == "recent" || view.sortBy == "smart"
    func place(_ root: Root) -> Int {
      let own = rank[Self.key(root.row.id, in: root.source)] ?? 0
      guard byActivity else { return own }
      return root.branch.children.reduce(own) { min($0, place(Root(source: root.source, branch: $1))) }
    }
    func ordered(_ roots: [Root]) -> [Root] {
      roots.map { root -> (Root, Int) in
        let children = ordered(root.branch.children.map { Root(source: root.source, branch: $0) }).map(\.branch)
        return (Root(source: root.source, branch: LineageBranch(entry: root.row, children: children)), place(root))
      }.sorted { $0.1 < $1.1 }.map(\.0)
    }
    func alone(_ branch: LineageBranch<Worktree>) -> [LineageBranch<Worktree>] {
      [LineageBranch(entry: branch.entry, children: [])] + branch.children.flatMap(alone)
    }
    let roots = ordered(sources.flatMap { source -> [Root] in
      let hidden = Set(source.repos.filter(\.isHidden).map(\.id))
      let folders = Set(source.repos.filter { $0.isFolder && !$0.isHidden }.map(\.id))
      return Worktree.lineage(sorted.filter { $0.0 == source.id }.map(\.1))
        .compactMap { Self.shown($0, hidden: hidden, folders: folders) }
        .flatMap { flat ? alone($0) : [$0] }.map { Root(source: source.id, branch: $0) }
    })

    func append(_ id: String, _ roots: [Root], depth: Int = 0, group: (name: String, count: Int)? = nil) {
      var section = Section(
        id: id, collapsed: !searching && view.collapsedGroups.contains(Self.foldKey(id)), depth: depth, group: group)
      if !section.collapsed {
        let quiet = searching ? [] : WorkspaceFold.folded(roots.map(\.branch), now: now)
        for (index, root) in roots.enumerated() {
          let rows = Self.rows(root.branch, source: root.source, depth: 0, collapsed: searching ? [] : view.collapsedGroups)
          if quiet.contains(index) {
            section.folded += rows
            section.foldedCount += Self.size(root.branch)
          } else {
            section.rows += rows
          }
        }
      }
      sections.append(section)
    }
    func lane(_ id: String, _ roots: [Root]) {
      guard !roots.isEmpty else { return }
      // Folder workspaces sit after the git ones.
      append(id, roots.filter { !$0.row.isFolderWorkspace } + roots.filter { $0.row.isFolderWorkspace })
    }
    if flat {
      let pinned = roots.filter(\.row.isPinned)
      if !pinned.isEmpty { append("pinned", pinned) }
      if pinned.count < roots.count { append("all", roots.filter { !$0.row.isPinned }) }
      return
    }
    if groupBySource {
      for source in sources where source.computer == nil {
        let ids = Set(sources.filter { $0.id == source.id || $0.computer == source.id }.map(\.id))
        lane("computer:\(source.id)", roots.filter { ids.contains($0.source) })
      }
      return
    }
    lane("pinned", roots.filter(\.row.isPinned))
    let rest = roots.filter { !$0.row.isPinned }
    switch view.groupBy {
    case "repo":
      let projects = Dictionary(grouping: rest) { Self.key($0.row.repoId, in: $0.source) }
      // Projects follow the workspaces in them when those go by time.
      let recent = view.projectOrderBy == "recent" || view.sortBy == "recent"
      func project(_ id: String, depth: Int = 0) {
        var roots = projects[id] ?? []
        // A project's own checkout leads its group (section-order.ts), unless the order is by hand or by time.
        if view.sortBy != "manual", view.sortBy != "recent" { roots = roots.filter(\.row.isMainWorktree) + roots.filter { !$0.row.isMainWorktree } }
        append("repo:\(id)", roots, depth: depth)
      }
      let order = Self.projectOrder(rest, sources: sources, recent: recent)
      // Only the desktop's own projects are filed in its groups; those of the servers behind it follow.
      guard let source = sources.first, source.id.isEmpty, !source.groups.isEmpty else {
        for id in order { project(id) }
        return
      }
      let own = Set(source.rows.map(\.repoId))
      let folderIds = Dictionary(source.groups.map { ($0.folderRepoId, $0.id) }, uniquingKeysWith: { first, _ in first })
      let tree = ProjectGroupTree(
        groups: source.groups, repos: source.repos, listed: order.filter { folderIds[$0] == nil && own.contains($0) },
        folderCounts: folderIds.reduce(into: [:]) { $0[$1.value] = projects[$1.key]?.count }, recent: recent)
      // Everything under a folded group goes with it.
      var foldedAt: Int?
      for entry in tree.entries(narrowed: searching || !view.filterRepoIds.isEmpty) {
        switch entry {
        case .group(let group, let depth, let count):
          if let folded = foldedAt, depth > folded { continue }
          append("project-group:\(group.id)", projects[group.folderRepoId] ?? [], depth: depth, group: (group.name, count))
          foldedAt = sections.last?.collapsed == true ? depth : nil
        case .project(let id, let depth):
          if let folded = foldedAt, depth > folded { continue }
          project(id, depth: depth)
        }
      }
      for id in order where !own.contains(id) { project(id) }
    case "workspace-status":
      for status in view.statuses { lane("status:\(status.id)", rest.filter { view.status(of: $0.row) == status.id }) }
    case "pr-status":
      for state in ["done", "in-review", "in-progress", "closed"] {
        lane("pr:\(state)", rest.filter { WorkspaceView.prLane(of: $0.row) == state })
      }
    default:
      lane("all", rest)
    }
  }

  /// Projects in their host's order, or by their latest workspace activity.
  private static func projectOrder(_ roots: [Root], sources: [Source], recent: Bool) -> [String] {
    var order: [String] = []
    func add(_ id: String) { if !order.contains(id) { order.append(id) } }
    guard recent else {
      let listed = Set(roots.map { key($0.row.repoId, in: $0.source) })
      for source in sources { for row in source.rows where listed.contains(key(row.repoId, in: source.id)) { add(key(row.repoId, in: source.id)) } }
      return order
    }
    func newest(_ branch: LineageBranch<Worktree>) -> Double {
      max(branch.entry.lastActivityAt ?? 0, branch.children.map(newest).max() ?? 0)
    }
    var latest: [String: Double] = [:]
    for root in roots {
      let id = key(root.row.repoId, in: root.source)
      add(id)
      latest[id] = max(latest[id] ?? 0, newest(root.branch))
    }
    return order.enumerated().sorted {
      let (a, b) = (latest[$0.element] ?? 0, latest[$1.element] ?? 0)
      return a == b ? $0.offset < $1.offset : a > b
    }.map(\.element)
  }

  /// A project hidden on the desktop lists nowhere but under a folder's own row (hidden-projects.ts).
  private static func shown(_ branch: LineageBranch<Worktree>, hidden: Set<String>, folders: Set<String>) -> LineageBranch<Worktree>? {
    guard !hidden.isEmpty, !branch.entry.isFolderWorkspace, !folders.contains(branch.entry.repoId) else { return branch }
    guard !hidden.contains(branch.entry.repoId) else { return nil }
    return LineageBranch(
      entry: branch.entry, children: branch.children.compactMap { shown($0, hidden: hidden, folders: folders) })
  }

  private static func size(_ branch: LineageBranch<Worktree>) -> Int { 1 + branch.children.reduce(0) { $0 + size($1) } }

  private static func needing(_ branch: LineageBranch<Worktree>) -> Int {
    branch.children.reduce(0) { $0 + ($1.entry.needsAttention ? 1 : 0) + needing($1) }
  }

  private static func rows(_ branch: LineageBranch<Worktree>, source: String, depth: Int, collapsed: Set<String>) -> [Row] {
    var row = Row(
      source: source, worktree: branch.entry, depth: depth, childCount: branch.children.count, childrenNeedingYou: needing(branch),
      childrenCollapsed: false)
    row.childrenCollapsed = collapsed.contains(row.foldKey)
    guard !row.childrenCollapsed else { return [row] }
    return [row] + branch.children.flatMap { rows($0, source: source, depth: depth + 1, collapsed: collapsed) }
  }
}

/// Home's workspace list options, kept on this phone and never sent to a desktop (home-workspace-view.ts).
public struct HomeWorkspaceView: Sendable, Equatable {
  /// `filterRepoIds` and `collapsedGroups` carry their computer, as `WorkspacePlan.key` writes it.
  public var view = WorkspaceView()
  /// Group by › Computer; the view's own grouping waits beneath it.
  public var groupByComputer = false
  /// Computers shown; nil shows all.
  public var visibleComputers: [String]?

  public init() { view.sortBy = "recent" }

  public init(stored data: Data?) {
    self.init()
    guard let data, let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { return }
    if let settings = json["view"] { view = WorkspaceView(settings) }
    view.sharesOtherDevices = true
    groupByComputer = json["groupByComputer"]?.boolValue ?? false
    visibleComputers = json["visibleComputers"]?.arrayValue?.compactMap(\.stringValue)
  }

  public var stored: Data? {
    var json: [String: JSONValue] = ["view": .object(view.settings), "groupByComputer": .bool(groupByComputer)]
    if let visibleComputers { json["visibleComputers"] = .array(visibleComputers.map(JSONValue.string)) }
    return try? JSONEncoder().encode(JSONValue.object(json))
  }

  /// The paired computers this list shows. Naming none that is still paired shows them all.
  public func shown(of computers: [String]) -> [String] {
    let named = computers.filter { visibleComputers?.contains($0) == true }
    return named.isEmpty ? computers : named
  }

  /// Rows the filters keep, over what every computer sent.
  public func kept(_ sources: [WorkspacePlan.Source]) -> [WorkspacePlan.Source] {
    let known = Set(sources.flatMap { source in source.rows.map { WorkspacePlan.key($0.repoId, in: source.id) } })
    let projects = Set(view.filterRepoIds).intersection(known)
    var rest = view
    rest.filterRepoIds = []
    return sources.map { source in
      var source = source
      source.rows = source.rows.filter {
        rest.keeps($0, knownRepoIds: [])
          && ($0.isFolderWorkspace || projects.isEmpty || projects.contains(WorkspacePlan.key($0.repoId, in: source.id)))
      }
      return source
    }
  }

  public func activeFilterCount(of computers: [String]) -> Int {
    view.activeFilterCount + (shown(of: computers).count < computers.count ? 1 : 0)
  }
}
