import Foundation

/// Commands of the agents that run in terminals, which list none themselves (native-chat-slash-commands.ts).
public struct TerminalAgentCommand: Sendable, Equatable {
  public let name: String
  public let description: String
  /// Sent on its own, it opens a screen only the terminal shows.
  let opensInTerminal: Bool

  private init(_ name: String, _ description: String, opens: Bool = false) {
    self.name = name
    self.description = description
    opensInTerminal = opens
  }

  public static func all(for agent: String?) -> [TerminalAgentCommand] {
    switch agent {
    case "claude": claude + [.init("resume", "Resume a saved chat", opens: true)]
    case "openclaude": claude + [.init("context", "Show context usage")]
    case "codex": codex
    case "omp": omp
    case "opencode", "opencode2": opencode
    default: common
    }
  }

  /// A command of the agent's own rather than a skill: it says nothing in the conversation.
  static func isBuiltIn(_ name: String, agent: String?) -> Bool {
    all(for: agent).contains { $0.name == name } || (["claude", "openclaude"].contains(agent) && ["model", "effort", "fast"].contains(name))
  }

  /// What was sent opens a screen of the agent's own.
  public static func opensInTerminal(_ text: String, agent: String?) -> Bool {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return TerminalChatOptions.opensAgentList(text, agent: agent) || all(for: agent).contains { $0.opensInTerminal && "/" + $0.name == text }
  }

  private static let claude: [TerminalAgentCommand] = [
    .init("clear", "Clear conversation history"),
    .init("compact", "Summarize and compact the conversation"),
    .init("init", "Initialize a CLAUDE.md"),
    .init("review", "Review the current changes"),
    .init("usage", "View account usage", opens: true),
    .init("status", "View status in Terminal", opens: true),
    .init("config", "Open settings in Terminal", opens: true),
    .init("help", "Show help in Terminal", opens: true),
  ]

  private static let codex: [TerminalAgentCommand] = [
    .init("model", "Choose the model and reasoning effort"),
    .init("ide", "Include IDE context"),
    .init("permissions", "Choose what Codex is allowed to do", opens: true),
    .init("keymap", "Remap TUI shortcuts", opens: true),
    .init("vim", "Toggle Vim mode"),
    .init("experimental", "Toggle experimental features", opens: true),
    .init("approve", "Approve one auto-review retry"),
    .init("memories", "Configure memory use", opens: true),
    .init("skills", "Manage and use skills", opens: true),
    .init("import", "Import setup from Claude Code"),
    .init("hooks", "View lifecycle hooks"),
    .init("review", "Review the current changes", opens: true),
    .init("rename", "Rename the current thread", opens: true),
    .init("new", "Start a new chat"),
    .init("archive", "Archive this session and exit"),
    .init("delete", "Delete this session and exit"),
    .init("resume", "Resume a saved chat", opens: true),
    .init("fork", "Fork the current chat"),
    .init("app", "Continue in Codex Desktop"),
    .init("init", "Create an AGENTS.md file"),
    .init("compact", "Compact the conversation"),
    .init("plan", "Switch to Plan mode"),
    .init("goal", "Set or view the goal"),
    .init("agent", "Switch the active agent thread"),
    .init("side", "Start a side conversation"),
    .init("copy", "Copy the last response as markdown"),
    .init("raw", "Toggle raw scrollback mode"),
    .init("diff", "Show the working diff"),
    .init("mention", "Mention a file"),
    .init("status", "Show session configuration and usage", opens: true),
    .init("usage", "View account usage", opens: true),
    .init("title", "Configure the terminal title", opens: true),
    .init("statusline", "Configure the status line", opens: true),
    .init("theme", "Choose a syntax highlighting theme", opens: true),
    .init("pets", "Choose or hide the terminal pet", opens: true),
    .init("mcp", "List configured MCP tools"),
    .init("plugins", "Browse plugins", opens: true),
    .init("logout", "Log out of Codex"),
    .init("exit", "Exit Codex"),
    .init("feedback", "Send logs to maintainers", opens: true),
    .init("ps", "List background terminals"),
    .init("stop", "Stop all background terminals"),
    .init("clear", "Clear the terminal and start a new chat"),
    .init("personality", "Choose a communication style"),
    .init("subagents", "Switch the active agent thread", opens: true),
  ]

  private static let omp: [TerminalAgentCommand] = [
    .init("model", "Open the model selector in Terminal", opens: true),
    .init("switch", "Open the temporary model selector in Terminal", opens: true),
    .init("plan", "Toggle plan mode"),
    .init("compact", "Compact conversation context"),
    .init("clear", "Clear context while keeping the session"),
    .init("new", "Start a new session"),
    .init("resume", "Resume a session; without arguments, choose in Terminal", opens: true),
    .init("fork", "Fork from a previous message in Terminal", opens: true),
    .init("branch", "Rewind to a previous message in Terminal", opens: true),
    .init("tree", "Browse the session tree in Terminal", opens: true),
    .init("session", "Show session information and controls"),
    .init("rename", "Rename the session"),
    .init("context", "Show estimated context usage"),
    .init("usage", "Show provider usage and limits"),
    .init("fast", "Toggle priority service tier"),
    .init("tools", "Show tools visible to the agent"),
    .init("jobs", "Show background jobs"),
    .init("git", "Open the Git viewer in Terminal", opens: true),
    .init("export", "Export the session to HTML"),
    .init("settings", "Open settings in Terminal", opens: true),
    .init("extensions", "Open the extension dashboard in Terminal", opens: true),
    .init("hotkeys", "Show keyboard shortcuts in Terminal", opens: true),
  ]

  private static let opencode: [TerminalAgentCommand] = [
    .init("clear", "Clear the conversation"),
    .init("models", "Open the model selector in Terminal", opens: true),
    .init("agents", "Choose the agent in Terminal", opens: true),
    .init("sessions", "Switch sessions in Terminal", opens: true),
    .init("resume", "Resume a saved chat", opens: true),
    .init("skills", "Browse skills in Terminal", opens: true),
    .init("mcps", "Manage MCP servers in Terminal", opens: true),
    .init("connect", "Connect a provider in Terminal", opens: true),
    .init("status", "View status in Terminal", opens: true),
    .init("themes", "Choose a theme in Terminal", opens: true),
    .init("diff", "Open the diff viewer in Terminal", opens: true),
    .init("editor", "Open your editor in Terminal", opens: true),
    .init("debug", "View debug info in Terminal", opens: true),
    .init("help", "Show help in Terminal", opens: true),
    .init("fork", "Fork the session in Terminal", opens: true),
    .init("rename", "Rename the session in Terminal", opens: true),
    .init("timeline", "Browse the session timeline in Terminal", opens: true),
    .init("export", "Export the session in Terminal", opens: true),
  ]

  private static let common: [TerminalAgentCommand] = [
    .init("clear", "Clear the conversation"),
    .init("help", "Show available commands"),
  ]
}
