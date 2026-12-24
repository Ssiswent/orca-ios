import OrcaCore
import UIKit

/// Opens `orca://bot/…` links (mobile/src/bots/BotLinkRouter.tsx): asks every paired desktop for the bot, then opens
/// its Home, one of its items, a thread's chat, or the page that answers a request for access.
@MainActor
final class BotLinkRouter {
  static let shared = BotLinkRouter()

  private var opening: Task<Void, Never>?
  private weak var tabs: HomeTabController?
  /// How long a desktop has to connect and list its bots.
  private static let hostWait = Duration.seconds(10)

  /// A newer link takes over from one still opening.
  func open(_ link: BotDeepLink, in tabs: HomeTabController) {
    opening?.cancel()
    self.tabs = tabs
    if let welcome = tabs.presentedViewController as? WelcomeViewController { WelcomeViewController.seen = true; welcome.dismiss(animated: false) }
    let wait = BotLinkWaitViewController { [weak self] in self?.opening?.cancel() }
    tabs.presentedViewController?.dismiss(animated: false)
    tabs.present(wait, animated: true)
    opening = Task {
      let step = await resolve(link)
      guard !Task.isCancelled else { return }
      wait.finish {
        guard !Task.isCancelled else { return }
        step()
      }
    }
  }

  private typealias Step = @MainActor () -> Void

  private func resolve(_ link: BotDeepLink) async -> Step {
    let model = AppModel.shared
    let start = ContinuousClock.now
    while !model.loaded, !model.credentialsUnavailable, ContinuousClock.now - start < Self.hostWait, !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(100))
    }
    var sessions = BotDirectory.sessions(model)
    guard !sessions.isEmpty else { return { self.askToPair() } }
    while sessions.contains(where: Self.pending), ContinuousClock.now - start < Self.hostWait, !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(150))
      // A desktop lists the servers behind it once it is reached.
      sessions = BotDirectory.sessions(model)
    }
    switch link {
    case .bot(let id, let item, let conversation, let sessionId, let entry):
      let resolution = BotLinkResolution(botId: id, answers: sessions.map { ($0.host.id, Self.answer($0)) })
      switch resolution {
      case .open(let hostId):
        guard let session = model.session(for: hostId) else { return {} }
        return await open(id, item: item, conversation: conversation, sessionId: sessionId, entry: entry, on: session)
      case .pick(let hosts):
        return { self.pick(id, item: item, conversation: conversation, sessionId: sessionId, entry: entry, on: hosts.compactMap(model.session)) }
      case .unreachable(let hosts): return { self.sayUnreachable(hosts) }
      case .updateNeeded(let hosts):
        return { self.askToUpdate(hosts.compactMap(model.session)) }
      case .missing:
        guard item == nil else {
          return {
            self.say(
              String(localized: "bots.link.itemNotOpened", defaultValue: "Can’t open this"),
              String(
                localized: "bots.link.itemNotOwner",
                defaultValue: "This work is tracked in its owner’s Orca. Only the agent’s owner can open it."))
          }
        }
        return { self.sayMissing() }
      }
    case .accessRequest(let token): return await redeem(token, sessions)
    }
  }

  private static func pending(_ session: HostSession) -> Bool {
    session.connectionState != .connected || session.botsAvailability == .loading
  }

  private static func answer(_ session: HostSession) -> BotLinkResolution.Answer {
    guard session.connectionState == .connected else { return .unreachable }
    switch session.botsAvailability {
    case .ready, .off: return .bots(session.bots.bots.map(\.id))
    case .unsupported: return .tooOld
    case .loading, .failed: return .unreachable
    }
  }

  private static func names(_ hosts: [UUID]) -> String {
    hosts.compactMap { AppModel.shared.session(for: $0)?.name }.formatted(.list(type: .and))
  }

  // MARK: One desktop

  private func open(
    _ botId: String, item: Int?, conversation: BotDeepLink.Conversation?, sessionId: String?, entry: String?, on session: HostSession
  ) async -> Step {
    guard let bot = session.bot(id: botId) else { return { self.sayMissing() } }
    if let item {
      do {
        guard let found = try await session.api.botItem(uid: String(item))?.item else { return { self.sayItemMissing() } }
        return {
          let home = self.show(bot, on: session)
          let panel = BotPanelViewController(session: session, botId: bot.id, home: home)
          home?.navigationController?.pushViewController(panel, animated: false)
          panel.land(on: .item(found))
        }
      } catch let error as RPCError where error.code == "not_found" {
        return { self.sayItemMissing() }
      } catch {
        return { self.sayUnreachable([session.host.id]) }
      }
    }
    guard let conversation else { return { self.show(bot, on: session) } }
    do {
      let place = try await session.api.locateBotLink(
        bot: bot, conversation: conversation, sessionId: sessionId, entry: entry, capabilities: Set(session.status?.capabilities ?? []))
      switch place {
      case .chat(let worktreeId, let chat, let row, let authority):
        try await session.api.revealChat(chat, link: authority)
        return {
          let page: SessionViewController?
          if worktreeId == bot.homeWorktreeId {
            page = self.show(bot, on: session, paneKey: ChatPane.key(chat))
          } else {
            let workspace = SessionViewController(session: session, worktreeId: worktreeId, sessionId: chat)
            self.push(workspace, on: session)
            page = workspace
          }
          if let row { page?.land(on: row, in: chat) }
        }
      case .home: return { self.show(bot, on: session) }
      // A thread link still lands on its bot's Home; one that names a chat says why it can't.
      case .tooOld where sessionId == nil: return { self.show(bot, on: session) }
      case .tooOld: return { self.askToUpdate([session]) }
      }
    } catch {
      if sessionId == nil, session.connectionState == .connected { return { self.show(bot, on: session) } }
      let line = switch error {
      case _ where session.connectionState != .connected:
        String(localized: "bots.link.offline", defaultValue: "\(session.name) is offline. Open the link again when it’s back online.")
      case let failure as ChatOpenFailure where [.worktreeRemoved, .folderRemoved, .projectRemoved].contains(failure.reason):
        String(
          localized: "bots.link.workspaceUnavailable",
          defaultValue: "This chat’s workspace is no longer available on \(session.name).")
      default:
        String(localized: "bots.link.chatOpenFailed", defaultValue: "\(session.name) couldn’t open this chat. Try the link again.")
      }
      return { self.say(String(localized: "bots.link.openFailed", defaultValue: "Couldn’t open this link"), line) }
    }
  }

  /// The list the page goes on: the shown tab's, back at its root.
  private func list() -> UINavigationController? {
    guard let tabs, let list = tabs.selectedList else { return nil }
    list.popToRootViewController(animated: false)
    return list
  }

  private func push(_ page: UIViewController, on session: HostSession) {
    list()?.pushViewController(page, animated: true)
  }

  @discardableResult
  private func show(_ bot: Bot, on session: HostSession, paneKey: String? = nil) -> SessionViewController? {
    guard let list = list() else { return nil }
    return BotDirectory.open(bot, in: session, from: list, paneKey: paneKey)
  }

  /// Several desktops list the bot: which one opens it.
  private func pick(
    _ botId: String, item: Int?, conversation: BotDeepLink.Conversation?, sessionId: String?, entry: String?, on sessions: [HostSession]
  ) {
    guard let tabs, let name = sessions.first?.bot(id: botId)?.name else { return }
    let page = SettingsPageViewController()
    page.title = String(localized: "bots.link.openOn", defaultValue: "Open \(name) On")
    page.sections = [
      .init(
        rows: sessions.map { session in
          .value(icon: .laptop, title: session.name, navigates: true) { [weak self, weak page] in
            page?.dismiss(animated: true) {
              guard let self else { return }
              self.opening = Task {
                let step = await self.open(botId, item: item, conversation: conversation, sessionId: sessionId, entry: entry, on: session)
                if !Task.isCancelled { step() }
              }
            }
          }
        })
    ]
    let sheet = UINavigationController(rootViewController: page)
    page.navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .close, primaryAction: UIAction { [weak page] _ in page?.dismiss(animated: true) })
    sheet.sheetPresentationController?.detents = [.medium(), .large()]
    tabs.present(sheet, animated: true)
  }

  // MARK: Access requests

  private func redeem(_ token: String, _ sessions: [HostSession]) async -> Step {
    var refusals: [BotAccessRedemption] = []
    for session in sessions where session.connectionState == .connected && session.botsAvailability == .ready {
      let outcome = await session.api.redeemBotAccess(token: token)
      if Task.isCancelled { return {} }
      if case .redeemed(let request) = outcome {
        guard let bot = session.bot(id: request.botId) else { return { self.sayMissing() } }
        return {
          let home = self.show(bot, on: session)
          let panel = BotPanelViewController(session: session, botId: bot.id, home: home)
          home?.navigationController?.pushViewController(panel, animated: false)
          panel.land(on: .access(request))
        }
      }
      refusals.append(outcome)
      if outcome == .expired { break }
    }
    let line: String
    if refusals.contains(.expired) {
      line = String(
        localized: "orcaios.bots.accessLink.expired",
        defaultValue: "This request was already opened or has expired. Open the bot’s settings to see what is waiting.")
    } else if refusals.contains(.failed) {
      line = String(
        localized: "orcaios.bots.accessLink.failed", defaultValue: "Couldn’t open this request. Check your connection, then try again.")
    } else if refusals.contains(.notOwner) {
      line = String(
        localized: "orcaios.bots.accessLink.notOwner",
        defaultValue: "This request is for another Orca account. Sign in as the bot’s owner to review it.")
    } else if refusals.isEmpty || refusals.contains(.notHere) {
      let silent = sessions.filter { Self.answer($0) == .unreachable }.map(\.host.id)
      return { silent.isEmpty ? self.sayMissing() : self.sayUnreachable(silent) }
    } else {
      line = String(localized: "orcaios.bots.accessLink.unsupported", defaultValue: "Review this request in Orca on your computer.")
    }
    return { self.say(String(localized: "bots.link.openRequestFailed", defaultValue: "Couldn’t open request"), line) }
  }

  // MARK: What it says

  private func say(_ title: String, _ message: String) {
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default))
    tabs?.present(alert, animated: true)
  }

  /// One desktop's update is a tap away; several are named, and updated each on its own.
  private func askToUpdate(_ sessions: [HostSession]) {
    guard let tabs else { return }
    let names = sessions.map(\.name).formatted(.list(type: .and))
    let alert = UIAlertController(
      title: String(format: String(localized: "host.updateNotice.title", defaultValue: "Update Orca on %1$@"), names),
      message: String(localized: "bots.link.needsNewerOrca", defaultValue: "Opening this link needs a newer version."), preferredStyle: .alert)
    guard sessions.count == 1, let session = sessions.first else {
      alert.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default))
      return tabs.present(alert, animated: true)
    }
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    let update = UIAlertAction(title: HostUpdateNotice.actionTitle(session), style: .default) { [weak self] _ in
      HostUpdateNotice.open(session, from: self?.list()?.topViewController)
    }
    alert.addAction(update)
    alert.preferredAction = update
    tabs.present(alert, animated: true)
  }

  private func sayMissing() {
    say(
      String(localized: "bots.link.botNotFound", defaultValue: "Bot not found"),
      String(localized: "bots.link.missing", defaultValue: "None of your paired computers has this bot."))
  }

  private func sayItemMissing() {
    say(
      String(localized: "bots.link.itemNotOpened", defaultValue: "Can’t open this"),
      String(localized: "bots.link.itemMissing", defaultValue: "That item isn’t on this computer."))
  }

  private func sayUnreachable(_ hosts: [UUID]) {
    let names = Self.names(hosts)
    say(
      String(localized: "bots.link.botNotFound", defaultValue: "Bot not found"),
      hosts.count == 1
        ? String(
          localized: "bots.link.unreachableSingle",
          defaultValue: "Couldn’t reach \(names). Make sure Orca is running there, then try again.")
        : String(
          localized: "bots.link.unreachable",
          defaultValue: "Couldn’t reach \(names). Make sure Orca is running on one, then try again."))
  }

  private func askToPair() {
    let title = String(localized: "bots.link.pairTitle", defaultValue: "Pair a computer")
    let alert = UIAlertController(
      title: title,
      message: String(
        localized: "bots.link.pairRequired",
        defaultValue: "To open this link, pair this phone with a computer, then open the link again."), preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    alert.addAction(
      UIAlertAction(title: String(localized: "bots.link.pairAction", defaultValue: "Pair a computer"), style: .default) { [weak tabs] _ in
        tabs?.present(UINavigationController(rootViewController: PairingViewController()), animated: true)
      })
    tabs?.present(alert, animated: true)
  }
}

/// "Loading…" while the desktops answer a link; dragging it away cancels.
private final class BotLinkWaitViewController: UIViewController, UIAdaptivePresentationControllerDelegate {
  private let onCancel: () -> Void

  init(onCancel: @escaping () -> Void) {
    self.onCancel = onCancel
    super.init(nibName: nil, bundle: nil)
    sheetPresentationController?.detents = [.custom { _ in 160 }]
    sheetPresentationController?.prefersGrabberVisible = true
    presentationController?.delegate = self
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    var content = UIContentUnavailableConfiguration.loading()
    content.text = String(localized: "bots.section.loadingShort", defaultValue: "Loading…")
    contentUnavailableConfiguration = content
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { onCancel() }

  func finish(_ then: @escaping () -> Void) {
    guard presentingViewController != nil else { return then() }
    dismiss(animated: true, completion: then)
  }
}
