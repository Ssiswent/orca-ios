import Foundation

/// A message the chat's host or Orca runs instead of sending it to the agent
/// (structured-agent-session-composer.ts, use-mobile-native-chat-orca-commands.tsx).
public enum ChatHostCommand: Sendable, Equatable {
  case clear
  case compact(instructions: String?)
  case goal(ChatSessionModel.GoalChange)
  /// `/goal` alone: the next message is the goal.
  case goalMode
  case option(key: String, value: String)
  /// `/model` or `/effort` alone opens the picker.
  case picker
  case plan(Bool)
  case mcp
  case usage
  case fork
  /// Text after a command that takes none.
  case takesNoText(String)
  case desktopOnly

  /// What this chat can run besides its options.
  public struct Offers: Sendable {
    public var agent: String?
    public var setsGoals = false
    public var showsMCP = false
    public var showsUsage = false
    public var forks = false
    public var plans = false
    /// The host's own conversation commands; nil on one that doesn't say.
    public var conversation: [String]?
    public var compactInstructions = false
    /// Commands the agent advertises.
    public var agentCommands: [String] = []

    public init(agent: String?) { self.agent = agent }
  }

  public init?(_ text: String, offers: Offers) {
    guard text.hasPrefix("/") else { return nil }
    let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst()
      .split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: \.isWhitespace).map(String.init)
    guard let typed = parts.first?.lowercased(), !typed.isEmpty else { return nil }
    let argument = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
    let name = typed == "new" && ["codex", "antigravity"].contains(offers.agent ?? "") ? "clear" : typed
    // Other commands take one line; a longer message that starts with their name is for the agent.
    guard !argument.contains(where: \.isNewline) || name == "clear" || name == "compact" else { return nil }
    switch name {
    case "clear":
      self = argument.isEmpty ? .clear : .takesNoText(typed)
    case "compact":
      // The agent's own, where the host runs none.
      if let conversation = offers.conversation, !conversation.contains(name), offers.agentCommands.contains(name) { return nil }
      if !argument.isEmpty, !offers.compactInstructions {
        self = .takesNoText(typed)
      } else {
        self = .compact(instructions: argument.isEmpty ? nil : argument)
      }
    case "goal":
      guard offers.setsGoals else { return nil }
      self = switch argument.lowercased() {
      case "": .goalMode
      case "pause": .goal(.pause)
      case "resume": .goal(.resume)
      case "clear": .goal(.clear)
      default: .goal(.set(argument))
      }
    case "plan" where offers.plans && argument.isEmpty: self = .plan(true)
    case "default" where offers.plans && argument.isEmpty && ["codex", "opencode", "opencode2"].contains(offers.agent ?? ""):
      self = .plan(false)
    case "model", "effort": self = argument.isEmpty ? .picker : .option(key: name, value: argument)
    case "mcp" where offers.showsMCP: self = .mcp
    case "usage" where offers.showsUsage && argument.isEmpty: self = .usage
    case "fork" where offers.forks: self = argument.isEmpty ? .fork : .takesNoText(typed)
    case "resume" where offers.agentCommands.contains(name) == false: self = .desktopOnly
    default: return nil
    }
  }

  /// A goal mode message without the `/goal` it may still start with.
  public static func objective(_ text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.lowercased().hasPrefix("/goal") else { return trimmed }
    let rest = trimmed.dropFirst(5)
    guard rest.isEmpty || rest.first?.isWhitespace == true else { return trimmed }
    return rest.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
