import Foundation

/// What a new bot's first turn found, one row per area it read, from its own tool calls and their
/// output (bot-first-look.ts).
public struct FirstLook: Sendable, Equatable {
  public enum Area: String, Sendable { case projects, github, linear, workspaces, tools }
  /// `stopped`: the turn ended while the read was still running. A read that failed has no row.
  public enum State: Sendable { case running, done, stopped }

  public struct Row: Sendable, Equatable {
    public var area: Area
    public var state: State
    /// What the output counted; nil when it couldn't be read.
    public var count: Int?
    /// The list stopped at its limit.
    public var more = false
    public var names: [String] = []
  }

  public private(set) var rows: [Row] = []
  /// The agent did something, so it is up.
  public private(set) var started = false

  public init(_ items: [TranscriptItem], ended: Bool) {
    let turn = items.lastIndex { item in
      if case .message(let message) = item.body { message.origin == "bot-created" } else { false }
    }.map { items[($0 + 1)...] } ?? []
    for item in turn {
      switch item.body {
      case .message(let message): started = started || message.role == "assistant" || message.role == "reasoning"
      case .toolCall(let call):
        started = true
        read(call, ended: ended)
      default: break
      }
    }
  }

  private mutating func read(_ call: TranscriptItem.ToolCall, ended: Bool) {
    let command = ToolCommand.fullCommand(call.input)
    guard let area = Self.area(command: command, path: call.input["file_path"]?.stringValue) else { return }
    let index = rows.firstIndex { $0.area == area }
    let current = index.map { rows[$0] }
    var next: Row
    switch call.outcome {
    case .failed: return
    case .done:
      next = Row(area: area, state: .done)
      if let output = call.output, !call.outputTruncated { Self.find(&next, command: command, output: output) }
      // A later read that counted nothing keeps what an earlier one counted.
      if next.count == nil, current?.state == .done, current?.count != nil { return }
    default:
      if current?.state == .done { return }
      next = Row(area: area, state: ended ? .stopped : .running)
    }
    if let index { rows[index] = next } else { rows.append(next) }
  }

  static func area(command: String?, path: String?) -> Area? {
    guard let command else {
      let file = path?.split(whereSeparator: { "/\\".contains($0) }).last
      return [".claude.json", ".mcp.json", "config.toml"].contains(file.map(String.init)) ? .tools : nil
    }
    // Each part of a chained command, without its environment.
    let parts = command.replacingOccurrences(of: "&&", with: ";").replacingOccurrences(of: "||", with: ";").split(separator: ";")
    for part in parts {
      let words = part.split(whereSeparator: \.isWhitespace).drop { $0.wholeMatch(of: /\w+=.*/) != nil }.map(String.init)
      guard let first = words.first else { continue }
      let second = words.dropFirst().first
      let third = words.dropFirst(2).first
      if first == "gh" { return .github }
      if first == "claude" || first == "codex", second == "mcp" { return .tools }
      guard first.localizedCaseInsensitiveContains("orca") else { continue }
      switch (second, third) {
      case ("repo", "list"): return .projects
      case ("linear", _): return .linear
      case ("worktree", "ps"): return .workspaces
      default: continue
      }
    }
    return nil
  }

  private static func find(_ row: inout Row, command: String?, output: String) {
    // The display copy keeps only the head of a long output, which can't be counted.
    guard output.firstMatch(of: /\n… \(\d+ bytes\)$/) == nil else { return }
    let output = output.trimmingCharacters(in: .whitespacesAndNewlines)
    let json = try? JSONDecoder().decode(JSONValue.self, from: Data(output.utf8))
    // `orca … --json` prints an envelope, its payload under `result`.
    let value = json?["result"] ?? json
    let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    func names(_ list: [JSONValue]?, _ key: String) -> [String]? {
      guard let list else { return nil }
      let names = list.compactMap { $0[key]?.stringValue }
      return names.count == list.count ? names : nil
    }
    switch row.area {
    case .projects:
      if let found = names(value?["repos"]?.arrayValue, "displayName") {
        row.names = found
      } else if json != nil {
        return
      } else if !output.hasPrefix("No repos found.") {
        // `id  name  path` per repo.
        let found = lines.map { $0.split(separator: /\s{2,}/).dropFirst().first.map(String.init) }
        guard found.allSatisfy({ $0 != nil }) else { return }
        row.names = found.compactMap { $0 }
      }
      row.count = row.names.count
    case .linear:
      if json != nil {
        guard let issues = value?["issues"]?.arrayValue else { return }
        row.count = issues.count
        row.more = value?["truncated"]?.boolValue ?? false
      } else if output.hasPrefix("No Linear issues found.") {
        row.count = 0
      } else {
        row.count = lines.count { $0.firstMatch(of: /^truncated: showing \d+/) == nil }
        row.more = lines.count > (row.count ?? 0)
      }
    case .github:
      if let list = json?.arrayValue {
        row.count = list.count
      } else if json == nil, let command, command.contains(/\bgh\s+(search\s+prs|pr\s+list)\b/) {
        row.count = lines.count
      }
    case .workspaces:
      if let list = value?["worktrees"]?.arrayValue {
        row.count = list.count { worktree in
          worktree["botHome"]?.boolValue != true
            && (worktree["agents"]?.arrayValue ?? []).contains { $0["address"]?.stringValue?.isEmpty == false }
        }
      } else if output.hasPrefix("No worktrees found.") {
        row.count = 0
      } else {
        // A block per workspace; an open agent's line names its terminal.
        let blocks = output.split(separator: /\n\s*\n/).filter { $0.contains(/(?m)^--worktree ['"]?id:/) }
        guard !blocks.isEmpty else { return }
        row.count = blocks.count { !$0.contains(" · home of bot ") && $0.contains(#/(?m)^agent .*\(--terminal /#) }
      }
    case .tools:
      if let found = names(json?.arrayValue ?? json?["servers"]?.arrayValue, "name") {
        row.names = found
      } else {
        // `name: command - status` per server.
        row.names = lines.compactMap { $0.firstMatch(of: /^([\w.@-]+):\s/).map { String($0.1) } }
        guard !row.names.isEmpty || output.localizedCaseInsensitiveContains("no mcp servers") else { return }
      }
      row.count = row.names.count
    }
  }
}
