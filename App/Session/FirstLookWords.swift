import OrcaCore

/// What a new bot finds as it first looks around (bot-first-look-words.ts).
extension FirstLook.Row {
  private static let namesShown = 3

  private var named: String {
    let shown = names.prefix(Self.namesShown).joined(separator: ", ")
    let more = names.count - Self.namesShown
    guard more > 0 else { return shown }
    return String(localized: "bots.firstScreen.namesMore", defaultValue: "\(shown) and \(more) more")
  }

  var words: String {
    guard state == .done else {
      return switch area {
      case .projects: String(localized: "bots.firstScreen.projectsReading", defaultValue: "Projects: looking at what you have in Orca…")
      case .github: String(localized: "bots.firstScreen.githubReading", defaultValue: "GitHub: reading your open PRs…")
      case .linear: String(localized: "bots.firstScreen.linearReading", defaultValue: "Linear: reading your open issues…")
      case .workspaces:
        String(localized: "bots.firstScreen.workspacesReading", defaultValue: "Workspaces: looking at what your agents are doing…")
      case .tools: String(localized: "bots.firstScreen.toolsReading", defaultValue: "Your tools: MCP servers…")
      }
    }
    switch (area, count) {
    case (.projects, nil): return String(localized: "bots.firstScreen.projectsDone", defaultValue: "Looked at your projects")
    case (.projects, 0): return String(localized: "bots.firstScreen.projectsNone", defaultValue: "No projects in Orca yet")
    case (.projects, 1): return String(localized: "bots.firstScreen.projectsOne", defaultValue: "Found 1 project: \(named)")
    case (.projects, let count?):
      return String(localized: "bots.firstScreen.projectsMany", defaultValue: "Found \(count) projects: \(named)")
    case (.github, nil): return String(localized: "bots.firstScreen.githubDone", defaultValue: "GitHub: looked at your work")
    case (.github, 1): return String(localized: "bots.firstScreen.githubOne", defaultValue: "GitHub: 1 open PR of yours")
    case (.github, let count?): return String(localized: "bots.firstScreen.githubMany", defaultValue: "GitHub: \(count) open PRs of yours")
    case (.linear, nil): return String(localized: "bots.firstScreen.linearDone", defaultValue: "Linear: looked at your issues")
    case (.linear, let count?) where more:
      return String(localized: "bots.firstScreen.linearMore", defaultValue: "Linear: \(count)+ open issues assigned to you")
    case (.linear, 1): return String(localized: "bots.firstScreen.linearOne", defaultValue: "Linear: 1 open issue assigned to you")
    case (.linear, let count?):
      return String(localized: "bots.firstScreen.linearMany", defaultValue: "Linear: \(count) open issues assigned to you")
    case (.workspaces, nil): return String(localized: "bots.firstScreen.workspacesDone", defaultValue: "Looked at your workspaces")
    case (.workspaces, 0): return String(localized: "bots.firstScreen.workspacesNone", defaultValue: "No workspaces with an agent open")
    case (.workspaces, 1): return String(localized: "bots.firstScreen.workspacesOne", defaultValue: "Workspaces: 1 with an agent open")
    case (.workspaces, let count?):
      return String(localized: "bots.firstScreen.workspacesMany", defaultValue: "Workspaces: \(count) with an agent open")
    case (.tools, nil): return String(localized: "bots.firstScreen.toolsDone", defaultValue: "Looked at your MCP servers")
    case (.tools, 0): return String(localized: "bots.firstScreen.toolsNone", defaultValue: "No MCP servers yet")
    case (.tools, 1): return String(localized: "bots.firstScreen.toolsOne", defaultValue: "1 MCP server: \(named)")
    case (.tools, let count?): return String(localized: "bots.firstScreen.toolsMany", defaultValue: "\(count) MCP servers: \(named)")
    }
  }

  var entry: ChatCardLook.Entry {
    let mark: ChatCardLook.Mark =
      switch state {
      case .running: .spinner
      case .done: .icon(.check)
      case .stopped: .icon(.x)
      }
    return .init(mark: mark, title: words)
  }
}
