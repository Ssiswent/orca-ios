import Foundation

/// The words an agent's row shows besides its title.
public enum AgentRowText {
  /// What it waits on or is doing, else what it last said (mobile/src/agents/agent-list-row-text.ts).
  /// A last-seen row passes no group and shows no tool, since the call is long over. Messages lose their Markdown;
  /// tool text stays exact, since it can be a command to approve.
  public static func preview(_ agent: Worktree.Agent, group: AgentListState.Group?, title: String) -> String {
    let tool = group == nil ? "" : oneLine(toolLine(agent))
    let said = lastMessage(agent)
    let preview = group == .needsYou || group == .working ? (tool.isEmpty ? said : tool) : (said.isEmpty ? tool : said)
    if !preview.isEmpty { return preview }
    let prompt = promptLabel(agent.prompt)
    // Titles keep their Markdown, so compare before cleaning.
    return oneLine(prompt) == title ? "" : MarkdownPreview.plain(prompt)
  }

  static func oneLine(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  static func lastMessage(_ agent: Worktree.Agent) -> String {
    // A visual or webhook directive is drawn in the chat, never words.
    let lines = (agent.lastAssistantMessage ?? "").split(whereSeparator: \.isNewline)
      .filter { line in
        let text = line.drop(while: \.isWhitespace)
        return !text.hasPrefix("::orca-visual{") && !text.hasPrefix("::orca-webhook{")
      }
    return MarkdownPreview.plain(lines.joined(separator: "\n"))
  }

  /// `tool: input`; input without a tool's name is left out.
  static func toolLine(_ agent: Worktree.Agent) -> String {
    let name = agent.toolName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !name.isEmpty else { return "" }
    // Codex's id for its question tool would push the question out of the row.
    let shown = name == "request_user_input_async" ? "question" : name
    let input = agent.toolInput?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return input.isEmpty ? shown : "\(shown): \(input)"
  }

  /// A prompt as a label: its words, a dispatched worker's task, else an attached file's name; empty for pasted data
  /// (shared/agent-status/presentation/agent-row-primary-text.ts).
  public static func promptLabel(_ prompt: String) -> String {
    if let task = dispatchedTask(prompt) { return task }
    let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    let lead = "<file name=\""
    if text.hasPrefix(lead) {
      let path = text.dropFirst(lead.count).prefix { $0 != "\"" }
      let after = text.range(of: "</file>", options: .backwards).map { promptLabel(String(text[$0.upperBound...])) } ?? ""
      return after.isEmpty ? path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? "" : after
    }
    let pasted = #"^(?:\{\s*"[^"]*"\s*:|\[\s*\{\s*"|\[\s*"[^"]*"\s*,|<\?xml\s|<!doctype\s)"#
    return text.range(of: pasted, options: [.regularExpression, .caseInsensitive]) == nil ? text : ""
  }

  /// The task under Orca's own dispatch preamble; empty when the preamble hides none, nil for any other prompt.
  private static func dispatchedTask(_ prompt: String) -> String? {
    let marker = "=== TASK ==="
    guard let preamble = prompt.range(of: "You are working inside Orca, a multi-agent IDE."),
      // Only Orca's typed lead and a pasted-content tag may come before it.
      prompt.distance(from: prompt.startIndex, to: preamble.lowerBound) < 220,
      preamble.lowerBound == prompt.startIndex
        || prompt.drop(while: \.isWhitespace).hasPrefix("You are working inside Orca")
        || prompt.contains("Please carry out this task from my Orca coordinator") || prompt.contains("<pasted_content")
    else { return nil }
    let body = prompt[preamble.upperBound...]
    // A commit subject quoted in the preamble can hold the marker, so a multiline prompt needs it on its own line.
    let found = body.contains(where: \.isNewline)
      ? body.range(of: "(?m)^\(marker)$", options: .regularExpression) : body.range(of: marker)
    guard let found else { return "" }
    let lines = body[found.upperBound...].prefix(512).split(whereSeparator: \.isNewline)
    return lines.map { oneLine(String($0)) }.first { !$0.isEmpty } ?? ""
  }
}

/// What a waiting agent wants, never the raw command or patch (mobile/src/home/feed-ask-line.ts).
public enum AgentAsk: Sendable, Equatable {
  /// Its own question, or what it last said.
  case said(String)
  case waiting, permission, plan
  case run(program: String?)
  case browser
  /// nil when the tool names no file.
  case edit(file: String?)
  case read(file: String)
  case lookThrough
  /// nil for a search.
  case web(site: String?)
  case tool(String)

  static let questionTools: Set<String> = [
    "askuserquestion", "ask_user_question", "askuser", "request_user_input", "request_user_input_async",
  ]

  public init(_ agent: Worktree.Agent) {
    let tool = agent.toolName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let input = agent.toolInput?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let said = AgentRowText.firstLine(agent.lastAssistantMessage ?? "")
    let word = tool.lowercased()
    if Self.questionTools.contains(word) {
      let words = [Self.question(in: input), said].first { !$0.isEmpty }
      self = words.map(Self.said) ?? .waiting
    } else if tool.isEmpty {
      self = said.isEmpty ? (agent.state == "blocked" ? .permission : .waiting) : .said(said)
    } else if tool == "ExitPlanMode" {
      self = .plan
    } else if word.hasPrefix("mcp__") {
      let server = tool.components(separatedBy: "__").dropFirst().first ?? ""
      self = .tool(server.isEmpty ? tool : server)
    } else {
      switch word {
      case "bash", "shell", "exec", "local_shell", "exec_command", "run_command", "run_terminal_cmd", "command":
        let drivesBrowser = input.range(of: #"\borca\s+browser\b"#, options: .regularExpression) != nil
        self = drivesBrowser ? .browser : .run(program: Self.program(of: input))
      case "diff", "edit", "multiedit", "write", "notebookedit", "apply_patch", "str_replace_based_edit_tool", "write_file",
        "edit_file", "create_file", "replace_file_content", "search_replace":
        let file = Self.fileName(input)
        self = .edit(file: file.isEmpty ? nil : file)
      case "read", "read_file", "view", "view_file":
        let file = Self.fileName(input)
        self = file.isEmpty ? .lookThrough : .read(file: file)
      case "search", "grep", "glob", "list", "ls", "grep_search", "find_by_name", "list_dir": self = .lookThrough
      case "webfetch", "websearch", "web search", "web_search", "search_web", "read_url_content":
        let host = URL(string: input).flatMap { ["http", "https"].contains($0.scheme?.lowercased()) ? $0.host() : nil }
        self = .web(site: host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 })
      default: self = .tool(tool)
      }
    }
  }

  /// The question tool's first question, or the plain text a host previews. JSON a host cut short isn't words.
  private static func question(in input: String) -> String {
    if input.hasPrefix("{") || input.range(of: #"^\[\s*[{"]"#, options: .regularExpression) != nil {
      let json = try? JSONDecoder().decode(JSONValue.self, from: Data(input.utf8))
      return AgentRowText.firstLine(json?["questions"]?.arrayValue?.first?["question"]?.stringValue ?? "")
    }
    return AgentRowText.firstLine(input)
  }

  private static func fileName(_ path: String) -> String {
    // A patch or a command isn't a path.
    guard !path.contains(where: \.isNewline), !path.hasPrefix("{"), !path.hasPrefix("*** ") else { return "" }
    return path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
  }

  /// The program a command runs ("pnpm" for `cd app && FOO=1 pnpm test`); nil when none stands out.
  static func program(of command: String) -> String? {
    let setup: Set<String> = ["cd", "export", "set", "source", ".", "unset"]
    let control = #"^(?:for|while|until|select|do|done|if|then|elif|else|fi|case|esac|function)(?:\(|$)"#
    for part in unquoted(String(command.prefix(4096))) {
      var words = part.split(whereSeparator: \.isWhitespace).map(String.init).filter {
        $0.range(of: "^[A-Za-z_][A-Za-z0-9_]*=", options: .regularExpression) == nil
      }
      let wrapped = words.first == "sudo" || words.first == "env"
      if wrapped { words.removeFirst() }
      guard let head = words.first else { continue }
      // What follows a wrapper's options is a guess: `sudo -u root pnpm`.
      if wrapped, head.hasPrefix("-") { return nil }
      if setup.contains(head) { continue }
      if !wrapped, head.range(of: control, options: .regularExpression) != nil { return nil }
      let program = head.split(separator: "/").last.map(String.init) ?? ""
      if program.range(of: #"^[\w.+-]+$"#, options: .regularExpression) != nil { return program }
    }
    return nil
  }

  /// The command's parts at top level, quoted text and substitutions emptied, up to a heredoc's body.
  private static func unquoted(_ command: String) -> [String] {
    var parts = [""]
    var closers: [Character] = []
    var escaped = false
    var heredoc = false
    var previous: Character = " "
    for character in command {
      defer { previous = character }
      if escaped {
        escaped = false
        if closers.isEmpty { parts[parts.count - 1].append("_") }
      } else if character == "\\", closers.last != "'" {
        escaped = true
      } else if character == closers.last {
        closers.removeLast()
      } else if closers.last == "'" || (closers.last == "\"" && character != "(") {
        continue
      } else if character == "(" {
        if previous == "$" || closers.last == ")" || closers.isEmpty {
          if closers.isEmpty { parts[parts.count - 1].append("()") }
          closers.append(")")
        }
      } else if character == "\"" || character == "'" {
        if closers.isEmpty { parts[parts.count - 1].append("\"\"") }
        closers.append(character)
      } else if closers.isEmpty {
        if character == "\n", heredoc { return parts }
        if character == "<", previous == "<" { heredoc = true }
        if "&|;\n".contains(character) { parts.append("") } else { parts[parts.count - 1].append(character) }
      }
    }
    return parts
  }
}

extension AgentRowText {
  /// The first line with words in it, without Markdown's marks.
  public static func firstLine(_ text: String) -> String {
    text.split(whereSeparator: \.isNewline).lazy.map(plain).first { !$0.isEmpty } ?? ""
  }

  private static func plain(_ line: Substring) -> String {
    oneLine(
      line.replacingOccurrences(of: #"^\s*(?:#{1,6}\s+|>\s*|[-*+]\s+|\d+[.)]\s+|```\w*)"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        .replacingOccurrences(of: #"\*\*|__|`"#, with: "", options: .regularExpression))
  }
}
