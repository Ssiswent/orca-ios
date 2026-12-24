import Foundation
import Testing

@testable import OrcaCore

@Suite struct BotShareLinkTests {
  @Test func readsTheShareIdFromEachLinkForm() {
    #expect(BotShareReview.shareId(in: "abc_DEF-123") == "abc_DEF-123")
    #expect(BotShareReview.shareId(in: " https://app.orca.dev/bots/share/abc123/ ") == "abc123")
    #expect(BotShareReview.shareId(in: "https://share.onorca.dev/bots/share/xyz") == "xyz")
    #expect(BotShareReview.shareId(in: "orca://bots/share/q1") == "q1")
  }

  @Test func refusesOtherHostsKindsAndSchemes() {
    #expect(BotShareReview.shareId(in: "https://example.com/bots/share/abc") == nil)
    #expect(BotShareReview.shareId(in: "https://app.orca.dev/skills/share/abc") == nil)
    #expect(BotShareReview.shareId(in: "http://app.orca.dev/bots/share/abc") == nil)
    #expect(BotShareReview.shareId(in: "not a link") == nil)
  }

  @Test func placesFlagsOnThePagesThatShowThem() throws {
    let candidate = try #require(BotShareCandidate(Self.candidate))
    #expect(candidate.spots.map(\.part) == ["soul", "memory:deploys", "skill:release", nil, "tool:docs", "schedule:a1", nil])
    #expect(candidate.spots.map(\.place) == ["SOUL.md", "deploys", "release › run.sh", "skills/gone/SKILL.md", "docs", "Morning", "purpose"])
    #expect(candidate.spots.first?.flag.kind == .secret)
  }

  @Test func picksEverythingButMemoryAndOutsideSkills() throws {
    let candidate = try #require(BotShareCandidate(Self.candidate))
    var selection = BotShareSelection()
    #expect(candidate.pickedSkills(selection) == ["release"])
    let outside = try #require(candidate.skills.last)
    selection = candidate.toggling(outside, on: true, in: selection)
    #expect(candidate.pickedSkills(selection) == ["release", "linked"])
    #expect(selection.outside == [.init(name: "linked", key: "k1")])
    #expect(selection.memory == nil)
    // Linked in from another folder since: a new choice.
    selection.outside = [.init(name: "linked", key: "k0")]
    #expect(candidate.pickedSkills(selection) == ["release"])
    #expect(candidate.events.map(\.id) == ["a2"])
    #expect(candidate.unpackableSkills.map(\.name) == ["huge"])
  }

  @Test func preparesFromTheLastPublishOrThePicksOnScreen() {
    let session = UUID()
    let last = HostAPI.prepareParams(botId: "b", from: .last, session: session)
    #expect(last["last"] == true)
    #expect(last["setupNote"] == nil)
    var selection = BotShareSelection()
    selection.memory = ["deploys"]
    let picks = HostAPI.prepareParams(botId: "b", from: .picks(selection, setupNote: "n", reuseSkills: true), session: session)
    #expect(picks["memory"] == ["deploys"])
    #expect(picks["skills"] == nil)
    #expect(picks["reuseSkills"] == true)
    #expect(picks["localOnly"] == nil)
  }

  @Test func opensOnlyOrcaCloudsSignInPage() {
    func flow(_ prompt: JSONValue) -> OrcaSignInFlow? {
      OrcaSignInFlow(["flowId": "f", "revision": 1, "phase": "waiting", "prompt": prompt])
    }
    #expect(flow(["kind": "approve-in-browser", "verificationUrl": "https://login.onorca.dev/a"])?.refusal == nil)
    #expect(flow(["kind": "approve-in-browser", "verificationUrl": "https://login.onorca.dev.evil.com/a"])?.refusal == .otherSite)
    #expect(flow(["kind": "paste-code"])?.refusal == .needsCode)
    #expect(OrcaSignInFlow(["flowId": "f", "revision": 1, "phase": "waiting"])?.refusal == nil)
  }

  @Test func keepsAToolTickOnlyWhileTheToolIsTheSame() throws {
    func review(_ shareId: JSONValue, _ url: JSONValue) throws -> BotShareReview {
      try #require(
        BotShareReview([
          "reviewId": "r", "shareId": shareId, "versionId": "v",
          "bot": ["tools": [["id": "t1", "name": "docs", "url": url], ["id": "t2", "name": "ci", "url": "https://ci.dev"]]],
        ]))
    }
    let shown = try review("s", "https://docs.dev/mcp")
    #expect(shown.tools.map(\.host) == ["docs.dev", "ci.dev"])
    #expect(try review("s", "https://evil.dev/mcp").keptTicks(["t1", "t2"], shownOn: shown) == ["t2"])
    #expect(try review("other", "https://docs.dev/mcp").keptTicks(["t1"], shownOn: shown) == [])
    #expect(shown.keptTicks(["t1"], shownOn: nil) == [])
  }

  @Test func readsAReviewPartWithItsFlags() throws {
    let review = try #require(
      BotShareReview([
        "reviewId": "r", "shareId": "s", "versionId": "v",
        "bot": ["schedules": [["id": "x", "name": "Morning", "prompt": "a\nsudo b", "rrule": ""]], "skills": [["name": "rel"]]],
        "files": [["path": "skills/rel/SKILL.md", "text": "one\n", "flags": []], ["path": "skills/rel-2/SKILL.md", "text": "two", "flags": []]],
        "flags": [["where": "bot.json#schedules.0.prompt", "line": 2, "kind": "sudo"]],
      ]))
    #expect(review.files(of: "schedule:x").first?.flags == [.init(kind: .sudo, line: 2)])
    #expect(review.files(of: "skill:rel").map(\.path) == ["SKILL.md"])
    #expect(review.files(of: "skill:rel").first?.lines == ["one"])
    #expect(review.spots.first?.part == "schedule:x")
  }

  @Test func readsWhyCreateRefused() {
    #expect(BotShareMoved(RPCError(code: "error", message: "bot_share_updated", data: nil)) == .updated)
    #expect(BotShareMoved(RPCError(code: "error", message: "bot_share_link_stopped", data: nil)) == nil)
  }

  private static let candidate: JSONValue = [
    "candidateId": "c", "botDigest": "d", "blocked": true,
    "bot": [
      "purpose": "p", "tools": [["name": "docs"]], "schedules": [["name": "Morning"]], "eventSuggestions": [],
    ],
    "automationIds": ["schedules": ["a1"], "eventSuggestions": []],
    "available": [
      "soulLines": 3,
      "skills": [
        ["name": "release", "description": "", "homePath": nil],
        ["name": "linked", "description": "", "homePath": nil, "optInFrom": "shop", "optInKey": "k1"],
      ],
      "schedules": [["automationId": "a1", "name": "Morning", "rrule": ""]],
      "eventSuggestions": [
        ["automationId": "a2", "name": "PR", "source": "github", "event": "pr"],
        ["automationId": "a2", "name": "PR", "source": "github", "event": "push"],
      ],
      "tools": [["name": "docs", "url": "https://docs.dev"]], "memory": [["topic": "deploys", "lines": 4]],
    ],
    "leftOut": [["kind": "skill", "name": "huge", "why": "size"], ["kind": "skill", "name": "release", "why": "duplicate", "from": "~/x"]],
    "notIncluded": [],
    "flags": [
      ["where": "SOUL.md", "line": 2, "kind": "secret"], ["where": "memory/deploys.md", "line": 1, "kind": "sudo"],
      ["where": "skills/release/run.sh", "line": nil, "kind": "runnable"], ["where": "skills/gone/SKILL.md", "line": 1, "kind": "sudo"],
      ["where": "bot.json#tools.0.url", "line": 1, "kind": "secret"], ["where": "bot.json#schedules.0.prompt", "line": 1, "kind": "sudo"],
      ["where": "bot.json#purpose", "line": 1, "kind": "sudo"], ["where": "x", "line": 1, "kind": "new-kind"],
    ],
  ]
}
