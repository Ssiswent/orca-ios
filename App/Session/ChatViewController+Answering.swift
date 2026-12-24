import OrcaCore
import UIKit

/// The bot's question that the field answers instead of writing to the chat.
@MainActor
final class AnsweredQuestion {
  let row: BotItemNote.Row
  let key: String
  var error: String?
  var isSending = false
  /// The last words sent without an answer from the host, and the name they went by.
  var attempt: (words: String, id: String)?

  /// What was typed for a question and not sent, by the question.
  static var drafts: [String: ComposerStore.Draft] = [:]

  init(row: BotItemNote.Row, key: String) {
    self.row = row
    self.key = key
  }
}

/// use-mobile-bot-question-answering.tsx
extension ChatViewController {
  func startAnswering(_ row: BotItemNote.Row, key: String) {
    guard composerParts.question?.key != key else {
      composer.focus()
      return
    }
    if model.queueEdit != nil { endEditingMessage() }
    stopAnswering()
    composerParts.stash = .init(text: composer.draftText, attachments: composer.attachments, skills: composer.skills)
    composerParts.question = AnsweredQuestion(row: row, key: key)
    put(AnsweredQuestion.drafts[key] ?? .init())
    updateAnswering()
    setNeedsUpdateProperties()
    traysChanged()
    composer.focus()
  }

  /// Its words and the chat's never share a draft, however answering ends.
  func stopAnswering(_ key: String? = nil) {
    guard let question = composerParts.question, key == nil || key == question.key else { return }
    let draft = ComposerStore.Draft(text: composer.draftText, skills: composer.skills)
    AnsweredQuestion.drafts[question.key] = draft.text.isEmpty ? nil : draft
    composerParts.question = nil
    put(composerParts.stash ?? .init())
    composerParts.stash = nil
    saveDraft()
    updateAnswering()
    setNeedsUpdateProperties()
    traysChanged()
  }

  private func put(_ draft: ComposerStore.Draft) {
    composer.skills = draft.skills
    composer.restore(text: draft.text, attachments: draft.attachments)
  }

  func updateAnswering() {
    let bar = composerParts.answering
    guard let question = composerParts.question else {
      bar.show(nil)
      return
    }
    // Answered on another device, it lets an empty box go.
    let settled = !question.isSending && cards.questions[question.key].map { $0.kind != .open } == true
    if settled, composer.draftText.isEmpty, !composer.isDictating {
      Task { [weak self] in self?.stopAnswering(question.key) }
    }
    let problem = settled
      ? String(localized: "chat.question.noLongerOpen", defaultValue: "This no longer needs an answer. Close this to go back to the chat.")
      : question.error
    let asked = question.row.question.flatMap { $0.isEmpty ? nil : $0 } ?? question.row.title
    bar.show(
      problem ?? String(format: String(localized: "chat.question.answering", defaultValue: "Answering “%1$@”"), asked),
      color: problem == nil ? Palette.textMuted : Palette.statusRed, lines: problem == nil ? 1 : 3)
  }

  func sendAnswer(_ typed: String, _ attachments: [OutgoingAttachment], skills: [PickedSkill]) {
    guard let question = composerParts.question else { return }
    func giveBack(_ words: String) {
      question.error = words
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      if composerParts.question === question {
        // Words typed since the send stay after it.
        let since = composer.draftText
        put(.init(text: [typed, since].filter { !$0.isEmpty }.joined(separator: "\n\n"), attachments: attachments, skills: skills))
        updateAnswering()
        traysChanged()
      } else {
        AnsweredQuestion.drafts[question.key] = .init(text: typed, skills: skills)
      }
    }
    // Never sent somewhere other than the bar says.
    guard attachments.isEmpty, !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      giveBack(
        String(localized: "chat.question.wordsOnly", defaultValue: "An answer here is words only. Close this to send files to the chat."))
      return
    }
    let again = question.attempt?.words == typed
    let id = again ? question.attempt!.id : UUID().uuidString.lowercased()
    question.attempt = (typed, id)
    question.error = nil
    question.isSending = true
    updateAnswering()
    Task {
      do {
        try await answer(question.row, typed, skills: skills, as: id, again: again)
        question.isSending = false
        question.attempt = nil
        AnsweredQuestion.drafts[question.key] = nil
        // Words typed since the send stay under the bar that names their question.
        if composerParts.question === question, composer.draftText.isEmpty { stopAnswering() } else { updateAnswering() }
      } catch {
        question.isSending = false
        giveBack(questionRefusal(error))
      }
    }
  }
}
