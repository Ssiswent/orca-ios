import Foundation

/// What one step of the agent's work says on its row: "Edited Theme.swift", "Ran npm test"
/// (native-chat-tool-line-label.ts, native-chat-tool-icon.ts).
public struct ToolLine: Sendable, Equatable {
  public enum Verb: String, Sendable, CaseIterable {
    case running, ran, reading, read, triedRead, editing, edited, triedEdit, added, deleted, renamed, subagent
    case searching, searched, triedSearch, listing, listed, triedList, fetching, fetched, triedFetch
    case searchingWeb, searchedWeb, triedSearchWeb, updatingPlan, updatedPlan, task, scheduling, scheduled
    case checkingSubagents, checkedSubagents, stoppingSubagent, stoppedSubagent, stoppingSubagents, stoppedSubagents
  }

  public enum Category: Sendable, Equatable, CaseIterable {
    case read, search, listFiles, command, fileChange, webSearch, browser, integration, subagent, plan, other
  }

  public var category: Category
  public var verb: Verb?
  /// The tool's name, for a row without a verb.
  public var name: String
  public var target = ""
  /// The target says it all: the agent's own words for a command, or the command itself.
  public var standsAlone = false
  /// The skill the step loaded.
  public var skill: String?
  /// The file a read or an edit names.
  public var filePath: String?
  /// The whole command, when the row holds one.
  public var command: String?
  /// Its text as the agent wrote it, for copying; nil for an argv.
  public var writtenCommand: String?
  public var commandLanguage: String?
}

extension TranscriptItem.ToolCall {
  public enum Outcome: Sendable, Equatable { case running, done, failed, stopped }

  /// A call a stop cut short is stored as failed, with how it ended beside it.
  public var outcome: Outcome {
    switch state {
    case "running": .running
    case "failed": endedAs == "interrupted" ? .stopped : .failed
    default: .done
    }
  }

  public var category: ToolLine.Category {
    let word = name.trimmingCharacters(in: .whitespaces).lowercased()
    if word.hasPrefix("mcp__") || mcpServer != nil { return .integration }
    switch word {
    case "bash", "shell", "powershell", "terminal", "execute", "run_command", "run_commands", "run_shell_command",
      "shell_command", "exec_command", "run_terminal_cmd", "run_terminal_command":
      return ToolCommand.usesOrcaBrowser(input) ? .browser : .command
    case "exec", "local_shell": return .command
    case "read", "read_file", "view_file": return .read
    case "search", "grep", "glob", "grep_search", "find_by_name": return .search
    case "list", "list_dir": return .listFiles
    case "webfetch", "web search", "websearch", "web_search", "search_web", "read_url_content": return .webSearch
    case "task", "agent", "subagent", "invoke_subagent": return .subagent
    case "todowrite", "update_plan", "update_steps": return .plan
    case "diff", "edit", "multiedit", "write", "str_replace", "apply_patch", "write_to_file", "write_file", "replace_file_content",
      "multi_replace_file_content", "edit_file", "notebookedit", "str_replace_based_edit_tool":
      return .fileChange
    default: return .other
    }
  }

  /// "Linear / create issue" for a tool a connected server offers.
  public var integrationName: String? {
    var server = mcpServer
    var tool = mcpTool
    if server == nil, name.hasPrefix("mcp__"), let split = name.dropFirst(5).range(of: "__") {
      server = String(name.dropFirst(5)[..<split.lowerBound])
      tool = String(name.dropFirst(5)[split.upperBound...])
    }
    guard let server, let tool, !server.isEmpty, !tool.isEmpty else { return nil }
    func words(_ text: String) -> String { text.split { $0 == "_" || $0 == "-" }.joined(separator: " ") }
    let label = words(server)
    return label.prefix(1).uppercased() + label.dropFirst() + " / " + words(tool)
  }

  public var line: ToolLine {
    let category = category
    var line = ToolLine(category: category, name: integrationName ?? name)
    let input = input.normalizedToolInput
    let outcome = outcome
    /// The verb for how the step stands; a stopped one has none.
    func verb(_ running: ToolLine.Verb, _ done: ToolLine.Verb, _ failed: ToolLine.Verb?) -> ToolLine.Verb? {
      switch outcome {
      case .running: running
      case .done: done
      case .failed, .stopped: failed
      }
    }
    let word = name.trimmingCharacters(in: .whitespaces).lowercased()
    if name == "Skill", let skill = input["skill"]?.stringValue?.trimmingCharacters(in: .whitespaces), !skill.isEmpty {
      line.skill = skill
      return line
    }
    if category != .integration, let row = Self.taskRow(word, input) {
      line.verb = verb(row.running, row.done, nil)
      line.target = row.target.map { ToolCommand.clipAtWord($0) } ?? Self.describe(input, quiet: word.hasSuffix("subagent") || word.hasSuffix("subagents"))
      return line
    }
    let path = Self.filePath(input)
    let quiet = category == .subagent || Self.collabTools.contains(name)
    line.target = Self.describe(input, quiet: quiet)
    switch category {
    case .command:
      line.verb = verb(.running, .ran, .ran)
      if let row = ToolCommand.row(tool: name, input: input) {
        line.target = row.text
        line.command = row.detail ?? row.command
        line.standsAlone = true
        line.commandLanguage = ToolCommand.language(tool: name, input: input)
      } else {
        line.standsAlone = !line.target.isEmpty
        line.command = line.target.isEmpty ? nil : line.target
      }
      line.writtenCommand = ToolCommand.plainCommand(input).flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
    case .read, .fileChange:
      line.verb = category == .read ? verb(.reading, .read, .triedRead) : verb(.editing, .edited, .triedEdit)
      if let path, !(name == "Diff" && ChatEdit.isFileCount(path)) {
        line.filePath = path
        line.target = (path as NSString).lastPathComponent
      }
    case .subagent:
      line.verb = .subagent
      line.target = ToolCommand.field(input, "description") ?? line.target
    case .search: line.verb = verb(.searching, .searched, .triedSearch)
    case .listFiles: line.verb = verb(.listing, .listed, .triedList)
    case .webSearch:
      if word == "webfetch" || word == "read_url_content" {
        let url = ToolCommand.field(input, "url") ?? line.target
        line.target = url.replacingOccurrences(of: #"^[A-Za-z][A-Za-z\d+.-]*://"#, with: "", options: .regularExpression)
        line.verb = verb(.fetching, .fetched, .triedFetch)
      } else {
        line.verb = verb(.searchingWeb, .searchedWeb, .triedSearchWeb)
      }
    case .plan:
      line.verb = verb(.updatingPlan, .updatedPlan, nil)
      line.target = Self.planStep(input["todos"] ?? input["plan"] ?? .null) ?? ""
    case .browser:
      if let row = ToolCommand.row(tool: name, input: input) {
        line.target = row.text
        line.command = row.detail ?? row.command
        line.standsAlone = true
        line.commandLanguage = ToolCommand.language(tool: name, input: input)
        line.writtenCommand = ToolCommand.plainCommand(input)
      }
    case .integration, .other:
      // A titled call that carries a command opens to it.
      if let command = ToolCommand.plainCommand(input)?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty, command != line.target {
        line.command = command
      }
    }
    return line
  }

  private static let collabTools: Set<String> = [
    "spawn_agent", "wait_agent", "close_agent", "resume_agent", "send_input", "send_message", "followup_task", "interrupt_agent", "list_agents",
  ]

  // MARK: Tools that name a step, a task or a prompt

  private static func taskRow(_ word: String, _ input: JSONValue) -> (running: ToolLine.Verb, done: ToolLine.Verb, target: String?)? {
    func text(_ key: String) -> String? {
      input[key]?.stringValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }
    switch word {
    case "update_steps": return (.updatingPlan, .updatedPlan, planStep(input["steps"] ?? .null))
    case "enter_plan_mode": return (.updatingPlan, .updatedPlan, openingLine(input["reason"]?.stringValue))
    case "exit_plan_mode", "exitplanmode": return (.updatingPlan, .updatedPlan, openingLine(input["plan"]?.stringValue))
    case "manage_task": return (.task, .task, text("TaskId").map { ($0 as NSString).lastPathComponent } ?? text("Action"))
    case "schedule": return (.scheduling, .scheduled, text("Prompt"))
    case "invoke_subagent":
      return (.subagent, .subagent, text("Role") ?? text("TypeName") ?? input["Prompt"]?.stringValue.map { openingLine($0) }.flatMap { $0.isEmpty ? nil : $0 })
    case "manage_subagents":
      switch text("Action") {
      case "list": return (.checkingSubagents, .checkedSubagents, "")
      case "kill": return (.stoppingSubagent, .stoppedSubagent, "")
      case "kill_all": return (.stoppingSubagents, .stoppedSubagents, "")
      default: return (.subagent, .subagent, "")
      }
    default: return nil
    }
  }

  /// The step a plan update is on: the one under way, else the first unfinished; empty for a finished list,
  /// nil when the input holds none.
  static func planStep(_ steps: JSONValue) -> String? {
    guard let steps = steps.normalizedToolInput.arrayValue else { return nil }
    func title(_ step: JSONValue) -> String? {
      for key in ["title", "activeForm", "content", "step"] {
        if let text = step[key]?.stringValue, !text.isEmpty { return text }
      }
      return nil
    }
    if let current = steps.first(where: { ["in_progress", "inProgress"].contains($0["status"]?.stringValue) }).flatMap(title) { return current }
    return steps.first { !["done", "completed", "skipped", "failed"].contains($0["status"]?.stringValue ?? "") }.flatMap(title) ?? ""
  }

  /// The first line of a Markdown text that says something.
  static func openingLine(_ text: String?) -> String {
    for line in (text ?? "").prefix(1000).split(separator: "\n") {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.isEmpty || ["```", "~~~", "<", "|", "---", "***", "___"].contains(where: trimmed.hasPrefix) { continue }
      return trimmed.replacingOccurrences(of: #"^(?:#{1,6}\s+|[-*+]\s+|\d+[.)]\s+|>\s*)"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
    }
    return ""
  }

  // MARK: Naming the input

  public static func filePath(_ input: JSONValue) -> String? {
    let input = input.normalizedToolInput
    if let text = input.stringValue { return ChatEdit.firstPatchPath(text) }
    func words(_ key: String) -> Bool { !(input[key]?.stringValue ?? "").allSatisfy(\.isWhitespace) }
    // A search's path is where it looks, not a file.
    let searches = words("query") || words("pattern")
    var keys = ["file_path", "filePath", "notebook_path", "AbsolutePath", "TargetFile"]
    if !searches { keys.insert("path", at: 2) }
    for key in keys {
      if let path = input[key]?.stringValue, !path.isEmpty { return path }
    }
    return input["changes"]?.arrayValue?.lazy.compactMap { $0["path"]?.stringValue }.first
  }

  /// What a step was called with, in a few words: its path, its main argument, else its arguments.
  static func describe(_ input: JSONValue, quiet: Bool) -> String {
    if let path = filePath(input) {
      let path = ToolCommand.collapse(path)
      guard path.count > ToolCommand.previewLimit else { return path }
      let tail = path.suffix(ToolCommand.previewLimit - 1)
      return "…" + (tail.firstIndex { $0 == "/" || $0 == "\\" }.map { String(tail[$0...]) } ?? String(tail))
    }
    for key in ["query", "pattern", "directory", "command", "cmd", "url", "description"] {
      if let text = ToolCommand.field(input, key), !text.allSatisfy(\.isWhitespace), input.stringValue == nil {
        return ToolCommand.preview(ToolCommand.unwrapLoginShell(text))
      }
    }
    if let text = input.stringValue { return ToolCommand.preview(ToolCommand.unwrapLoginShell(text)) }
    guard let fields = input.objectValue ?? input.arrayValue.map({ ["": .array($0)] }), !fields.isEmpty, !quiet else { return "" }
    var envelope = fields
    if fields.count == 1, let inner = fields["Arguments"]?.normalizedToolInput.objectValue { envelope = inner }
    for key in ["toolSummary", "thought", "current_step"] {
      if let text = envelope[key]?.stringValue, !text.allSatisfy(\.isWhitespace) { return ToolCommand.preview(text) }
    }
    return ToolCommand.preview(input.serialized())
  }
}
