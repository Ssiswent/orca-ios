import OrcaCore
import UIKit

/// What a chat with nothing to show says instead (mobile-native-chat-render-data.ts): who it is with, that it is
/// loading, or why it can't be read.
@MainActor
struct ChatEmptyState: Equatable {
  var title: String
  var message: String?
  var agent: String?
  var isLoading = false
  /// The chat can't be read however often it is tried: it takes the composer's place too.
  var isFinal = false

  init?(_ model: ChatSessionModel, isEmpty: Bool) {
    if let failure = model.readFailure, failure.isFinal || isEmpty {
      title = String(localized: "session.nativeChatRenderData.errorTitle", defaultValue: "Could not load conversation")
      message = Self.words(for: failure)
      isFinal = failure.isFinal
      return
    }
    guard isEmpty else { return nil }
    switch model.phase {
    case .loading:
      title =
        model.isTerminalChat
        ? String(localized: "orcaios.session.terminalChatLoading", defaultValue: "Waiting for the agent’s transcript…")
        : String(localized: "session.nativeChatView.loading", defaultValue: "Loading conversation…")
      isLoading = true
    case .ready:
      // A `/clear` leaves the page blank until its divider lands; older pages may still hold something to draw.
      if model.isClearing || model.transcript.hasOlder { return nil }
      agent = model.pendingSwitch?.agent ?? model.agent
      title = String(
        format: String(localized: "session.nativeChatRenderData.emptyTitle", defaultValue: "Start a chat with %1$@"),
        agent.map(ChatViewController.agentName)
          ?? String(localized: "session.nativeChatRenderData.defaultAgentLabel", defaultValue: "the agent"))
    case .failed(let reason):
      title = String(localized: "session.nativeChatRenderData.errorTitle", defaultValue: "Could not load conversation")
      message =
        reason.isEmpty
        ? String(
          localized: "session.nativeChatRenderData.errorMessage",
          defaultValue: "The conversation couldn’t be read. The terminal view still works.") : reason
    }
  }

  static func words(for failure: ChatReadFailure) -> String {
    switch failure.reason {
    case "journalCorrupt":
      return String(localized: "session.writeNotice.historyUnusable", defaultValue: "Unable to load this chat.")
    case "journalWrittenByNewerOrca":
      return [
        String(localized: "session.writeNotice.chatSavedByNewerOrca", defaultValue: "This chat was saved by a newer Orca."),
        String(localized: "session.writeNotice.updateOrcaToOpenChat", defaultValue: "Update Orca to open it."),
      ].joined(separator: joint)
    case "journalStorageFull":
      return [
        String(localized: "session.writeNotice.diskFull", defaultValue: "The disk on the computer running this chat is full."),
        String(localized: "session.writeNotice.freeDiskSpace", defaultValue: "Free up space on that disk, then try again."),
      ].joined(separator: joint)
    default:
      if failure.code == "agent_session_journal_unreadable" {
        return String(
          localized: "session.writeNotice.historyUnavailable", defaultValue: "Orca couldn't open this chat's history right now.")
      }
      return failure.message.isEmpty
        ? String(localized: "common.loadError.generic", defaultValue: "Something went wrong. Try again.") : failure.message
    }
  }

  /// Chinese sentences carry no space between them, and this app's end without a full stop.
  private static var joint: String {
    Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true ? "，" : " "
  }

  var configuration: UIContentUnavailableConfiguration {
    var configuration = isLoading ? UIContentUnavailableConfiguration.loading() : .empty()
    configuration.text = title
    configuration.textProperties.font = .systemFont(ofSize: isLoading ? 15 : 17, weight: isLoading ? .regular : .semibold)
    configuration.textProperties.color = isLoading ? Palette.textMuted : Palette.textPrimary
    configuration.secondaryText = message
    configuration.secondaryTextProperties.color = Palette.textSecondary
    if let agent {
      configuration.image = AgentMark.menuImage(for: agent, size: 28)
      configuration.imageProperties.tintColor = Palette.textPrimary
    } else if !isLoading {
      configuration.image = Lucide.circleAlert.image(size: 28, strokeWidth: 1.6)
      configuration.imageProperties.tintColor = Palette.textMuted
    }
    return configuration
  }
}

/// Sits over an empty transcript and lets touches through.
final class ChatEmptyStateView: UIView {
  private let content = UIContentUnavailableView(configuration: .empty())
  private(set) var state: ChatEmptyState?

  init() {
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    isHidden = true
    content.translatesAutoresizingMaskIntoConstraints = false
    addSubview(content)
    // Centered rather than filling: its own height must never push the composer.
    NSLayoutConstraint.activate([
      content.centerYAnchor.constraint(equalTo: centerYAnchor),
      content.leadingAnchor.constraint(equalTo: leadingAnchor),
      content.trailingAnchor.constraint(equalTo: trailingAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ state: ChatEmptyState?) {
    guard state != self.state else { return }
    let appears = self.state == nil || self.state?.isLoading != state?.isLoading
    self.state = state
    isHidden = state == nil
    guard let state else { return }
    content.configuration = state.configuration
    // A chat that opens at once never flashes "Loading".
    guard state.isLoading, appears else { return }
    layer.removeAllAnimations()
    alpha = 0
    UIView.animate(withDuration: 0.2, delay: 0.4) { self.alpha = 1 }
  }
}
