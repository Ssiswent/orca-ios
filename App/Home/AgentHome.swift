import Observation
import OrcaCore
import UIKit

/// What the home lists of agents share: their desktops' rows, the marks on their way out, and bots' asks.
@MainActor
@Observable
final class AgentHome {
  static let shared = AgentHome()

  let writes = AgentActivityWrites()
  let activity = ActivityStore()
  /// When each desktop's rows were last known to be current.
  @ObservationIgnored private var seen: [UUID: Date] = [:]

  private init() {}

  static var now: Double { Date().timeIntervalSince1970 * 1000 }

  func hosts(only hostId: UUID? = nil) -> [AgentListHost] {
    let model = AppModel.shared
    let servers = HostServers.reached()
    let behind = Set(servers.compactMap(\.server.server?.installationId))
    return model.orderedHosts.flatMap { host -> [AgentListHost] in
      guard hostId == nil || host.id == hostId, let session = model.session(for: host.id) else { return [] }
      let connected = session.connectionState == .connected
      if connected, session.hasLiveWorktrees { seen[host.id] = Date() }
      // What it last showed would double the rows a computer passes on from it now.
      let doubled = !connected && session.host.knownMachine?.installationId.map(behind.contains) == true
      let own = AgentListHost(
        id: host.id, name: session.name, connected: connected, live: session.hasLiveWorktrees, seenAt: seen[host.id],
        worktrees: doubled ? [] : session.worktrees)
      return [own]
        + servers.filter { $0.computer === session && $0.server.hasLiveWorktrees }.map { _, server in
          AgentListHost(
            id: server.host.id, name: server.name, connected: server.connectionState == .connected, live: true, seenAt: nil,
            worktrees: server.worktrees, computer: .init(id: host.id, name: session.name))
        }
    }
  }

  var needingYou: Int { AgentList.needingYou(hosts: hosts(), now: Self.now) }

  /// What Activity holds that waits on the user.
  var activityNeedingYou: Int {
    BotDirectory.sessions(AppModel.shared).reduce(needingYou) { $0 + activity.waiting(on: $1, now: Self.now) }
  }

  /// Everything that waits on the user, a line per bot, and whether any computer answered.
  func asks() -> (asks: FeedAsks, anyLive: Bool) {
    let hosts = hosts()
    let sessions = BotDirectory.sessions(AppModel.shared)
    let list = ActivityList(
      hosts: hosts, bots: sessions.flatMap(activity.bots(of:)), now: Self.now, pending: writes.pending, typeLabel: Self.typeLabel,
      isBotHome: { _, _ in false })
    return (FeedAsks(list.entries, bot: bot(of:)), list.anyLive)
  }

  /// What waits behind the bots' lines.
  var botAsks: Int {
    let chats = asks().asks.lines.reduce(0) { sum, line in
      sum + (line.bot == nil ? 0 : 1 + line.more)
    }
    // Items not read yet still count, as the host counts them.
    let sessions = BotDirectory.sessions(AppModel.shared)
    let read = sessions.reduce(0) { sum, session in
      sum + activity.bots(of: session).reduce(0) { $0 + $1.items.count + $1.access.count }
    }
    let waiting = sessions.reduce(0) { $0 + activity.waiting(on: $1, now: Self.now) }
    return chats + max(0, waiting - read)
  }

  func bot(of row: AgentListRow) -> Bot? {
    AppModel.shared.session(for: row.hostId)?.bots.bots.first { $0.homeWorktreeId == row.worktreeId }
  }

  static func typeLabel(_ type: String?) -> String {
    guard let type, !type.isEmpty, type != "unknown" else {
      return String(localized: "agents.groupBy.agent", defaultValue: "Agent")
    }
    // Status-only names the launch list doesn't have.
    let aliases = ["qodercli": "Qoder CLI", "qoderclicn": "Qoder CLI China", "dsb": "DeepSeek Build"]
    return NewWorkspaceViewController.agentNames[type] ?? aliases[type] ?? type
  }

  /// Reads every connected desktop again and tries the others now.
  static func refresh() async {
    let sessions = Array(AppModel.shared.sessions.values)
    for session in sessions where session.connectionState != .connected && !session.isHeldByUser {
      session.nudge(retryRelay: true)
    }
    let servers = HostServers.reached().map(\.server)
    let reads = (sessions + servers).filter { $0.connectionState == .connected }.map { session in Task { await session.refresh() } }
    for read in reads { await read.value }
  }
}

extension AgentListState {
  var label: String {
    switch self {
    case .working: String(localized: "worktree.agentRowDisplay.working", defaultValue: "Working")
    case .monitoring: String(localized: "worktree.agentRowDisplay.monitoring", defaultValue: "Monitoring background tasks")
    case .blocked: String(localized: "worktree.agentRowDisplay.blocked", defaultValue: "Blocked")
    case .waiting: String(localized: "worktree.agentRowDisplay.waiting", defaultValue: "Waiting for input")
    case .permission: String(localized: "worktree.agentRowDisplay.permission", defaultValue: "Needs attention")
    case .interrupted: String(localized: "worktree.agentRowDisplay.interrupted", defaultValue: "Interrupted")
    case .failed: String(localized: "worktree.agentRowDisplay.failed", defaultValue: "Failed")
    case .unconfirmed: String(localized: "worktree.agentRowDisplay.unconfirmed", defaultValue: "Couldn’t confirm")
    case .done: String(localized: "worktree.agentRowDisplay.done", defaultValue: "Done")
    case .idle: String(localized: "worktree.agentRowDisplay.idle", defaultValue: "Idle")
    case .unverifiable: String(localized: "worktree.agentRowDisplay.unverifiable", defaultValue: "No recent update")
    }
  }
}

extension AgentAsk {
  var text: String {
    switch self {
    case .said(let words): words
    case .waiting: String(localized: "chat.askRow.waitingForYou", defaultValue: "Waiting for your answer")
    case .permission: String(localized: "bots.row.permissionNeeded", defaultValue: "Permission needed")
    case .plan: String(localized: "home.feed.ask.plan", defaultValue: "Plan ready for your review")
    case .run(let program?): String(localized: "home.feed.ask.runProgram", defaultValue: "Wants to run \(program)")
    case .run: String(localized: "home.feed.ask.runCommand", defaultValue: "Wants to run a command")
    case .browser: String(localized: "home.feed.ask.browser", defaultValue: "Wants to use the browser")
    case .edit(let file?): String(localized: "home.feed.ask.editFile", defaultValue: "Wants to edit \(file)")
    case .edit: String(localized: "home.feed.ask.editFiles", defaultValue: "Wants to edit files")
    case .read(let file): String(localized: "home.feed.ask.readFile", defaultValue: "Wants to read \(file)")
    case .lookThrough: String(localized: "home.feed.ask.lookThrough", defaultValue: "Wants to look through files")
    case .web(let site?): String(localized: "home.feed.ask.openSite", defaultValue: "Wants to open \(site)")
    case .web: String(localized: "home.feed.ask.webSearch", defaultValue: "Wants to search the web")
    case .tool(let tool): String(localized: "home.feed.ask.useTool", defaultValue: "Wants to use \(tool)")
    }
  }
}

/// Opening, reading and clearing agents from a home list (mobile/src/agents/use-agent-list-row-actions.tsx).
@MainActor
struct AgentRowActions {
  let screen: UIViewController
  var onOpen: ((HostSession, AgentListRow) -> Void)?

  /// Opens the agent's pane and marks it read, as a desktop does when a pane is shown.
  func open(_ row: AgentListRow) {
    guard let session = online(row) else { return }
    if row.unread == true {
      Task { _ = await AgentHome.shared.writes.apply(.read, to: [row]) { AppModel.shared.session(for: $0) } }
    }
    if let onOpen { return onOpen(session, row) }
    screen.navigationController?.pushViewController(
      SessionViewController(
        session: session, worktreeId: row.worktreeId, sessionId: row.agent.orcaSessionId, paneKey: row.agent.paneKey),
      animated: true)
  }

  func openWorkspace(_ row: AgentListRow) {
    guard let session = online(row) else { return }
    screen.navigationController?.pushViewController(SessionViewController(session: session, worktreeId: row.worktreeId), animated: true)
  }

  private func online(_ row: AgentListRow) -> HostSession? {
    if !row.offline, let session = AppModel.shared.session(for: row.hostId), session.connectionState == .connected { return session }
    let alert = UIAlertController(
      title: String(localized: "agents.list.offlineTitle", defaultValue: "\(row.hostName) is offline"),
      message: String(localized: "agents.list.offlineMessage", defaultValue: "Reconnect it to open this agent."), preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default))
    screen.topPresenter.present(alert, animated: true)
    return nil
  }

  /// Only rows the desktop gave a verdict for; the phone never invents read state.
  static func setRead(_ rows: [AgentListRow], _ read: Bool) {
    change(rows.filter { $0.unread != nil }, read ? .read : .unread)
  }

  static func clear(_ rows: [AgentListRow]) { change(rows.filter(\.clearable), .cleared) }

  private static func change(_ rows: [AgentListRow], _ kind: AgentActivityChange.Kind) {
    guard !rows.isEmpty else { return }
    Task {
      let failures = await AgentHome.shared.writes.apply(kind, to: rows) { AppModel.shared.session(for: $0) }
      guard let failure = failures.first else { return }
      let text = failure.needsWindow
        ? String(localized: "agents.activity.needsWindow", defaultValue: "Couldn’t update. Open Orca on \(failure.hostName).")
        : String(localized: "agents.activity.failed", defaultValue: "Couldn’t update the agent list.")
      Toast.shared.show(text, kind: .error)
    }
  }

  func menu(for row: AgentListRow) -> UIMenu {
    let hint = row.offline ? String(localized: "agents.actions.offlineHint", defaultValue: "Its desktop is offline.") : nil
    let attributes: UIMenuElement.Attributes = row.offline ? .disabled : []
    var actions = [
      UIAction(
        title: String(localized: "agents.actions.open", defaultValue: "Open"), subtitle: hint,
        image: Lucide.arrowUpRight.image(size: 18), attributes: attributes
      ) { _ in open(row) },
      UIAction(
        title: String(localized: "agents.actions.goToWorkspace", defaultValue: "Go to workspace"), subtitle: hint,
        image: Lucide.folder.image(size: 18), attributes: attributes
      ) { _ in openWorkspace(row) },
    ]
    if let unread = row.unread {
      actions.append(
        UIAction(title: Self.readTitle(unread), image: (unread ? Lucide.eye : .eyeOff).image(size: 18)) { _ in
          Self.setRead([row], unread)
        })
    }
    actions.append(
      UIAction(
        title: String(localized: "agents.actions.copyTitle", defaultValue: "Copy title"), image: Lucide.copy.image(size: 18)
      ) { _ in
        UIPasteboard.general.string = row.title
        Toast.shared.show(String(localized: "agents.actions.copied", defaultValue: "Copied"))
      })
    if row.clearable {
      actions.append(UIAction(title: Self.clearTitle, image: Lucide.x.image(size: 18)) { _ in Self.clear([row]) })
    }
    return UIMenu(title: row.title, children: actions)
  }

  private static func readTitle(_ unread: Bool) -> String {
    unread
      ? String(localized: "agents.actions.markRead", defaultValue: "Mark as read")
      : String(localized: "agents.actions.markUnread", defaultValue: "Mark as unread")
  }
  static var clearTitle: String { String(localized: "agents.actions.clear", defaultValue: "Clear from list") }

  static func readSwipe(for row: AgentListRow) -> UISwipeActionsConfiguration? {
    guard let unread = row.unread, !row.offline else { return nil }
    let title = unread
      ? String(localized: "agents.swipe.read", defaultValue: "Read") : String(localized: "agents.swipe.unread", defaultValue: "Unread")
    let action = UIContextualAction(style: .normal, title: title) { _, _, done in
      setRead([row], unread)
      done(true)
    }
    action.image = (unread ? Lucide.eye : .eyeOff).image(size: 20)
    action.backgroundColor = Palette.accentBlue
    action.accessibilityLabel = readTitle(unread)
    return UISwipeActionsConfiguration(actions: [action])
  }

  static func clearSwipe(for row: AgentListRow) -> UISwipeActionsConfiguration? {
    row.clearable && !row.offline ? clearSwipe { clear([row]) } : nil
  }

  static func clearSwipe(_ clear: @escaping () -> Void) -> UISwipeActionsConfiguration {
    let action = UIContextualAction(style: .normal, title: String(localized: "agents.swipe.clear", defaultValue: "Clear")) {
      _, _, done in
      clear()
      done(true)
    }
    action.image = Lucide.x.image(size: 20)
    action.backgroundColor = Palette.textMuted
    action.accessibilityLabel = clearTitle
    return UISwipeActionsConfiguration(actions: [action])
  }
}

/// A list's empty, loading and offline words. Set as the list's background so it can still be pulled to refresh.
@MainActor
enum HomeListState {
  static func view(
    _ title: String, _ message: String? = nil, loading: Bool = false, action: (title: String, run: () -> Void)? = nil
  ) -> UIView {
    var configuration = loading ? UIContentUnavailableConfiguration.loading() : .empty()
    configuration.text = title
    configuration.secondaryText = message
    if let action {
      configuration.button = .gray()
      configuration.button.title = action.title
      configuration.buttonProperties.primaryAction = UIAction { _ in action.run() }
    }
    return UIContentUnavailableView(configuration: configuration)
  }

  /// Still on its way to a desktop, so its rows may yet come.
  static func isReaching(_ session: HostSession) -> Bool {
    switch session.connectionState {
    case .connecting, .handshaking: true
    case .reconnecting(let attempt): attempt < 3
    case .connected, .disconnected, .relayUnavailable, .authFailed: false
    }
  }
}
