import Foundation
import Testing

@testable import OrcaCore

@Suite struct AgentListTests {
  private let host = UUID()
  private let now = 10_000_000.0

  private func agent(_ key: String, _ state: String, listed: [String: JSONValue]? = [:], _ fields: [String: JSONValue] = [:]) -> JSONValue {
    var json: [String: JSONValue] = [
      "paneKey": .string(key), "state": .string(state), "prompt": "", "stateStartedAt": 1, "updatedAt": .number(now),
      "agentType": "claude",
    ]
    if let listed {
      var verdict: [String: JSONValue] = [
        "listed": true, "title": .string(key), "status": .string(state), "sortAt": 1, "unread": false, "clearable": .bool(state == "done"),
      ]
      verdict.merge(listed) { $1 }
      json["activity"] = .object(verdict)
    }
    return .object(json.merging(fields) { $1 })
  }

  private func hosted(_ agents: [JSONValue], id: UUID? = nil, live: Bool = true, workspace: String = "w") -> AgentListHost {
    let worktree = Worktree(["worktreeId": .string(workspace), "repoId": "r", "repo": "orca", "displayName": .string(workspace), "agents": .array(agents)])!
    return AgentListHost(id: id ?? host, name: "Mac", connected: live, live: live, seenAt: nil, worktrees: [worktree])
  }

  private func list(
    _ hosts: [AgentListHost], _ view: AgentListView = AgentListView(), query: String = "", pending: [String: AgentActivityChange] = [:]
  ) -> AgentList {
    AgentList(hosts: hosts, view: view, query: query, now: now, pending: pending) { $0 ?? "Agent" }
  }

  private func titles(_ section: AgentListSection) -> [String] { section.rows.map(\.title) }

  @Test func groupsByStatusWithTheNewestFinishedFirst() {
    let sections = list([
      hosted([
        agent("old", "interrupted", listed: ["sortAt": 1]), agent("new", "done", listed: ["sortAt": 9]),
        agent("asks", "waiting"), agent("broke", "failed"), agent("runs", "monitoring"), agent("quiet", "idle"),
        agent("hidden", "done", listed: ["listed": false]),
      ])
    ]).sections
    #expect(sections.map(\.id) == ["needs-you", "failed", "working", "done", "idle"])
    #expect(titles(sections[3]) == ["new", "old"])
  }

  @Test func aServersAgentsAreListedUnderItsComputer() {
    var server = hosted([agent("there", "waiting")], id: UUID())
    server.name = "Studio"
    server.computer = .init(id: host, name: "Mac")
    var view = AgentListView()
    view.groupBy = .desktop
    let sections = list([hosted([agent("here", "working")]), server], view).sections
    #expect(sections.map(\.title) == ["Mac"])
    #expect(titles(sections[0]) == ["there", "here"])
    // One computer, so its name says nothing; the server's does.
    #expect(list([hosted([agent("here", "working")]), server]).sections.map(\.namesDesktop) == [false, false])
    #expect(sections[0].rows.map { $0.host(namingComputer: false) } == ["Studio", nil])
  }

  @Test func readsAStateWithoutAVerdict() {
    func state(_ state: String, _ fields: [String: JSONValue] = [:]) -> AgentListState {
      list([hosted([agent("a", state, listed: nil, fields)])]).rows[0].state
    }
    #expect(state("working") == .working)
    #expect(state("working", ["workingMode": "monitoring"]) == .monitoring)
    #expect(state("working", ["updatedAt": 1]) == .idle)
    #expect(state("working", ["updatedAt": 1, "hasLivePty": true]) == .unverifiable)
    #expect(state("working", ["updatedAt": 1, "structuredHostOwned": true]) == .working)
    #expect(state("done", ["interrupted": true]) == .interrupted)
    #expect(state("working", ["mainAgent": ["state": "done", "outcome": "failure"]]) == .failed)
    #expect(state("done", ["mainAgent": ["state": "done", "outcome": "unconfirmed"]]) == .unconfirmed)
  }

  @Test func keepsAWorkerThatNeedsYouOutOfItsFoldedCoordinator() {
    let agents = [
      agent("lead", "working"), agent("asks", "waiting", listed: ["childOf": "lead"]),
      agent("done", "done", listed: ["childOf": "lead", "foldedChild": true]),
    ]
    var view = AgentListView()
    view.groupBy = .workspace
    let rows = list([hosted(agents)], view).sections[0].rows
    #expect(rows.map(\.title) == ["asks", "lead"])
    #expect(rows[1].workers.map(\.title) == ["asks", "done"])
    view.showWorkers = false
    #expect(list([hosted(agents)], view).sections[0].rows.map(\.title) == ["asks", "lead"])
    #expect(list([hosted(agents)]).rows.count == 3)
  }

  @Test func filtersUnreadButKeepsRowsWithoutAVerdict() {
    var view = AgentListView()
    view.unreadOnly = true
    let rows = list([hosted([agent("read", "done"), agent("new", "done", listed: ["unread": true]), agent("silent", "done", listed: nil, ["taskTitle": "silent"])])], view)
    #expect(Set(rows.rows.map(\.title)) == ["new", "silent"])
  }

  @Test func offlineRowsClaimNoStateAndStayUnderTheirComputer() {
    let other = UUID()
    let result = list([hosted([agent("live", "waiting")]), hosted([agent("seen", "waiting", listed: ["unread": true])], id: other, live: false)])
    #expect(result.sections.map(\.id) == ["needs-you", other.uuidString])
    let seen = result.sections[1].rows[0]
    #expect(seen.state == .idle && seen.unread == nil && !seen.needsYou && !seen.clearable)
    #expect(result.sections[1].lastSeen?.offline == true)
    #expect(AgentList.needingYou(hosts: [hosted([agent("seen", "waiting")], live: false)], now: now) == 0)
  }

  @Test func showsAWriteUntilANewerTurn() {
    let done = agent("a", "done", listed: ["unread": true, "sortAt": 5])
    let id = "\(host.uuidString):a"
    #expect(list([hosted([done])], pending: [id: .init(kind: .read, through: 5)]).rows[0].unread == false)
    #expect(list([hosted([done])], pending: [id: .init(kind: .read, through: 4)]).rows[0].unread == true)
    #expect(list([hosted([done])], pending: [id: .init(kind: .cleared, through: 5)]).rows.isEmpty)
    let working = agent("a", "working", listed: ["sortAt": 5])
    #expect(list([hosted([working])], pending: [id: .init(kind: .cleared, through: 5)]).rows.count == 1)
  }

  @Test func searchesEveryRowFlat() {
    let agents = [agent("lead", "working"), agent("fix login", "done", listed: ["childOf": "lead"])]
    let sections = list([hosted(agents)], query: "LOGIN fix").sections
    #expect(sections.map(\.id) == ["search"])
    #expect(titles(sections[0]) == ["fix login"])
    #expect(list([hosted(agents)], query: "nothing").sections.isEmpty)
  }

  @Test func cutsSectionsAndPagesThem() {
    let result = list([hosted((0..<40).map { agent("a\($0)", "done", listed: ["sortAt": .number(Double($0))]) })])
    var paging = AgentListPaging()
    var section = paging.window(result.sections, groupBy: .status, searching: false, disclosure: [:]).sections[0]
    #expect(section.shown == 10 && section.remaining == 30)
    paging.showMore(section)
    section = paging.window(result.sections, groupBy: .status, searching: false, disclosure: [:]).sections[0]
    #expect(section.shown == 35 && section.remaining == 5)
    let closed = paging.window(result.sections, groupBy: .status, searching: false, disclosure: [section.disclosureKey!: false])
    #expect(!closed.sections[0].open && closed.sections[0].items.isEmpty && closed.sections[0].remaining == 0)
  }

  @Test func groupedViewsOpenTheFirstThreeGroupsAndKeepThem() {
    let hosts = (0..<5).map { index in
      hosted((0..<6).map { agent("\(index)-\($0)", "done", listed: ["sortAt": .number(Double(100 - index))]) }, id: UUID(), workspace: "w\(index)")
    }
    var view = AgentListView()
    view.groupBy = .workspace
    var paging = AgentListPaging()
    let window = paging.window(list(hosts, view).sections, groupBy: .workspace, searching: false, disclosure: [:])
    #expect(window.sections.map(\.open) == [true, true, true, false, false])
    #expect(window.sections[0].shown == 5)
    let reversed = Array(list(hosts, view).sections.reversed())
    #expect(paging.window(reversed, groupBy: .workspace, searching: false, disclosure: [:]).sections.map(\.open) == [false, false, true, true, true])
  }

  @Test func sendsOneCutoffPerRequest() {
    let rows = list([hosted([agent("a", "done", listed: ["sortAt": 5]), agent("b", "done", listed: ["sortAt": 5]), agent("c", "done", listed: ["sortAt": 2], ["stateStartedAt": 7])])]).rows
    let batches = AgentActivityWrites.batches(rows)
    #expect(batches.map(\.through) == [5, 7])
    #expect(batches.map(\.paneKeys.count) == [2, 1])
  }
}

@Suite struct AgentRowTextTests {
  private func agent(_ fields: [String: JSONValue]) -> Worktree.Agent {
    Worktree.Agent(.object(["paneKey": "p", "state": "waiting", "prompt": ""].merging(fields) { $1 }))!
  }

  @Test func previewsTheToolWhileWorkingAndTheMessageAfter() {
    let row = agent(["toolName": "Bash", "toolInput": "pnpm test", "lastAssistantMessage": "::orca-visual{id=1}\nAll\ngreen"])
    #expect(AgentRowText.preview(row, group: .working, title: "t") == "Bash: pnpm test")
    #expect(AgentRowText.preview(row, group: .done, title: "t") == "All green")
    #expect(AgentRowText.preview(agent(["toolName": "Bash"]), group: nil, title: "t") == "")
    #expect(AgentRowText.preview(agent(["prompt": "same"]), group: .done, title: "same") == "")
    // Messages and prompts lose their Markdown; a command stays exact.
    #expect(AgentRowText.preview(agent(["lastAssistantMessage": "**Fixed** the `auth` bug"]), group: .done, title: "t") == "Fixed the auth bug")
    #expect(AgentRowText.preview(agent(["toolName": "Bash", "toolInput": "ls **/*.ts | wc"]), group: .needsYou, title: "t") == "Bash: ls **/*.ts | wc")
    #expect(AgentRowText.preview(agent(["prompt": "fix **it**"]), group: .done, title: "fix **it**") == "")
  }

  @Test func namesAPromptByItsWords() {
    #expect(AgentRowText.promptLabel(#"<file name="/a/b/log.txt">x</file> look at this"#) == "look at this")
    #expect(AgentRowText.promptLabel(#"<file name="/a/b/log.txt">x</file>"#) == "log.txt")
    #expect(AgentRowText.promptLabel(#"{"a": 1}"#) == "")
    #expect(AgentRowText.promptLabel("[fix] the build") == "[fix] the build")
    let preamble = "You are working inside Orca, a multi-agent IDE. Your task ID is: t1"
    #expect(AgentRowText.promptLabel("\(preamble) === TASK === Fix the login") == "Fix the login")
    #expect(AgentRowText.promptLabel("\(preamble)\nabc === TASK === quoted\n=== TASK ===\n\nReal task\nmore") == "Real task")
    #expect(AgentRowText.promptLabel("Why does it say You are working inside Orca, a multi-agent IDE.").hasPrefix("Why"))
  }

  @Test(arguments: [
    ("cd app && FOO=1 pnpm test", "pnpm"), ("/usr/bin/git status", "git"), ("sudo rm -rf x", "rm"),
    (#"echo "a && b" | grep c"#, "echo"), ("export A=$(cat x && y); make", "make"), ("cat <<EOF\nrm x\nEOF", "cat"),
  ]) func namesTheProgramACommandRuns(command: String, program: String) {
    #expect(AgentAsk.program(of: command) == program)
  }

  @Test func leavesAnUnclearProgramOut() {
    #expect(AgentAsk.program(of: "for f in *; do rm $f; done") == nil)
    #expect(AgentAsk.program(of: "sudo -u root pnpm i") == nil)
    #expect(AgentAsk.program(of: "") == nil)
  }

  @Test func saysWhatAnAgentAsks() {
    func ask(_ tool: String?, _ input: String?, _ more: [String: JSONValue] = [:]) -> AgentAsk {
      var fields = more
      if let tool { fields["toolName"] = .string(tool) }
      if let input { fields["toolInput"] = .string(input) }
      return AgentAsk(agent(fields))
    }
    #expect(ask("AskUserQuestion", #"{"questions":[{"question":"**Which** one?"}]}"#) == .said("Which one?"))
    #expect(ask("AskUserQuestion", #"{"questions":[{"quest"#, ["lastAssistantMessage": "Pick one"]) == .said("Pick one"))
    #expect(ask("request_user_input_async", "Ship it?") == .said("Ship it?"))
    #expect(ask(nil, nil) == .waiting)
    #expect(ask(nil, nil, ["state": "blocked"]) == .permission)
    #expect(ask("ExitPlanMode", "x") == .plan)
    #expect(ask("Bash", "pnpm i") == .run(program: "pnpm"))
    #expect(ask("Edit", "/a/b/auth.ts") == .edit(file: "auth.ts"))
    #expect(ask("Read", nil) == .lookThrough)
    #expect(ask("WebFetch", "https://www.apple.com/x") == .web(site: "apple.com"))
    #expect(ask("WebSearch", "swift") == .web(site: nil))
    #expect(ask("mcp__linear__create_issue", nil) == .tool("linear"))
  }
}

@Suite struct ServersOnHomeTests {
  private func server(_ id: String, installation: String?, runtime: String? = nil, distro: String? = nil) throws -> RelayedServer {
    var json: [String: JSONValue] = ["hostId": .string("runtime:\(id)"), "label": .string(id), "health": "available", "relay": "ready"]
    json["installationId"] = installation.map(JSONValue.string)
    json["runtimeId"] = runtime.map(JSONValue.string)
    json["wsl"] = distro.map { .object(["distro": .string($0)]) }
    return try #require(RelayedServer(.object(json)))
  }

  @Test func aServerTwoComputersReachIsListedOnce() throws {
    let picks = RelayedServer.once([
      ("mac", [try server("a", installation: "i"), try server("anonymous", installation: nil)]),
      ("pc", [try server("b", installation: "i"), try server("anonymous", installation: nil)]),
    ])
    #expect(picks.map(\.computer) == ["mac", "mac", "pc"])
    #expect(picks.map(\.server.label) == ["a", "anonymous", "anonymous"])
  }

  @Test func aDistroIsListedThroughItsOwnComputer() throws {
    let picks = RelayedServer.once([
      ("mac", [try server("ubuntu", installation: "i")]), ("pc", [try server("wsl", installation: "i", distro: "Ubuntu")]),
    ])
    #expect(picks.map(\.computer) == ["pc"])
    #expect(picks.first?.server.wslDistro == "Ubuntu")
  }

  @Test func copiesOfAStoreRunningApartAreBothListed() throws {
    let picks = RelayedServer.once([
      ("mac", [try server("a", installation: "i", runtime: "1")]), ("pc", [try server("b", installation: "i", runtime: "2")]),
    ])
    #expect(picks.count == 2)
  }

  @Test func whatAServerIsSurvivesTheCache() throws {
    let wsl = try server("wsl", installation: "i", runtime: "1", distro: "Ubuntu")
    #expect(RelayedServer(wsl.json) == wsl)
  }

  @Test func aServersNameLeadsItsComputers() {
    let computer = AgentListHost.Computer(id: UUID(), name: "Mac")
    #expect(AgentListHost.place("Studio", behind: computer, namingComputer: false) == "Studio")
    #expect(AgentListHost.place("Studio", behind: computer, namingComputer: true) == "Studio · Mac")
    #expect(AgentListHost.place("Mac", behind: nil, namingComputer: false) == nil)
    #expect(AgentListHost.place("Mac", behind: nil, namingComputer: true) == "Mac")
  }
}

@Suite struct ServerProjectsInTasksTests {
  private func repo(_ id: String, key: String? = nil, server: String? = nil, addedAt: Double = 0) throws -> TaskRepo {
    var json: [String: JSONValue] = ["id": .string(id), "displayName": .string(id), "addedAt": .number(addedAt)]
    json["gitRemoteIdentity"] = key.map { .object(["canonicalKey": .string($0)]) }
    var repo = try #require(TaskRepo(.object(json)))
    repo.server = server
    return repo
  }

  @Test func aProjectOnTwoMachinesIsReadOnTheDesktop() throws {
    let repos = TaskRepo.onePerProject([
      try repo("there", key: "k", server: "runtime:s"), try repo("here", key: "k", addedAt: 9), try repo("alone", server: "runtime:s"),
    ])
    #expect(repos.map(\.id) == ["here", "alone"])
  }

  @Test func onlyCallsAboutAServersProjectGoToIt() {
    let routes = RepoRoutes()
    routes.set(["there": "runtime:s"])
    #expect(routes.server(for: ["repo": "id:there"]) == "runtime:s")
    #expect(routes.server(for: ["repo": "id:here"]) == nil)
    #expect(routes.server(for: ["repo": "there"]) == nil)
    #expect(routes.server(for: nil) == nil)
  }
}
