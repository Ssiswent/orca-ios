import OrcaCore
import UIKit

/// Keeps bots' waiting items and access requests read while a page lists them.
@MainActor
final class BotAskReader {
  /// What each desktop said waits, when its items were last read.
  private var signature = ""
  private var reading: Task<Void, Never>?
  private var listening: [UUID: Task<Void, Never>] = [:]
  private var running = false

  func start() {
    running = true
    signature = ""
    readWhenMoved()
  }

  func stop() {
    running = false
    reading?.cancel()
    reading = nil
    listening.values.forEach { $0.cancel() }
    listening = [:]
  }

  /// Reads again when a desktop connects or its count of waiting items moves. Call from `updateProperties()`.
  func readWhenMoved() {
    let sessions = BotDirectory.sessions(AppModel.shared)
    let now = sessions.filter { $0.connectionState == .connected }.map { session in
      let counts = session.bots.needsYou.filter { $0.value > 0 }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
      return "\(session.host.id):\(session.bots.bots.count):\(counts.joined(separator: ","))"
    }.sorted().joined(separator: ";")
    guard running else { return }
    for session in sessions where listening[session.host.id] == nil {
      let events = session.hostEvents()
      listening[session.host.id] = Task { [weak self] in
        for await event in events where event["type"]?.stringValue == "botsChanged" { self?.schedule() }
      }
    }
    guard now != signature else { return }
    signature = now
    schedule()
  }

  func schedule() {
    guard reading == nil else { return }
    reading = Task { [weak self] in
      await self?.read()
      // Changes come in bursts; one read covers those of the next three seconds.
      guard (try? await Task.sleep(for: .seconds(3))) != nil else { return }
      self?.reading = nil
    }
  }

  func read() async { await AgentHome.shared.activity.refresh(BotDirectory.sessions(AppModel.shared)) }
}

extension BotItem {
  /// The question it waits on, and how many when it asks several.
  var asked: String {
    guard let (text, count) = question?.line else { return "" }
    guard count > 1 else { return text }
    return text.isEmpty
      ? String(localized: "bots.needs.questions", defaultValue: "\(count) questions")
      : String(localized: "bots.needs.questionWithCount", defaultValue: "\(text) · \(count) questions")
  }
}

/// Where something waiting on the user leads: an agent's chat, a bot's item, or the answer to someone asking for access.
@MainActor
struct AskActions {
  let screen: UIViewController
  let asks: BotAskReader

  func open(_ entry: ActivityEntry) {
    if case .agent(let row) = entry.content { return AgentRowActions(screen: screen).open(row) }
    guard let session = AppModel.shared.session(for: entry.hostId) else { return }
    switch entry.content {
    case .agent: break
    case .item(let item, let bot):
      let page = BotItemViewController(session: session, item: item)
      page.onOpenChat = { [weak screen] chatId in Self.openChat(chatId, of: bot, in: session, from: screen) }
      screen.navigationController?.pushViewController(page, animated: true)
    case .access(let request, let bot): decide(request, of: bot, in: session)
    }
  }

  /// A bot's Items list, where all it asks is.
  func openItems(of bot: Bot, hostId: UUID) {
    guard let session = AppModel.shared.session(for: hostId) else { return }
    let route = BotRoute(session: session, botId: bot.id)
    route.start()
    let page = BotItemsViewController(route: route)
    page.onOpenChat = { [weak screen] chatId in Self.openChat(chatId, of: bot, in: session, from: screen) }
    page.onDraft = { [weak screen] draft in BotDirectory.open(bot, in: session, from: screen?.navigationController, draft: draft) }
    page.onOpenHome = { [weak screen] in BotDirectory.open(bot, in: session, from: screen?.navigationController) }
    screen.navigationController?.pushViewController(page, animated: true)
  }

  static func clear(_ item: BotItem, of bot: Bot, hostId: UUID) {
    Task {
      let shared = await AgentHome.shared.activity.clear(item, of: bot, in: AppModel.shared.session(for: hostId), hostId: hostId)
      guard !shared else { return }
      Toast.shared.show(
        String(localized: "activity.options.localClear", defaultValue: "Cleared here. Sync with other devices wasn’t confirmed."))
    }
  }

  private static func openChat(_ chatId: String, of bot: Bot, in session: HostSession, from screen: UIViewController?) {
    screen?.navigationController?.pushViewController(
      SessionViewController(session: session, worktreeId: bot.homeWorktreeId, sessionId: chatId), animated: true)
  }

  private func decide(_ request: ActivityAccessRequest, of bot: Bot, in session: HostSession) {
    var lines = [String(localized: "bots.access.confirmWarning", defaultValue: "They’ll act as you on \(session.name).")]
    if !request.identity.isEmpty {
      lines.insert(
        String(localized: "bots.access.account", defaultValue: "Their \(request.service) account: \(request.identity)"), at: 0)
    }
    lines.append(String(localized: "bots.access.removeAnyTime", defaultValue: "You can remove them from Who can ask at any time."))
    let alert = UIAlertController(
      title: String(localized: "bots.access.titleOne", defaultValue: "Give \(request.person) access to \(bot.name)?"),
      message: lines.joined(separator: "\n"), preferredStyle: .alert)
    func answer(_ granted: Bool) {
      Task {
        if await session.api.decideActivityAccess(request.id, granted: granted) {
          AgentHome.shared.activity.removeAccess(request.id, hostId: session.host.id)
        } else {
          Toast.shared.show(
            String(localized: "bots.access.decideFailed", defaultValue: "Couldn’t save your answer. Try again."), kind: .error)
        }
        asks.schedule()
      }
    }
    alert.addAction(
      UIAlertAction(title: String(localized: "bots.access.confirm", defaultValue: "Give access"), style: .default) { _ in answer(true) })
    alert.addAction(
      UIAlertAction(title: String(localized: "bots.access.decline", defaultValue: "Decline"), style: .destructive) { _ in answer(false) })
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    screen.topPresenter.present(alert, animated: true)
  }
}
