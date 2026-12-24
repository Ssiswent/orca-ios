import OrcaCore
import UIKit

/// What Home's + starts: a workspace, a bot, or a side chat with one (home/search/HomeFeedStartSheet.tsx).
@MainActor
struct HomeStart {
  let screen: UIViewController

  static var connected: [HostSession] {
    AppModel.shared.orderedHosts.compactMap { AppModel.shared.session(for: $0.id) }.filter { $0.connectionState == .connected }
  }

  private static var workspaceTitle: String { String(localized: "home.bottomBar.newWorkspace", defaultValue: "New workspace") }
  private static var botTitle: String { String(localized: "home.search.newBot", defaultValue: "New bot") }

  func menu() -> [UIMenuElement] {
    let sessions = Self.connected
    guard !sessions.isEmpty else { return [] }
    func start(_ title: String, _ icon: Lucide, _ asks: String, _ run: @escaping (HostSession) -> Void) -> UIMenuElement {
      let image = icon.image(size: 18)
      if sessions.count == 1 { return UIAction(title: title, image: image) { _ in run(sessions[0]) } }
      return UIMenu(
        title: title, image: image,
        children: [
          UIMenu(title: asks, options: .displayInline, children: sessions.map { session in UIAction(title: session.name) { _ in run(session) } })
        ])
    }
    var elements = [
      start(
        Self.workspaceTitle, .folder, String(localized: "newWorkspace.hostPicker.newWorkspaceOn", defaultValue: "New workspace on"),
        newWorkspace),
      start(Self.botTitle, .bot, String(localized: "bots.new.runsOn", defaultValue: "Runs on"), newBot),
    ]
    let bots = BotDirectory.all(AppModel.shared).filter { $0.session.connectionState == .connected }
    if !bots.isEmpty {
      elements.append(
        UIMenu(
          title: String(localized: "home.start.sideChatWith", defaultValue: "Side chat with"), image: Lucide.messageSquare.image(size: 18),
          children: bots.map { entry in
            UIAction(title: entry.bot.name, subtitle: sessions.count > 1 ? entry.session.name : nil) { _ in
              sideChat(with: entry.bot, in: entry.session)
            }
          }))
    }
    return elements
  }

  /// New workspace alone, asking which computer when several are connected.
  func workspaceMenu(only hostId: UUID? = nil) -> [UIMenuElement] {
    let sessions = Self.connected.filter { hostId == nil || $0.host.id == hostId }
    let actions = sessions.map { session in
      UIAction(title: sessions.count > 1 ? session.name : Self.workspaceTitle, image: Lucide.folder.image(size: 18)) { _ in
        newWorkspace(on: session)
      }
    }
    return sessions.count > 1 ? [
        UIMenu(
          title: String(localized: "newWorkspace.hostPicker.newWorkspaceOn", defaultValue: "New workspace on"), options: .displayInline,
          children: actions)
      ] : actions
  }

  /// Search's own rows: straight away with one computer, asking which at the row with several.
  func chooseWorkspace(from row: UIView) {
    choose(String(localized: "newWorkspace.hostPicker.newWorkspaceOn", defaultValue: "New workspace on"), from: row, newWorkspace)
  }

  func chooseBot(from row: UIView) {
    choose(String(localized: "bots.new.runsOn", defaultValue: "Runs on"), from: row, newBot)
  }

  private func choose(_ title: String, from row: UIView, _ run: @escaping (HostSession) -> Void) {
    let sessions = Self.connected
    if sessions.count == 1 { return run(sessions[0]) }
    guard !sessions.isEmpty else { return }
    let sheet = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
    for session in sessions { sheet.addAction(UIAlertAction(title: session.name, style: .default) { _ in run(session) }) }
    sheet.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    sheet.popoverPresentationController?.sourceView = row
    screen.topPresenter.present(sheet, animated: true)
  }

  private func newWorkspace(on session: HostSession) {
    let sheet = NewWorkspaceViewController.sheet(session: session, projects: []) { [weak screen] session, worktreeId in
      screen?.navigationController?.pushViewController(SessionViewController(session: session, worktreeId: worktreeId), animated: true)
    }
    screen.topPresenter.present(sheet, animated: true)
  }

  private func newBot(on session: HostSession) {
    let sheet = NewBotViewController.sheet(session: session, sessions: Self.connected) { [weak screen] bot, session, draft in
      BotDirectory.open(bot, in: session, from: screen?.navigationController, draft: draft)
    }
    screen.topPresenter.present(sheet, animated: true)
  }

  private func sideChat(with bot: Bot, in session: HostSession) {
    Task { [weak screen] in
      do {
        let chatId = try await session.api.startBotChat(botId: bot.id, newChatId: UUID().uuidString.lowercased())
        guard let screen, screen.viewIfLoaded?.window != nil else { return }
        screen.navigationController?.pushViewController(
          SessionViewController(session: session, worktreeId: bot.homeWorktreeId, sessionId: chatId), animated: true)
      } catch {
        Toast.shared.show(String(localized: "bots.chatStartFailed", defaultValue: "Couldn’t start the chat"), kind: .error)
      }
    }
  }
}
