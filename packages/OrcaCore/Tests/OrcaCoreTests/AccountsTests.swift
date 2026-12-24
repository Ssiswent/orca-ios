import Foundation
import Testing

@testable import OrcaCore

struct AccountsTests {
  private static func window(_ used: Double, _ minutes: Int) -> JSONValue {
    ["usedPercent": .number(used), "windowMinutes": .number(Double(minutes)), "resetsAt": nil, "resetDescription": nil]
  }

  private static func reading(_ provider: String, used: Double, at: Double, of account: JSONValue?, status: String = "ok") -> JSONValue {
    var fields: [String: JSONValue] = [
      "provider": .string(provider), "session": window(used, 300), "weekly": nil, "status": .string(status), "error": nil,
      "updatedAt": .number(at),
    ]
    if let account { fields["usageMetadata"] = ["readingAccount": ["accountId": account, "runtime": "host", "wslDistro": nil]] }
    return .object(fields)
  }

  private static func snapshot(_ limits: [String: JSONValue], claude: [String] = [], active: String? = nil) -> JSONValue {
    let accounts = claude.map { JSONValue.object(["id": .string($0), "email": .string("\($0)@x.com")]) }
    return [
      "claude": ["accounts": .array(accounts), "activeAccountId": active.map(JSONValue.string) ?? .null],
      "codex": ["accounts": [], "activeAccountId": nil], "rateLimits": .object(limits),
    ]
  }

  @Test func limitsFollowTheAccountTheyNameNotTheSelection() throws {
    // "b" was just picked; the live reading is still "a"'s.
    let accounts = AccountsSnapshot(
      Self.snapshot(
        [
          "claude": Self.reading("claude", used: 40, at: 2, of: "a"),
          "inactiveClaudeAccounts": [
            ["accountId": "b", "rateLimits": Self.reading("claude", used: 10, at: 1, of: "b"), "isFetching": false],
            ["accountId": "claude-system-default", "rateLimits": Self.reading("claude", used: 5, at: 1, of: .null), "isFetching": true],
          ],
        ], claude: ["a", "b"], active: "b")
    ).claude
    #expect(accounts.usage(of: accounts.accounts[0]).usage?.session?.usedPercent == 40)
    #expect(accounts.usage(of: accounts.accounts[1]).usage?.session?.usedPercent == 10)
    let system = accounts.systemDefaultUsage(provider: "claude")
    #expect(system.usage?.session?.usedPercent == 5 && system.fetching)
  }

  @Test func olderDesktopsPlaceReadingsByPosition() {
    let accounts = AccountsSnapshot(
      Self.snapshot(["claude": Self.reading("claude", used: 40, at: 2, of: nil)], claude: ["a"], active: "a")
    ).claude
    #expect(accounts.usage(of: accounts.accounts[0]).usage?.session?.usedPercent == 40)
    #expect(accounts.systemDefaultUsage(provider: "claude").usage == nil)
  }

  @Test func theStreamAppliesDeltasToTheRosterTheyName() {
    var stream = AccountsStream()
    let ready: JSONValue = [
      "type": "ready", "rosterRevision": 3, "snapshot": Self.snapshot([:], claude: ["a", "b"], active: "a"),
    ]
    guard case .snapshot? = stream.read(ready) else {
      Issue.record("no snapshot")
      return
    }
    func delta(_ revision: Double) -> JSONValue {
      [
        "type": "usageDelta", "rosterRevision": .number(revision),
        "updates": [
          ["provider": "claude", "accountId": nil, "rateLimits": Self.reading("claude", used: 7, at: 5, of: "a"), "isFetching": false],
          ["provider": "claude", "accountId": "b", "rateLimits": Self.reading("claude", used: 9, at: 5, of: "b"), "isFetching": false],
        ],
      ]
    }
    guard case .snapshot(let next)? = stream.read(delta(3)) else {
      Issue.record("delta refused")
      return
    }
    #expect(next.claude.usage?.session?.usedPercent == 7)
    #expect(next.claude.usage(of: next.claude.accounts[1]).usage?.session?.usedPercent == 9)
    #expect(stream.read(delta(4)) == .invalid)
    // What it held is gone, so a delta for the right roster no longer lands either.
    #expect(stream.read(delta(3)) == .invalid)
  }

  @Test func poolsReadShortestWindowFirst() throws {
    func bucket(_ group: String, _ minutes: Int) -> JSONValue {
      [
        "name": .string("\(group) \(minutes)"), "group": .string(group), "usedPercent": 1, "windowMinutes": .number(Double(minutes)),
        "resetsAt": nil, "resetDescription": nil,
      ]
    }
    let usage = try #require(
      ProviderUsage([
        "provider": "antigravity", "status": "ok",
        "buckets": [bucket("Gemini Pro and Flash models", 10_080), bucket("Claude models", 300), bucket("Gemini Pro and Flash models", 300)],
      ]))
    #expect(
      ProviderUsage.sections(of: usage, showsEmpty: true).map(\.label) == [
        .pool(group: "Gemini Pro/Flash", minutes: 300, windowName: nil), .pool(group: "Gemini Pro/Flash", minutes: 10_080, windowName: nil),
        .pool(group: "Claude", minutes: 300, windowName: nil),
      ])
    #expect(ProviderUsage.poolName("Claude models", among: ["Claude models", "Claude"]) == "Claude models")
  }

  @Test func aLoginWithSomethingReadShowsNoEmptyBars() throws {
    let usage = try #require(ProviderUsage(Self.reading("claude", used: 3, at: 1, of: nil)))
    #expect(ProviderUsage.sections(of: usage, showsEmpty: true).count == 1)
    #expect(ProviderUsage.sections(of: nil, showsEmpty: true).count == 2)
  }

  private static func codex(updatedAt: Double = 100, distro: JSONValue = .null) -> JSONValue {
    [
      "claude": ["accounts": [], "activeAccountId": nil],
      "codex": [
        "accounts": [["id": "c1", "email": "c@x.com", "updatedAt": .number(updatedAt)]], "activeAccountId": "c1",
        "activeAccountIdsByRuntime": ["host": "c1", "wsl": [:]],
      ],
      "rateLimits": [
        "codexTarget": ["runtime": "host", "wslDistro": distro],
        "codex": [
          "provider": "codex", "status": "ok", "error": nil, "updatedAt": 1_700_000_000_123,
          "session": ["usedPercent": 33.5, "windowMinutes": 300, "resetsAt": 1_700_000_900_000, "resetDescription": nil], "weekly": nil,
          "rateLimitResetCredits": [
            "availableCount": 2, "nextExpiresAt": 1_800_000_000_000,
            "credits": [["status": "b", "expiresAt": 2, "grantedAt": 1], ["status": "a", "expiresAt": nil, "grantedAt": 1]],
          ],
        ],
      ],
    ]
  }

  @Test func aResetNamesTheOfferAsTheDesktopSpellsIt() throws {
    let scope = try #require(CodexResetScope(AccountsSnapshot(Self.codex())))
    #expect(
      scope.offerRevision
        == #"v1:[2,null,1800000000000,[["a",null,1],["b",2,1]],[33.5,300,1700000900000],null,1700000000123]"#)
    #expect(CodexResetScope(AccountsSnapshot(Self.codex(distro: "Ubuntu"))) == nil)
  }

  @Test func aResetAnswerMustBeAboutTheSameAccount() throws {
    let scope = try #require(CodexResetScope(AccountsSnapshot(Self.codex())))
    let done = try HostAPI.codexResetResult(["outcome": "reset", "scope": scope.json, "snapshot": Self.codex()], scope: scope)
    #expect(done.outcome == .reset)
    let changed = try HostAPI.codexResetResult(
      ["status": "rejectedBeforeProvider", "scope": scope.json, "snapshot": Self.codex(updatedAt: 200)], scope: scope)
    #expect(changed.outcome == .changed)
    #expect(throws: InvalidCodexResetReply.self) {
      try HostAPI.codexResetResult(["outcome": "reset", "scope": scope.json, "snapshot": Self.codex(updatedAt: 200)], scope: scope)
    }
  }

  @Test func aSwitchMadeHereWaitsForTheStreamToShowIt() throws {
    let listed = try AntigravityAccounts([
      "accounts": [["id": "a", "email": "a@x.com"], ["id": "b", "email": nil]], "activeAccountId": "b", "selectedAccountId": "b",
    ])
    let snapshot = AccountsSnapshot(
      Self.snapshot([
        "antigravityTarget": ["runtime": "host"],
        "antigravityAccounts": [["accountId": "a", "email": "a@x.com", "active": true], ["accountId": "b", "email": nil, "active": false]],
      ]))
    let waiting = AntigravityAccounts.section(listed, snapshot: snapshot, pending: .init(targetId: "b", priorActiveId: "a"))
    #expect(waiting.rows.map(\.active) == [false, true])
    let settled = AntigravityAccounts.section(listed, snapshot: snapshot, pending: nil)
    #expect(settled.rows.map(\.active) == [true, false])
  }
}

@MainActor
struct AccountSignInTests {
  private nonisolated static func status(_ revision: Double, _ phase: String, _ more: [String: JSONValue] = [:]) throws -> AccountSignInStatus {
    var fields: [String: JSONValue] = ["flowId": "f", "provider": "claude", "revision": .number(revision), "phase": .string(phase)]
    fields.merge(more) { $1 }
    return try AccountSignInStatus(.object(fields), provider: "claude")
  }

  private static var quick: AccountSignIn.Timing {
    var timing = AccountSignIn.Timing()
    timing.retryDelay = .milliseconds(5)
    timing.maxRetryDelay = .milliseconds(5)
    timing.prompt = .milliseconds(200)
    return timing
  }

  @Test func onlyTheProvidersOwnPageIsOffered() throws {
    func prompt(_ url: String) throws -> AccountSignInStatus.Prompt? {
      try Self.status(1, "waiting", ["prompt": ["url": .string(url), "userCode": nil, "needsCode": true]]).prompt
    }
    #expect(try prompt("https://claude.ai/oauth?x=1") != nil)
    #expect(try prompt("http://claude.ai/oauth") == nil)
    #expect(try prompt("https://claude.ai.evil.com/") == nil)
  }

  @Test func aLostWaitIsAskedAgain() async throws {
    let calls = Counter()
    let run = AccountSignIn(
      AccountSignInTransport(
        start: { try Self.status(1, "waiting") },
        wait: { _, _, _ in
          if await calls.next() < 3 { throw ConnectionError.interrupted }
          return try Self.status(2, "signedIn", ["claude": ["accounts": [["id": "a", "email": "a@x.com"]]]])
        },
        submitCode: { _, _ in try Self.status(1, "waiting") }, cancel: { _ in try Self.status(1, "waiting") }), timing: Self.quick)
    #expect(try await run.run().accounts.map(\.id) == ["a"])
  }

  @Test func aRefusalEndsItInTheDesktopsWords() async {
    let run = AccountSignIn(
      AccountSignInTransport(
        start: { try Self.status(1, "starting") }, wait: { _, _, _ in try Self.status(2, "failed", ["error": "No claude on PATH"]) },
        submitCode: { _, _ in try Self.status(1, "waiting") }, cancel: { _ in try Self.status(1, "waiting") }), timing: Self.quick)
    await #expect(throws: AccountSignInError.failed("No claude on PATH")) { try await run.run() }
  }

  @Test func noPageInTimeStopsTheFlow() async {
    let cancelled = Counter()
    let run = AccountSignIn(
      AccountSignInTransport(
        start: { try Self.status(1, "starting") },
        wait: { _, _, _ in
          try await Task.sleep(for: .milliseconds(20))
          return try Self.status(1, "starting")
        },
        submitCode: { _, _ in try Self.status(1, "waiting") },
        cancel: { _ in
          _ = await cancelled.next()
          return try Self.status(2, "cancelled")
        }), timing: Self.quick)
    await #expect(throws: AccountSignInError.noPrompt) { try await run.run() }
    #expect(await cancelled.count == 1)
  }

  private actor Counter {
    private(set) var count = 0
    func next() -> Int {
      count += 1
      return count
    }
  }
}
