import Foundation
import Testing

@testable import OrcaCore

@Suite struct TerminalChatOptionsTests {
  private func claude() throws -> TerminalChatOptions { try #require(TerminalChatOptions(agent: "claude")) }

  @Test func onlyAgentsWithCommandsHaveOptions() {
    #expect(["claude", "codex", "grok", "omp"].allSatisfy { TerminalChatOptions(agent: $0) != nil })
    #expect(TerminalChatOptions(agent: "opencode") == nil)
  }

  @Test func namesNoModelUntilOneIsKnown() throws {
    var options = try claude()
    #expect(options.modelId == nil)
    #expect(options.options.currentModel == nil)
    #expect(options.efforts.isEmpty)
    options.fill(["effort": "high"])
    #expect(options.effort == "high")
    #expect(options.efforts.count == 5)
    let grok = try #require(TerminalChatOptions(agent: "grok"))
    #expect(grok.model?.label == "Grok 4.7")
  }

  @Test func theSameReportAgainKeepsANewerPick() throws {
    var options = try claude()
    options.heard(model: "claude-opus-5-5", effort: "high", session: "s")
    #expect(options.modelId == "opus")
    #expect(options.source(of: "model") == .reported)
    options.took("model", "haiku", from: options.ground(for: "model", "haiku"))
    #expect(options.effort == nil)
    options.took("effort", "low", from: options.ground(for: "effort", "low"))
    options.heard(model: "claude-opus-5-5", effort: "high", session: "s")
    #expect(options.modelId == "haiku")
    #expect(options.effort == "low")
    #expect(options.source(of: "effort") == .sent)
    options.heard(model: "claude-opus-5-5", effort: "medium", session: "s")
    #expect(options.modelId == "haiku")
    #expect(options.effort == "medium")
    // A new session says what it runs afresh.
    options.heard(model: "claude-opus-5-5", effort: "medium", session: "next")
    #expect(options.modelId == "opus")
    #expect(options.effort == "medium")
  }

  @Test func fastModeFlipsOnlyFromAKnownValue() throws {
    var options = try claude()
    options.heard(model: "opus", effort: nil, session: "s")
    #expect(options.fastMode == nil)
    #expect(options.offersFastMode)
    options.record("/fast")
    #expect(options.fastMode == nil)
    options.fill(["fastMode": "true"])
    #expect(options.fastMode == nil)
    #expect(options.command(for: "fastMode", "true") == "/fast")
  }

  @Test func typedCommandsCount() throws {
    var options = try claude()
    options.record("/model sonnet")
    options.record("/effort xhigh")
    #expect(options.modelId == "sonnet")
    #expect(options.effort == "xhigh")
    options.record("/effort sideways")
    options.record("/model please tell me")
    #expect(options.modelId == "sonnet")
    #expect(options.effort == "xhigh")
    options.record("/model")
    #expect(options.modelId == nil)
    #expect(TerminalAgentCommand.opensInTerminal("/model", agent: "codex"))
    #expect(!TerminalAgentCommand.opensInTerminal("/model opus", agent: "claude"))
  }

  @Test func launchOptionsFillGapsOnly() throws {
    var options = try claude()
    options.fill(["model": "opus", "effort": "max"])
    #expect(options.modelId == "opus")
    #expect(options.effort == "max")
    options.heard(model: "sonnet", effort: "low", session: "s")
    options.fill(["model": "opus", "effort": "max"])
    #expect(options.modelId == "sonnet")
    #expect(options.effort == "low")
  }

  @Test func aReportWhileTypingKeepsTheLastWord() throws {
    var options = try claude()
    options.heard(model: "opus", effort: "high", session: "s")
    let ground = options.ground(for: "effort", "low")
    options.heard(model: "opus", effort: "max", session: "s")
    options.took("effort", "low", from: ground)
    #expect(options.effort == "max")
  }

  @Test func codexAndOmpChangeElsewhere() throws {
    var codex = try #require(TerminalChatOptions(agent: "codex"))
    codex.heard(model: "gpt-7-nova", effort: "high", session: "s")
    #expect(codex.modelId == "gpt-7-nova")
    #expect(codex.model?.label == "GPT 7 Nova")
    #expect(codex.modelChange == .agentList)
    var omp = try #require(TerminalChatOptions(agent: "omp"))
    omp.switchesModels = false
    #expect(omp.modelChange == .atStart)
    omp.switchesModels = true
    omp.heard(model: "openrouter/qwen/qwen3", effort: nil, session: "s")
    #expect(omp.modelId == "openrouter/qwen/qwen3")
    #expect(omp.command(for: "model", "a/b") == "/orca-model a/b")
  }

  @Test func museKeepsItsEffortWithoutAModel() throws {
    var muse = try #require(TerminalChatOptions(agent: "muse"))
    #expect(muse.models.isEmpty && muse.efforts.count == 7)
    #expect(muse.modelChange == .atStart && muse.effortChange == .command && !muse.canList)
    muse.heard(model: nil, effort: "high", session: "s")
    #expect(muse.effort == "high" && muse.source(of: "effort") == .reported)
    muse.took("effort", "low", from: muse.ground(for: "effort", "low"))
    muse.heard(model: nil, effort: "high", session: "s")
    #expect(muse.effort == "low")
    // Naming its model keeps the level.
    muse.heard(model: "muse-spark", effort: nil, session: "s")
    #expect(muse.model != nil && muse.effort == "low" && muse.efforts.count == 7)
    var claude = try claude()
    claude.heard(model: nil, effort: "high", session: "s")
    #expect(claude.effort == nil)
  }

  @Test func theComputersListReplacesTheSeeds() throws {
    let reply: JSONValue = [
      "success": true, "catalogOrigin": "probe",
      "models": [
        ["id": "claude-opus-5-5", "label": "Opus 5.5", "thinkingLevels": [["id": "low", "label": "Low"], ["id": "high", "label": "High"]],
          "supportsFastMode": true],
        ["id": "old", "label": "Old", "hidden": true],
      ],
    ]
    var options = try claude()
    options.heard(model: "claude-opus-5-5", effort: "high", session: "s")
    options.replace(try #require(TerminalChatOptions.models(discovered: reply)))
    options.heard(model: "claude-opus-5-5", effort: "high", session: "s")
    #expect(options.modelId == "claude-opus-5-5")
    #expect(options.model?.label == "Opus 5.5")
    #expect(options.effort == "high")
    #expect(options.models.count == 1)
    #expect(TerminalChatOptions.models(discovered: ["success": true, "catalogOrigin": "spec", "models": [["id": "a"]]]) == nil)
  }

  @Test func namesModelsTheAgentDidNotList() {
    #expect(TerminalChatOptions.label("claude-opus-5-5[1m]", agent: "claude") == "Opus 5.5 (1M context)")
    #expect(TerminalChatOptions.label("gpt-4o-2024-08-06", agent: "codex") == "GPT 4O 2024 08 06")
    #expect(TerminalChatOptions.label("openrouter/grok-4-1-fast", agent: "grok") == "Openrouter Grok 4.1 Fast")
    #expect(TerminalChatOptions.match("claude-sonnet-5-5", in: [], unlistedRoute: true, selected: "openrouter/claude-sonnet-5-5") == "openrouter/claude-sonnet-5-5")
  }
}

@Suite struct TerminalPromptClearTests {
  @Test func clearsWhatTheDraftHolds() {
    #expect(ChatSessionModel.clear("")?.count == 34)
    #expect(ChatSessionModel.clear("one\ntwo\r\nthree")?.count == 42)
    #expect(ChatSessionModel.clear(nil)?.count == 58)
    #expect(ChatSessionModel.clear(String(repeating: "x\n", count: 15)) == nil)
  }
}
