import OrcaCore
import UIKit

/// The chat of an agent in a terminal: what it asks, and what is said when a write didn't go through.
extension ChatViewController {
  static let terminalCardId = "terminal"

  func terminalCard(_ prompt: TerminalChatPrompt) -> ChatPrompt {
    switch prompt {
    case .approval(let approval):
      var asked = approval.prompt
      var note: String?
      switch approval.kind {
      case .tool: break
      case .plan:
        note = String(
          localized: "orcaios.chat.planRefineHint", defaultValue: "Refine plan closes the review so you can send what to change.")
      case .folderTrust:
        asked.title = String(localized: "orcaios.chat.folderTrustTitle", defaultValue: "Trust this folder?")
        note = String(
          localized: "orcaios.chat.folderTrustHint",
          defaultValue: "The agent asks before it can read, edit and run files in this folder.")
        for index in asked.options.indices { asked.options[index].label = Self.trustWords(asked.options[index].label) }
      case .startupMenu:
        asked.title = String(
          format: String(localized: "orcaios.chat.startupMenuTitle", defaultValue: "%1$@ is waiting for a choice in the terminal"), agentLabel)
      }
      return ChatPrompt(
        id: Self.terminalCardId, kind: .approval(asked), title: ChatPromptCard.title(of: asked), agentName: agentLabel, takesWords: false,
        note: note, inTerminal: asked.options.isEmpty ? .only : .no, folds: !approval.holdsComposer)
    case .questions(let ask):
      let only = model.terminalAsksInTerminal
      return ChatPrompt(
        id: Self.terminalCardId, kind: .questions(ask.questions), title: ask.questions[0].text, agentName: agentLabel,
        cancel: only ? nil : String(localized: "chat.ask.notNow", defaultValue: "Not now"),
        inTerminal: only ? .explained : .no)
    }
  }

  private static func trustWords(_ label: String) -> String {
    switch label {
    case "Trust folder": String(localized: "orcaios.chat.trustFolder", defaultValue: "Trust folder")
    case "Exit": String(localized: "orcaios.chat.exitAgent", defaultValue: "Exit")
    default: String(localized: "chat.approval.deny", defaultValue: "Deny")
    }
  }

  func answerTerminal(_ prompt: TerminalChatPrompt, _ response: ChatPromptCard.Response) async -> String? {
    switch (prompt, response) {
    case (_, .terminal):
      onShowTerminal?()
      return nil
    case (.approval(let approval), .option(let id, _)):
      return await model.respond(to: approval, optionId: id).map { Self.words(for: $0, sending: .response) }
    case (.questions(let ask), .answers(let answers)):
      return await model.answer(ask, with: answers).map { Self.words(for: $0, sending: .answer) }
    case (.questions(let ask), .cancel):
      return await model.cancelTerminalAsk(ask).map { Self.words(for: $0, sending: .cancel) }
    default: return nil
    }
  }

  enum TerminalWrite { case message, stop, response, answer, cancel }

  static func words(for failure: TerminalWriteFailure, sending write: TerminalWrite) -> String {
    if failure == .needsTerminal {
      return String(localized: "chat.promptSend.answerInTerminalView", defaultValue: "Answer this question in terminal view")
    }
    switch (write, failure) {
    case (.message, .disconnected):
      return String(localized: "chat.sendError.notSentDisconnected", defaultValue: "Message not sent (disconnected)")
    case (.message, .refused): return String(localized: "session.structuredSendDelivery.messageNotSent", defaultValue: "Message not sent")
    case (.message, _):
      return String(localized: "chat.sendError.deliveryUnconfirmed", defaultValue: "Delivery unconfirmed — check chat before retrying")
    case (.stop, .disconnected):
      return String(localized: "session.useNativeChatStop.terminalNotReady", defaultValue: "Stop not sent (terminal not ready)")
    case (.stop, .refused): return String(localized: "session.useNativeChatStop.stopNotSent", defaultValue: "Stop not sent")
    case (.stop, _):
      return String(localized: "session.useNativeChatStop.stopUnconfirmed", defaultValue: "Stop unconfirmed — check chat before retrying")
    case (.response, .disconnected):
      return String(localized: "chat.promptSend.responseNotSentDisconnected", defaultValue: "Response not sent (disconnected)")
    case (.response, .refused): return String(localized: "chat.promptSend.responseNotSent", defaultValue: "Response not sent")
    case (.response, _):
      return String(localized: "chat.promptSend.responseUnconfirmed", defaultValue: "Response unconfirmed — check chat before retrying")
    case (.answer, .disconnected):
      return String(localized: "chat.promptSend.answerNotSentDisconnected", defaultValue: "Answer not sent (disconnected)")
    case (.answer, .refused): return String(localized: "chat.promptSend.answerNotSent", defaultValue: "Answer not sent")
    case (.answer, .partly):
      return String(localized: "chat.promptSend.answerPartlySent", defaultValue: "Answer partly sent — check chat before retrying")
    case (.answer, _):
      return String(localized: "chat.promptSend.answerUnconfirmed", defaultValue: "Answer unconfirmed — check chat before retrying")
    case (.cancel, .disconnected):
      return String(localized: "chat.promptSend.cancelNotSentDisconnected", defaultValue: "Cancel not sent (disconnected)")
    case (.cancel, .refused): return String(localized: "chat.promptSend.cancelNotSent", defaultValue: "Cancel not sent")
    case (.cancel, _):
      return String(localized: "chat.promptSend.cancelUnconfirmed", defaultValue: "Cancel unconfirmed — check chat before retrying")
    }
  }
}
