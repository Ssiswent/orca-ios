import OrcaCore
import UIKit

/// Where a session or a started agent can be looked at.
struct AgentPlace {
  var worktreeId: String
  var sessionId: String?
  var paneKey: String?
}

/// Resume and Hand off for one past session, shared by the list and its details page. One runs at a time.
@MainActor
final class AgentHistoryActions {
  /// Opens a chat or terminal; without it, the workspace is pushed.
  var onOpen: ((AgentPlace) -> Void)?
  /// The session being resumed or handed off changed.
  var onBusy: (() -> Void)?
  private(set) var busyId: String?

  private let session: HostSession
  private let worktreeId: String?
  /// One id per session until its resume succeeds, so a retry after a lost reply doesn't open a second terminal.
  private var mutationIds: [String: String] = [:]

  init(session: HostSession, worktreeId: String?) {
    self.session = session
    self.worktreeId = worktreeId
  }

  static func canHandOff(_ status: HostStatus?) -> Bool {
    guard let status else { return false }
    return [HostAPI.agentHistoryCapability, HostCapability.sessionHandoff, HostCapability.agentLaunch, HostCapability.agentLaunchReplay]
      .allSatisfy(status.supports)
  }

  var canHandOff: Bool { Self.canHandOff(session.status) }

  static func canResume(_ item: AgentHistorySession) -> Bool {
    item.structuredSessionId != nil || (!item.sessionId.isEmpty && !item.resumeCommand.isEmpty)
  }

  // MARK: Resume

  /// The session's chat comes back as a tab; one that isn't a chat continues in a new terminal.
  func resume(_ item: AgentHistorySession, from presenter: UIViewController) {
    run(item, from: presenter) { [self] in
      if item.isGroupMember, let sessionId = item.structuredSessionId {
        guard let room = try await session.api.groupRoom(ofSession: sessionId) else {
          throw Refusal(Self.message(.gone, agent: item.agentLabel))
        }
        guard presenter.viewIfLoaded?.window != nil else { return }
        presenter.navigationController?.pushViewController(
          BotGroupViewController(session: session, group: room.group, threadId: room.threadId), animated: true)
        return
      }
      if let sessionId = item.structuredSessionId {
        do {
          let chat = try await session.api.revealChat(sessionId: sessionId)
          open(AgentPlace(worktreeId: chat.worktreeId, sessionId: chat.sessionId), from: presenter)
          return
        } catch ReopenChatFailure.unsupported where !item.sessionId.isEmpty && !item.resumeCommand.isEmpty {
          // Nothing opened on the host: the terminal can still take it.
        } catch let failure as ReopenChatFailure {
          throw Refusal(Self.message(failure, agent: item.agentLabel))
        }
      }
      guard !item.sessionId.isEmpty else {
        throw Refusal(
          String(localized: "agentHistory.panel.missingResumeId", defaultValue: "This session is missing a resume id."))
      }
      let target = try target(for: item)
      guard let platform = session.status?.hostPlatform else {
        throw Refusal(
          String(localized: "agentHistory.panel.unknownHostPlatform", defaultValue: "Unable to determine host platform."))
      }
      let posix = platform != "win32" || target.hostId?.hasPrefix("ssh:") == true || target.path.lowercased().hasPrefix("\\\\wsl")
      let mutationId = mutationIds[item.id] ?? "ai-vault-resume:" + UUID().uuidString.lowercased()
      mutationIds[item.id] = mutationId
      do {
        let pane = try await session.api.resumeInTerminal(item, worktree: target, posix: posix, mutationId: mutationId)
        mutationIds[item.id] = nil
        open(AgentPlace(worktreeId: target.id, paneKey: pane), from: presenter)
      } catch let error as RPCError {
        throw Refusal(Self.message(error, agent: item.agentLabel))
      }
    }
  }

  // MARK: Hand off

  /// The host writes a prompt from the session; the picked agent starts with it in the session's workspace.
  func handOff(_ item: AgentHistorySession, from presenter: UIViewController) {
    run(item, from: presenter) { [self] in
      guard canHandOff else { throw Refusal(Self.updateHost) }
      let target = try target(for: item)
      guard let prompts = try await session.api.sessionHandoffPrompts(item) else {
        throw Refusal(
          String(
            localized: "agentHistory.handoff.noContext",
            defaultValue: "No session context is available to continue in a new session."))
      }
      let sheet = HandoffSheetController(
        api: session.api, worktreeId: target.id, subtitle: item.displayTitle, hasTranscript: prompts.full != nil)
      sheet.onPick = { [weak self, weak presenter] agent, full in
        guard let self, let presenter else { return }
        self.launch(agent, item: item, prompt: full ? prompts.full ?? prompts.focused : prompts.focused, in: target, from: presenter)
      }
      let navigation = UINavigationController(rootViewController: sheet)
      navigation.sheetPresentationController?.detents = [.medium(), .large()]
      navigation.sheetPresentationController?.prefersGrabberVisible = true
      presenter.present(navigation, animated: true)
    }
  }

  private func launch(
    _ agent: String, item: AgentHistorySession, prompt: String, in target: Worktree, from presenter: UIViewController
  ) {
    run(item, from: presenter) { [self] in
      let result: AgentLaunchResult
      do {
        result = try await session.api.launchAgent(agent, worktree: target.selector, prompt: prompt, cwd: item.cwd)
      } catch let failure as AgentLaunchFailure {
        throw Refusal(Self.message(failure))
      }
      let place = AgentPlace(worktreeId: result.worktreeId, sessionId: result.sessionId, paneKey: result.paneKey)
      if !result.promptDelivered {
        offerPrompt(prompt, notice: result.notice, place: place, from: presenter)
      } else if let notice = result.notice {
        // The host's note (a terminal instead of a chat) is read before leaving.
        let alert = UIAlertController(title: nil, message: notice, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "common.close", defaultValue: "Close"), style: .cancel))
        alert.addAction(openAction(place, from: presenter))
        presenter.present(alert, animated: true)
      } else {
        open(place, from: presenter)
      }
    }
  }

  private func offerPrompt(_ prompt: String, notice: String?, place: AgentPlace, from presenter: UIViewController) {
    UINotificationFeedbackGenerator().notificationOccurred(.error)
    let alert = UIAlertController(
      title: String(localized: "session.prAiTriageLaunch.promptNotSent", defaultValue: "The agent started, but the prompt wasn't sent."),
      message: notice, preferredStyle: .alert)
    let copy = UIAlertAction(
      title: String(localized: "components.agentLaunchNotice.copyPrompt", defaultValue: "Copy prompt"), style: .default
    ) { [weak self, weak presenter] _ in
      UIPasteboard.general.string = prompt
      guard let self, let presenter else { return }
      let copied = UIAlertController(
        title: nil,
        message: String(
          localized: "agentHistory.handoff.promptCopied", defaultValue: "Prompt copied. Open the agent to paste it."),
        preferredStyle: .alert)
      copied.addAction(UIAlertAction(title: String(localized: "common.close", defaultValue: "Close"), style: .cancel))
      copied.addAction(self.openAction(place, from: presenter))
      presenter.present(copied, animated: true)
    }
    alert.addAction(copy)
    alert.addAction(openAction(place, from: presenter))
    alert.addAction(UIAlertAction(title: String(localized: "common.close", defaultValue: "Close"), style: .cancel))
    alert.preferredAction = copy
    presenter.present(alert, animated: true)
  }

  // MARK: Shared

  /// Words for the user; anything else thrown shows its own message.
  private struct Refusal: Error {
    let text: String
    init(_ text: String) { self.text = text }
  }

  private func run(_ item: AgentHistorySession, from presenter: UIViewController, _ work: @escaping () async throws -> Void) {
    guard busyId == nil else { return }
    guard session.connectionState == .connected else {
      Toast.shared.show(
        String(localized: "agentHistory.panel.waitingForHost", defaultValue: "Waiting for host..."), kind: .error)
      return
    }
    busyId = item.id
    onBusy?()
    Task { [weak self, weak presenter] in
      do {
        try await work()
      } catch {
        let text = (error as? Refusal)?.text ?? TasksViewController.message(error)
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default))
        presenter?.present(alert, animated: true)
      }
      self?.busyId = nil
      self?.onBusy?()
    }
  }

  private func target(for item: AgentHistorySession) throws -> Worktree {
    do {
      return try item.resumeTarget(worktrees: session.worktrees, repos: session.repos, activeWorktreeId: worktreeId)
    } catch let refusal as AgentHistoryTargetRefusal {
      switch refusal {
      case .runtimeHosted:
        throw Refusal(
          String(
            localized: "agentHistory.resumeTarget.runtimeUnavailable",
            defaultValue: "Resume from history is not available in runtime-hosted workspaces."))
      case .differentHost:
        throw Refusal(
          String(
            localized: "agentHistory.resumeTarget.differentHost",
            defaultValue: "This session belongs to a different host. Open a workspace on the same host to resume it."))
      case .noWorkspace:
        throw Refusal(
          String(
            localized: "agentHistory.resumeTarget.openWorkspace", defaultValue: "Open a workspace before resuming a session."))
      }
    }
  }

  private func openAction(_ place: AgentPlace, from presenter: UIViewController) -> UIAlertAction {
    UIAlertAction(title: String(localized: "automations.mobile.openAgent", defaultValue: "Open agent"), style: .default) {
      [weak self, weak presenter] _ in
      if let presenter { self?.open(place, from: presenter) }
    }
  }

  private func open(_ place: AgentPlace, from presenter: UIViewController) {
    // Left while the host worked: the page the user is on now stays.
    guard presenter.viewIfLoaded?.window != nil else {
      Toast.shared.show(String(localized: "session.prAiTriageLaunch.agentStarted", defaultValue: "Agent started"))
      return
    }
    if let onOpen { return onOpen(place) }
    presenter.navigationController?.pushViewController(
      SessionViewController(session: session, worktreeId: place.worktreeId, sessionId: place.sessionId, paneKey: place.paneKey),
      animated: true)
  }

  static var updateHost: String {
    String(
      localized: "session.prAiTriageLaunch.updateRequired",
      defaultValue: "Update Orca on this host to start an agent from your phone.")
  }

  static func message(_ failure: AgentLaunchFailure) -> String {
    let unconfirmed = String(
      localized: "session.agentLaunch.unconfirmed",
      defaultValue: "Couldn't confirm the agent started. Check the workspace before trying again.")
    switch failure {
    case .unsupported: return updateHost
    case .unconfirmed(let detail): return [unconfirmed, detail ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
    case .tabClosed:
      return String(
        localized: "session.agentLaunch.tabClosed", defaultValue: "The agent's tab was closed, so the agent was stopped.")
    case .refused(let text):
      return text.isEmpty
        ? String(localized: "session.agentLaunch.startFailed", defaultValue: "Couldn't start the agent.") : text
    }
  }

  private static func message(_ failure: ReopenChatFailure, agent: String) -> String {
    let format =
      switch failure {
      case .gone:
        String(
          localized: "session.structuredOpen.gone",
          defaultValue: "%1$@'s chat is no longer on this host, so it cannot be reopened here.")
      case .worktreeRemoved: String(localized: "session.structuredOpen.worktreeDeleted", defaultValue: "The worktree was deleted.")
      case .folderRemoved:
        String(localized: "session.structuredOpen.folderWorkspaceRemoved", defaultValue: "The folder workspace was removed.")
      case .projectRemoved:
        String(localized: "session.structuredOpen.projectRemoved", defaultValue: "The project was removed from Orca.")
      case .unsupported:
        String(
          localized: "session.structuredOpen.unsupported", defaultValue: "%1$@'s chat can't be reopened until Orca is updated.")
      case .unreachable:
        String(
          localized: "session.structuredOpen.unreachable", defaultValue: "%1$@'s chat is not available yet. Retry in a moment.")
      }
    return String(format: format, agent)
  }

  /// The host answers a refused resume with a bare code.
  private static func message(_ error: RPCError, agent: String) -> String {
    let code = [error.code, error.message].first {
      ["agent_session_conflict", "agent_session_ownership_unknown", "execution_owner_reconciling", "terminal_input_locked",
        "terminal_create_failed"].contains($0)
    }
    switch code {
    case "agent_session_conflict":
      return String(
        format: String(
          localized: "session.aiVaultResumePreparation.openInChat",
          defaultValue: "This %1$@ conversation is open in a chat. Refresh Session History to open it."), agent)
    case "agent_session_ownership_unknown":
      return String(
        format: String(
          localized: "session.aiVaultResumePreparation.ownershipUnknown",
          defaultValue: "Orca could not confirm who owns this %1$@ conversation. Refresh Session History and try again."), agent)
    case "execution_owner_reconciling":
      return String(
        format: String(
          localized: "session.aiVaultResumePreparation.preparationRefused",
          defaultValue: "Orca could not prepare this %1$@ conversation. Start a new chat to continue."), agent)
    case "terminal_input_locked":
      return String(localized: "session.aiVaultResumeLaunch.inputLocked", defaultValue: "Terminal input is locked")
    case "terminal_create_failed":
      return String(localized: "session.aiVaultResumeLaunch.createFailed", defaultValue: "Failed to create terminal")
    default:
      return error.message.isEmpty
        ? String(localized: "agentHistory.panel.resumeFailed", defaultValue: "Failed to resume session.") : error.message
    }
  }
}

extension AgentHistorySession {
  var displayTitle: String {
    title.isEmpty ? String(localized: "agentHistory.sessionCard.untitledSession", defaultValue: "Untitled session") : title
  }
}

/// Hand off to agent: how much of the old session goes along, then the agent that takes it (AgentHistoryHandoffSheet.tsx).
final class HandoffSheetController: UITableViewController {
  /// The agent, and whether it gets the full transcript.
  var onPick: ((String, Bool) -> Void)?

  private let api: HostAPI
  private let worktreeId: String
  private let subtitle: String
  private let hasTranscript: Bool
  private var agents: [String]?
  private var failed = false
  private let context = UISegmentedControl()

  init(api: HostAPI, worktreeId: String, subtitle: String, hasTranscript: Bool) {
    self.api = api
    self.worktreeId = worktreeId
    self.subtitle = subtitle
    self.hasTranscript = hasTranscript
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "agentHistory.handoff.title", defaultValue: "Hand off to agent")
    navigationItem.subtitle = subtitle
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    context.insertSegment(
      withTitle: String(localized: "agentHistory.handoff.latestStatus", defaultValue: "Latest status"), at: 0, animated: false)
    context.insertSegment(
      withTitle: String(localized: "agentHistory.handoff.fullTranscript", defaultValue: "Full transcript"), at: 1, animated: false)
    context.selectedSegmentIndex = 0
    context.addAction(UIAction { _ in Haptics.select() }, for: .valueChanged)
    context.translatesAutoresizingMaskIntoConstraints = false
    load()
  }

  private func load() {
    failed = false
    tableView.reloadData()
    Task { [weak self, api, worktreeId] in
      let agents = await api.launchableAgents(worktreeId: worktreeId)
      self?.agents = agents
      self?.failed = agents == nil
      self?.tableView.reloadData()
    }
  }

  private var agentSection: Int { hasTranscript ? 1 : 0 }

  override func numberOfSections(in tableView: UITableView) -> Int { agentSection + 1 }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    section == agentSection ? max(agents?.count ?? 0, 1) : 1
  }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    section == agentSection
      ? String(localized: "agentHistory.viewControls.agents", defaultValue: "Agents")
      : String(localized: "agentHistory.handoff.context", defaultValue: "Context")
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    guard indexPath.section == agentSection else {
      let cell = UITableViewCell()
      cell.selectionStyle = .none
      cell.contentView.addSubview(context)
      NSLayoutConstraint.activate([
        context.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: Spacing.md),
        context.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -Spacing.md),
        context.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: Spacing.sm),
        context.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -Spacing.sm),
      ])
      return cell
    }
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    cell.accessoryView = nil
    var content = UIListContentConfiguration.cell()
    if let agents, !agents.isEmpty {
      let agent = agents[indexPath.row]
      content.text = NewWorkspaceViewController.agentNames[agent] ?? agent
      content.image = AgentMark.icon(for: agent)?.image(size: 20) ?? Lucide.squareTerminal.image(size: 20)
      content.imageProperties.tintColor = Palette.textPrimary
      content.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
    } else if failed {
      content.text = String(localized: "session.prAiTriageLaunch.loadFailed", defaultValue: "Could not load the available agents.")
      content.secondaryText = String(localized: "common.retry", defaultValue: "Retry")
      content.secondaryTextProperties.color = Palette.accentBlue
    } else if agents == nil {
      content.text = String(localized: "common.loading", defaultValue: "Loading…")
      content.textProperties.color = Palette.textSecondary
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      cell.accessoryView = spinner
    } else {
      content.text = String(localized: "session.usePanelRouteActions.noEnabledAgents", defaultValue: "No Enabled Agents")
      content.textProperties.color = Palette.textSecondary
    }
    cell.contentConfiguration = content
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard indexPath.section == agentSection else { return }
    if failed { return load() }
    guard let agents, agents.indices.contains(indexPath.row) else { return }
    Haptics.select()
    let agent = agents[indexPath.row]
    let full = hasTranscript && context.selectedSegmentIndex == 1
    dismiss(animated: true) { [onPick] in onPick?(agent, full) }
  }
}
