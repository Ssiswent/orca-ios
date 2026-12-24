import Foundation
import Testing

@testable import OrcaCore

@Suite struct WorkspacePlanTests {
  private let now = 1_000_000_000_000.0

  private func row(_ id: String, repo: String = "r", _ extra: [String: JSONValue] = [:]) -> Worktree {
    var json: [String: JSONValue] = [
      "worktreeId": .string(id), "repoId": .string(repo), "repo": .string(repo), "displayName": .string(id), "status": "inactive",
      "lastActivityAt": .number(now - 1_000),
    ]
    json.merge(extra) { $1 }
    return Worktree(.object(json))!
  }

  private var view: WorkspaceView {
    var view = WorkspaceView()
    view.sortBy = "name"
    return view
  }

  private func plan(_ sources: [WorkspacePlan.Source], _ view: WorkspaceView, searching: Bool = false, computers: Bool = false)
    -> [(String, [String])]
  {
    WorkspacePlan(sources, view: view, searching: searching, groupBySource: computers, now: now).sections
      .map { ($0.id, $0.rows.map(\.id)) }
  }

  @Test func keepsTheSameProjectOnTwoComputersApart() {
    let sources = [
      WorkspacePlan.Source(id: "a", rows: [row("b", ["isMainWorktree": true]), row("a"), row("p", ["isPinned": true])]),
      WorkspacePlan.Source(id: "b", rows: [row("a")]),
    ]
    let byProject = plan(sources, view)
    #expect(byProject.map(\.0) == ["pinned", "repo:a|r", "repo:b|r"])
    #expect(byProject.map(\.1) == [["a|p"], ["a|b", "a|a"], ["b|a"]])
    #expect(plan(sources, view, computers: true).map(\.0) == ["computer:a", "computer:b"])
    var flat = view
    flat.groupBy = "none"
    #expect(plan(sources, flat).last?.1 == ["a|a", "b|a", "a|b"])
  }

  @Test func aParentStandsWhereTheLatestOfItsFamilyDoes() {
    func at(_ minutes: Double, _ parent: String? = nil) -> [String: JSONValue] {
      var json: [String: JSONValue] = ["lastActivityAt": .number(now - minutes * 60_000)]
      if let parent { json["parentWorktreeId"] = .string(parent) }
      return json
    }
    let rows = [
      row("main", at(500).merging(["isMainWorktree": true]) { $1 }), row("quiet", at(30)), row("parent", at(900)),
      row("early", at(60, "parent")), row("busy", at(1, "parent")), row("elsewhere", repo: "s", at(2)),
    ]
    var recent = view
    recent.sortBy = "recent"
    #expect(plan([.init(rows: rows)], recent).map(\.1) == [["parent", "busy", "early", "quiet", "main"], ["elsewhere"]])
    let flat = WorkspacePlan([.init(rows: rows)], view: view, flat: true, now: now).sections
    #expect(flat.map(\.id) == ["all"])
    #expect(flat[0].rows.map(\.id) == ["busy", "elsewhere", "quiet", "early", "main", "parent"])
    #expect(flat[0].rows.allSatisfy { $0.depth == 0 && $0.childCount == 0 })
    // By name a family stays where its parent's name puts it.
    #expect(plan([.init(rows: rows)], view)[0].1 == ["main", "parent", "busy", "early", "quiet"])
  }

  @Test func foldsWhatTheUserAndTheClockFolded() {
    let old: [String: JSONValue] = ["lastActivityAt": .number(now - 3 * 86_400_000)]
    let rows = [row("parent"), row("child", ["parentWorktreeId": "parent"]), row("old", old), row("older", old)]
    var folded = view
    folded.collapsedGroups = ["lineage:parent"]
    let section = WorkspacePlan([.init(rows: rows)], view: folded, now: now).sections[0]
    #expect(section.rows.map(\.id) == ["parent"])
    #expect(section.rows[0].childCount == 1 && section.rows[0].childrenCollapsed)
    #expect(section.foldedCount == 2 && section.folded.map(\.id) == ["old", "older"])

    folded.collapsedGroups = ["repo:r"]
    #expect(plan([.init(rows: rows)], folded)[0].1.isEmpty)
    #expect(plan([.init(rows: rows)], folded, searching: true)[0].1 == ["old", "older", "parent", "child"])
  }

  @Test func homeViewFiltersByComputerAndProjectAndIsKept() {
    var home = HomeWorkspaceView()
    home.view.filterRepoIds = ["a|r"]
    home.view.hideDetachedHead = true
    home.groupByComputer = true
    home.visibleComputers = ["a"]
    let sources = [
      WorkspacePlan.Source(id: "a", rows: [row("x"), row("y", repo: "s")]), WorkspacePlan.Source(id: "b", rows: [row("z")]),
    ]
    #expect(home.kept(sources).map { $0.rows.map(\.id) } == [["x"], []])
    #expect(home.shown(of: ["a", "b"]) == ["a"])
    #expect(home.activeFilterCount(of: ["a", "b"]) == 3)
    // A computer that was unpaired since hides nothing.
    #expect(home.shown(of: ["b", "c"]) == ["b", "c"])
    #expect(HomeWorkspaceView(stored: home.stored) == home)
  }

  private func repo(_ id: String, group: String? = nil, hidden: Bool = false) -> Repo {
    var json: [String: JSONValue] = ["id": .string(id), "displayName": .string(id)]
    if let group { json["projectGroupId"] = .string(group) }
    if hidden { json["hiddenAt"] = 5 }
    return Repo(.object(json))!
  }

  private func group(_ id: String, in parent: String? = nil, order: Double = 0) -> ProjectGroup {
    ProjectGroup(["id": .string(id), "name": .string("Group \(id)"), "parentGroupId": parent.map(JSONValue.string) ?? .null, "tabOrder": .number(order)])!
  }

  @Test func serversProjectsFollowTheDesktopsGroupsAndShareItsFolds() {
    let desktop = WorkspacePlan.Source(
      rows: [row("1", repo: "a"), row("2", repo: "b")], repos: [repo("a"), repo("b", group: "g1")], groups: [group("g1")])
    let server = WorkspacePlan.Source(id: "runtime:s", rows: [row("1", repo: "a"), row("3", repo: "c")])
    #expect(plan([desktop, server], view).map(\.0) == ["project-group:g1", "repo:b", "repo:a", "repo:runtime:s|a", "repo:runtime:s|c"])
    var folded = view
    folded.collapsedGroups = ["repo:c"]
    #expect(plan([desktop, server], folded.folding(in: ["runtime:s"])).last?.1 == [])
  }

  @Test func chosenHostsAreWrittenAsTheDesktopKeepsThem() {
    var one = view
    one.visibleHostIds = ["local"]
    #expect(view.changes(to: one) == ["visibleWorkspaceHostIds": ["local"], "workspaceHostScope": "local"])
    #expect(one.changes(to: view) == ["visibleWorkspaceHostIds": .null, "workspaceHostScope": "all"])
    #expect(!one.shows(host: "runtime:s") && view.shows(host: "runtime:s"))
  }

  @Test func projectsNestUnderTheirGroupsAndAFoldTakesAllBelow() {
    let folder = row("f", repo: "folder-workspace:g1", ["workspaceKind": "folder-workspace"])
    let source = WorkspacePlan.Source(
      rows: [row("1", repo: "a"), row("2", repo: "b"), row("3", repo: "c"), folder],
      repos: [repo("a"), repo("b", group: "g1"), repo("c", group: "g2")],
      groups: [group("g2", in: "g1"), group("g1"), group("empty", order: 1)])
    func sections(_ view: WorkspaceView, _ source: WorkspacePlan.Source, searching: Bool = false) -> [String] {
      WorkspacePlan([source], view: view, searching: searching, now: now).sections
        .map { "\($0.depth) \($0.id) \($0.group?.count ?? -1) \($0.rows.map(\.id).joined())" }
    }
    let all = [
      "0 project-group:g1 3 f", "1 repo:b -1 2", "1 project-group:g2 1 ", "2 repo:c -1 3", "0 project-group:empty 0 ", "0 repo:a -1 1",
    ]
    #expect(sections(view, source) == all)
    var folded = view
    folded.collapsedGroups = ["project-group:g1"]
    #expect(sections(folded, source) == ["0 project-group:g1 3 ", all[4], all[5]])
    // A search opens folds and drops what it left empty.
    #expect(sections(folded, source, searching: true) == all.filter { !$0.contains("empty") })
    #expect(source.matching("group g2").map(\.id) == ["3"])
    #expect(Set(source.matching("Group g1").map(\.id)) == ["2", "3", "f"])
  }

  @Test func hiddenProjectsAndGroupsOfThemStayOff() {
    let source = WorkspacePlan.Source(
      rows: [row("1", repo: "a"), row("2", repo: "b", ["isPinned": true])], repos: [repo("a"), repo("b", group: "g", hidden: true)],
      groups: [group("g")])
    #expect(plan([source], view).map(\.0) == ["repo:a"])
  }
}
