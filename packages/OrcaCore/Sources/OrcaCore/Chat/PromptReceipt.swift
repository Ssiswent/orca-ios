import Foundation

/// An answered question or approval as the transcript keeps it: who answered what, and when
/// (agent-session-approval-record.ts, native-chat-resolution-receipt.ts).
public struct PromptReceipt: Sendable, Equatable {
  public enum Tone: Sendable, Equatable { case allowed, denied, closed }

  public enum Sentence: Sendable, Equatable {
    case cancelled, coordinatorAllowed, coordinatorDenied, allowed, denied, youAllowed, youAllowedForSession, youDenied
    /// An option that neither grants nor refuses; nil when it can't be read.
    case youAnswered(String?)
  }

  public enum Device: Sendable, Equatable {
    case thisPhone, computer, other
    case named(String)
  }

  public struct Answer: Sendable, Equatable {
    /// The question, when the prompt asked more than one.
    public var question: String?
    /// Empty when the words were; nil when this build can't read what was picked.
    public var text: String?
    public var files: [String]
  }

  public var isQuestion: Bool
  public var isPending: Bool
  public var isCancelled: Bool
  public var tone: Tone = .closed
  public var sentence: Sentence = .cancelled
  /// The tool asked about, or the prompt's title.
  public var tool: String
  public var toolName: String?
  public var title: String
  public var detail: String?
  /// The command itself, when it was a shell the agent asked for.
  public var command: String?
  public var isPlan = false
  /// A page the person opened to answer; whether it reported back.
  public var page: (host: String, finished: Bool, message: String?)?
  /// The person's words with a refusal.
  public var feedback: String?
  public var device: Device?
  public var resolvedAt: Double?
  public var questions: [String] = []
  public var answers: [Answer] = []

  public static func == (a: PromptReceipt, b: PromptReceipt) -> Bool {
    a.isPending == b.isPending && a.isCancelled == b.isCancelled && a.tone == b.tone && a.sentence == b.sentence && a.tool == b.tool
      && a.detail == b.detail && a.feedback == b.feedback && a.device == b.device && a.resolvedAt == b.resolvedAt
      && a.answers == b.answers && a.questions == b.questions && a.page?.host == b.page?.host && a.page?.finished == b.page?.finished
  }

  init?(_ body: JSONValue) {
    let kind = body["kind"]?.stringValue
    guard kind == "approval" || kind == "question" else { return nil }
    let resolution = body["resolution"]
    let state = resolution?["state"]?.stringValue ?? "pending"
    isQuestion = kind == "question"
    isPending = state == "pending"
    isCancelled = state == "cancelled"
    title = body["displayName"]?.stringValue ?? body["title"]?.stringValue ?? body["question"]?.stringValue ?? ""
    toolName = body["toolName"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    tool = toolName ?? title
    resolvedAt = resolution?["resolvedAt"]?.doubleValue
    feedback = resolution?["feedback"]?.stringValue?.nonEmpty
    let by = resolution?["resolvedBy"]?.stringValue ?? ""
    switch resolution?["resolvedByDevice"]?["kind"]?.stringValue {
    case "current": device = .thisPhone
    case "named":
      let name = resolution?["resolvedByDevice"]?["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
      device = name.map(Device.named) ?? .other
    default:
      device = by.isEmpty ? nil : by == "desktop-renderer" || by.hasPrefix("trusted-local:") ? .computer : .other
    }
    let picked = resolution?["selectedOptionId"]?.stringValue
    if isQuestion {
      readAnswers(body, resolution, picked: picked, resolved: state == "resolved")
      return
    }
    detail = body["detail"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    let subject = body["subject"]
    isPlan = subject?["kind"]?.stringValue == "plan"
    if subject?["kind"]?.stringValue == "url", state == "resolved", picked == "open",
      let url = subject?["url"]?.stringValue.flatMap(URL.init), let host = url.host
    {
      let message = body["description"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
      page = (host, subject?["completedAt"].map { $0 != .null } ?? false, message)
    }
    command = detail.flatMap { Self.command(tool: toolName, detail: $0) }
    guard state == "resolved" else { return }
    let option = body["options"]?.arrayValue?.first { $0["id"]?.stringValue == picked }
    let intent = option?["intent"]?.stringValue
    let allows = intent == "allow_once"
    if allows || intent == "reject_once" {
      tone = allows ? .allowed : .denied
      let orchestrated = "trusted-local:orchestration:approval:"
      if by.hasPrefix(orchestrated + "coordinator:") {
        sentence = allows ? .coordinatorAllowed : .coordinatorDenied
      } else if by.hasPrefix(orchestrated), !by.hasPrefix(orchestrated + "person:") {
        // Older builds named no one: the coordinator or a person in its chat.
        sentence = allows ? .allowed : .denied
      } else {
        sentence = allows ? .youAllowed : .youDenied
      }
    } else if intent == "allow_always" {
      tone = .allowed
      sentence = .youAllowedForSession
    } else if intent == "reject_always" {
      tone = .denied
      sentence = .youDenied
    } else {
      sentence = .youAnswered(option?["label"]?.stringValue)
    }
  }

  /// The command in a shell request's detail, which holds the call's arguments.
  static func command(tool: String?, detail: String) -> String? {
    guard let tool, TranscriptItem.ToolCall(name: tool, input: .null, output: nil).category == .command,
      let input = try? JSONDecoder().decode(JSONValue.self, from: Data(detail.utf8)), let command = input["command"]?.stringValue
    else { return nil }
    return command.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
  }

  private mutating func readAnswers(_ body: JSONValue, _ resolution: JSONValue?, picked: String?, resolved: Bool) {
    let asked = body["questions"]?.arrayValue ?? []
    questions = asked.isEmpty ? [title] : asked.compactMap { $0["question"]?.stringValue }
    guard resolved else { return }
    func labels(_ options: JSONValue?, _ ids: [String]) -> [String]? {
      var labels: [String] = []
      for id in ids {
        guard let label = options?.arrayValue?.first(where: { $0["id"]?.stringValue == id })?["label"]?.stringValue else { return nil }
        // The card showed "(Recommended)" as a tag.
        labels.append(label.replacingOccurrences(of: #"\s*\(recommended\)\s*$"#, with: "", options: [.regularExpression, .caseInsensitive]))
      }
      return labels
    }
    guard let recorded = resolution?["answers"]?.arrayValue else {
      // Written before hosts kept structured answers.
      if let picked { answers = [Answer(question: nil, text: labels(body["options"], [picked])?.first, files: [])] }
      return
    }
    for (index, answer) in recorded.enumerated() {
      let id = answer["questionId"]?.stringValue
      let question = asked.first { $0["id"]?.stringValue == id }
      let picked = labels(question?["options"] ?? body["options"], (answer["optionIds"]?.arrayValue ?? []).compactMap(\.stringValue))
      let other = answer["other"]?.stringValue
      let files = (answer["attachments"]?.arrayValue ?? []).compactMap(\.stringValue)
      // One skipped in a partly answered set was never answered.
      if picked == [], other == nil, files.isEmpty { continue }
      let parts = (picked ?? []) + [other].compactMap { $0 }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
      answers.append(
        Answer(
          question: question?["question"]?.stringValue ?? (recorded.count > 1 ? questions.indices.contains(index) ? questions[index] : nil : nil),
          text: picked == nil ? nil : parts.joined(separator: " · "), files: files))
    }
  }
}
