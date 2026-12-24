import Foundation

/// What the chat a comment went to is doing until its answer shows (shared/bots/bot-item-comment-wait.ts).
public enum BotItemCommentWait: Sendable, Equatable {
  case compacting, attention, working, starting, busy
  case usageLimit(UsageLimitStop)

  /// The newest comment by the owner or a teammate, until an agent comments or the item closes.
  public static func unanswered(_ events: [BotItemEvent]) -> BotItemEvent? {
    let last = events.last { event in
      event.kind == "commented" || (event.kind == "status" && ["done", "canceled"].contains(event.data["to"]?.stringValue))
    }
    return last?.kind == "commented" && last?.actor.isOwner == true ? last : nil
  }

  /// Nil whenever the host doesn't say. `comment.at` and the feed's times are the same host's clock.
  public init?(_ item: BotItem, comment: BotItemEvent, chats: [String: ChatStatus]) {
    guard let mail = item.commentMail, mail.eventId == comment.id, let chat = chats[mail.sessionId] else { return nil }
    let inReply = chat.isOwned && chat.replyItemEvents.contains(mail.eventId)
    // The reply that had it ended.
    if mail.read, !inReply { return nil }
    let working = chat.isOwned && chat.status == "working"
    if working, chat.isCompacting {
      self = .compacting
    } else if chat.isOwned, chat.status == "attention" {
      self = .attention
    } else if inReply {
      guard working else { return nil }
      self = .working
    } else if chat.phase == "starting" {
      self = .starting
    } else if working {
      // A reply begun after the comment, without it: the host hasn't said what it is about.
      guard let started = chat.statusStartedAt, started < comment.at else { return nil }
      self = .busy
    } else if let stop = chat.usageLimit {
      self = .usageLimit(stop)
    } else {
      return nil
    }
  }
}

extension BotItemOpenAsk {
  /// The ask as a chat's own question card asks one. `recommended` marks the agent's pick; `skips`: the host takes an
  /// answer that leaves lines out.
  public func prompt(recommended: String, skips: Bool) -> TranscriptItem? {
    let questions = open.map { index in
      let decision = shape.decisions[index]
      return TranscriptItem.Question(
        id: String(index), text: decision.question, header: nil, multiSelect: decision.multi,
        options: decision.replies.enumerated().map { at, reply in
          let detail = [reply.recommended ? recommended : nil, reply.detail].compactMap { $0 }.joined(separator: " · ")
          return .init(id: String(at), label: reply.label, description: detail.isEmpty ? nil : detail)
        },
        freeText: .init(placeholder: nil, multiline: true, allowEmpty: false), skippable: skips && open.count > 1)
    }
    var item = TranscriptItem(["itemId": .string(askId), "body": ["type": "question"]])
    item?.body = .question(
      .init(title: shape.body, detail: nil, options: [], resolutionState: "pending", questions: questions))
    return item
  }

  /// The card's answers as this ask's comment: options by their labels in the agent's order, or typed words.
  public func comment(_ answers: [TranscriptItem.Answer]) -> (text: String, skipped: [Int]) {
    comment(
      open.map { index in
        guard let answer = answers.first(where: { $0.questionId == String(index) }) else { return nil }
        if let other = answer.other { return other }
        let labels = shape.decisions[index].replies.enumerated().filter { answer.optionIds.contains(String($0.offset)) }
        return labels.isEmpty ? nil : labels.map(\.element.label).joined(separator: ", ")
      })
  }
}
