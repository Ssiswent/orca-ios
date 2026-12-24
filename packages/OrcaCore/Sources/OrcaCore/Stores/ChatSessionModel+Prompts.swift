import Foundation

/// Answering what the agent asks.
extension ChatSessionModel {
  /// A question asked in passing; a prompt that holds the agent comes first.
  public var asyncQuestion: AsyncQuestion? {
    guard isTerminalChat ? takesTerminalInput && terminalPrompt == nil : waitingPrompts.isEmpty, phase == .ready else { return nil }
    guard let asked = transcript.asyncQuestion(skippedThrough: host?.chatStatuses[sessionId]?.questionsSkippedThrough),
      asked.id != skippedQuestion
    else { return nil }
    return asked
  }

  private func settled(_ result: Result<JSONValue, ChatWriteRefusal>) -> ChatWriteRefusal? { PromptWrite.settled(result.refusal) }

  /// Picks an approval's option. `words` tell the agent what to do instead of what was declined.
  public func respond(to item: TranscriptItem, optionId: String, words: String? = nil) async -> ChatWriteRefusal? {
    var fields = PromptWrite.target(item)
    fields["optionId"] = .string(optionId)
    guard item.isApproval else { return settled(await write("agentSession.respondToQuestion", fields)) }
    let words = words?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    let carries = item.prompt?.takesDeclineWords == true
    if carries, let words { fields["feedback"] = .string(String(words.prefix(16_384))) }
    let refusal = settled(await write("agentSession.respondToApproval", fields))
    if refusal == nil, !carries, let words {
      // This agent's decline takes no words, so they follow as a message into the turn.
      await send(text: words, attachments: [], queue: false)
    }
    return refusal
  }

  /// Answers a structured question. `answers` holds one for each of its questions.
  public func answer(_ item: TranscriptItem, with answers: [TranscriptItem.Answer]) async -> ChatWriteRefusal? {
    guard let answered = PromptWrite.answers(answers, to: item, capabilities: capabilities) else {
      return .init(code: "answer_too_large", message: "", write: .answer)
    }
    let fields = PromptWrite.target(item).merging(answered) { $1 }
    return settled(await write("agentSession.respondToQuestion", fields))
  }

  public var attachesToAnswers: Bool {
    capabilities.contains(HostCapability.questionAnswers) && capabilities.contains(HostCapability.questionAnswerAttachments) && acceptsFiles
  }

  /// Takes the prompt away without an answer, on hosts that can.
  public var cancelsPrompts: Bool { capabilities.contains(HostCapability.promptCancel) }

  /// For these agents a cancel only closes the request; for the rest it ends the turn too.
  public var cancelOnlyDismisses: Bool { ["claude", "claude-agent-teams", "pi"].contains(agent ?? "") }

  public func cancelPrompt(_ item: TranscriptItem) async -> ChatWriteRefusal? {
    var fields: [String: JSONValue] = ["prompt": .object(PromptWrite.target(item))]
    if let turn = transcript.runningTurnId { fields["turnId"] = .string(turn) }
    return settled(await write("agentSession.cancel", fields))
  }

  /// Answers a question asked in passing: into the running turn where it can go.
  public func answer(_ asked: AsyncQuestion, with answers: [TranscriptItem.Answer]) async {
    let text = asked.message(answers)
    guard !text.isEmpty else { return }
    await send(text: text, attachments: [], queue: queues(alternate: queues(alternate: false)))
  }

  public func skip(_ asked: AsyncQuestion) async {
    skippedQuestion = asked.id
    guard capabilities.contains(HostCapability.skipAsyncQuestions) else { return }
    _ = try? await api.connection.request(
      "agentSession.skipAsyncQuestions", ["sessionId": .string(sessionId), "itemId": .string(asked.id)], timeout: .seconds(15))
  }
}
