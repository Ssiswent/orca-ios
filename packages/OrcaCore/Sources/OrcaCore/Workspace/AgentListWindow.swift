import Foundation

/// How much of each section reaches the screen before the user asks for more (mobile/src/agents/agent-list-window.ts).
public struct AgentListPaging: Sendable, Equatable {
  /// One tap's worth of rows.
  public static let page = 25
  static let sectionFirst = 10
  static let groupFirst = 5
  static let openGroups = 3
  static let groupsPerPage = 20

  private var shown: [String: Int] = [:]
  private var workersShown: [String: Int] = [:]
  private var groupsShown = AgentListPaging.groupsPerPage
  /// The groups a grouped view opens with, latched at its first data so live reordering moves none.
  private var openByDefault: Set<String>?

  public init() {}

  /// Starts the counts over for another view; `keepsGroups` when only the search text changed.
  public mutating func reset(keepsGroups: Bool) {
    let groups = openByDefault
    self = AgentListPaging()
    if keepsGroups { openByDefault = groups }
  }

  public mutating func showMore(_ section: AgentListWindow.Section) {
    shown[section.id] = section.shown + Self.page
  }

  public mutating func showMoreGroups() { groupsShown += Self.groupsPerPage }

  public mutating func showMoreWorkers(of rowId: String) {
    workersShown[rowId, default: Self.page] += Self.page
  }

  /// A section the user opens shows at least a page, never the preview it was cut to.
  public mutating func opened(_ sectionId: String) {
    shown[sectionId] = max(shown[sectionId] ?? 0, Self.page)
  }

  public mutating func window(
    _ sections: [AgentListSection], groupBy: AgentListView.GroupBy, searching: Bool, disclosure: [String: Bool]
  ) -> AgentListWindow {
    let grouped = groupBy != .status && !searching
    if grouped, openByDefault == nil, !sections.isEmpty {
      openByDefault = Set(sections.prefix(Self.openGroups).map(\.id))
    }
    let listed = grouped ? Array(sections.prefix(groupsShown)) : sections
    return AgentListWindow(
      sections: listed.map { slice($0, groupBy: groupBy, grouped: grouped, disclosure: disclosure) },
      groupsRemaining: sections.count - listed.count)
  }

  private func slice(
    _ section: AgentListSection, groupBy: AgentListView.GroupBy, grouped: Bool, disclosure: [String: Bool]
  ) -> AgentListWindow.Section {
    var opensItself = section.kind != .status(.idle)
    var first: Int
    if grouped {
      opensItself = openByDefault?.contains(section.id) == true
      first = opensItself ? Self.groupFirst : Self.page
    } else {
      switch section.kind {
      case .status(.needsYou), .status(.idle), .search: first = Self.page
      default: first = Self.sectionFirst
      }
    }
    let foldable = section.kind != .search && !section.rows.isEmpty
    let key = section.id == AgentListState.Group.idle.rawValue
      ? "agents:idle:\(groupBy.rawValue)" : "agents:section:\(groupBy.rawValue):\(section.id)"
    let open = !foldable || disclosure[key] ?? opensItself
    let count = open ? min(section.rows.count, shown[section.id] ?? first) : 0
    var items: [AgentListWindow.Item] = []
    for row in section.rows.prefix(count) {
      let workersOpen = !row.workers.isEmpty && disclosure[Self.workersKey(row.id)] == true
      items.append(.row(row, under: nil, workersOpen: row.workers.isEmpty ? nil : workersOpen))
      guard workersOpen else { continue }
      let limit = workersShown[row.id] ?? Self.page
      items += row.workers.prefix(limit).map { .row($0, under: row.id, workersOpen: nil) }
      if row.workers.count > limit { items.append(.moreWorkers(of: row.id, remaining: row.workers.count - limit)) }
    }
    return AgentListWindow.Section(
      section: section, open: open, needsYou: grouped ? section.rows.count { $0.needsYou } : 0, items: items, shown: count,
      disclosureKey: foldable ? key : nil)
  }

  public static func workersKey(_ rowId: String) -> String { "agents:workers:\(rowId)" }
}

public struct AgentListWindow: Sendable {
  public enum Item: Sendable {
    /// `workersOpen` is nil on a row without workers.
    case row(AgentListRow, under: String?, workersOpen: Bool?)
    case moreWorkers(of: String, remaining: Int)
  }

  public struct Section: Sendable, Identifiable {
    public var id: String { section.id }
    public var section: AgentListSection
    public var open: Bool
    /// Rows that need the user, in a group whose title doesn't say so.
    public var needsYou: Int
    public var items: [Item]
    /// Top-level rows shown.
    public var shown: Int
    /// Where a header tap keeps its choice; nil for a header with nothing to fold.
    public var disclosureKey: String?

    /// Top-level rows still behind "Show more".
    public var remaining: Int { open ? section.rows.count - shown : 0 }
  }

  public var sections: [Section] = []
  public var groupsRemaining = 0

  public init() {}

  init(sections: [Section], groupsRemaining: Int) {
    self.sections = sections
    self.groupsRemaining = groupsRemaining
  }
}
