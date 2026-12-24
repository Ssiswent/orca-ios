import OrcaCore
import UIKit

/// How a tab reads wherever it is listed: the strip, the tabs sheet, the menus and their confirms.
extension SessionTab {
  /// Its title, or what it is when it has none.
  var label: String {
    let text = plainTitle
    switch kind {
    case .browser:
      let blank = ["", "about:blank", "data:text/html,"]
      if !blank.contains(text) { return text }
      return blank.contains(browser?.url ?? "")
        ? String(localized: "session.terminalTabAgent.newBrowser", defaultValue: "New Browser")
        : String(localized: "session.terminalTabAgent.browser", defaultValue: "Browser")
    case .markdown:
      return text.isEmpty ? String(localized: "session.terminalTabAgent.markdown", defaultValue: "Markdown") : text
    case .file:
      return text.isEmpty ? String(localized: "session.terminalTabAgent.file", defaultValue: "File") : text
    case .agentSession:
      let name = text.isEmpty ? String(localized: "session.terminalTabAgent.chat", defaultValue: "Chat") : text
      guard isFork else { return name }
      return String(
        format: String(localized: "chat.fork.markedName", defaultValue: "%1$@ %2$@"),
        String(localized: "chat.fork.mark", defaultValue: "Fork ·"), name)
    default:
      return text.isEmpty ? String(localized: "session.terminalTabAgent.terminal", defaultValue: "Terminal") : text
    }
  }

  var icon: Lucide {
    switch kind {
    case .browser: .globe
    case .file, .markdown: .fileText
    default: .squareTerminal
    }
  }

  func image(size: CGFloat) -> UIImage {
    if let agentId, AgentMark.icon(for: agentId) != nil || AgentMark.logo(for: agentId, size: size) != nil {
      return AgentMark.menuImage(for: agentId, size: size)
    }
    return icon.image(size: size)
  }
}

extension AgentListState {
  var word: String {
    switch self {
    case .working: String(localized: "worktree.agentRowDisplay.working", defaultValue: "Working")
    case .monitoring: String(localized: "worktree.agentRowDisplay.monitoring", defaultValue: "Monitoring background tasks")
    case .blocked: String(localized: "worktree.agentRowDisplay.blocked", defaultValue: "Blocked")
    case .waiting: String(localized: "worktree.agentRowDisplay.waiting", defaultValue: "Waiting for input")
    case .interrupted: String(localized: "worktree.agentRowDisplay.interrupted", defaultValue: "Interrupted")
    case .failed: String(localized: "worktree.agentRowDisplay.failed", defaultValue: "Failed")
    case .unconfirmed: String(localized: "worktree.agentRowDisplay.unconfirmed", defaultValue: "Couldn’t confirm")
    case .done: String(localized: "worktree.agentRowDisplay.done", defaultValue: "Done")
    case .idle: String(localized: "worktree.agentRowDisplay.idle", defaultValue: "Idle")
    case .unverifiable: String(localized: "worktree.agentRowDisplay.unverifiable", defaultValue: "No recent update")
    case .permission: String(localized: "worktree.agentRowDisplay.permission", defaultValue: "Needs attention")
    }
  }
}

extension TabAsk {
  /// "Asks", or "Allow Bash?".
  var lead: String {
    switch self {
    case .question: String(localized: "session.tabRows.asks", defaultValue: "Asks")
    case .allow(let tool, _):
      String(
        format: String(localized: "session.tabRows.allowTool", defaultValue: "Allow %1$@?"),
        tool == "request_user_input_async" ? "question" : tool)
    }
  }

  var detail: String {
    switch self {
    case .question(let text): text
    case .allow(_, let detail): detail
    }
  }

  /// The line under a waiting agent: what it asks, else its state and what it last said.
  static func line(for agent: Worktree.Agent, title: String, now: Double) -> String {
    let state = agent.listedState(now: now)
    let parts: [String] =
      if let ask = agent.ask(now: now) { [ask.lead, ask.detail] } else {
        [state.word, AgentRowText.preview(agent, group: state.group, title: title)]
      }
    return parts.filter { !$0.isEmpty }.joined(separator: " · ")
  }
}

/// "Close 3 tabs", in the words every bulk close shares.
enum TabCloseWords {
  static func confirm(_ count: Int) -> String {
    count == 1
      ? String(format: String(localized: "session.bulkTabClose.confirm_one", defaultValue: "Close %1$lld tab"), count)
      : String(format: String(localized: "session.bulkTabClose.confirm_other", defaultValue: "Close %1$lld tabs"), count)
  }

  static func others(_ count: Int) -> String {
    count == 1
      ? String(format: String(localized: "session.bulkTabClose.titleOthers_one", defaultValue: "Close %1$lld other tab?"), count)
      : String(format: String(localized: "session.bulkTabClose.titleOthers_other", defaultValue: "Close %1$lld other tabs?"), count)
  }

  static func finished(_ count: Int) -> String {
    count == 1
      ? String(
        format: String(localized: "session.tabsSheet.closeFinishedTitle_one", defaultValue: "Close %1$lld finished tab?"), count)
      : String(
        format: String(localized: "session.tabsSheet.closeFinishedTitle_other", defaultValue: "Close %1$lld finished tabs?"), count)
  }

  static func closeFinished(_ count: Int) -> String {
    count == 1
      ? String(format: String(localized: "session.tabsSheet.closeFinished_one", defaultValue: "Close %1$lld finished tab"), count)
      : String(format: String(localized: "session.tabsSheet.closeFinished_other", defaultValue: "Close %1$lld finished tabs"), count)
  }
}

/// Why a chat couldn't be opened (mobile-structured-session-open-message.ts).
enum ChatOpenWords {
  static func text(_ failure: ChatOpenFailure, agent: String?) -> String {
    switch failure.reason {
    case .gone where failure.wasTerminal:
      return String(localized: "session.structuredOpen.paneUnavailable", defaultValue: "Agent's pane is no longer available.")
    case .worktreeRemoved:
      return String(localized: "session.structuredOpen.worktreeDeleted", defaultValue: "The worktree was deleted.")
    case .folderRemoved:
      return String(localized: "session.structuredOpen.folderWorkspaceRemoved", defaultValue: "The folder workspace was removed.")
    case .projectRemoved:
      return String(localized: "session.structuredOpen.projectRemoved", defaultValue: "The project was removed from Orca.")
    default: break
    }
    guard let agent, agent != "unknown", !agent.isEmpty else { return generic(failure.reason) }
    let format =
      switch failure.reason {
      case .gone:
        String(
          localized: "session.structuredOpen.gone",
          defaultValue: "%1$@'s chat is no longer on this host, so it cannot be reopened here.")
      case .unsupported:
        String(
          localized: "session.structuredOpen.unsupported",
          defaultValue: "%1$@'s chat can't be reopened until Orca is updated.")
      case .unreachable:
        String(
          localized: "session.structuredOpen.unreachable",
          defaultValue: "%1$@'s chat is not available yet. Retry in a moment.")
      default:
        String(
          localized: "session.structuredOpen.unknown",
          defaultValue: "%1$@'s chat could not be found on this host. Reconnect to its computer and try again.")
      }
    return String(format: format, NewWorkspaceViewController.agentNames[agent] ?? agent)
  }

  private static func generic(_ reason: ChatOpenFailure.Reason) -> String {
    switch reason {
    case .gone:
      String(
        localized: "session.structuredOpen.goneGeneric",
        defaultValue: "Agent's chat is no longer on this host, so it cannot be reopened here.")
    case .unsupported:
      String(
        localized: "session.structuredOpen.unsupportedGeneric",
        defaultValue: "Agent's chat can't be reopened until Orca is updated.")
    case .unreachable:
      String(
        localized: "session.structuredOpen.unreachableGeneric",
        defaultValue: "Agent's chat is not available yet. Retry in a moment.")
    default:
      String(
        localized: "session.structuredOpen.unknownGeneric",
        defaultValue: "Agent's chat could not be found on this host. Reconnect to its computer and try again.")
    }
  }
}
