import Foundation

/// The jobs Source Control hands to an agent, each with its own saved recipe (source-control-ai-actions.ts).
public enum SourceControlAgentAction: String, Sendable, Hashable {
  case fixChecks, resolveConflicts, resolveComments, fixCommitFailure

  /// What the host files the launch under.
  public var launchSource: String {
    switch self {
    case .fixChecks, .resolveComments: "task_page"
    case .resolveConflicts: "conflict_resolution"
    case .fixCommitFailure: "source_control_recovery"
    }
  }
}

/// How an action runs, as saved in the desktop's Source Control AI settings with the project's own on top.
public struct SourceControlRecipe: Sendable, Equatable {
  private struct Choice: Sendable, Equatable {
    var agent: String
    var value: String?
  }

  /// The agent saved for the action; nil follows the host's default.
  public private(set) var agent: String?
  /// Wraps the prompt at `{basePrompt}`.
  private var template: String?
  private var arguments: String?
  /// `chat` or `terminal`, meant for `agent`.
  private var surface: String?
  private var choices: [String: Choice] = [:]

  init(settings: JSONValue?, repo: JSONValue?, action: SourceControlAgentAction) {
    let global = settings?["sourceControlAi"]?["actions"]?[action.rawValue]
    let own = repo?["sourceControlAi"]?["actionOverrides"]?[action.rawValue].flatMap { $0.objectValue == nil ? nil : $0 }
    let ownsAgent = own?["agentId"] != nil
    // The settings' custom command isn't an agent a workspace can start.
    agent = (ownsAgent ? own : global)?["agentId"]?.stringValue.flatMap { $0 == "custom" ? nil : $0 }
    template = own?["commandInputTemplate"]?.stringValue ?? global?["commandInputTemplate"]?.stringValue
    let ownsArguments = own?["agentArgs"] != nil
    arguments = ownsArguments ? Self.arguments(own) ?? "" : Self.arguments(global)
    surface = own?["surface"]?.stringValue ?? (ownsAgent ? nil : global?["surface"]?.stringValue)

    let ownChoices = Self.model(own?["launchPreferences"])
    let globalChoices = Self.model(global?["launchPreferences"])
    if own == nil {
      choices = globalChoices.choices
    } else if ownsArguments || ownChoices.replaces {
      choices = ownChoices.choices
    } else {
      choices = globalChoices.choices.merging(ownChoices.choices) { $1 }
    }
    let permission = own?["launchPreferences"] ?? (ownsAgent ? nil : global?["launchPreferences"])
    if let agent = permission?["agentId"]?.stringValue, let mode = permission?["permissionMode"]?.stringValue {
      choices["permissionMode"] = Choice(agent: agent, value: mode)
    }
  }

  /// The saved flags; ones the settings page keeps apart go back where they were typed.
  private static func arguments(_ recipe: JSONValue?) -> String? {
    guard let raw = recipe?["agentArgs"]?.stringValue else { return nil }
    let units = Array(raw.utf16)
    var text = "", cursor = 0
    for node in recipe?["argumentChoices"]?["nodes"]?.arrayValue ?? [] {
      guard let at = node["at"]?.intValue, let flag = node["text"]?.stringValue, at >= cursor, at <= units.count else { continue }
      text += String(decoding: units[cursor..<at], as: UTF16.self) + " \(flag) "
      cursor = at
    }
    return (text + String(decoding: units[cursor...], as: UTF16.self)).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// A saved model and its options; `replaces` when they stand alone rather than add to the wider setting's.
  private static func model(_ preferences: JSONValue?) -> (choices: [String: Choice], replaces: Bool) {
    guard let preferences, let agent = preferences["agentId"]?.stringValue else { return ([:], false) }
    var found: [String: Choice] = [:]
    if let selection = preferences["modelSelection"], selection.objectValue != nil {
      var entries = selection["options"]?.objectValue ?? [:]
      entries["model"] = selection["model"]
      for (key, entry) in entries {
        if let agent = entry["agentId"]?.stringValue { found[key] = Choice(agent: agent, value: entry["value"]?.stringValue) }
      }
      return (found, selection["base"]?.stringValue == "default")
    }
    for (key, value) in preferences["options"]?.objectValue ?? [:] {
      found[key] = Choice(agent: agent, value: value.stringValue)
    }
    if let model = preferences["model"]?.stringValue { found["model"] = Choice(agent: agent, value: model) }
    return (found, !found.isEmpty)
  }

  /// The prompt inside the saved template; empty when the template was cleared.
  public func prompt(_ base: String) -> String {
    let template = template?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "{basePrompt}"
    let filled = template.replacing(/\{\{\s*basePrompt\s*\}\}|\{\s*basePrompt\s*\}/) { _ in base }
    return filled.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// What a launch of `agent` carries: only values saved for that agent.
  public func launch(of agent: String, capabilities: Set<String>) -> AgentLaunchChoices {
    var launch = AgentLaunchChoices()
    launch.arguments = arguments
    let bound = choices.compactMapValues { $0.agent == agent ? $0.value : nil }
    if capabilities.contains(HostCapability.launchChatOptions) { launch.options = bound }
    if self.agent == agent {
      launch.prefersChat = surface == "chat"
      launch.terminalOnly = surface == "terminal" && capabilities.contains(HostCapability.launchSurface)
    }
    return launch
  }
}

/// A launch's own flags, model and place, over the agent's settings on the host.
public struct AgentLaunchChoices: Sendable, Equatable {
  public var arguments: String?
  /// `model`, `permissionMode` and the model's options.
  public var options: [String: String] = [:]
  public var prefersChat = false
  public var terminalOnly = false

  public init() {}
}

/// Why no agent could be picked for an action.
public enum SourceControlAgentFailure: Error, Sendable, Equatable { case unreadable, savedAgentMissing, noAgent }

extension HostAPI {
  /// The agent an action starts in the workspace and its recipe: the one saved for it, never another in its place;
  /// else the host's default when it is there, else the first found. `action` nil uses no recipe.
  public func sourceControlAgent(for action: SourceControlAgentAction?, worktreeId: String, repoId: String) async throws -> (
    agent: String, recipe: SourceControlRecipe?
  ) {
    async let agents = launchableAgents(worktreeId: worktreeId)
    async let settings = try? connection.request("settings.get", [:])
    async let repos = try? connection.request("repo.list", [:])
    let (found, saved, list) = await (agents, settings, repos)
    guard let found else { throw SourceControlAgentFailure.unreadable }
    let repo = (list?["repos"]?.arrayValue ?? []).first { $0["id"]?.stringValue == repoId }
    let recipe = action.map { SourceControlRecipe(settings: saved?["settings"], repo: repo, action: $0) }
    if let agent = recipe?.agent {
      guard found.contains(agent) else { throw SourceControlAgentFailure.savedAgentMissing }
      return (agent, recipe)
    }
    guard let first = found.first else { throw SourceControlAgentFailure.noAgent }
    return (first, recipe)
  }
}
