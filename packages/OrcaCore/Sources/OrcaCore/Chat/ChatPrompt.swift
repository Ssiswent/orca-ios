import Foundation

extension TranscriptItem {
  public var prompt: Prompt? {
    switch body {
    case .approval(let prompt), .question(let prompt): prompt
    default: nil
    }
  }

  public var isApproval: Bool { if case .approval = body { true } else { false } }

  /// Only a newer client can answer it, so it can't hold this one's messages back.
  var isUnanswerableHere: Bool { prompt?.subject == .newer }
}

/// A shell command an approval asks about, read from the call's own input.
public struct ApprovalCommand: Sendable, Equatable {
  public var command: String
  /// The rest of the input as JSON, the sandbox opt-out first.
  public var otherArguments: String?
  /// It asked to run outside the sandbox, which is always shown.
  public var leavesSandbox: Bool

  /// The first lines, for a card that isn't opened out.
  public var preview: String {
    String(command.split(separator: "\n", omittingEmptySubsequences: false).prefix(4).joined(separator: "\n").prefix(512))
  }
  public var isLong: Bool { preview.count < command.count }

  static let toolNames: Set<String> = [
    "bash", "shell", "powershell", "terminal", "execute", "run_command", "run_commands", "run_shell_command", "shell_command",
    "exec_command", "run_terminal_cmd", "run_terminal_command",
  ]

  init?(detail: String?, toolName: String?, description: String?) {
    guard let detail, let toolName, Self.toolNames.contains(toolName.lowercased()),
      let input = (try? JSONDecoder().decode(JSONValue.self, from: Data(detail.utf8)))?.objectValue,
      let command = input["command"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty
    else { return nil }
    self.command = command
    var rest = input
    rest["command"] = nil
    if let own = rest["description"]?.stringValue, description?.contains(own) == true { rest["description"] = nil }
    let sandbox = rest.removeValue(forKey: "dangerouslyDisableSandbox")
    leavesSandbox = sandbox?.boolValue == true
    var parts = rest.keys.sorted().map { CanonicalJSON.string(.string($0)) + ":" + CanonicalJSON.string(rest[$0] ?? .null) }
    if let sandbox { parts.insert("\"dangerouslyDisableSandbox\":" + CanonicalJSON.string(sandbox), at: 0) }
    otherArguments = parts.isEmpty ? nil : "{" + parts.joined(separator: ",") + "}"
  }
}

/// How an approval's options sit on its card (mobile-native-chat-permission.ts).
public enum ApprovalLayout: Sendable, Equatable {
  /// Allow and Deny side by side; allowing for the session and stopping are in a menu.
  case paired(
    allow: TranscriptItem.PromptOption, session: TranscriptItem.PromptOption, deny: TranscriptItem.PromptOption,
    stop: TranscriptItem.PromptOption?)
  /// One under another, the first that grants something leading.
  case stacked([TranscriptItem.PromptOption], primary: String?)
}

extension TranscriptItem.Prompt {
  public var command: ApprovalCommand? { ApprovalCommand(detail: detail, toolName: toolName, description: explanation) }

  public var layout: ApprovalLayout {
    paired ?? .stacked(options, primary: options.first { !$0.isRejection && !Self.isStop($0) }?.id)
  }

  private var paired: ApprovalLayout? {
    guard subject == .none, (3...4).contains(options.count) else { return nil }
    var allow: TranscriptItem.PromptOption?
    var session: TranscriptItem.PromptOption?
    var deny: TranscriptItem.PromptOption?
    var stop: TranscriptItem.PromptOption?
    func fits(_ option: TranscriptItem.PromptOption, _ intent: String, _ ids: [String]) -> Bool {
      option.intent == intent || (option.intent == nil && ids.contains(option.id))
    }
    for option in options {
      if allow == nil, fits(option, "allow_once", ["allow", "accept"]) {
        allow = option
      } else if session == nil, fits(option, "allow_always", ["allowForSession", "acceptForSession"]) {
        session = option
      } else if deny == nil, fits(option, "reject_once", ["deny", "decline"]) {
        deny = option
      } else if stop == nil, Self.isStop(option) {
        stop = option
      } else {
        return nil
      }
    }
    guard let allow, let session, let deny else { return nil }
    return .paired(allow: allow, session: session, deny: deny, stop: stop)
  }

  static func isStop(_ option: TranscriptItem.PromptOption) -> Bool { option.intent == nil && option.id == "cancel" }

  /// The option that turns the call down and can go with words saying what to do instead.
  public var declineOption: TranscriptItem.PromptOption? {
    switch subject {
    case .url, .newer: nil
    default: options.first { $0.intent == "reject_once" }
    }
  }
}

extension TranscriptItem.PromptOption {
  /// The label without the agent's "(Recommended)", which is shown as a badge.
  public var bareLabel: String { isRecommended ? String(label.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces) : label }
  public var isRecommended: Bool { !suffix.isEmpty && label.count > suffix.count }
  private var suffix: String {
    let end = "(recommended)"
    return label.lowercased().hasSuffix(end) ? String(label.suffix(end.count)) : ""
  }
}

/// What the person has put into a question's card so far.
public struct PromptAnswers: Sendable, Equatable {
  public private(set) var picked: [String: [String]] = [:]
  public private(set) var typed: [String: String] = [:]
  /// Uploaded files that go with a question's words, by question.
  public var files: [String: [String]] = [:]

  public init(_ questions: [TranscriptItem.Question] = []) {
    for question in questions {
      if let words = question.freeText?.initialValue, !words.isEmpty { typed[question.id] = words }
    }
  }

  /// A choice replaces typed words, as typed words replace choices.
  public mutating func toggle(_ option: String, in question: TranscriptItem.Question) {
    typed[question.id] = nil
    guard question.multiSelect else {
      picked[question.id] = [option]
      return
    }
    var ids = picked[question.id] ?? []
    if let at = ids.firstIndex(of: option) { ids.remove(at: at) } else { ids.append(option) }
    picked[question.id] = ids
  }

  public mutating func type(_ words: String, in question: TranscriptItem.Question) {
    typed[question.id] = words
    if !words.isEmpty { picked[question.id] = nil }
  }

  public mutating func clear(_ question: TranscriptItem.Question) {
    typed[question.id] = nil
    picked[question.id] = nil
    files[question.id] = nil
  }

  public func isAnswered(_ question: TranscriptItem.Question) -> Bool {
    let words = (typed[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return !(picked[question.id] ?? []).isEmpty || !words.isEmpty || !(files[question.id] ?? []).isEmpty
      || (question.freeText?.allowEmpty == true && typed[question.id] != nil)
  }

  /// One answer for every question, a skipped one empty: the host refuses a set with one missing.
  public func complete(_ questions: [TranscriptItem.Question]) -> [TranscriptItem.Answer] {
    questions.map { question in
      let words = typed[question.id]
      let attached = files[question.id] ?? []
      let ids = question.options.map(\.id).filter { (picked[question.id] ?? []).contains($0) }
      let other = words.flatMap { $0.isEmpty && question.freeText?.allowEmpty != true ? nil : $0 }
      return .init(questionId: question.id, optionIds: other == nil ? ids : [], other: other ?? (attached.isEmpty ? nil : ""), attachments: attached)
    }
  }
}

/// Answers as hosts older than `question-answers.v1` take them: packed into one option id.
enum LegacyAnswer {
  static let maxLength = 1024

  static func optionId(_ answers: [TranscriptItem.Answer], grouped: Bool) -> String? {
    let id: String?
    if grouped {
      let groups = JSONValue.array(answers.map(\.json))
      id = "question-group:" + CanonicalJSON.string(groups).replacingOccurrences(of: "%", with: "%25")
    } else if let answer = answers.first {
      let encode = { (text: String) in text.addingPercentEncoding(withAllowedCharacters: .urlUnreserved) ?? text }
      id = answer.other.map { encode(answer.questionId) + ":" + encode($0) } ?? answer.optionIds.first
    } else {
      id = nil
    }
    return id.flatMap { $0.utf16.count <= maxLength ? $0 : nil }
  }
}

/// Questions Codex asks in passing: it goes on working, and takes the answers as an ordinary message
/// (codex-async-question-input.ts).
public struct AsyncQuestion: Sendable, Equatable, Identifiable {
  public var id: String
  public var questions: [TranscriptItem.Question]

  static let tool = "request_user_input_async"

  init?(_ item: TranscriptItem) {
    guard case .toolCall(let call) = item.body, call.name == Self.tool else { return nil }
    let asked = (call.input["questions"]?.arrayValue ?? []).enumerated().compactMap { index, raw -> TranscriptItem.Question? in
      guard let title = raw["title"]?.stringValue else { return nil }
      return .init(
        id: String(index), text: title, header: nil, multiSelect: false,
        options: (raw["options"]?.arrayValue ?? []).compactMap(\.stringValue).map { .init(id: $0, label: $0) },
        freeText: .init(placeholder: nil, multiline: true, allowEmpty: false), skippable: true)
    }
    guard !asked.isEmpty else { return nil }
    id = item.id
    questions = asked
  }

  /// The message that answers them, each question quoted over its answer.
  public func message(_ answers: [TranscriptItem.Answer]) -> String {
    questions.compactMap { question in
      guard let answer = answers.first(where: { $0.questionId == question.id }) else { return nil }
      let words = (answer.other ?? answer.optionIds.joined(separator: ", ")).trimmingCharacters(in: .whitespacesAndNewlines)
      guard !words.isEmpty else { return nil }
      return quote(question) + words
    }.joined(separator: "\n\n")
  }

  func quote(_ question: TranscriptItem.Question) -> String {
    question.text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n") + "\n\n"
  }
}

extension ChatTranscript {
  /// The newest questions asked in passing that nothing has answered: a message of the person's after them, a queued one
  /// quoting them, or a Skip on any device settles them.
  func asyncQuestion(skippedThrough: String?) -> AsyncQuestion? {
    for item in items.reversed() where item.agentId == nil {
      if item.id == skippedThrough { return nil }
      if case .message(let message) = item.body, message.role == "user", message.agentSenders == nil { return nil }
      guard let asked = AsyncQuestion(item) else { continue }
      let answered = queuedMessages.contains { card in asked.questions.contains { card.text.contains(asked.quote($0)) } }
      return answered ? nil : asked
    }
    return nil
  }
}
