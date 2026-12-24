import Foundation

/// The desktop's Workspace options (`ui.get`'s `ui`), shared by every client of the host.
public struct WorkspaceView: Sendable, Equatable {
  /// `none`, `workspace-status`, `pr-status`, `repo`.
  public var groupBy = "repo"
  /// `name`, `smart`, `recent`, `repo`, `manual`.
  public var sortBy = "smart"
  /// `manual`, `recent`.
  public var projectOrderBy = "manual"
  public var hideSleeping = false
  /// Keeps each project's main checkout out of the Hide sleeping sweep. Absent means on.
  public var alwaysShowDefaultBranch = true
  public var hideDefaultBranch = false
  public var hideAutomationCreated = false
  public var hideCliCreated = false
  public var hideDetachedHead = false
  public var hideOtherDevices = false
  /// The host lets clients set `hideOtherDevices`; one that keeps it to itself has other devices' workspaces hidden.
  public var sharesOtherDevices = true
  public var filterRepoIds: [String] = []
  /// The hosts shown, as execution host ids (`local`, `ssh:<target>`, `runtime:<server>`); nil shows every one.
  public var visibleHostIds: [String]?
  /// Folded sections and parents, shared with the desktop's sidebar: `pinned`, `repo:<id>`, a status, `lineage:<id>`…
  public var collapsedGroups: Set<String> = []
  /// The host's workspace statuses in board order, as named there (workspace-status-defaults.ts).
  public var statuses: [(id: String, label: String)] = WorkspaceView.defaultStatuses

  public static let defaultStatuses: [(id: String, label: String)] = [
    ("todo", "Todo"), ("in-progress", "In progress"), ("in-review", "In review"), ("completed", "Done"),
  ]

  public init() {}

  public static func == (a: WorkspaceView, b: WorkspaceView) -> Bool {
    a.groupBy == b.groupBy && a.sortBy == b.sortBy && a.projectOrderBy == b.projectOrderBy
      && a.hideSleeping == b.hideSleeping && a.alwaysShowDefaultBranch == b.alwaysShowDefaultBranch
      && a.hideDefaultBranch == b.hideDefaultBranch && a.hideAutomationCreated == b.hideAutomationCreated
      && a.hideCliCreated == b.hideCliCreated && a.hideDetachedHead == b.hideDetachedHead
      && a.hideOtherDevices == b.hideOtherDevices && a.sharesOtherDevices == b.sharesOtherDevices
      && a.filterRepoIds == b.filterRepoIds && a.visibleHostIds == b.visibleHostIds && a.collapsedGroups == b.collapsedGroups && a.statuses.map(\.id) == b.statuses.map(\.id)
      && a.statuses.map(\.label) == b.statuses.map(\.label)
  }

  /// The status a workspace sits under: its own when the host still lists it, else the default.
  public func status(of row: Worktree) -> String {
    if let id = row.workspaceStatus, statuses.contains(where: { $0.id == id }) { return id }
    return statuses.contains { $0.id == "in-progress" } ? "in-progress" : statuses.first?.id ?? "in-progress"
  }

  /// The PR lane a workspace sits in (workspace-pr-groups.ts): `done`, `in-review`, `in-progress`, `closed`.
  public static func prLane(of row: Worktree) -> String {
    guard let pr = row.linkedPR else { return "in-progress" }
    switch pr.state.lowercased() {
    case "draft": return "in-progress"
    case "merged": return "done"
    case "closed": return "closed"
    default: return "in-review"
    }
  }

  /// The `ui.get` fields read here, for caching without the rest of the desktop's state.
  static let cachedFields = [
    "groupBy", "sortBy", "projectOrderBy", "hideSleepingWorkspaces", "alwaysShowDefaultBranchWorkspace",
    "hideDefaultBranchWorkspace", "hideAutomationGeneratedWorkspaces", "hideCliCreatedWorkspaces",
    "hideDetachedHeadWorkspaces", "hideWorkspacesFromOtherDevices", "filterRepoIds", "visibleWorkspaceHostIds",
    "workspaceHostScope", "collapsedGroups", "workspaceStatuses",
  ]

  init(_ ui: JSONValue) {
    groupBy = ui["groupBy"]?.stringValue ?? groupBy
    sortBy = ui["sortBy"]?.stringValue ?? sortBy
    projectOrderBy = ui["projectOrderBy"]?.stringValue ?? projectOrderBy
    hideSleeping = ui["hideSleepingWorkspaces"]?.boolValue ?? false
    alwaysShowDefaultBranch = ui["alwaysShowDefaultBranchWorkspace"]?.boolValue ?? true
    hideDefaultBranch = ui["hideDefaultBranchWorkspace"]?.boolValue ?? false
    hideAutomationCreated = ui["hideAutomationGeneratedWorkspaces"]?.boolValue ?? false
    hideCliCreated = ui["hideCliCreatedWorkspaces"]?.boolValue ?? false
    hideDetachedHead = ui["hideDetachedHeadWorkspaces"]?.boolValue ?? false
    sharesOtherDevices = ui["hideWorkspacesFromOtherDevices"]?.boolValue != nil
    hideOtherDevices = ui["hideWorkspacesFromOtherDevices"]?.boolValue ?? false
    filterRepoIds = (ui["filterRepoIds"]?.arrayValue ?? []).compactMap(\.stringValue)
    // With no list saved, an older desktop's single scope still narrows.
    visibleHostIds =
      ui["visibleWorkspaceHostIds"]?.arrayValue?.compactMap(\.stringValue)
      ?? ui["workspaceHostScope"]?.stringValue.flatMap { $0 == "all" ? nil : [$0] }
    collapsedGroups = Set((ui["collapsedGroups"]?.arrayValue ?? []).compactMap(\.stringValue))
    let listed = (ui["workspaceStatuses"]?.arrayValue ?? []).compactMap { status -> (id: String, label: String)? in
      guard let id = status["id"]?.stringValue, let label = status["label"]?.stringValue else { return nil }
      return (id, label)
    }
    if !listed.isEmpty { statuses = listed }
  }

  /// Every field, in the desktop's own shape.
  var settings: [String: JSONValue] {
    [
      "groupBy": .string(groupBy), "sortBy": .string(sortBy), "projectOrderBy": .string(projectOrderBy),
      "hideSleepingWorkspaces": .bool(hideSleeping), "alwaysShowDefaultBranchWorkspace": .bool(alwaysShowDefaultBranch),
      "hideDefaultBranchWorkspace": .bool(hideDefaultBranch), "hideAutomationGeneratedWorkspaces": .bool(hideAutomationCreated),
      "hideCliCreatedWorkspaces": .bool(hideCliCreated), "hideDetachedHeadWorkspaces": .bool(hideDetachedHead),
      "filterRepoIds": .array(filterRepoIds.map(JSONValue.string)),
      "collapsedGroups": .array(collapsedGroups.sorted().map(JSONValue.string)),
    ]
  }

  /// The `ui.set` fields where `other` differs; only those are sent, so an older host's strict schema and
  /// another client's sibling edits both survive.
  public func changes(to other: WorkspaceView) -> [String: JSONValue] {
    var patch: [String: JSONValue] = [:]
    if groupBy != other.groupBy { patch["groupBy"] = .string(other.groupBy) }
    if sortBy != other.sortBy { patch["sortBy"] = .string(other.sortBy) }
    if projectOrderBy != other.projectOrderBy { patch["projectOrderBy"] = .string(other.projectOrderBy) }
    let flags: [(String, KeyPath<WorkspaceView, Bool>)] = [
      ("hideSleepingWorkspaces", \.hideSleeping),
      ("alwaysShowDefaultBranchWorkspace", \.alwaysShowDefaultBranch),
      ("hideDefaultBranchWorkspace", \.hideDefaultBranch),
      ("hideAutomationGeneratedWorkspaces", \.hideAutomationCreated),
      ("hideCliCreatedWorkspaces", \.hideCliCreated),
      ("hideDetachedHeadWorkspaces", \.hideDetachedHead),
      ("hideWorkspacesFromOtherDevices", \.hideOtherDevices),
    ]
    for (key, path) in flags where self[keyPath: path] != other[keyPath: path] {
      patch[key] = .bool(other[keyPath: path])
    }
    if filterRepoIds != other.filterRepoIds { patch["filterRepoIds"] = .array(other.filterRepoIds.map { .string($0) }) }
    if visibleHostIds != other.visibleHostIds {
      patch["visibleWorkspaceHostIds"] = other.visibleHostIds.map { .array($0.map(JSONValue.string)) } ?? .null
      // A desktop that finds no list reads its old scope, so all, and one alone, are written there too.
      if (other.visibleHostIds?.count ?? 1) == 1 { patch["workspaceHostScope"] = .string(other.visibleHostIds?.first ?? "all") }
    }
    return patch
  }

  /// This view with every filter off, as the desktop's Clear filters leaves it.
  public var cleared: WorkspaceView {
    var view = self
    view.hideSleeping = false
    view.alwaysShowDefaultBranch = true
    view.hideDefaultBranch = false
    view.hideAutomationCreated = false
    view.hideCliCreated = false
    view.hideDetachedHead = false
    view.hideOtherDevices = false
    view.filterRepoIds = []
    view.visibleHostIds = nil
    return view
  }

  public var activeFilterCount: Int {
    [
      hideSleeping, hideSleeping && !alwaysShowDefaultBranch, hideDefaultBranch, hideAutomationCreated, hideCliCreated,
      hideDetachedHead, hideOtherDevices, !filterRepoIds.isEmpty, visibleHostIds != nil,
    ].filter { $0 }.count
  }

  /// Whether a host is among those shown. The list may name hosts that are gone; naming none that is here shows none.
  public func shows(host: String) -> Bool { visibleHostIds?.contains(host) ?? true }

  /// This view with the folds the desktop keeps by plain project or parent also naming them on each of `sources`.
  public func folding(in sources: [String]) -> WorkspaceView {
    var view = self
    for source in sources {
      for key in collapsedGroups {
        if key.hasPrefix("repo:") {
          view.collapsedGroups.insert("repo:" + WorkspacePlan.key(String(key.dropFirst(5)), in: source))
        } else if key.hasPrefix("lineage:") {
          view.collapsedGroups.insert(WorkspacePlan.key(key, in: source))
        }
      }
    }
    return view
  }

  /// Whether the filters keep `row` (workspace-row-filters.ts). Folder workspaces follow only the devices one.
  public func keeps(_ row: Worktree, knownRepoIds: Set<String>) -> Bool {
    if row.isArchived { return false }
    if row.otherClient && (hideOtherDevices || !sharesOtherDevices) { return false }
    if row.isFolderWorkspace { return true }
    if hideDefaultBranch && row.isDefaultBranch { return false }
    if hideAutomationCreated && row.automationCreated { return false }
    if hideCliCreated && row.cliCreated { return false }
    if hideDetachedHead && row.detachedHead { return false }
    let listed = filterRepoIds.filter(knownRepoIds.contains)
    if !listed.isEmpty && !listed.contains(row.repoId) { return false }
    return !hideSleeping || (alwaysShowDefaultBranch && row.isMainWorktree) || !row.isSleeping
  }
}

extension WorkspaceView {
  /// Rows in Sort by order (workspace-list-ordering.ts). A host that stamps its rows decides Agent activity;
  /// an older one is ranked by its saved order, then attention, then Recent.
  public func sorted(_ rows: [Worktree], now: Double = Date().timeIntervalSince1970 * 1000) -> [Worktree] {
    sorted(rows, row: \.self, now: now)
  }

  func sorted<Item>(_ items: [Item], row: (Item) -> Worktree, now: Double) -> [Item] {
    let byStamps = items.contains { row($0).sortedByStamps }
    func label(_ a: Worktree, _ b: Worktree) -> Bool {
      let order = a.displayName.localizedStandardCompare(b.displayName)
      return order == .orderedSame ? a.id < b.id : order == .orderedAscending
    }
    // New workspaces keep a five-minute floor so ambient output can't bury them in Recent.
    func recent(_ row: Worktree) -> Double {
      let last = row.lastActivityAt ?? 0
      guard !byStamps, let created = row.createdAt, now < created + 300_000 else { return last }
      return max(last, created + 300_000)
    }
    func tier(_ row: Worktree) -> Int {
      switch row.smartTier {
      case "needs-you": 0
      case "done" where row.unread: 1
      case "working": 2
      default: 3
      }
    }
    let attention = ["permission": 0, "working": 1, "done": 2, "active": 3, "inactive": 4]
    func status(_ row: Worktree) -> String {
      if row.hasHostSidebarActivity == false { return "inactive" }
      return row.status
    }
    // Negative when a sorts first.
    func smart(_ a: Worktree, _ b: Worktree) -> Double {
      if byStamps {
        let (ta, tb) = (tier(a), tier(b))
        if ta != tb { return Double(ta - tb) }
        if ta < 3, (a.smartAt ?? 0) != (b.smartAt ?? 0) { return (b.smartAt ?? 0) - (a.smartAt ?? 0) }
        return recent(b) - recent(a)
      }
      if a.sortOrder != b.sortOrder { return b.sortOrder - a.sortOrder }
      if a.sortOrder != 0 { return 0 }
      let (sa, sb) = (attention[status(a)] ?? 4, attention[status(b)] ?? 4)
      if sa != sb { return Double(sa - sb) }
      return recent(b) - recent(a)
    }
    func manual(_ row: Worktree) -> Double? { row.manualOrder ?? row.sortOrder }
    return items.map { (item: $0, row: row($0)) }.sorted { left, right in
      let (a, b) = (left.row, right.row)
      switch sortBy {
      case "name":
        return label(a, b)
      case "recent":
        return recent(a) == recent(b) ? label(a, b) : recent(a) > recent(b)
      case "repo":
        let order = a.repo.localizedStandardCompare(b.repo)
        return order == .orderedSame ? label(a, b) : order == .orderedAscending
      case "manual":
        let (ra, rb) = (manual(a), manual(b))
        if ra != rb { return (ra ?? -.infinity) > (rb ?? -.infinity) }
        return label(a, b)
      default:
        let order = smart(a, b)
        return order == 0 ? label(a, b) : order < 0
      }
    }.map(\.item)
  }
}

extension Worktree {
  /// Where the desktop keeps this parent's fold (getWorktreeLineageGroupKey).
  public var lineageGroupKey: String { "lineage:" + (hostId.map { "\($0)|\(id)" } ?? id) }
}

extension HostAPI {
  /// The desktop's `ui` state as sent; `WorkspaceView` reads its part of it.
  func workspaceViewReply() async throws -> JSONValue {
    try await connection.request("ui.get", [:])["ui"] ?? [:]
  }

  /// Folds or unfolds one section, leaving another device's edit to a sibling alone (`ui.setCollapsed`). `sequence`
  /// grows with every change this launch makes, so the host can settle a repeat.
  func setCollapsed(_ collapsed: Bool, group key: String, sequence: Int, all: Set<String>) async throws {
    do {
      _ = try await connection.request(
        "ui.setCollapsed",
        [
          "key": .string(key), "collapsed": .bool(collapsed),
          "opId": ["writer": .string(Self.viewWriter), "seq": .number(Double(sequence))],
        ])
    } catch let error as RPCError where error.isUnsupportedMethod {
      _ = try await connection.request("ui.set", ["collapsedGroups": .array(all.sorted().map(JSONValue.string))])
    }
  }

  private static let viewWriter = "phone-\(UUID().uuidString.lowercased())"

  /// Sends only the fields that changed from `old`.
  public func setWorkspaceView(from old: WorkspaceView, to new: WorkspaceView) async throws {
    let patch = old.changes(to: new)
    guard !patch.isEmpty else { return }
    _ = try await connection.request("ui.set", .object(patch))
  }
}
