import Foundation

/// The list a planning tool writes: what the agent means to do and how far it is (native-chat-task-list.ts).
public struct ChatTasks: Sendable, Equatable {
  public enum Status: Sendable, Equatable { case pending, inProgress, completed, skipped, failed }

  public struct Entry: Sendable, Equatable {
    public var content: String
    public var status: Status
    public var activeForm: String?

    /// How it reads now: "Running the tests" while it is under way.
    public var label: String { status == .inProgress ? activeForm ?? content : content }
  }

  public enum Change: Sendable, Equatable { case added, removed, started, completed, skipped, failed, reset, updated }

  public var entries: [Entry]
  /// Which plan it is, for an agent that keeps several.
  public var planId: String?

  public var completed: Int { entries.count { $0.status == .completed } }
  public var isFinished: Bool { !entries.contains { $0.status == .pending || $0.status == .inProgress } }

  public init?(_ call: TranscriptItem.ToolCall) {
    guard call.outcome == .done || call.outcome == .running else { return nil }
    let input = call.input.normalizedToolInput
    let format: (list: String, label: String)
    switch call.name.trimmingCharacters(in: .whitespaces).lowercased() {
    case "todowrite": format = ("todos", "content")
    case "update_plan": format = ("plan", "step")
    case "update_steps": format = ("steps", "title")
    default: return nil
    }
    guard let list = input[format.list]?.normalizedToolInput.arrayValue else { return nil }
    entries = list.compactMap { entry in
      guard let content = entry[format.label]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !content.isEmpty else { return nil }
      let status: Status = switch entry["status"]?.stringValue {
      case "in_progress", "inProgress": .inProgress
      case "completed", "done": .completed
      case "skipped": .skipped
      case "failed": .failed
      default: .pending
      }
      let active = entry["activeForm"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
      return Entry(content: content, status: status, activeForm: active?.isEmpty == false ? active : nil)
    }
    if entries.isEmpty, !list.isEmpty { return nil }
    planId = input["planId"]?.stringValue
  }

  /// What changed since the list was last written. The same words twice are told apart by their order.
  public func changes(since previous: ChatTasks) -> [(Change, Entry)] {
    var waiting: [String: [Entry]] = [:]
    for entry in previous.entries { waiting[entry.content, default: []].append(entry) }
    var changes: [(Change, Entry)] = []
    for entry in entries {
      guard var before = waiting[entry.content], !before.isEmpty else {
        changes.append((.added, entry))
        continue
      }
      let old = before.removeFirst()
      waiting[entry.content] = before
      if old.status != entry.status {
        let change: Change = switch entry.status {
        case .completed: .completed
        case .inProgress: .started
        case .skipped: .skipped
        case .failed: .failed
        case .pending: .reset
        }
        changes.append((change, entry))
      } else if old.activeForm != entry.activeForm {
        changes.append((.updated, entry))
      }
    }
    for entry in previous.entries {
      guard var left = waiting[entry.content], !left.isEmpty else { continue }
      left.removeFirst()
      waiting[entry.content] = left
      changes.append((.removed, entry))
    }
    return changes
  }
}

/// A task that ran beside the chat, as the transcript records it once and again when it ends
/// (native-chat-background-task-run.ts).
public struct ChatBackgroundRun: Sendable, Equatable {
  public enum State: Sendable, Equatable { case working, monitoring, waiting, done, failed, stopped, unknown }

  public var taskId: String
  /// `agent`, `workflow`, `command`, `monitor`, `unknown`.
  public var kind: String
  public var label: String
  public var state: State
  /// The step that started it.
  public var callId: String?
  /// The provider's sentence about how it went.
  public var sentence: String?
  /// What a command printed at its end.
  public var output: String?
  public var outputFile: String?
  public var tokens: Int?
  public var startedAt: Double?
  public var settledAt: Double?

  public var isRunning: Bool { state == .working || state == .monitoring || state == .waiting }

  public var seconds: Int? {
    guard !isRunning, let startedAt, let settledAt, settledAt >= startedAt else { return nil }
    return Int((settledAt - startedAt) / 1000)
  }

  /// The output's last line that says something.
  public var lastLine: String? {
    let lines = (output ?? "").split(separator: "\n").map { ToolCommand.collapse(String($0)) }.filter { !$0.isEmpty }
    return lines.last { !$0.allSatisfy { "[]{}(),; ".contains($0) } } ?? lines.last
  }

  init?(_ json: JSONValue) {
    guard let id = json["taskId"]?.stringValue, !id.isEmpty else { return nil }
    func text(_ key: String) -> String? {
      json[key]?.stringValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }
    taskId = id
    kind = json["kind"]?.stringValue ?? "unknown"
    label = text("label") ?? ""
    state = switch json["state"]?.stringValue {
    case "working": .working
    case "monitoring": .monitoring
    case "waiting": .waiting
    case "done": .done
    // The record keeps a failure as "blocked".
    case "blocked": .failed
    case "idle": .stopped
    default: .unknown
    }
    callId = text("parentToolUseId")
    let report = text("summary") ?? text("error")
    // An ACP agent's call that went on in the background is named by its own id, and reports what it printed.
    if kind == "command", callId == id { output = report } else { sentence = report }
    outputFile = text("outputFile")
    tokens = json["tokens"]?.intValue
    startedAt = json["startedAt"]?.doubleValue
    settledAt = json["settledAt"]?.doubleValue
  }

  /// Its name as a row says it: a command cut to what it runs.
  public var name: String { isCommand ? ToolCommand.preview(ToolCommand.firstRealLine(label)) : label }
  public var isCommand: Bool {
    label.range(of: #"&&|\|\||[;|<>`]|\$\(|\$\{|^\s*[\w.-]+=|^\s*[~/.]"#, options: .regularExpression) != nil
  }
}

extension TranscriptItem.ToolCall {
  /// A subagent's answer without the line Claude frames it with, and the indent after it.
  public static func subagentReport(_ output: String) -> String {
    let lines = output.components(separatedBy: "\n")
    guard let frame = lines.lastIndex(where: { $0.hasPrefix("[Subagent hand-back]") }) else {
      return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return lines[(frame + 1)...].map { $0.hasPrefix("  ") ? String($0.dropFirst(2)) : $0 }.joined(separator: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// What a subagent was asked.
  public var subagentPrompt: String? {
    let input = input.normalizedToolInput
    let text = (input["prompt"]?.stringValue ?? input["Prompt"]?.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines)
    return text?.isEmpty == false ? text : nil
  }
}
