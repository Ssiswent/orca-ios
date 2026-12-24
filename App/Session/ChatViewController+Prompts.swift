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
    if let asked = model.asyncQuestion {
      return ChatPrompt(
        id: asked.id, kind: .questions(asked.questions), title: asked.questions[0].text, agentName: agentLabel, isOptional: true)
    }
    return nil
  }

  private var agentLabel: String {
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
    guard model.waitingPrompts.contains(where: { $0.id == id }) else { return }
    composerParts.preferredPrompt = id
    updateTrays()
    composerParts.prompt.unfold()
  }

  /// Nil once the answer was taken.
  func respond(_ prompt: ChatPrompt, _ response: ChatPromptCard.Response) async -> String? {
    if let asked = model.asyncQuestion, asked.id == prompt.id {
      if case .answers(let answers) = response {
        await model.answer(asked, with: answers)
      } else {
        await model.skip(asked)
      }
      return nil
    }
    guard let item = model.waitingPrompts.first(where: { $0.id == prompt.id }) else { return nil }
    let refusal: ChatWriteRefusal? =
      switch response {
      case .option(let id, let words): await model.respond(to: item, optionId: id, words: words)
      case .answers(let answers): await model.answer(item, with: answers)
      case .cancel, .skip: await model.cancelPrompt(item)
      }
    guard let refusal else { return nil }
    guard refusal.code == ChatWriteRefusal.unknownOutcome else { return Self.words(for: refusal) }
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
      do { uploaded.append((try await model.upload(file) { _ in }, file.name)) } catch { say(ChatSessionModel.uploadFailure(error)) }
    }
    return uploaded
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
    done?.resume(returning: urls.compactMap { AttachmentIntake.attachment(fromFile: $0) })
    done = nil
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    done?.resume(returning: [])
    done = nil
  }
}
