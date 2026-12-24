import Testing

@testable import OrcaCore

@Suite struct ChatAgentSwitchTests {
  private let catalog = ChatOptions([
    "models": [
      [
        "id": "a", "label": "A", "isDefault": true, "supportsFastMode": true, "defaultReasoningEffort": "low",
        "supportedReasoningEfforts": [["value": "low", "label": "Low"], ["value": "high", "label": "High"]],
      ],
      ["id": "b", "label": "B", "supportedReasoningEfforts": [["value": "low", "label": "Low"]]],
    ]
  ])

  @Test func foldsTheStatusFeed() throws {
    var held: [String: ChatStatus] = [:]
    ChatStatus.fold(
      &held,
      ["type": "snapshot", "sessions": [["sessionId": "s1", "agent": "claude"], ["sessionId": "s2", "agent": "codex"]]])
    #expect(held.count == 2)
    ChatStatus.fold(
      &held,
      [
        "type": "status",
        "session": [
          "sessionId": "s1", "agent": "claude",
          "stagedTargetSelection": ["agent": "codex", "options": ["model": "b"], "changedBy": ["via": "cli", "at": 1]],
        ],
      ])
    let staged = try #require(held["s1"]?.stagedTarget)
    #expect(staged.agent == "codex" && staged.options == ["model": "b"] && staged.via == "cli")
    ChatStatus.fold(&held, ["type": "removed", "sessionIds": ["s2"]])
    #expect(held.keys.sorted() == ["s1"])
    ChatStatus.fold(&held, ["type": "something-newer"])
    #expect(held.count == 1)
  }

  @Test func anotherModelDropsThePicksItLacks() {
    var seeded = catalog
    seeded.effort = "high"
    let plain = ChatTargetSelection(agent: "codex")
    #expect(seeded.applying(plain).effort == "high")
    let high = seeded.changing("effort", to: "high", in: plain)
    let fast = seeded.changing("fastMode", to: "true", in: high)
    #expect(fast.options == ["effort": "high", "fastMode": "true"])
    let other = seeded.changing("model", to: "b", in: fast)
    #expect(other.options == ["model": "b"] && other.modelLabel == "B")
    #expect(seeded.applying(other).effort != "high")
  }

  @Test func readsASwitchFromAStatusRow() throws {
    let change = try #require(
      HarnessSwitch([
        "fromAgent": "claude", "toAgent": "codex", "fromModelLabel": "Opus", "toModel": "gpt",
        "changedBy": ["via": "cli", "at": 5],
      ]))
    #expect(change.fromModel == "Opus" && change.toModel == "gpt" && change.via == "cli" && change.changedAt == 5)
    #expect(HarnessSwitch(["fromAgent": "claude"]) == nil)
  }
}
