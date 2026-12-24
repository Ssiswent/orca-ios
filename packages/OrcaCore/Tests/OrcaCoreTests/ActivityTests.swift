import Foundation
import Testing

@testable import OrcaCore

@Suite struct ActivityTests {
  private let host = UUID()
  private let now = 1_000.0

  private func agent(_ key: String, _ status: String, _ verdict: [String: JSONValue] = [:]) -> JSONValue {
    ["paneKey": .string(key), "state": "done", "prompt": "", "activity": .object([
      "listed": true, "title": .string(key), "status": .string(status), "sortAt": 1, "unread": false, "clearable": true,
    ].merging(verdict) { $1 })]
  }

  private func hosted(_ agents: [JSONValue], workspace: String = "w") -> AgentListHost {
    let worktree = Worktree(["worktreeId": .string(workspace), "repoId": "r", "agents": .array(agents)])!
    return AgentListHost(id: host, name: "Mac", connected: true, live: true, seenAt: nil, worktrees: [worktree])
  }

  private func item(_ uid: String, others: String = "e5", last: String = "e6", snoozed: Double? = nil) -> BotItem {
    var json: [String: JSONValue] = [
      "uid": .string(uid), "number": 1, "title": .string(uid), "status": "needs_you", "othersLastEventId": .string(others),
      "lastEventId": .string(last), "lastActivityAt": 50,
    ]
    if let snoozed { json["snoozedUntil"] = .number(snoozed) }
    return BotItem(.object(json))!
  }

  private let bot = Bot(["id": "b", "name": "Kit", "folderWorkspaceId": "f"])!

  private func list(_ hosts: [AgentListHost], items: [BotItem] = [], access: [ActivityAccessRequest] = []) -> ActivityList {
    ActivityList(
      hosts: hosts, bots: [ActivityBot(hostId: host, hostName: "Mac", bot: bot, items: items, access: access)], now: now,
      typeLabel: { $0 ?? "Agent" }, isBotHome: { $1 == "folder:f" })
  }

  private func names(_ list: ActivityList) -> Set<String> {
    Set(list.entries.map { entry in
      switch entry.content {
      case .agent(let row): row.title
      case .item(let item, _): item.uid
      case .access(let request, _): request.person
      }
    })
  }

  @Test func listsAsksAndFinishedTurnsButNotWorkers() {
    let agents = [
      agent("asks", "waiting"), agent("done", "done"), agent("failed", "failed"), agent("busy", "working"), agent("idle", "idle"),
      agent("worker", "done", ["childOf": "busy"]), agent("asking worker", "blocked", ["childOf": "busy"]),
      agent("folded", "done", ["foldedChild": true]),
    ]
    #expect(names(list([hosted(agents)])) == ["asks", "done", "failed", "asking worker"])
    // A bot's own finished turns stay with the bot.
    #expect(names(list([hosted(agents, workspace: "folder:f")])) == ["asks", "failed", "asking worker"])
  }

  @Test func listsWaitingItemsAndPeople() throws {
    let request = { (expires: Double) in
      ActivityAccessRequest([
        "requestId": "q", "botId": "b", "source": "slack", "workspaceName": "Acme", "createdAt": 900, "expiresAt": .number(expires),
        "requester": ["id": "U1", "name": "Ann", "handle": "ann", "detail": ""],
      ])!
    }
    #expect(request(2_000).identity == "ann · U1")
    let entries = list([], items: [item("open"), item("later", snoozed: 2_000), item("back", snoozed: 700)], access: [request(2_000)]).entries
    #expect(entries.map(\.at) == [900, 700, 50])
    #expect(entries.allSatisfy { $0.needsYou && $0.unread })
    #expect(list([], access: [request(500)]).entries.isEmpty)
  }

  @Test func feedGivesEachBotOneLine() {
    let agents = [agent("chat", "waiting", ["sortAt": 60]), agent("done", "done", ["sortAt": 90])]
    let own = hosted([agent("bot chat", "waiting", ["sortAt": 40])], workspace: "folder:f")
    let entries = list([hosted(agents), own], items: [item("a"), item("b")]).entries
    let asks = FeedAsks(entries) { $0.worktreeId == "folder:f" ? bot : nil }
    #expect(asks.total == 4)
    #expect(asks.lines.map(\.more) == [0, 2])
    #expect(asks.lines.map { $0.bot?.id } == [nil, "b"])
  }

  @Test func aClearedItemReturnsWhenSomeoneElseMovesIt() {
    var marks = ActivityItemMarks()
    #expect(!marks.clears(item("a"), local: nil))
    #expect(marks.clears(item("a"), local: 5))
    #expect(!marks.clears(item("a", others: "e7"), local: 5))
    marks.byItem["a"] = 7
    #expect(marks.clears(item("a", others: "e7"), local: nil))
    marks = ActivityItemMarks()
    marks.all = 6
    #expect(marks.clears(item("a"), local: nil))
    #expect(!marks.clears(item("a", last: "e8"), local: nil))
  }

  @Test func aRowKeepsItsPlaceForTheVisit() {
    func entries(_ unread: Bool, at: Double = 1) -> [ActivityEntry] {
      list([hosted([agent("newer", "done", ["sortAt": 5]), agent("a", "done", ["unread": .bool(unread), "sortAt": .number(at)])])]).entries
    }
    func order(_ order: inout ActivityOrder, _ entries: [ActivityEntry]) -> [String] {
      order.order(entries).map { if case .agent(let row) = $0.content { row.title } else { "" } }
    }
    var visit = ActivityOrder()
    #expect(order(&visit, entries(true)) == ["a", "newer"])
    #expect(order(&visit, entries(false)) == ["a", "newer"])
    #expect(order(&visit, entries(false, at: 2)) == ["newer", "a"])
    #expect(order(&visit, entries(true, at: 3)) == ["a", "newer"])
    visit.startVisit()
    #expect(order(&visit, entries(false, at: 3)) == ["newer", "a"])
  }

  @Test func marksProjectsApart() {
    func repo(_ id: String, _ name: String, _ fields: [String: JSONValue] = [:]) -> Repo {
      Repo(.object(["id": .string(id), "displayName": .string(name)].merging(fields) { $1 }))!
    }
    let marks = ProjectMark.resolve([
      repo("2", "orca", ["addedAt": 2]), repo("1", "orca-relay", ["addedAt": 1]), repo("3", "orbit", ["addedAt": 3, "badgeColor": "#8b5cf6"]),
      repo("4", "x", ["addedAt": 4, "repoIcon": ["type": "emoji", "emoji": "🐙"]]), repo("5", "微信实验室", ["addedAt": 5]),
    ])
    #expect(marks["1"] == ProjectMark(icon: .letters("OR"), color: "#ec4899"))
    #expect(marks["2"] == ProjectMark(icon: .letters("OC"), color: "#ef4444"))
    #expect(marks["3"]?.color == "#8b5cf6")
    #expect(marks["4"] == ProjectMark(icon: .emoji("🐙"), color: "#737373"))
    #expect(marks["5"]?.icon == .letters("微"))
    #expect(ProjectMark.letters(for: "myAppStore") == "MA")
    #expect(ProjectMark.letters(for: "dev") == "DE")
    #expect(ProjectMark.letters(for: "--") == "?")
  }
}

@Suite struct ArtifactTests {
  private func artifact(_ slug: String, _ updated: String, url: String? = nil) -> PublishedArtifact? {
    PublishedArtifact([
      "shareUrl": .string(url ?? "https://share.onorca.dev/a/\(slug)"),
      "artifact": ["slug": .string(slug), "title": " ", "originalFileName": "Report.md", "sourceContentType": "text/markdown",
        "updatedAt": .string(updated), "expiresAt": "2026-01-10T00:00:00.000Z"],
    ])
  }

  @Test func opensOnlyOrcaShareLinks() {
    #expect(artifact("abc", "2026-01-01T00:00:00Z")?.title == "Report.md")
    #expect(artifact("a", "", url: "https://share.onorca.dev.evil.com/a/abc") == nil)
    #expect(artifact("a", "", url: "https://share.onorca.dev/a/abc?x=1") == nil)
    #expect(artifact("a", "", url: "http://share.onorca.dev/a/abc") == nil)
  }

  @Test func mergesPagesAndStopsOnARepeatedCursor() throws {
    var library = ArtifactLibrary()
    library.append(ArtifactPage(items: [try #require(artifact("a", "2026-01-01T00:00:00Z"))], nextCursor: "c1"))
    #expect(library.nextCursor == "c1")
    library.append(
      ArtifactPage(
        items: [try #require(artifact("a", "2026-01-03T00:00:00Z")), try #require(artifact("b", "2026-01-02T00:00:00.500Z"))], nextCursor: "c1"))
    #expect(library.items.map(\.id) == ["b", "a"])
    #expect(library.nextCursor == nil)
    #expect(library.matching("report").count == 2)
    #expect(library.matching("zzz").isEmpty)
  }

  @Test func filesByLocalDay() throws {
    var library = ArtifactLibrary()
    for (slug, date) in [("t", "2026-01-09T01:00:00Z"), ("w", "2026-01-02T00:00:00Z"), ("o", "2026-01-01T23:59:59Z")] {
      library.append(ArtifactPage(items: [try #require(artifact(slug, date))], nextCursor: nil))
    }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let now = try #require(ISO8601DateFormatter().date(from: "2026-01-09T12:00:00Z"))
    let groups = library.byAge(now: now, calendar: calendar)
    #expect(groups.map(\.age) == [.today, .week, .older])
    #expect(groups.map { $0.items.map(\.id) } == [["t"], ["w"], ["o"]])
    #expect(!library.items[0].isExpired(now: now))
    #expect(library.items[0].isExpired(now: now.addingTimeInterval(86_400)))
  }
}
