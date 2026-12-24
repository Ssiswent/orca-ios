import OrcaCore
import PhotosUI
import UIKit

/// The request on the composer: which one shows, and where its answer goes.
extension ChatViewController {
  func currentPrompt() -> ChatPrompt? {
    let waiting = model.waitingPrompts
    if let first = waiting.first(where: { $0.id == composerParts.preferredPrompt }) ?? waiting.first, let prompt = first.prompt {
      let index = waiting.firstIndex { $0.id == first.id } ?? 0
      let asks = !first.isApproval && !prompt.questions.isEmpty
      return ChatPrompt(
        id: first.id, kind: asks ? .questions(prompt.questions) : .approval(prompt), title: ChatPromptCard.title(of: prompt),
        agentName: agentLabel, position: index + 1, total: waiting.count, cancel: cancelTitle(first), takesFiles: model.attachesToAnswers)
    }
    if let prompt = model.terminalPrompt { return terminalCard(prompt) }
    if let asked = model.asyncQuestion {
      return ChatPrompt(
        id: asked.id, kind: .questions(asked.questions), title: asked.questions[0].text, agentName: agentLabel, isOptional: true)
    }
    return workerPrompt() ?? pairedServerPrompt()
  }

  /// The oldest request of this chat's workers, while the chat has none of its own.
  private func workerPrompt() -> ChatPrompt? {
    guard let ask = model.workerApprovals.first else { return nil }
    // Workers, not requests: one worker's helpers can each ask at once.
    let waiting = Set(model.workerApprovals.map(\.workerKey)).count
    return ChatPrompt(
      id: ask.id, kind: .approval(ask.prompt), title: ask.prompt.title, agentName: ask.worker, takesWords: false,
      note: waiting > 1
        ? String(
          format: String(localized: "chat.workerApproval.waiting", defaultValue: "%1$lld workers waiting · oldest first"), waiting) : nil,
      expiresAt: ask.expiresAt, worker: ask.dispatchId)
  }

  private func pairedServerPrompt() -> ChatPrompt? {
    guard let ask = model.pairedAsks.first else { return nil }
    let once = TranscriptItem.PromptOption(
      id: "once", label: String(localized: "chat.pairedServerAsk.once", defaultValue: "Allow once"), intent: "allow_once")
    let title: String
    let options: [TranscriptItem.PromptOption]
    if ask.isServerAccess {
      title = String(
        format: String(localized: "chat.pairedServerAsk.serverAccess", defaultValue: "Let agents on %1$@ message bots here?"),
        ask.server ?? String(localized: "chat.pairedServerAsk.onThisServer", defaultValue: "this server"))
      options = [
        once,
        .init(id: "allow", label: String(localized: "chat.pairedServerAsk.alwaysAllow", defaultValue: "Always allow")),
        .init(id: "not_now", label: String(localized: "chat.pairedServerAsk.notNow", defaultValue: "Not now")),
      ]
    } else {
      title = String(
        format: String(localized: "chat.pairedServerAsk.title", defaultValue: "%1$@ wants to message %2$@ on this computer"), ask.from, ask.bot)
      options = [
        once,
        .init(
          id: "always",
          label: String(
            format: String(localized: "chat.pairedServerAsk.always", defaultValue: "Always allow %1$@"),
            ask.server ?? String(localized: "chat.pairedServerAsk.thisServer", defaultValue: "this server"))),
        .init(id: "deny", label: String(localized: "chat.pairedServerAsk.deny", defaultValue: "Deny"), intent: "reject_once"),
      ]
    }
    return ChatPrompt(
      id: ask.id, kind: .approval(.asked(title, explanation: ask.words.isEmpty ? nil : ask.words, options: options)), title: title,
      agentName: ask.from, takesWords: false)
  }

  var agentLabel: String {
    model.agent.map(Self.agentName) ?? String(localized: "session.backgroundTask.agent", defaultValue: "Agent")
  }

  private func cancelTitle(_ item: TranscriptItem) -> String? {
    guard model.cancelsPrompts else { return nil }
    if !item.isApproval { return String(localized: "chat.ask.notNow", defaultValue: "Not now") }
    return model.cancelOnlyDismisses
      ? String(localized: "chat.sendError.dismiss", defaultValue: "Dismiss")
      : String(localized: "chat.permission.denyAndStop", defaultValue: "Deny and stop")
  }

  /// Brings a request's card up from its row in the chat.
  func showPrompt(_ id: String) {
    if model.terminalPrompt != nil {
      composerParts.prompt.unfold()
      return
    }
    guard model.waitingPrompts.contains(where: { $0.id == id }) else { return }
    composerParts.preferredPrompt = id
    updateTrays()
    composerParts.prompt.unfold()
  }

  /// Nil once the answer was taken.
  func respond(_ prompt: ChatPrompt, _ response: ChatPromptCard.Response) async -> String? {
    if let asked = model.terminalPrompt, prompt.id == Self.terminalCardId { return await answerTerminal(asked, response) }
    if let asked = model.asyncQuestion, asked.id == prompt.id {
      if case .answers(let answers) = response {
        await model.answer(asked, with: answers)
      } else {
        await model.skip(asked)
      }
      return nil
    }
    if case .option(let id, _) = response {
      if let ask = model.workerApprovals.first(where: { $0.id == prompt.id }), let decision = WorkerApproval.Decision(rawValue: id) {
        return await model.answer(ask, decision)
      }
      if let ask = model.pairedAsks.first(where: { $0.id == prompt.id }) { return await model.answer(ask, id) }
    }
    guard let item = model.waitingPrompts.first(where: { $0.id == prompt.id }) else { return nil }
    let refusal: ChatWriteRefusal? =
      switch response {
      case .option(let id, let words): await model.respond(to: item, optionId: id, words: words)
      case .answers(let answers): await model.answer(item, with: answers)
      case .cancel, .skip, .terminal: await model.cancelPrompt(item)
      }
    guard let refusal else { return nil }
    guard refusal.code == ChatWriteRefusal.unknownOutcome else { return words(for: refusal) }
    if case .answers = response {
      return String(localized: "chat.promptSend.answerUnconfirmed", defaultValue: "Answer unconfirmed — check chat before retrying")
    }
    return String(localized: "chat.promptSend.responseUnconfirmed", defaultValue: "Response unconfirmed — check chat before retrying")
  }

  /// Files for an answer's words, uploaded as they are picked.
  func pickAnswerFiles(from anchor: UIView) async -> [(path: String, name: String)] {
    let picked = await AnswerFilePicker.pick(from: self)
    var uploaded: [(String, String)] = []
    for file in picked {
      do { uploaded.append((try await model.upload(file) { _ in }, file.name)) } catch { say(Self.uploadWords(error, name: file.name)) }
    }
    return uploaded
  }
}

extension WorkerApproval {
  var prompt: TranscriptItem.Prompt {
    let title = tool.map {
      String(format: String(localized: "chat.workerApproval.allowFor", defaultValue: "Allow %1$@ for %2$@?"), $0, worker)
    } ?? String(format: String(localized: "chat.workerApproval.title", defaultValue: "%1$@ · %2$@"), worker, self.title)
    let options = decisions.map { decision in
      switch decision {
      case .allow:
        TranscriptItem.PromptOption(
          id: decision.rawValue, label: String(localized: "chat.workerApproval.allow", defaultValue: "Allow"), intent: "allow_once")
      case .allowForSession:
        TranscriptItem.PromptOption(
          id: decision.rawValue, label: String(localized: "chat.approval.allowForSession", defaultValue: "Allow for this session"),
          intent: "allow_always")
      case .deny:
        TranscriptItem.PromptOption(
          id: decision.rawValue, label: String(localized: "chat.workerApproval.deny", defaultValue: "Deny"), intent: "reject_once")
      }
    }
    return .asked(title, detail: detail, reason: reason, options: options)
  }
}

/// The system's file picker as one call.
@MainActor
private final class AnswerFilePicker: NSObject, UIDocumentPickerDelegate {
  private static var open: AnswerFilePicker?
  private var done: CheckedContinuation<[OutgoingAttachment], Never>?

  static func pick(from presenter: UIViewController) async -> [OutgoingAttachment] {
    let picker = AnswerFilePicker()
    open = picker
    let files = await withCheckedContinuation { continuation in
      picker.done = continuation
      let controller = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
      controller.allowsMultipleSelection = true
      controller.delegate = picker
      presenter.present(controller, animated: true)
    }
    open = nil
    return files
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    done?.resume(returning: AttachmentIntake.read(files: urls).attachments)
    done = nil
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    done?.resume(returning: [])
    done = nil
  }
}
