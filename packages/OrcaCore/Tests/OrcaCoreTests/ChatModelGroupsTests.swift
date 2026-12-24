import Testing

@testable import OrcaCore

@Suite struct ChatModelGroupsTests {
  private func models(_ rows: [(String, String?)], default first: String? = nil) -> [ChatOptions.Model] {
    ChatOptions(.object(["models": .array(rows.map { id, resolved in
      var row: [String: JSONValue] = ["id": .string(id), "isDefault": .bool(id == first)]
      if let resolved { row["resolvedModel"] = .string(resolved) }
      return .object(row)
    })])).models
  }

  @Test func foldsOlderClaudeModelsAndHidesCoveredAliases() {
    let listed = models([
      ("opus", "claude-opus-5-5"), ("claude-opus-5-5", "claude-opus-5-5"), ("claude-opus-4-8", nil), ("opusplan", "claude-opus-5-5"),
      ("sonnet", "claude-sonnet-5-5"), ("vendor/claude-opus-4-1", nil),
    ])
    let groups = ChatModelGroups(listed, agent: "claude", selected: nil)
    #expect(groups.current.map(\.id) == ["claude-opus-5-5", "sonnet", "vendor/claude-opus-4-1"])
    #expect(groups.hidden.map(\.id) == ["opus"])
    #expect(Set(groups.legacy.map(\.id)) == ["claude-opus-4-8", "opusplan"])
    // The one in use stays listed.
    #expect(ChatModelGroups(listed, agent: "claude", selected: "opus").current.first?.id == "opus")
  }

  @Test func foldsSupersededCodexModels() {
    let listed = models([("gpt-6.2-sol", nil), ("gpt-6.1-sol", nil), ("gpt-6-luna", nil), ("gpt-6-sol", nil), ("gpt-5.9-sol", nil)])
    let groups = ChatModelGroups(listed, agent: "codex", selected: nil)
    #expect(groups.current.map(\.id) == ["gpt-6.2-sol", "gpt-6.1-sol", "gpt-6-luna"])
    #expect(groups.legacy.map(\.id) == ["gpt-6-sol", "gpt-5.9-sol"])
  }

  @Test func anotherAgentsListStaysWhole() {
    #expect(ChatModelGroups(models([("a-1", nil), ("a-2", nil)]), agent: "grok", selected: nil).current.count == 2)
  }

  @Test func aPickShowsOverWhatTheHostSaid() {
    let options = ChatOptions(["models": [["id": "a", "defaultEffort": "low"], ["id": "b", "defaultEffort": "high"]], "current": ["model": "a", "effort": "low"]])
    #expect(options.setting("model", to: "b").effort == "high")
    #expect(options.setting("effort", to: "max").effort == "max")
    #expect(options.setting("permissionMode", to: "ask").permissionMode == "ask")
  }
}
