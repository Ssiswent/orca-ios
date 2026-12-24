import Foundation

/// Which approvals a chat asks for (agent-chat-permission-support.ts).
public enum ChatPermissionMode: String, Sendable, CaseIterable {
  case ask
  case acceptEdits = "accept-edits"
  case auto
  case fullAccess = "full-access"

  /// The modes an agent's chats offer; nil for one that asks no approvals, or that this client doesn't know.
  public static func offered(by agent: String) -> [ChatPermissionMode]? {
    switch agent {
    case "claude", "antigravity", "qwen-code", "devin", "codebuddy": allCases
    case "codex", "copilot", "kimi", "goose", "droid": [.ask, .auto, .fullAccess]
    case "hermes": [.ask, .acceptEdits, .fullAccess]
    case "grok", "opencode", "opencode2", "omp", "cursor", "kiro", "kilo", "mimo-code", "gemini", "cline", "dsh", "qoder-cn", "muse":
      [.ask, .fullAccess]
    default: nil
    }
  }
}

/// The permissions a chat runs with (structured-agent-session-permission-option.ts).
public struct ChatPermissions: Sendable, Equatable {
  /// Follows the agent's own settings rather than one of Orca's modes.
  public static let own = "own"

  public var agent: String
  public var modes: [ChatPermissionMode]
  /// The saved choice: a mode, or `own`. Nil where an older host applies one setting to every chat.
  public var saved: String?
  /// What the agent says it runs with, under `own`.
  public var reported: String?
  /// What it still runs with until the next message, when that isn't the saved choice.
  public var running: String?

  public var isFixedByHost: Bool { saved == nil }

  /// The mode in force: what still runs, else what the agent reports, else the choice itself.
  public var effective: String? { saved == Self.own ? running ?? reported ?? saved : saved }
  public var isFullAccess: Bool { effective == ChatPermissionMode.fullAccess.rawValue }

  init?(agent: String?, options: ChatOptions?, status: ChatStatus?, fence: Int?, hostHasModes: Bool) {
    guard let agent, let modes = ChatPermissionMode.offered(by: agent), let options else { return nil }
    self.agent = agent
    self.modes = modes
    guard let saved = status?.permissionMode ?? options.permissionMode else {
      guard !hostHasModes else { return nil }
      return
    }
    guard saved == Self.own || modes.contains(where: { $0.rawValue == saved }) else { return nil }
    self.saved = saved
    if saved == Self.own { reported = status?.reportedPermission(since: fence) ?? options.reportedPermissionMode }
    // Only Claude proves what it runs from how it was started: it applies a pick by restarting.
    let running = status?.runningPermissionMode ?? (agent == "claude" ? status?.launchPermissionMode : nil)
    if running != saved { self.running = running }
  }
}
