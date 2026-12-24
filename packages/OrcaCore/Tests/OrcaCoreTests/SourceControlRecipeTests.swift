import Testing

@testable import OrcaCore

@Suite struct SourceControlRecipeTests {
  private func settings(_ recipe: JSONValue) -> JSONValue { ["sourceControlAi": ["actions": ["fixChecks": recipe]]] }
  private func repo(_ recipe: JSONValue) -> JSONValue { ["sourceControlAi": ["actionOverrides": ["fixChecks": recipe]]] }
  private let all: Set<String> = [HostCapability.launchChatOptions, HostCapability.launchSurface]

  @Test func nothingSavedSendsThePromptAsItIs() {
    let recipe = SourceControlRecipe(settings: nil, repo: nil, action: .fixChecks)
    #expect(recipe.agent == nil)
    #expect(recipe.prompt("fix {it}") == "fix {it}")
    #expect(recipe.launch(of: "claude", capabilities: all) == AgentLaunchChoices())
  }

  @Test func templatesWrapThePromptAndAnEmptyOneStaysEmpty() {
    let wrapped = SourceControlRecipe(
      settings: settings(["commandInputTemplate": "/fix {{ basePrompt }} {other}"]), repo: nil, action: .fixChecks)
    #expect(wrapped.prompt("a $1 {basePrompt}") == "/fix a $1 {basePrompt} {other}")
    let empty = SourceControlRecipe(settings: settings(["commandInputTemplate": " "]), repo: nil, action: .fixChecks)
    #expect(empty.prompt("a").isEmpty)
  }

  @Test func theProjectsOwnAgentLeavesTheGlobalSurfaceBehind() {
    let global = settings(["agentId": "claude", "surface": "terminal", "agentArgs": "--fast"])
    let shared = SourceControlRecipe(settings: global, repo: nil, action: .fixChecks)
    #expect(shared.launch(of: "claude", capabilities: all).terminalOnly)
    #expect(!shared.launch(of: "codex", capabilities: all).terminalOnly)
    #expect(!shared.launch(of: "claude", capabilities: []).terminalOnly)
    let own = SourceControlRecipe(settings: global, repo: repo(["agentId": "codex"]), action: .fixChecks)
    #expect(own.agent == "codex")
    #expect(!own.launch(of: "codex", capabilities: all).terminalOnly)
    #expect(own.launch(of: "codex", capabilities: all).arguments == "--fast")
    // An explicit null goes back to the host's default agent.
    #expect(SourceControlRecipe(settings: global, repo: repo(["agentId": .null]), action: .fixChecks).agent == nil)
    #expect(SourceControlRecipe(settings: settings(["agentId": "custom"]), repo: nil, action: .fixChecks).agent == nil)
  }

  @Test func modelsReachOnlyTheirAgentAndHostsThatReadThem() {
    let global = settings([
      "agentId": "claude",
      "launchPreferences": ["agentId": "claude", "model": "opus", "options": ["effort": "high"], "permissionMode": "plan"],
    ])
    let recipe = SourceControlRecipe(settings: global, repo: nil, action: .fixChecks)
    #expect(
      recipe.launch(of: "claude", capabilities: all).options == ["model": "opus", "effort": "high", "permissionMode": "plan"])
    #expect(recipe.launch(of: "codex", capabilities: all).options.isEmpty)
    #expect(recipe.launch(of: "claude", capabilities: []).options.isEmpty)
    let own = repo([
      "launchPreferences": [
        "agentId": "claude", "modelSelection": ["base": "inherit", "options": ["effort": ["agentId": "claude", "value": "low"]]],
      ]
    ])
    let merged = SourceControlRecipe(settings: global, repo: own, action: .fixChecks)
    #expect(merged.launch(of: "claude", capabilities: all).options == ["model": "opus", "effort": "low"])
  }

  @Test func flagsKeptApartGoBackInPlace() {
    let recipe = SourceControlRecipe(
      settings: settings([
        "agentArgs": "--a  --b", "argumentChoices": ["syntaxAgent": "claude", "nodes": [["at": 4, "text": "--model opus"]]],
      ]), repo: nil, action: .fixChecks)
    #expect(recipe.launch(of: "claude", capabilities: []).arguments == "--a  --model opus  --b")
  }
}
