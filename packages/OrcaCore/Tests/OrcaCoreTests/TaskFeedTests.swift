import Foundation
import Testing

@testable import OrcaCore

@MainActor @Suite struct TaskFeedTests {
  private let repo = TaskRepo(["id": "r1", "displayName": "web"])!

  private nonisolated static func pull(_ number: Int, day: Int) -> JSONValue {
    [
      "id": .string("pr-\(number)"), "type": "pr", "number": .number(Double(number)), "title": .string("PR \(number)"),
      "state": "open", "url": .string("https://github.com/o/web/pull/\(number)"),
      "createdAt": .string(String(format: "2026-05-%02dT00:00:00Z", day)),
    ]
  }

  private func feed(_ responder: @escaping FakeHost.Responder) async -> (TaskFeed, FakeHost, OrcaConnection) {
    let host = FakeHost { request, socket in
      if request["method"] == "runtime.clientCapabilities.update" { return socket.succeed(request, [:]) }
      responder(request, socket)
    }
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    await waitFor(.connected, on: connection)
    return (TaskFeed(api: HostAPI(connection: connection, clientId: "c")), host, connection)
  }

  private func settle(_ done: () -> Bool) async {
    for _ in 0..<500 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
  }

  @Test func forYouAsksEachQueryWhenTheHostHasNoBatch() async {
    let (feed, host, connection) = await feed { request, socket in
      switch request["method"]?.stringValue {
      case "github.listWorkItemsBatch":
        socket.reply(["id": request["id"] ?? .null, "ok": false, "error": ["code": "method_not_found", "message": "no"]])
      case "github.listWorkItems":
        let query = request["params"]?["query"]?.stringValue ?? ""
        socket.succeed(request, ["items": query.contains("author") ? [Self.pull(1, day: 1)] : []])
      default: socket.succeed(request, [])
      }
    }
    let query = TaskQuery(tab: .forYou, sources: [.github])
    feed.read(query, repos: [repo])
    await settle { !feed.isReading }
    #expect(feed.snapshot?.sections(query, search: "", teams: []).map(\.section) == [.mine])
    #expect(host.seenRequests.filter { $0["method"] == "github.listWorkItems" }.count == 3)
    await connection.close()
  }

  @Test func oneFailedSourceLeavesTheOthersRows() async {
    let (feed, _, connection) = await feed { request, socket in
      switch request["method"]?.stringValue {
      case "github.listWorkItems": socket.succeed(request, ["items": [Self.pull(2, day: 2)]])
      default: socket.reply(["id": request["id"] ?? .null, "ok": false, "error": ["code": "x", "message": "glab broke"]])
      }
    }
    var query = TaskQuery(tab: .pullRequests, sources: [.github, .gitlab, .linear])
    query.text = "login"
    feed.read(query, repos: [repo])
    await settle { !feed.isReading }
    #expect(feed.failure == nil)
    #expect(feed.snapshot?.notes == [.source(.gitlab, message: "glab broke")])
    #expect(feed.snapshot?.sections(query, search: "", teams: []).first?.items.count == 1)
    await connection.close()
  }

  @Test func openLinearIssuesFallBackOnAnOlderHost() async {
    let (feed, host, connection) = await feed { request, socket in
      if request["params"]?["filter"] == "open" {
        return socket.reply(["id": request["id"] ?? .null, "ok": false, "error": ["code": "invalid_argument", "message": "filter"]])
      }
      socket.succeed(request, [])
    }
    var query = TaskQuery(tab: .issues, sources: [.linear])
    query.linearTeamIds = ["b", "a"]
    feed.read(query, repos: [])
    await settle { !feed.isReading }
    #expect(feed.failure == nil)
    let asked = host.seenRequests.filter { $0["method"] == "linear.listIssues" }.compactMap { $0["params"] }
    #expect(asked.map { $0["filter"]?.stringValue } == ["open", "all"])
    #expect(asked.first?["teamIds"] == ["a", "b"] && asked.last?["teamIds"] == nil)
    await connection.close()
  }

  @Test func readingMoreAppendsUntilAShortPage() async {
    let (feed, _, connection) = await feed { request, socket in
      let page = request["params"]?["page"]?.intValue ?? 1
      let limit = request["params"]?["limit"]?.intValue ?? 1
      let count = page == 1 ? limit : 2
      let first = 1000 - (page - 1) * limit
      socket.succeed(request, ["items": .array((0..<count).map { Self.pull(first - $0, day: page == 1 ? 20 : 10) })])
    }
    let query = TaskQuery(tab: .pullRequests, sources: [.github])
    feed.read(query, repos: [repo])
    await settle { !feed.isReading }
    #expect(feed.snapshot?.hasMore == true)
    feed.readMore()
    await settle { !feed.isReadingMore }
    #expect(feed.snapshot?.hasMore == false)
    #expect(feed.snapshot?.sections(query, search: "", teams: []).first?.items.count == GitHubTaskPaging.perRepoFetchLimit + 2)
    await connection.close()
  }

  @Test func searchKeepsTheTabUnlessItNamesAnother() {
    #expect(TaskSearch.githubQuery("", pullRequests: true, state: .merged) == "is:pr is:merged")
    #expect(TaskSearch.githubQuery("TypeError: x", pullRequests: false, state: .open) == "is:issue is:open TypeError: x")
    #expect(TaskSearch.githubQuery("label:bug", pullRequests: false, state: .open) == "is:issue label:bug")
    #expect(TaskSearch.githubQuery("is:pr is:issue login", pullRequests: true, state: .open) == "is:pr login")
    #expect(TaskSearch.githubQuery("review-requested:@me", pullRequests: false, state: .open) == "is:pr review-requested:@me")
    #expect(TaskSearch.withoutTabQualifiers("is:issue is:open (a OR b) \"is:pr x\"") == "(a OR b) \"is:pr x\"")
    #expect(TaskSearch.tokens("won't fix 'two words'") == ["won't", "fix", "'two words'"])
  }
}
