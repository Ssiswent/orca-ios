import Foundation

/// What an agent running in a terminal waits on, read from its status and answered with keys
/// (native-chat-interactive-prompt.ts, native-chat-approval-envelope.ts, omp-plan-review-prompt.ts).
public enum TerminalChatPrompt: Sendable, Equatable {
  case approval(Approval)
  case questions(Ask)

  public struct Approval: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case tool, plan, folderTrust, startupMenu }

    public var kind: Kind
    /// Each option's id is looked up in `keys`.
    public var prompt: TranscriptItem.Prompt
    var keys: [String: String]
    /// The dialog on the agent's screen this answers: the host writes a choice only while it still shows.
    var startupDialog: String?
    /// Its card stays open: a freed composer's Return would answer the prompt on the agent's screen.
    public var holdsComposer: Bool { startupDialog != nil || prompt.options.isEmpty }
  }

  public struct Ask: Sendable, Equatable {
    public var questions: [TranscriptItem.Question]
    /// Claude shows options with a preview in a list of its own, which takes other keys.
    var previews: Set<String> = []
    /// Read from the transcript rather than the agent's status.
    var isFromTranscript = false
  }

  static let escape = "\u{1b}"

  init?(json text: String?, tool: String?, agent: String) {
    guard let text, let json = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) else { return nil }
    if tool != AsyncQuestion.tool, let ask = Ask(json, agent: agent) {
      self = .questions(ask)
    } else if let approval = Approval(json, text: text, agent: agent) {
      self = .approval(approval)
    } else {
      return nil
    }
  }

  /// An approval the agent reports with no choices: its card only opens the terminal.
  init(reportedApproval words: String) {
    self = .approval(.init(reported: words))
  }

  /// The same words twice are the same prompt.
  var key: String {
    switch self {
    case .approval(let approval):
      "approval:" + [approval.prompt.title, approval.prompt.detail, approval.prompt.explanation].compactMap { $0 }.joined(separator: "\u{0}")
    case .questions(let ask):
      "ask:" + ask.questions.map { ([$0.text] + $0.options.map(\.label)).joined(separator: "\u{0}") }.joined(separator: "\u{1}")
    }
  }
}

extension TerminalChatPrompt.Approval {
  init?(_ json: JSONValue, text: String, agent: String) {
    if let review = json["planReview"], let id = review["reviewId"]?.stringValue, let plan = review["plan"]?.stringValue,
      id.wholeMatch(of: /[\w-]+/) != nil
    {
      // OMP owns the keyboard while its review is open; its extension reads the answer from this sequence.
      let choices = (review["options"]?.arrayValue ?? []).compactMap { option -> (String, String)? in
        guard let choice = option["id"]?.stringValue, let label = option["label"]?.stringValue, !label.isEmpty else { return nil }
        let sent = choice == "refine" ? "dismiss" : choice
        guard ["execute", "compact", "keep", "save", "dismiss"].contains(sent) else { return nil }
        return (label, "\u{1b}]7503;orca-plan-review;\(id);\(sent)\u{7}")
      }
      guard !choices.isEmpty else { return nil }
      self.init(.plan, "Review proposed plan", choices)
      prompt.subject = .plan(text: plan, filePath: nil)
    } else if let trust = json["folderTrust"], trust.objectValue != nil {
      let back = trust["escBack"]?.boolValue == true
      var choices: [(String, String)] = []
      if let keys = trust["trustSend"] {
        guard let keys = keys.stringValue, Self.isMenuKeys(keys) else { return nil }
        choices.append(("Trust folder", keys))
      }
      choices.append((back ? "Deny" : "Exit", TerminalChatPrompt.escape))
      self.init(.folderTrust, "Trust this folder?", choices)
      startupDialog = text
    } else if let rows = json["startupMenu"]?["choices"]?.arrayValue {
      var choices: [(String, String)] = []
      for row in rows.prefix(9) {
        guard let label = row["label"]?.stringValue, (1...300).contains(label.count), let keys = row["send"]?.stringValue,
          keys == TerminalChatPrompt.escape || Self.isMenuKeys(keys)
        else { return nil }
        choices.append((label, keys))
      }
      self.init(.startupMenu, "", choices)
      if let words = json["startupMenu"]?["description"]?.stringValue, (1...4000).contains(words.count) { prompt.explanation = words }
      startupDialog = text
    } else if let tool = json["approval"]?["tool"]?.stringValue, !tool.isEmpty {
      let allow = TerminalChatAgent(agent) == .opencode ? "\r" : "1"
      self.init(.tool, "Allow \(tool)?", [])
      prompt.toolName = tool
      prompt.detail = json["approval"]?["summary"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
      prompt.options = [
        .init(id: "allow", label: "Allow", intent: "allow_once"), .init(id: "deny", label: "Deny", intent: "reject_once"),
      ]
      keys = ["allow": allow, "deny": TerminalChatPrompt.escape]
    } else {
      return nil
    }
  }

  private init(_ kind: Kind, _ title: String, _ choices: [(label: String, keys: String)]) {
    self.kind = kind
    prompt = .asked(title, options: choices.enumerated().map { .init(id: String($0.offset), label: $0.element.label) })
    keys = Dictionary(uniqueKeysWithValues: choices.enumerated().map { (String($0.offset), $0.element.keys) })
  }

  init(reported words: String) {
    self.init(.startupMenu, "", [])
    if !words.isEmpty { prompt.explanation = words }
  }

  /// Arrow keys, then Return: nothing else is a menu's keystroke.
  private static func isMenuKeys(_ keys: String) -> Bool { keys.range(of: "^(?:\u{1b}\\[[AB])*\r$", options: .regularExpression) != nil }
}

extension TerminalChatPrompt.Ask {
  static let tools: Set<String> = ["AskUserQuestion", "ask_user_question", "askUserQuestion", "ask"]

  init?(_ input: JSONValue, agent: String) {
    if let html = input["html"]?.stringValue {
      // OMP's own form: it is answered in the terminal, so its words are all the card needs.
      let words = Self.plain(html)
      guard !words.isEmpty else { return nil }
      questions = [.init(id: "0", text: words, header: nil, multiSelect: false, options: [], freeText: nil, skippable: false)]
      return
    }
    guard let rows = input["questions"]?.arrayValue else { return nil }
    questions = []
    for row in rows where row.objectValue != nil {
      // Muse names it a selection's mode.
      let multiple =
        row["multiSelect"].map { $0.boolValue == true }
        ?? (row["multiple"]?.boolValue == true || row["multi"]?.boolValue == true || row["selection"]?["mode"]?.stringValue == "multiple")
      let options = (row["options"]?.arrayValue ?? []).compactMap { option -> (TranscriptItem.PromptOption, Bool)? in
        guard let label = option.stringValue ?? option["label"]?.stringValue else { return nil }
        let recommended = option["recommended"]?.boolValue == true && !label.lowercased().hasSuffix("(recommended)")
        var choice = TranscriptItem.PromptOption(
          id: "", label: recommended ? label + " (Recommended)" : label, description: option["description"]?.stringValue)
        let preview = option["preview"]?.stringValue.flatMap { $0.contains { !$0.isWhitespace } ? $0 : nil }
        if !multiple { choice.preview = preview }
        return (choice, preview != nil)
      }
      let text = row["question"]?.stringValue ?? ""
      guard !text.isEmpty || !options.isEmpty else { continue }
      let id = String(questions.count)
      if !multiple, options.contains(where: \.1) { previews.insert(id) }
      questions.append(
        .init(
          id: id, text: text, header: row["header"]?.stringValue, multiSelect: multiple,
          options: options.enumerated().map { index, option in
            var option = option.0
            option.id = String(index)
            return option
          }, freeText: .init(placeholder: nil, multiline: true, allowEmpty: false), skippable: row["required"]?.boolValue != true))
    }
    guard !questions.isEmpty else { return nil }
  }

  private static func plain(_ html: String) -> String {
    var text = String(html.prefix(64_000))
    for (pattern, with) in [
      ("(?is)<(script|style|svg)\\b.*?</\\1>", ""), ("(?i)<(option|input|li)\\b[^>]*>", "\n• "),
      ("(?i)<(br|/p|/div|/label|/legend|/h[1-6]|/li|/option)\\b[^>]*>", "\n"), ("<[^>]*>", ""),
      ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&"),
    ] { text = text.replacingOccurrences(of: pattern, with: with, options: .regularExpression) }
    return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty && $0 != "•" }.joined(separator: "\n")
  }
}

/// Agents whose terminals take the same keys (native-chat-agent-support.ts).
enum TerminalChatAgent {
  case claude, codex, opencode, muse, omp, other

  init(_ agent: String) {
    self =
      switch agent {
      case "claude", "openclaude": .claude
      case "codex": .codex
      case "opencode", "opencode2", "zcode": .opencode
      case "muse": .muse
      case "omp": .omp
      default: .other
      }
  }

  /// Its questions are a list worked with keys; the others read a pasted answer.
  var stepsThroughQuestions: Bool { [.claude, .codex, .opencode, .muse].contains(self) }
}

/// Keys typed as they are, or words that go in as a paste.
enum TerminalAnswerStep: Equatable {
  case keys(String)
  case words(String)
}

extension TerminalChatPrompt.Ask {
  private static let enter = "\r"
  private static let nextTab = "\u{1b}[C"

  private struct Reply {
    var picks: [Int] = []
    var words = ""
    var isEmpty: Bool { picks.isEmpty && words.isEmpty }
  }

  private func replies(_ answers: [TranscriptItem.Answer]) -> [Reply] {
    questions.map { question in
      guard let answer = answers.first(where: { $0.questionId == question.id }) else { return Reply() }
      return Reply(
        picks: answer.optionIds.compactMap(Int.init).filter(question.options.indices.contains),
        words: (answer.other ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
    }
  }

  private func labels(_ question: TranscriptItem.Question, _ reply: Reply) -> String {
    (reply.picks.map { question.options[$0].bareLabel } + (reply.words.isEmpty ? [] : [reply.words])).joined(separator: ", ")
  }

  /// One line for each question, an unanswered one empty.
  func text(_ answers: [TranscriptItem.Answer]) -> String {
    zip(questions, replies(answers)).map(labels).joined(separator: "\n")
  }

  /// Options are picked by number, since Return alone takes the highlighted one and pasted labels pick nothing.
  func steps(_ answers: [TranscriptItem.Answer], agent: TerminalChatAgent) -> [TerminalAnswerStep] {
    let replies = replies(answers)
    guard replies.contains(where: { !$0.isEmpty }) else { return [] }
    return switch agent {
    case .codex: codexSteps(replies)
    case .muse: museSteps(replies)
    default: claudeSteps(replies)
    }
  }

  private func claudeSteps(_ replies: [Reply]) -> [TerminalAnswerStep] {
    var steps: [TerminalAnswerStep] = []
    for (question, reply) in zip(questions, replies) {
      let typeSomething = String(question.options.count + 1)
      if previews.contains(question.id), !reply.isEmpty {
        if let pick = reply.picks.first {
          // A note goes with its row only once the highlight has moved, and it starts on the first.
          if pick == 0, !reply.words.isEmpty, question.options.count > 1 { steps.append(.keys("2")) }
          steps.append(.keys(String(pick + 1)))
        }
        if !reply.words.isEmpty { steps += [.keys("n"), .words(reply.words)] }
        steps.append(.keys(Self.enter))
      } else if question.multiSelect {
        steps += reply.picks.map { .keys(String($0 + 1)) }
        if !reply.words.isEmpty { steps += [.keys(typeSomething), .words(reply.words), .keys(Self.enter)] }
        steps.append(.keys(Self.nextTab))
      } else if !reply.words.isEmpty {
        steps += [.keys(typeSomething), .words(labels(question, reply)), .keys(Self.enter)]
      } else if let pick = reply.picks.first {
        steps.append(.keys(String(pick + 1)))
      } else if questions.count > 1 {
        steps.append(.keys(Self.nextTab))
      }
    }
    // Several questions, or one that takes many answers, end on a Submit tab.
    if questions.count > 1 || questions.first?.multiSelect == true { steps.append(.keys(Self.enter)) }
    return steps
  }

  /// A number only moves the highlight; Return picks the row, or ticks it where several can be. "None of the above"
  /// follows the options, then Submit where several can be (muse-ask-answer-keys.ts).
  private func museSteps(_ replies: [Reply]) -> [TerminalAnswerStep] {
    var steps: [TerminalAnswerStep] = []
    var reviews = questions.count > 1
    func press(_ row: Int) { steps += [.keys(String(row + 1)), .keys(Self.enter)] }
    for (question, reply) in zip(questions, replies) {
      let none = question.options.count
      // One left out would be answered with its first option.
      let rows = reply.picks.isEmpty ? [none] : reply.picks
      if question.multiSelect {
        reviews = true
        // A note ticks the row it is on.
        if !reply.picks.isEmpty || reply.words.isEmpty { rows.forEach(press) }
        if reply.words.isEmpty {
          press(none + 1)
          continue
        }
      }
      if reply.words.isEmpty {
        press(rows[0])
      } else {
        reviews = true
        steps += [.keys(String(rows[rows.count - 1] + 1)), .keys("\t"), .words(reply.words), .keys(Self.enter)]
      }
    }
    if reviews { steps.append(.keys(Self.enter)) }
    return steps
  }

  private func codexSteps(_ replies: [Reply]) -> [TerminalAnswerStep] {
    var steps: [TerminalAnswerStep] = []
    var skipped = false
    for (index, (question, reply)) in zip(questions, replies).enumerated() {
      if !reply.words.isEmpty {
        // Words are a note on the highlighted row: walk there the shorter way round.
        let target = reply.picks.first ?? question.options.count
        let back = question.options.count + 1 - target
        steps += Array(repeating: .keys(back < target ? "\u{1b}[A" : "\u{1b}[B"), count: min(back, target))
        steps += [.keys("\t"), .words(reply.words), .keys(Self.enter)]
      } else if let pick = reply.picks.first {
        steps.append(.keys(String(pick + 1)))
      } else {
        skipped = true
        steps += [.keys("\u{7f}"), .keys(index < questions.count - 1 ? Self.nextTab : Self.enter)]
      }
    }
    // It asks to confirm an answer with something left out.
    if skipped { steps.append(.keys(Self.enter)) }
    return steps
  }
}

extension ChatTranscript {
  /// A question the agent's transcript holds without an answer, for a status that doesn't carry it.
  func openTerminalAsk(agent: String) -> TerminalChatPrompt.Ask? {
    for item in items.reversed() {
      switch item.body {
      case .message(let message) where message.role == "user": return nil
      case .toolCall(let call) where TerminalChatPrompt.Ask.tools.contains(call.name):
        guard call.output == nil, call.state != "failed", call.endedAs == nil else { return nil }
        var ask = TerminalChatPrompt.Ask(call.askInput, agent: agent)
        ask?.isFromTranscript = true
        return ask
      default: continue
      }
    }
    return nil
  }
}

extension TranscriptItem.ToolCall {
  /// Codex and OMP keep a call's input as the JSON text the model wrote.
  fileprivate var askInput: JSONValue {
    input.stringValue.flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) } ?? input
  }

  /// What the call asks the person, nil for any other call or one that failed (native-chat-ask-row.ts).
  public var asked: [String]? {
    guard TerminalChatPrompt.Ask.tools.contains(name) || name == "request_user_input", state != "failed" else { return nil }
    let ask = TerminalChatPrompt.Ask(askInput, agent: "")
    // OMP's tool has a generic name, so it counts only when its input reads as questions.
    if name == "ask", ask == nil { return nil }
    return ask?.questions.map(\.text).filter { !$0.isEmpty } ?? []
  }

  /// Nobody has answered yet.
  public var isAwaitingAnswer: Bool { output == nil && endedAs == nil && asked != nil }
}
