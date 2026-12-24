import Foundation
import Testing

@testable import OrcaCore

private func bot(_ id: String, _ extra: [String: JSONValue] = [:]) throws -> Bot {
  var json: [String: JSONValue] = ["id": .string(id), "folderWorkspaceId": .string("ws-\(id)"), "name": .string(id)]
  json.merge(extra) { $1 }
  return try #require(Bot(.object(json)))
}

private func worktree(_ id: String, agents: [JSONValue] = [], parent: String? = nil, status: String = "idle") throws -> Worktree {
  var json: [String: JSONValue] = [
    "worktreeId": .string(id), "repoId": "r", "agents": .array(agents), "sidebarStatus": .string(status),
  ]
  if let parent { json["workspaceLineage"] = ["parentWorkspaceKey": .string(parent)] }
  return try #require(Worktree(.object(json)))
}

@Test func changeScopeKeepsAPageToItsOwnBot() throws {
  let scope = try #require(
    BotChangeScope(event: ["type": "botsChanged", "botIds": ["a", "b"], "kinds": ["items", "access"], "kindBots": ["items": ["b"]]]))
  #expect(scope.concerns(botId: "a", ["items"]) == false)
  // A kind left out of kindBots covers every bot.
  #expect(scope.concerns(botId: "c", ["access"]))
  #expect(scope.concerns(botId: "b", ["items"]))
  #expect(!scope.concerns(botId: "b", ["chats"]))
  let newer = try #require(BotChangeScope(event: ["type": "botsChanged", "botIds": ["a"], "kinds": ["something-new"]]))
  #expect(newer.concerns(botId: "a", ["items"]))
  #expect(!newer.concerns(botId: "c", ["items"]))
  let bare = try #require(BotChangeScope(event: ["type": "botsChanged"]))
  #expect(bare.concerns(botId: "c", ["items"]))
}

@Test func paneKeysNameTheirSession() {
  // sha256("abc") = ba7816bf 8f01 cfea 4141 40de5dae2223…
  let key = ChatPane.key("abc")
  #expect(key == "structured-agent-session-abc:ba7816bf-8f01-4fea-a141-40de5dae2223")
  #expect(ChatPane.sessionId(of: key) == "abc")
  #expect(ChatPane.sessionId(of: "structured-agent-session-abc:other") == nil)
  #expect(ChatPane.sessionId(of: "tab:leaf") == nil)
}

@Test func rowSaysWhatNeedsTheOwnerFirst() throws {
  let subject = try bot("a", ["chatSessionId": "home", "chatStartedAt": 100])
  let now = 1_000_000.0
  let home: JSONValue = [
    "paneKey": .string(ChatPane.key("home")), "state": "working", "updatedAt": 900_000, "lastAssistantMessage": "Reading the diff",
  ]
  let facts = { (agents: [JSONValue], workers: [Worktree]) in
    BotRowFacts(
      bot: subject, listing: BotsListing(), reads: BotRowReads(), worktrees: [try worktree(subject.homeWorktreeId, agents: agents)] + workers,
      online: true, stops: [], now: now)
  }
  let working = try facts([home], [])
  #expect(working.face == .working)
  #expect(working.needsYou == 0)
  let asked = try facts([home], [try worktree("w", parent: subject.homeWorktreeId, status: "permission")])
  #expect(asked.askingWorkers == 1)
  #expect(asked.line == .needYouElsewhere(1))
  #expect(asked.face == .ask)
}

@Test func sidebarFollowsTheDesktopsOrder() {
  typealias Entry = BotSidebarView.Entry
  func entry(_ id: String, order: Double?, created: Double, active: Double = 0, priority: Int = 3) -> Entry {
    var entry = Entry(id: id, name: id, isBot: true, order: order, createdAt: created, activityAt: active)
    entry.priority = priority
    entry.asleep = priority == 3
    return entry
  }
  var view = BotSidebarView()
  view.sort = .manual
  let entries = [
    entry("b", order: 2, created: 1, active: 50), entry("a", order: 1, created: 2), entry("old", order: nil, created: 3),
    entry("new", order: nil, created: 4, active: 10, priority: 0),
  ]
  #expect(view.arranged(entries).map(\.id) == ["new", "old", "a", "b"])
  view.sort = .smart
  #expect(view.arranged(entries).map(\.id) == ["new", "b", "old", "a"])
  view.sort = .name
  view.hideSleeping = true
  #expect(view.arranged(entries).map(\.id) == ["new"])
  // The last two rows stand for "Show 2 more"; a lone one shows itself.
  #expect(BotSidebarView.capped([entries[0], entries[1], entries[2], entries[1]], limit: 3).count == 4)
  #expect(BotSidebarView.capped([entries[0], entries[1], entries[2], entries[1], entries[3]], limit: 2).map(\.id) == ["b", "a", "new"])
}

@Test func reorderedRowsTradeTheirOwnPlaces() {
  typealias Entry = BotSidebarView.Entry
  func entry(_ id: String, _ order: Double?) -> Entry { Entry(id: id, name: id, isBot: true, order: order, createdAt: 0, activityAt: 0) }
  // 3 and 5 belong to another computer's bots.
  let rows = [entry("a", 2), entry("b", 4), entry("c", 6)]
  #expect(BotSidebarView.places(rows) == [2, 4, 6])
  #expect(BotSidebarView.ordered(rows, by: ["c", "a", "b"]).map(\.id) == ["c", "a", "b"])
  // A row made since the drop leads.
  #expect(BotSidebarView.ordered(rows, by: ["c", "a"]).map(\.id) == ["b", "c", "a"])
  #expect(BotSidebarView.places([entry("a", 2), entry("b", 2)]) == [0, 1])
  #expect(BotSidebarView.places([entry("a", nil), entry("b", 2)]) == [0, 1])
}

@Test func groupDraftKeepsItsSeats() {
  #expect(BotGroupDraft.missing(picked: 1, name: "Room", existing: false) == .pickTwo)
  #expect(BotGroupDraft.missing(picked: 1, name: "Room", existing: true) == nil)
  #expect(BotGroupDraft.missing(picked: 2, name: "  ", existing: false) == .nameIt)
  #expect(BotGroupDraft.order(saved: ["a", "b", "c"], selected: ["d", "c", "a"]) == ["a", "c", "d"])
}

@Test func newBotTakesAFreeName() {
  #expect(BotDraft.freeName("Review", among: ["Other"]) == "Review")
  #expect(BotDraft.freeName("Review", among: ["review", "Review 2 "]) == "Review 3")
}

@Test func connectorRemovalsKeepTheRest() throws {
  let subject = try bot("a", [
    "github": ["removedInstallationIds": ["1"]],
    "members": [
      ["source": "slack", "id": "U1", "name": "Ann"], ["source": "slack", "id": "U2", "workspaceId": "T2"],
      ["source": "github", "id": "9"],
    ],
    "slack": ["teamId": "T1"],
  ])
  #expect(subject.gitHub(removing: "2", of: ["1", "2", "3"]) == ["github": ["removedInstallationIds": ["1", "2"]]])
  #expect(subject.gitHub(removing: "2", of: ["1", "2"]) == ["github": .null])
  #expect(subject.gitHub(addingBack: "1") == ["github": ["removedInstallationIds": []]])
  #expect(subject.members(from: "slack", in: "T2").map(\.userId) == ["U2"])
}

@Test func botLinksParse() throws {
  func link(_ text: String) -> BotDeepLink? { URL(string: text).flatMap(BotDeepLink.init) }
  #expect(link("orca://bot/b_1") == .bot(id: "b_1", item: nil, conversation: nil, sessionId: nil))
  #expect(link("orca://bot/b_1/?botItem=12") == .bot(id: "b_1", item: 12, conversation: nil, sessionId: nil))
  #expect(link("orca://bot/b_1?botItem=012") == nil)
  #expect(
    link("orca://bot/b?conversation=slack:C1:17.5&session=s1&item=x")
      == .bot(id: "b", item: nil, conversation: .init(source: "slack", externalId: "C1:17.5"), sessionId: "s1", entry: "x"))
  #expect(link("orca://bot/b?conversation=other:C1") == nil)
  #expect(link("orca://bot/b?conversation=slack:C1&item=x") == nil)
  let token = String(repeating: "a", count: 43)
  #expect(link("orca://bot/access-request?t=\(token)") == .accessRequest(token: token))
  #expect(link("orca://bot/access-request?t=short") == nil)
  #expect(link("orca://bots/share/1") == nil)
}

@Test func aSilentDesktopOutranksAnOldOne() {
  let (a, b, c) = (UUID(), UUID(), UUID())
  #expect(BotLinkResolution(botId: "x", answers: [(a, .bots(["x"])), (b, .unreachable)]) == .open(a))
  #expect(BotLinkResolution(botId: "x", answers: [(a, .bots(["x"])), (b, .bots(["x"]))]) == .pick([a, b]))
  #expect(BotLinkResolution(botId: "x", answers: [(a, .bots([])), (b, .unreachable), (c, .tooOld)]) == .unreachable([b]))
  #expect(BotLinkResolution(botId: "x", answers: [(a, .bots([])), (c, .tooOld)]) == .updateNeeded([c]))
  #expect(BotLinkResolution(botId: "x", answers: [(a, .bots([]))]) == .missing)
}
