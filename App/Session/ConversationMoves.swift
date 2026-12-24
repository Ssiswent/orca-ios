import OrcaCore
import UIKit

/// Forks a chat, and moves a conversation between a terminal's agent CLI and a chat. One runs at a time.
@MainActor
final class ConversationMoves {
  private let session: HostSession
  private let worktreeId: String
  private let tabs: () -> [SessionTab]
  private unowned let presenter: UIViewController
  /// Shows the tab that opened, by its chat or its pane.
  private let focus: (_ sessionId: String?, _ paneKey: String?) -> Void
  /// In the bar while something opens.
  private let spinner = UIActivityIndicatorView(style: .medium)
  private lazy var spinnerItem = UIBarButtonItem(customView: spinner)
  private var running = false

  init(
    session: HostSession, worktreeId: String, tabs: @escaping () -> [SessionTab], presenter: UIViewController,
    focus: @escaping (String?, String?) -> Void
  ) {
    self.session = session
    self.worktreeId = worktreeId
    self.tabs = tabs
    self.presenter = presenter
    self.focus = focus
  }

  private var selector: String { "id:\(worktreeId)" }

  // MARK: Fork

  func fork(_ sessionId: String, through itemId: String, agent: String) {
    let name = Self.name(agent)
    guard !running else {
      say(
        String(
          format: String(
            localized: "chat.fork.busy",
            defaultValue: "Another chat or terminal is opening. Wait, then fork the %@ chat again."), name))
      return
    }
    let source = tabs().first { if case .agentSession(sessionId, _) = $0.kind { true } else { false } }
    let after = session.status?.supports(HostCapability.chatPlacement) == true ? source?.id : nil
    run { [self] in
      do {
        focus(
          try await session.api.createChat(
            agent: agent, worktree: selector, forkFrom: (sessionId, itemId), after: after), nil)
      } catch ChatCreateFailure.refused(let message, _, let refusal) {
        say(
          String(
            format: String(localized: "chat.fork.failed", defaultValue: "%1$@ couldn't fork this chat. %2$@"), name,
            HostText.start(refusal, agent: agent) ?? HostText.localized(message)))
      } catch {
        say(
          String(
            format: String(
              localized: "chat.fork.unconfirmed",
              defaultValue:
                "%@ couldn't confirm the fork. It may have opened anyway; check Session History before forking again."), name))
      }
    }
  }

  /// "Copy & start new chat": the message waits in the new chat's composer.
  func startChat(agent: String, text: String, images: [OutgoingAttachment]) {
    guard !running else {
      say(
        String(
          format: String(
            localized: "chat.newChat.busy",
            defaultValue: "Another chat or terminal is opening. Wait, then try starting the %1$@ chat again."), Self.name(agent)))
      return
    }
    run { [self] in
      do {
        let created = try await session.api.createChat(
          agent: agent, worktree: selector, options: session.newChatOptions(agent))
        ChatDraftStore.save(created, text: text, attachments: images)
        focus(created, nil)
        Toast.shared.show(String(localized: "chat.newChat.draftAdded", defaultValue: "Message added to the new chat."))
      } catch let failure as ChatCreateFailure {
        say(Self.message(failure))
      } catch {
        say((error as? RPCError)?.message ?? error.localizedDescription)
      }
    }
  }

  // MARK: Terminal and chat

  /// What the tab on screen can continue as.
  func menu(for tab: SessionTab?) -> [UIMenuElement] {
    guard let tab, !running else { return [] }
    switch tab.kind {
    case .agentSession(let sessionId, let agent):
      let host = session.worktree(id: worktreeId)?.hostId
      guard session.status?.supports(HostCapability.chatToTerminal) == true, HostAPI.forkingAgents.contains(agent),
        host?.hasPrefix("runtime:") != true
      else { return [] }
      return [
        UIAction(
          title: String(localized: "session.nativeChatCliFork.continueInTerminal", defaultValue: "Continue in terminal"),
          image: Lucide.squareTerminal.image(size: 18)
        ) { [weak self] _ in self?.continueInTerminal(sessionId, agent: agent, tab: tab) }
      ]
    case .terminal:
      // An agent whose transcript reads as a chat in place keeps that view.
      guard tab.terminalChat == nil, let conversation = tab.conversation, conversation.canContinueInChat(session.status) else {
        return []
      }
      return [
        UIAction(
          title: String(localized: "session.terminalChatContinuation.continueInChat", defaultValue: "Continue in chat"),
          image: Lucide.messageSquare.image(size: 18)
        ) { [weak self] _ in self?.continueInChat(conversation, tab: tab) }
      ]
    default: return []
    }
  }

  private func continueInTerminal(_ sessionId: String, agent: String, tab: SessionTab) {
    let name = Self.name(agent)
    run { [self] in
      do {
        let opened = try await session.api.continueInTerminal(sessionId: sessionId, tabId: tab.id, worktree: selector)
        focus(nil, opened.paneKey)
        if opened.hidden {
          say(
            String(
              format: String(
                localized: "session.chatForkFeedback.desktopTabHidden",
                defaultValue:
                  "%@ opened in a CLI, but its desktop tab could not be shown. Check open tabs on the host before retrying."),
              name))
        }
      } catch let error as RPCError {
        say(
          String(
            format: String(
              localized: "session.chatForkFeedback.openFailedWithGuidance",
              defaultValue: "Could not open %1$@ in a new CLI. %2$@"), name, Self.guidance(error.code)))
      } catch {
        say(
          String(
            format: String(
              localized: "session.chatForkFeedback.mayHaveOpened",
              defaultValue: "%@ may have opened. Reconnect and check open tabs on the host before retrying."), name))
      }
    }
  }

  private static func guidance(_ code: String) -> String {
    switch code {
    case "chat_fork_anchor_changed":
      String(localized: "session.chatForkFeedback.anchorChanged", defaultValue: "Select a tab and try again.")
    case "chat_fork_runtime_incompatible":
      String(
        localized: "session.chatForkFeedback.runtimeIncompatible",
        defaultValue: "Open the chat in a native workspace on its host and try again.")
    case "chat_fork_source_unavailable":
      String(
        localized: "session.chatForkFeedback.sourceUnavailable",
        defaultValue:
          "Check that the chat has a saved conversation and review the agent's command and settings on the host, then try again.")
    case "project_runtime_repair_required":
      String(
        localized: "session.chatForkFeedback.runtimeRepairRequired",
        defaultValue:
          "Review Project Runtime settings on the host and restore native Windows execution for this chat, then try again.")
    default:
      String(
        localized: "session.chatForkFeedback.reconnectCheckTabs",
        defaultValue: "Reconnect and check open tabs on the host before retrying.")
    }
  }

  private func continueInChat(_ conversation: TerminalConversation, tab: SessionTab) {
    let api = session.api
    let selector = selector
    run { [self] in
      do {
        let id = try await api.continueInChat(
          conversation, tab: tab, worktreeId: worktreeId, status: session.status,
          current: { [weak self] in await self?.tabs().first { $0.id == tab.id } },
          close: { (try? await api.closeTab(tab.id, worktree: selector, terminal: conversation.handle))?.closed == true })
        focus(id, nil)
      } catch let failure as ContinueInChatFailure {
        say(Self.message(failure, agent: conversation.agent))
      }
    }
  }

  private static func message(_ failure: ContinueInChatFailure, agent: String) -> String {
    switch failure {
    case .uncheckable:
      return String(
        localized: "session.terminalChatContinuation.uncheckable",
        defaultValue: "Orca couldn't check what's running in this terminal. Try again.")
    case .otherJob(let process):
      return String(
        format: String(
          localized: "session.terminalChatContinuation.otherJob",
          defaultValue: "%@ is running in this terminal. Quit it, then continue in chat."), process)
    case .terminalChanged:
      return String(
        localized: "session.terminalChatContinuation.terminalChanged",
        defaultValue: "This terminal changed while Orca checked it. Try again.")
    case .agentUnavailable:
      return String(
        format: String(
          localized: "session.terminalChatContinuation.unavailable",
          defaultValue: "%@ chats aren't available on this computer."), name(agent))
    case .workerTaskOpen:
      return String(
        localized: "session.terminalChatContinuation.workerTaskOpen",
        defaultValue: "This terminal still has an open worker task. Try again after that task ends.")
    case .unconfirmed:
      return String(
        localized: "session.terminalChatContinuation.unconfirmed",
        defaultValue: "Orca couldn't confirm the chat opened. Check your tabs before trying again.")
    case .failed(let words, let closed, let refusal):
      let words = HostText.start(refusal, agent: agent) ?? HostText.localized(words)
      let detail =
        words.isEmpty ? String(localized: "session.terminalChatContinuation.tryAgain", defaultValue: "Try again.") : words
      let format =
        closed
        ? String(
          localized: "session.terminalChatContinuation.failedAfterClose",
          defaultValue: "Couldn't continue in chat. %@ The conversation is in Agent History.")
        : String(localized: "session.terminalChatContinuation.failed", defaultValue: "Couldn't continue in chat. %@")
      return String(format: format, detail)
    }
  }

  /// Why a new chat didn't open.
  static func message(_ failure: ChatCreateFailure) -> String {
    let words: String? =
      switch failure {
      case .refused(let message, _, let refusal): HostText.start(refusal, agent: nil) ?? HostText.localized(message)
      case .unconfirmed(let message): message
      }
    if let words, !words.isEmpty { return words }
    return String(
      localized: "session.terminalChatContinuation.unconfirmed",
      defaultValue: "Orca couldn't confirm the chat opened. Check your tabs before trying again.")
  }

  // MARK: Running

  private static func name(_ agent: String) -> String { NewWorkspaceViewController.agentNames[agent] ?? agent }

  private func run(_ work: @escaping () async throws -> Void) {
    guard !running else { return }
    running = true
    spinner.startAnimating()
    presenter.navigationItem.rightBarButtonItems?.append(spinnerItem)
    Task {
      try? await work()
      running = false
      presenter.navigationItem.rightBarButtonItems?.removeAll { $0 === spinnerItem }
    }
  }

  private func say(_ message: String) {
    let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default))
    presenter.present(alert, animated: true)
  }
}
