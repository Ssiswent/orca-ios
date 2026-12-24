import CoreGraphics
import Foundation
import Testing

@testable import OrcaCore

@Suite struct HiddenCharactersTests {
  @Test func removesWhatHidesText() {
    let tagged = "ok" + String(String.UnicodeScalarView("hi".unicodeScalars.map { Unicode.Scalar(0xE0000 + $0.value)! }))
    let result = HiddenCharacters.strip(tagged + "\u{200B}\u{202E}x\u{FE01}")
    #expect(result.text == "okx")
    #expect(result.removed?.count == 5)
    #expect(result.removed?.kinds == [.tag, .zeroWidth, .direction, .variationSelector])
  }

  @Test(arguments: ["👨‍👩‍👧", "❤️", "می‌خواهم", "क्‍ष", "🏴󠁧󠁢󠁥󠁮󠁧󠁿", "1️⃣", "שלום\u{200F}!", "日本語\tcafé\n"])
  func keepsWhatRealTextNeeds(_ text: String) {
    let result = HiddenCharacters.strip(text)
    #expect(Array(result.text.unicodeScalars) == Array(text.unicodeScalars))
    #expect(result.removed == nil)
  }

  @Test func joinersKeepTheContextAroundAPaste() {
    #expect(HiddenCharacters.strip("\u{200C}", before: "می", after: "خ").removed == nil)
    #expect(HiddenCharacters.strip("\u{200C}", before: "a", after: "b").removed?.count == 1)
    #expect(HiddenCharacters.strip("a\r\nb\rc").text == "a\nb\nc")
  }
}

@Suite struct LongImageTilesTests {
  @Test func cutsOnlyWhatWouldShrinkPastReading() throws {
    #expect(LongImageTiles.rects(for: CGSize(width: 1000, height: 2900))?.count == 1)
    #expect(LongImageTiles.rects(for: CGSize(width: 500, height: 1900))?.count == 1)
    #expect(LongImageTiles.rects(for: CGSize(width: 600, height: 5000)) == nil)
    let tiles = try #require(LongImageTiles.rects(for: CGSize(width: 1000, height: 5000)))
    #expect(tiles.map(\.minY) == [0, 1900, 3800])
    #expect(tiles.last?.maxY == 5000)
  }
}

@Suite struct ChatHostCommandTests {
  static func offers(_ change: (inout ChatHostCommand.Offers) -> Void = { _ in }) -> ChatHostCommand.Offers {
    var offers = ChatHostCommand.Offers(agent: "codex")
    offers.setsGoals = true
    offers.plans = true
    offers.forks = true
    offers.compactInstructions = true
    change(&offers)
    return offers
  }

  @Test func readsTheCommandsOrcaRuns() {
    let offers = Self.offers()
    #expect(ChatHostCommand("/new", offers: offers) == .clear)
    #expect(ChatHostCommand("/clear now", offers: offers) == .takesNoText("clear"))
    #expect(ChatHostCommand("/compact keep the plan", offers: offers) == .compact(instructions: "keep the plan"))
    #expect(ChatHostCommand("/goal", offers: offers) == .goalMode)
    #expect(ChatHostCommand("/goal Pause", offers: offers) == .goal(.pause))
    #expect(ChatHostCommand("/goal ship it", offers: offers) == .goal(.set("ship it")))
    #expect(ChatHostCommand("/model", offers: offers) == .picker)
    #expect(ChatHostCommand("/plan", offers: offers) == .plan(true))
    #expect(ChatHostCommand("/default", offers: offers) == .plan(false))
    #expect(ChatHostCommand("/fork", offers: offers) == .fork)
    #expect(ChatHostCommand("/resume", offers: offers) == .desktopOnly)
  }

  @Test func leavesTheAgentsWordsAlone() {
    #expect(ChatHostCommand("/model a\nand more", offers: Self.offers()) == nil)
    #expect(ChatHostCommand("/goal ship", offers: Self.offers { $0.setsGoals = false }) == nil)
    #expect(ChatHostCommand("/compact", offers: Self.offers { $0.conversation = ["clear"]; $0.agentCommands = ["compact"] }) == nil)
    #expect(ChatHostCommand("/new", offers: .init(agent: "claude")) == nil)
    #expect(ChatHostCommand("hello /model", offers: Self.offers()) == nil)
  }

  @Test func aGoalLosesOnlyItsOwnCommand() {
    #expect(ChatHostCommand.objective("/goal ship it") == "ship it")
    #expect(ChatHostCommand.objective(" /goals are good ") == "/goals are good")
  }
}

@Suite struct ChatPermissionsTests {
  static func make(_ agent: String, current: JSONValue, status: JSONValue? = nil, hasModes: Bool = true) -> ChatPermissions? {
    var row = status?.objectValue ?? [:]
    row["sessionId"] = "s"
    row["agent"] = .string(agent)
    return ChatPermissions(
      agent: agent, options: ChatOptions(["models": [], "current": current]), status: ChatStatus(.object(row)), fence: 4,
      hostHasModes: hasModes)
  }

  @Test func aPickWaitsForTheNextMessage() {
    let pending = Self.make("claude", current: ["permissionMode": "ask"], status: ["permissionMode": "full-access", "launchPermissionMode": "ask"])
    #expect(pending?.saved == "full-access")
    #expect(pending?.running == "ask")
    #expect(pending?.isFullAccess == true)
    // Only Claude proves what runs from how it started.
    let codex = Self.make("codex", current: ["permissionMode": "auto"], status: ["launchPermissionMode": "ask"])
    #expect(codex?.running == nil)
  }

  @Test func ownFollowsWhatTheAgentReports() {
    let own = Self.make(
      "claude", current: ["permissionMode": "own", "reportedPermissionMode": "ask"],
      status: ["runtimePermission": ["fence": 5, "mode": "full-access"]])
    #expect(own?.effective == "full-access")
    let stale = Self.make(
      "claude", current: ["permissionMode": "own", "reportedPermissionMode": "ask"],
      status: ["runtimePermission": ["fence": 3, "mode": "full-access"]])
    #expect(stale?.effective == "ask")
  }

  @Test func olderHostsAndOtherAgents() {
    #expect(Self.make("codex", current: [:], hasModes: false)?.isFixedByHost == true)
    #expect(Self.make("codex", current: [:]) == nil)
    #expect(Self.make("pi", current: ["permissionMode": "ask"]) == nil)
    #expect(Self.make("codex", current: ["permissionMode": "accept-edits"]) == nil)
  }
}
