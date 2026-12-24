import Foundation

/// The agent a terminal tab runs, as its hooks last reported it on the tab's row.
/// Mirrors `mobile-terminal-tab-agent.ts` and `agent-smart-keys.ts` in stablyai/orca.
public struct TerminalAgent: Sendable, Equatable {
  public private(set) var id: String
  private var state: String?
  private var interactivePrompt: String?
  private var toolName: String?

  /// Nil for a shell, or a tab whose agent has finished and handed the prompt back.
  init?(tab json: JSONValue) {
    let status = json["agentStatus"]
    let state = status?["state"]?.stringValue
    let title = json["title"]?.stringValue ?? ""
    if state == "done", Self.isShell(title) || Self.isClaudeManagement(title) { return nil }
    let hook = status?["agentType"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard let id = hook.isEmpty || hook == "unknown" ? json["launchAgent"]?.stringValue : hook, !id.isEmpty else { return nil }
    self.id = id
    self.state = state
    interactivePrompt = status?["interactivePrompt"]?.stringValue
    toolName = status?["toolName"]?.stringValue
  }

  /// Cursor runs Claude's hooks, and hosts that predate the fix report it as Claude; the terminal knows better.
  public func corrected(by identity: String?) -> TerminalAgent {
    guard id == "claude", identity == "cursor" else { return self }
    var agent = self
    agent.id = "cursor"
    return agent
  }

  private static let shells: Set<String> = [
    "bash", "zsh", "sh", "fish", "cmd", "powershell", "pwsh", "nu", "ksh", "mksh", "dash", "ash", "tcsh", "csh", "elvish", "xonsh",
  ]

  static func isShell(_ title: String) -> Bool {
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    let base = name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? name
    return shells.contains(base.replacing(/\.(exe|cmd|bat|ps1)$/, with: ""))
  }

  static func isClaudeManagement(_ title: String) -> Bool {
    title.firstMatch(of: /(?i)^\s*["']?\S*claude(\.\w+)?["']?\s+agents\s*$/) != nil
  }

  // MARK: Keys

  public struct Key: Sendable, Equatable, Identifiable {
    public enum Name: String, Sendable {
      case stop, sendNow, background, mode, yes, always, no, cancel, history, rewind, queue, edit, answer, skip, confirm, reject
    }

    public let id: String
    /// Nil when the combination is its own label: digits and arrows.
    public let name: Name?
    public let combo: String
    /// One send each, `stepDelay` apart: Esc Esc in one send reads as Alt+Esc.
    public let writes: [String]
    public let isPrimary: Bool

    public static let stepDelay = Duration.milliseconds(120)

    fileprivate init(_ name: Name, _ combo: String, _ writes: String..., primary: Bool = false) {
      id = name.rawValue
      self.name = name
      self.combo = combo
      self.writes = writes
      isPrimary = primary
    }

    fileprivate init(plain combo: String, _ write: String) {
      id = combo
      name = nil
      self.combo = combo
      writes = [write]
      isPrimary = false
    }
  }

  private enum Family { case claude, codex, opencode }

  private var family: Family? {
    switch id {
    case "claude", "openclaude": .claude
    case "codex": .codex
    case "opencode", "opencode2", "zcode": .opencode
    default: nil
    }
  }

  private static let escape = "\u{1b}"

  /// The keys for what the agent is doing now; none for an agent or a state this has no keys for.
  /// Never a key that quits the agent, such as Ctrl+C at an empty prompt.
  public var smartKeys: [Key] {
    guard let family, let state else { return [] }
    switch state {
    case "working":
      switch family {
      case .claude:
        return [
          Key(.stop, "Esc", Self.escape), Key(.sendNow, "⌃X ⌃S", "\u{18}\u{13}"), Key(.background, "⌃B", "\u{02}"),
          Key(.mode, "⇧Tab", "\u{1b}[Z"),
        ]
      case .codex:
        return [Key(.stop, "Esc", Self.escape), Key(.queue, "Tab", "\t"), Key(.edit, "⇧←", "\u{1b}[1;2D")]
      case .opencode:
        return [Key(.stop, "Esc Esc", Self.escape, Self.escape)]
      }
    case "blocked", "waiting":
      return approvalKeys(family) ?? questionKeys(family)
    default:
      guard family == .claude else { return [] }
      return [Key(.mode, "⇧Tab", "\u{1b}[Z"), Key(.history, "↑", "\u{1b}[A"), Key(.rewind, "Esc Esc", Self.escape, Self.escape)]
    }
  }

  private var prompt: JSONValue? { interactivePrompt.flatMap(JSONValue.parse) }

  private func approvalKeys(_ family: Family) -> [Key]? {
    guard let approval = prompt?["approval"], approval["tool"]?.stringValue?.isEmpty == false else { return nil }
    switch family {
    case .claude:
      // Without an "always", option 2 is No or another mode.
      let always = approval["noAlways"]?.boolValue == true ? [] : [Key(.always, "2", "2")]
      return [Key(.yes, "1", "1", primary: true)] + always + [Key(.no, "Esc", Self.escape)]
    case .codex:
      // `n` turns down this request only; Esc would drop every queued one.
      return [Key(.yes, "y", "y", primary: true), Key(.no, "n", "n")]
    case .opencode:
      return [
        Key(plain: "←", "\u{1b}[D"), Key(plain: "→", "\u{1b}[C"), Key(.confirm, "Enter", "\r", primary: true),
        Key(.reject, "Esc", Self.escape),
      ]
    }
  }

  private func questionKeys(_ family: Family) -> [Key] {
    guard let questions = prompt?["questions"]?.arrayValue, !questions.isEmpty else { return [] }
    // Which question is open is not known here, so there are digits for the longest.
    let count = min(9, questions.map { $0["options"]?.arrayValue?.count ?? 0 }.max() ?? 0)
    let digits = (0..<count).map { Key(plain: "\($0 + 1)", "\($0 + 1)") }
    switch family {
    case .claude:
      return digits.isEmpty ? [] : digits + [Key(plain: "←", "\u{1b}[D"), Key(plain: "→", "\u{1b}[C"), Key(.cancel, "Esc", Self.escape)]
    case .codex:
      // Only a question Codex asks while it keeps working waits under the composer, where these reach it.
      guard toolName == "request_user_input_async", questions.contains(where: { $0["title"]?.stringValue != nil }) else { return [] }
      return [Key(.answer, "⇧←", "\u{1b}[1;2D", primary: true)] + digits + [Key(plain: "Enter", "\r"), Key(.skip, "⌃]", "\u{1d}")]
    case .opencode:
      return []
    }
  }

  // MARK: Images

  private static let attachesImages: Set<String> = [
    "claude", "openclaude", "gemini", "cursor", "copilot", "droid", "grok",
  ]

  /// Host paths of pictures as pastes for whatever runs in the terminal, each followed by a space so the next
  /// word is not glued on. An agent that takes a pasted path as a picture gets the bare path, any other agent
  /// a file mention, and a shell (or Codex) a quoted path.
  public static func imagePastes(_ paths: [String], agent: String?) -> [String] {
    paths.map { path in
      let text =
        switch agent {
        case nil, "codex": shellQuoted(path)
        case let agent? where attachesImages.contains(agent): path
        case let agent?: mention(path, agent: agent)
        }
      return "\u{1b}[200~" + text.replacingOccurrences(of: "\u{1b}", with: "\u{241b}") + "\u{1b}[201~ "
    }
  }

  private static func shellQuoted(_ path: String) -> String {
    let safe = path.allSatisfy { $0.isLetter || $0.isNumber || "/._-+=:,@%".contains($0) }
    return safe ? path : "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  private static func mention(_ path: String, agent: String) -> String {
    let spaced = path.contains { $0.isWhitespace || $0 == "@" }
    if !spaced, !path.hasPrefix("\""), !path.hasPrefix("'") { return "@" + path }
    if !path.contains("\"") { return "@\"\(path)\"" }
    if !path.contains("'") { return "@'\(path)'" }
    // omp cannot escape a quote in a mention, but it decodes file URLs.
    if agent == "omp", spaced, path.hasPrefix("/") { return "@\"\(URL(filePath: path).absoluteString)\"" }
    return "@\"" + path.replacingOccurrences(of: "\"", with: "\\\"") + "\""
  }
}
