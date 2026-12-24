import Foundation

/// How the desktop's Agents list shows an agent, in its rank order (shared/agent-status/presentation/agent-list-status.ts).
public enum AgentListState: String, Sendable, CaseIterable {
  case waiting, blocked, permission, failed, unconfirmed, working, monitoring, interrupted, unverifiable, done, idle

  /// The status sections, in order.
  public enum Group: String, Sendable, CaseIterable { case needsYou = "needs-you", failed, working, done, idle }

  public var group: Group {
    switch self {
    case .waiting, .blocked, .permission: .needsYou
    case .failed, .unconfirmed: .failed
    case .working, .monitoring: .working
    case .interrupted, .unverifiable, .done: .done
    case .idle: .idle
    }
  }

  /// Every finished state ranks alike, so a section cut short shows the agent that just finished.
  var rank: Int {
    Self.allCases.firstIndex(of: group == .done ? .done : self)!
  }
}

extension Worktree.Agent {
  /// The host's verdict, else what the row's own state says at `now` (agent-row-display.ts agentDotState).
  public func listedState(now: Double) -> AgentListState {
    if listed == true, let listState, let state = AgentListState(rawValue: listState) { return state }
    if let mark = verdictMark { return mark }
    if state == "done" { return .done }
    guard isFresh(now: now) else { return hasLivePty && !restoredUnconfirmed ? .unverifiable : .idle }
    switch state {
    case "working": return isMonitoring ? .monitoring : .working
    case "blocked": return .blocked
    case "waiting": return .waiting
    default: return .idle
    }
  }

  /// How the agent's own turn ended, which leads even while its subagents keep the row working.
  private var verdictMark: AgentListState? {
    guard mainState == nil || mainState == "done" else { return nil }
    switch mainOutcome {
    case "failure", "interruption": return .failed
    case "cancellation", "superseded": return state == "done" ? .interrupted : nil
    case "unconfirmed": return state == "done" ? .unconfirmed : nil
    case nil: return state == "done" && interrupted ? .interrupted : nil
    default: return nil
    }
  }

  var listedAt: Double {
    if let listSortAt, listed == true { return listSortAt }
    if state != "done", verdictMark == .failed, let mainStartedAt { return mainStartedAt }
    return stateStartedAt ?? updatedAt ?? 0
  }

  /// The end of what a read or clear covers: a session boundary can come after the last event.
  var activityThrough: Double { max(listedAt, stateStartedAt ?? 0) }

  /// Its conversation's name, else its task, else what it was asked.
  public func listName(typeLabel: String) -> String {
    [conversationName, displayName, taskTitle, AgentRowText.promptLabel(prompt)]
      .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? typeLabel
  }
}

/// One desktop's agents as the list reads them.
public struct AgentListHost: Sendable {
  public struct Computer: Sendable, Equatable {
    public var id: UUID
    public var name: String

    public init(id: UUID, name: String) {
      self.id = id
      self.name = name
    }
  }

  public var id: UUID
  public var name: String
  public var connected: Bool
  /// The rows were read on this connection; otherwise they are what the agents last were.
  public var live: Bool
  public var seenAt: Date?
  public var worktrees: [Worktree]
  /// For a server, the computer it is behind: its agents are listed under that one.
  public var computer: Computer?

  public init(
    id: UUID, name: String, connected: Bool, live: Bool, seenAt: Date?, worktrees: [Worktree], computer: Computer? = nil
  ) {
    self.id = id
    self.name = name
    self.connected = connected
    self.live = connected && live
    self.seenAt = seenAt
    self.worktrees = worktrees
    self.computer = computer
  }

  static func place(_ name: String, behind computer: Computer?, namingComputer: Bool) -> String? {
    let names = [computer == nil ? nil : name, namingComputer ? computer?.name ?? name : nil].compactMap { $0 }
    return names.isEmpty ? nil : names.joined(separator: " · ")
  }
}

/// A read or clear the phone asked for, shown until the desktop's next list carries it.
public struct AgentActivityChange: Sendable, Equatable {
  public enum Kind: Sendable, Equatable { case read, unread, cleared }
  public var kind: Kind
  public var through: Double

  public init(kind: Kind, through: Double) {
    self.kind = kind
    self.through = through
  }

  /// A turn newer than the write, or one the host won't clear, is shown as the host has it.
  func applies(to agent: Worktree.Agent) -> Bool {
    agent.listed == true && agent.activityThrough <= through && (kind != .cleared || agent.clearable)
  }
}

public struct AgentListRow: Sendable, Equatable, Identifiable {
  public var id: String { "\(hostId.uuidString):\(agent.paneKey)" }
  public var hostId: UUID
  public var hostName: String
  /// The computer its server is behind; nil when it runs on the computer itself.
  public var computer: AgentListHost.Computer? = nil
  public var worktreeId: String
  public var workspaceName: String
  public var branch: String
  public var repoId: String
  public var repo: String
  public var agent: Worktree.Agent
  public var typeLabel: String
  public var title: String
  /// The title names a forked chat, drawn after the fork mark.
  public var forked: Bool
  public var state: AgentListState
  /// Epoch milliseconds.
  public var timeAt: Double
  /// A copy from a read the desktop no longer backs: it claims no state.
  public var stale: Bool
  /// Its desktop isn't connected, so the row can't open.
  public var offline: Bool
  /// nil when the host gave no read verdict, so the phone claims nothing.
  public var unread: Bool?
  public var clearable: Bool
  public var depth: Int
  /// Everything under it, in tree order.
  public var workers: [AgentListRow]

  /// The paired computer it is listed under.
  public var computerId: UUID { computer?.id ?? hostId }

  /// The server it runs on, always, and its computer once a list holds more than one.
  public func host(namingComputer: Bool) -> String? {
    AgentListHost.place(hostName, behind: computer, namingComputer: namingComputer)
  }

  public var needsYou: Bool { !stale && state.group == .needsYou }
  public var activityThrough: Double { max(timeAt, agent.activityThrough) }

  /// The row on its own, away from its coordinator.
  public var alone: AgentListRow {
    var row = self
    row.depth = 0
    row.workers = []
    return row
  }

  func matches(_ words: [String]) -> Bool {
    let fields = [
      title, agent.listName(typeLabel: typeLabel), workspaceName, branch, repo, typeLabel, agent.prompt, agent.lastAssistantMessage ?? "",
    ]
    return words.allSatisfy { word in fields.contains { $0.localizedStandardContains(word) } }
  }

  public static func precedes(_ a: AgentListRow, _ b: AgentListRow) -> Bool {
    if a.state.rank != b.state.rank { return a.state.rank < b.state.rank }
    if a.timeAt != b.timeAt { return a.timeAt > b.timeAt }
    return a.id < b.id
  }
}

/// How the Agents list is grouped and filtered on this phone (mobile/src/agents/agent-list-model.ts).
public struct AgentListView: Sendable, Equatable, Codable {
  public enum GroupBy: String, Sendable, Codable, CaseIterable { case status, workspace, project, agent, desktop }

  public var groupBy = GroupBy.status
  public var showWorkers = true
  public var unreadOnly = false

  public init() {}
}

public struct AgentListSection: Sendable, Identifiable {
  public enum Kind: Sendable, Equatable {
    case status(AgentListState.Group)
    case workspace, project, agent, desktop, search
  }

  public var id: String
  public var kind: Kind
  /// The workspace, project, agent or computer the section is for; empty for a status.
  public var title = ""
  public var hostName: String?
  public var rows: [AgentListRow]
  /// Its computer's rows are last seen rather than live.
  public var lastSeen: (offline: Bool, at: Date?)?
  /// The header names the workspace, so each row's footer names its agent instead.
  public var footerNamesAgent = false
  public var namesDesktop = false
}

/// The Agents tab's rows and sections (mobile/src/agents/agent-list-rows.ts, agent-list-model.ts).
public struct AgentList: Sendable {
  public private(set) var sections: [AgentListSection] = []
  /// Some desktop was read; without one an empty list says nothing about running agents.
  public private(set) var anyLive = false

  struct HostRows {
    var host: AgentListHost
    var roots: [AgentListRow]
  }

  /// Every listed agent, each once, whatever its section shows.
  public var rows: [AgentListRow] {
    var seen: Set<String> = []
    return sections.flatMap(\.rows).flatMap(Self.withWorkers).filter { seen.insert($0.id).inserted }
  }

  /// Every agent of a desktop, workers included, each on its own.
  public static func agents(
    of host: AgentListHost, now: Double, pending: [String: AgentActivityChange], typeLabel: (String?) -> String
  ) -> [AgentListRow] {
    read(host, now: now, pending: pending, typeLabel: typeLabel).roots.flatMap(withWorkers).map(\.alone)
  }

  static func withWorkers(_ row: AgentListRow) -> [AgentListRow] { [row] + row.workers }

  /// A desktop's agents, workers under the coordinator the desktop files them with.
  static func read(
    _ host: AgentListHost, now: Double, pending: [String: AgentActivityChange], typeLabel: (String?) -> String
  ) -> HostRows {
    var placed: [String: Worktree] = [:]
    var agents: [Worktree.Agent] = []
    for worktree in host.worktrees where !worktree.isArchived {
      for agent in worktree.agents where agent.listed != false && placed[agent.paneKey] == nil {
        let change = pending["\(host.id.uuidString):\(agent.paneKey)"]
        // A cleared coordinator's workers stay, as rows of their own.
        if let change, change.kind == .cleared, change.applies(to: agent) { continue }
        placed[agent.paneKey] = worktree
        agents.append(agent)
      }
    }
    func rows(_ branch: AgentBranch<Worktree.Agent>, depth: Int) -> [AgentListRow] {
      let agent = branch.entry
      guard let worktree = placed[agent.paneKey] else { return [] }
      let label = typeLabel(agent.agentType)
      let listTitle = agent.listed == true ? agent.listTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" : ""
      let title = listTitle.isEmpty ? agent.listName(typeLabel: label) : listTitle
      let state = host.live ? agent.listedState(now: now) : .idle
      let change = pending["\(host.id.uuidString):\(agent.paneKey)"].flatMap { $0.applies(to: agent) ? $0.kind : nil }
      let workers = branch.children.flatMap { rows($0, depth: depth + 1) }
      var row = AgentListRow(
        hostId: host.id, hostName: host.name, computer: host.computer, worktreeId: worktree.id, workspaceName: worktree.title, branch: worktree.branch,
        repoId: worktree.repoId, repo: worktree.repo, agent: agent, typeLabel: label, title: title,
        forked: agent.conversationForked
          && title == agent.conversationName?.trimmingCharacters(in: .whitespacesAndNewlines),
        state: state, timeAt: agent.listedAt, stale: !host.live, offline: !host.connected,
        unread: host.live && agent.unread != nil ? change.map { $0 == .unread } ?? agent.unread : nil,
        clearable: host.live && agent.clearable && state.group != .needsYou, depth: depth, workers: [])
      guard depth == 0 else { return [row] + workers }
      row.workers = workers
      return [row]
    }
    return HostRows(host: host, roots: Worktree.Agent.lineage(agents, forAgentsTab: true).flatMap { rows($0, depth: 0) })
  }

  /// A server's agents join those of the computer it is behind.
  private static func byComputer(_ hosts: [HostRows]) -> [HostRows] {
    var computers = hosts.filter { $0.host.computer == nil }
    for server in hosts {
      guard let computer = server.host.computer, let index = computers.firstIndex(where: { $0.host.id == computer.id }) else { continue }
      computers[index].roots += server.roots
    }
    return computers
  }

  /// Agents waiting on the user, workers included: the tab's badge.
  public static func needingYou(hosts: [AgentListHost], now: Double) -> Int {
    hosts.filter(\.live).reduce(0) { sum, host in
      sum + read(host, now: now, pending: [:]) { $0 ?? "" }.roots.flatMap(withWorkers).count { $0.needsYou }
    }
  }

  public init(
    hosts: [AgentListHost], view: AgentListView, query: String, now: Double, pending: [String: AgentActivityChange] = [:],
    typeLabel: (String?) -> String
  ) {
    let hosts = Self.byComputer(hosts.map { Self.read($0, now: now, pending: pending, typeLabel: typeLabel) })
    anyLive = hosts.contains { $0.host.live }
    // Being paired isn't enough: with one computer's agents listed, its name on every row says nothing.
    let namesDesktop = hosts.count { !$0.roots.isEmpty } > 1
    let words = query.split(whereSeparator: \.isWhitespace).map(String.init)

    func shown(_ row: AgentListRow) -> Bool {
      // Rows without a verdict stay: hiding them would claim they were read.
      !view.unreadOnly || row.unread == true || (row.unread == nil && row.agent.listed != true)
        || row.workers.contains { $0.unread == true }
    }
    func topLevel(_ host: HostRows, flat: Bool = false) -> [AgentListRow] {
      let every = host.roots.flatMap(Self.withWorkers)
      if !words.isEmpty { return every.filter { $0.matches(words) }.map(\.alone).filter(shown) }
      if !view.showWorkers {
        return every.filter { $0.agent.listed == true ? !$0.agent.foldedChild : $0.depth == 0 || $0.needsYou }
          .map(\.alone).filter(shown)
      }
      if flat { return every.map(\.alone).filter(shown) }
      // A worker that needs the user can't hide inside a folded coordinator.
      return (host.roots + host.roots.flatMap { $0.workers.filter(\.needsYou).map(\.alone) }).filter(shown)
    }
    func desktopSection(_ host: HostRows) -> AgentListSection {
      AgentListSection(
        id: host.host.id.uuidString, kind: .desktop, title: host.host.name,
        rows: topLevel(host).sorted(by: AgentListRow.precedes),
        lastSeen: host.host.live ? nil : (!host.host.connected, host.host.seenAt))
    }

    if !words.isEmpty {
      let rows = hosts.flatMap { topLevel($0) }.sorted(by: AgentListRow.precedes)
      if !rows.isEmpty { sections = [.init(id: "search", kind: .search, rows: rows, namesDesktop: namesDesktop)] }
      return
    }
    switch view.groupBy {
    case .desktop:
      // An offline computer keeps its header, so its absence reads as offline rather than idle.
      sections = hosts.map(desktopSection).filter { !$0.rows.isEmpty || $0.lastSeen != nil }
    case .status:
      let live = hosts.filter(\.host.live).flatMap { topLevel($0, flat: true) }.sorted(by: AgentListRow.precedes)
      sections = AgentListState.Group.allCases.compactMap { group in
        let rows = live.filter { $0.state.group == group }
        return rows.isEmpty ? nil : .init(id: group.rawValue, kind: .status(group), rows: rows, namesDesktop: namesDesktop)
      }
      // Last-seen rows claim no status, so they stay under their computer.
      sections += hosts.filter { !$0.host.live }.map(desktopSection).filter { !$0.rows.isEmpty }
    case .workspace, .project, .agent:
      let groupBy = view.groupBy
      let groups = Dictionary(grouping: hosts.flatMap { topLevel($0) }) { row in
        switch groupBy {
        case .workspace: "\(row.hostId.uuidString):\(row.worktreeId)"
        case .project: "\(row.hostId.uuidString):\(row.repo)"
        default: row.typeLabel
        }
      }
      sections = groups.map { key, rows in
        (key: key, urgent: rows.contains(where: \.needsYou), latest: rows.map(\.timeAt).max() ?? 0, rows: rows)
      }
      .sorted { a, b in
        if a.urgent != b.urgent { return a.urgent }
        return a.latest != b.latest ? a.latest > b.latest : a.key < b.key
      }
      .map { group in
        let first = group.rows[0]
        var section = AgentListSection(
          id: group.key, kind: .agent, title: first.typeLabel, rows: group.rows.sorted(by: AgentListRow.precedes),
          namesDesktop: namesDesktop)
        guard groupBy != .agent else { return section }
        section.kind = groupBy == .workspace ? .workspace : .project
        section.title = groupBy == .workspace ? first.workspaceName : first.repo
        section.hostName = first.host(namingComputer: namesDesktop)
        section.footerNamesAgent = groupBy == .workspace
        section.namesDesktop = false
        return section
      }
    }
  }
}
