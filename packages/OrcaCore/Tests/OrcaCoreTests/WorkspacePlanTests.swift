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
}
