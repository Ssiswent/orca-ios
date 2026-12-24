import OrcaCore
import UIKit

/// Reads the desktop again for a change made elsewhere, such as an install or an approval: often at first, then less,
/// then not at all, and whenever the app comes back (connectors/MobileConnectorAccountParts.tsx).
@MainActor
final class HostFollower {
  private var following: Task<Void, Never>?
  private var back: NSObjectProtocol?

  func set(_ on: Bool, read: @escaping @MainActor () async -> Void) {
    guard on != (following != nil) else { return }
    guard on else { return stop() }
    let since = Date()
    following = Task {
      while !Task.isCancelled {
        let age = -since.timeIntervalSinceNow
        guard age < 600 else { return }
        try? await Task.sleep(for: .seconds(age < 120 ? 5 : 30))
        if !Task.isCancelled { await read() }
      }
    }
    back = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
      Task { @MainActor in await read() }
    }
  }

  func stop() {
    following?.cancel()
    following = nil
    if let back { NotificationCenter.default.removeObserver(back) }
    back = nil
  }

  isolated deinit { stop() }
}

/// A connector's page: its rows with their marks, its people, its ⋯ menu and the way off it.
class BotConnectorPageController: BotPeoplePageController {
  typealias Styled = (row: Row, decor: Decor?)
  private lazy var menuItem = UIBarButtonItem(image: Lucide.moreHorizontal.image(size: 22), menu: nil)
  private var menuActions: [UIAction] = []
  var busy = false

  override func viewDidLoad() {
    super.viewDidLoad()
    menuItem.menu = UIMenu(children: [
      UIDeferredMenuElement.uncached { [weak self] done in done(self?.menuActions ?? []) }
    ])
  }

  /// Rows with what each wears.
  func add(_ rows: [Styled], header: String? = nil, footer: String? = nil, to sections: inout [Section]) {
    for (row, styled) in rows.enumerated() where styled.decor != nil {
      decor[IndexPath(row: row, section: firstSection + sections.count)] = styled.decor
    }
    sections.append(Section(header: header, footer: footer, rows: rows.map(\.row)))
  }

  func note(_ text: String) -> Section { Section(footer: text, rows: []) }

  func errorSection(_ text: String) -> Section {
    Section(rows: [.status(icon: .triangleAlert, color: Palette.statusRed, title: text, detail: nil)])
  }

  /// A row that opens a page outside Orca.
  func outside(_ title: String, subtitle: String? = nil, waiting: Bool = false, enabled: Bool = true, action: @escaping () -> Void) -> Styled {
    var spinner: UIActivityIndicatorView?
    if waiting {
      spinner = UIActivityIndicatorView(style: .medium)
      spinner?.startAnimating()
    }
    return (
      .value(icon: .arrowUpRight, title: title, subtitle: subtitle, enabled: enabled, action: action),
      Decor(lines: 0, titleColor: Palette.accentBlue, accessory: spinner)
    )
  }

  func marked(_ row: Row, _ source: String) -> Styled { (row, Decor(image: ConnectorMark.logo(source, size: 20))) }

  @discardableResult
  func openLink(_ url: String, on hosts: [String]? = nil) -> Bool {
    guard let target = ConnectorLink.target(url, on: hosts) else {
      Toast.shared.show(String(localized: "bots.errors.generic", defaultValue: "Something went wrong. Try again."), kind: .error)
      return false
    }
    UIApplication.shared.open(target)
    return true
  }

  /// The ⋯ menu; no actions, no button.
  func setMenu(_ name: String, _ actions: [UIAction]) {
    menuActions = actions
    menuItem.accessibilityLabel = String(localized: "bots.connector.actions", defaultValue: "\(name) actions")
    if actions.isEmpty != (navigationItem.rightBarButtonItem == nil) { navigationItem.rightBarButtonItem = actions.isEmpty ? nil : menuItem }
  }

  func menuAction(_ title: String, _ icon: Lucide, enabled: Bool = true, run: @escaping () -> Void) -> UIAction {
    let action = UIAction(title: title, image: icon.image(size: 18)) { _ in run() }
    if !enabled { action.attributes = .disabled }
    return action
  }

  /// Who waits for access there, then the owner and everyone added.
  func addPeople(_ bot: Bot, _ people: [BotMember], requests: [BotAccessRequest] = [], to sections: inout [Section]) {
    addRequests(requests, to: &sections)
    let section = sections.count
    decor[IndexPath(row: 0, section: firstSection + section)] = Decor(fill: { cell in
      BotPersonFace.fill(cell, name: String(localized: "bots.settings.you", defaultValue: "You"), kind: nil, url: nil)
    })
    let you = Row.value(
      title: String(localized: "bots.settings.you", defaultValue: "You"), value: String(localized: "bots.settings.owner", defaultValue: "Owner"))
    sections.append(
      Section(
        header: String(localized: "bots.settings.whoCanAskName", defaultValue: "Who can ask \(bot.name)"),
        rows: [you] + personRows(people, in: section, from: 1)))
  }

  func removeSection(from place: String, _ bot: Bot, message: String, confirmLabel: String, run: @escaping () -> Void) -> Section {
    Section(rows: [
      .button(
        title: String(localized: "bots.connector.removeFrom", defaultValue: "Remove from \(place)…"), destructive: true,
        enabled: route.online && !busy && !route.saving
      ) { [weak self] in
        guard let self else { return }
        self.confirm(
          title: String(localized: "bots.slack.connection.removeFromTitle", defaultValue: "Remove \(bot.name) from \(place)?"),
          message: message, action: confirmLabel, at: self.tapped, run: run)
      }
    ])
  }

  /// Takes a place's people off one at a time, then the place itself.
  func leave(removing members: [BotMember], then updates: JSONValue) {
    busy = true
    refresh()
    Task {
      var saved = true
      for member in members where saved { saved = await route.save(member.removalUpdate) }
      if saved { saved = await route.save(updates) }
      busy = false
      if saved { goBack() } else { refresh() }
    }
  }

  /// Its connector went, or its work here is done; a page the owner moved on to stays.
  func goBack() {
    guard navigationController?.topViewController === self else { return }
    navigationController?.popViewController(animated: true)
  }

  func goBackSoon() { DispatchQueue.main.async { [weak self] in self?.goBack() } }

  /// A connector call from its page: its error is said, and the page reads again.
  func call(_ words: @escaping (Error) -> String, _ run: @escaping () async throws -> Void) {
    guard !busy else { return }
    busy = true
    refresh()
    Task {
      do { try await run() } catch { Toast.shared.show(words(error), kind: .error) }
      busy = false
      refresh()
    }
  }

  static func sheet(_ page: UIViewController, swipes: Bool = true) -> UINavigationController {
    let navigation = UINavigationController(rootViewController: page)
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    navigation.isModalInPresentation = !swipes
    return navigation
  }
}

/// Setting a connector up, over the page it was opened from: Close or Cancel, a step at a time, then Try it.
class BotConnectorSetupController: BotConnectorPageController {
  private lazy var closeItem = UIBarButtonItem(primaryAction: UIAction { [weak self] _ in self?.close() })
  private lazy var primaryItem = UIBarButtonItem(primaryAction: UIAction { [weak self] _ in self?.primary?.action() })
  private var primary: (title: String, action: () -> Void)?
  private var closed = false
  /// The step is one Close would throw away.
  private var cancels: (() -> Void)?

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.leftBarButtonItem = closeItem
    primaryItem.style = .prominent
    if let name = route.bot?.name {
      navigationItem.subtitle = String(localized: "bots.setup.for", defaultValue: "for \(name)")
    }
  }

  /// `cancel` stops the step's wait and stays; without it the button closes the setup.
  func setBar(cancel: (() -> Void)? = nil, primary: (title: String, action: () -> Void)? = nil, busy: Bool = false, enabled: Bool = true) {
    cancels = cancel
    closeItem.title = cancel == nil
      ? String(localized: "bots.linear.setup.close", defaultValue: "Close")
      : String(localized: "bots.connect.cancel", defaultValue: "Cancel")
    self.primary = primary
    primaryItem.title = primary?.title
    primaryItem.isEnabled = enabled && !busy && route.online
    let wanted = primary == nil ? nil : primaryItem
    if navigationItem.rightBarButtonItem !== wanted { navigationItem.rightBarButtonItem = wanted }
  }

  private func close() {
    if let cancels { cancels() } else { finish() }
  }

  func finish(_ then: (() -> Void)? = nil) { dismiss(animated: true, completion: then) }

  /// The setup is gone, however it was closed.
  func left() {}

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard !closed, isBeingDismissed || navigationController?.isBeingDismissed == true else { return }
    closed = true
    left()
  }

  func checking(_ title: String) -> Section { Section(rows: [.spinner(title)]) }

  func failed(_ text: String, retry: (() -> Void)?) -> Section {
    var rows: [Row] = [.status(icon: .triangleAlert, color: Palette.statusRed, title: text, detail: nil)]
    if let retry {
      rows.append(.button(title: String(localized: "bots.linear.setup.retry", defaultValue: "Try again"), enabled: route.online, action: retry))
    }
    return Section(rows: rows)
  }

  /// What to write to try it; `copy` lands on the clipboard.
  func addTryIt(_ heading: String, prompt: String, copy: String?, footer: String?, more: [Styled] = [], to sections: inout [Section]) {
    let row = Row.value(
      title: prompt,
      action: copy.map { text in
        {
          UIPasteboard.general.string = text
          Toast.shared.show(String(localized: "common.copied", defaultValue: "Copied"))
        }
      })
    let icon = UIImageView(image: Lucide.copy.image(size: 17).withRenderingMode(.alwaysTemplate))
    icon.tintColor = Palette.textSecondary
    add([(row, Decor(accessory: copy == nil ? nil : icon))] + more, header: heading, footer: footer, to: &sections)
  }

  // MARK: Waiting on a sign-in

  /// The host page this setup shows, taken down once its sign-in ends.
  private weak var signInPage: UIViewController?

  func addHandoff(_ source: ConnectorTrip.Source, message: String, stuck: String? = nil, to sections: inout [Section]) {
    let trip = route.connectors.trip
    guard case .waiting(_, let page, let here) = trip.state(of: source) else { return }
    let spinner = UIActivityIndicatorView(style: .medium)
    spinner.startAnimating()
    var rows: [Styled] = [
      (
        .value(
          title: here != nil
            ? String(localized: "bots.share.waitingSignIn", defaultValue: "Waiting for sign-in in your browser")
            : String(localized: "bots.connect.continueOn", defaultValue: "Continue on \(session.name)"), subtitle: message),
        Decor(lines: 0, accessory: spinner)
      )
    ]
    let open = String(localized: "bots.connect.openSignInPage", defaultValue: "Open sign-in page")
    if let here {
      rows.append(outside(open) { UIApplication.shared.open(here) })
    } else if let page, let id = page.id, session.status?.supports(BrowserCapability.screencast) != false {
      rows.append(outside(open) { [weak self] in self?.showSignIn(source, page: page.url, id: id) })
    }
    add(
      rows, footer: stuck ?? String(localized: "bots.connect.updatesWhenDone", defaultValue: "This updates when you finish."), to: &sections)
  }

  private func showSignIn(_ source: ConnectorTrip.Source, page url: String, id: String) {
    guard presentedViewController == nil, let worktreeId = route.bot?.homeWorktreeId else { return }
    let page = BrowserTabViewController(
      api: session.api, worktreeId: worktreeId, tab: BrowserTabState(["browserPageId": .string(id), "url": .string(url)]),
      streamingSupported: session.status?.supports(BrowserCapability.screencast),
      certificateTrustSupported: session.status?.supports(BrowserCertificateTrustCapability.certificateTrust) == true)
    page.navigationItem.title = String(
      localized: "bots.connect.signInTo", defaultValue: "Sign in to \(ConnectorAccountText.name(source))")
    page.navigationItem.subtitle = URL(string: url)?.host()
    page.navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .cancel,
      primaryAction: UIAction { [weak self] _ in
        self?.route.connectors.trip.cancel(source)
        self?.dismissSignIn()
      })
    let sheet = Self.sheet(page, swipes: false)
    signInPage = sheet
    present(sheet, animated: true)
  }

  func dismissSignIn() {
    guard let signInPage, presentedViewController === signInPage else { return }
    self.signInPage = nil
    dismiss(animated: true)
  }
}

/// "Default bot for my requests": ask which bot, or one of the desktop's bots on this service.
final class ConnectorDefaultBotViewController: BotSettingsPageController {
  private let bots: (Bot) -> Bool
  private let current: () -> String?
  private let onPick: (String?) -> Void

  init(route: BotRoute, bots: @escaping (Bot) -> Bool, current: @escaping () -> String?, onPick: @escaping (String?) -> Void) {
    self.bots = bots
    self.current = current
    self.onPick = onPick
    super.init(route: route)
    title = String(localized: "bots.connect.defaultBot", defaultValue: "Default bot for my requests")
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func build(_ bot: Bot) -> [Section] {
    let current = current()
    var choices: [(id: String?, name: String)] = [(nil, String(localized: "bots.connect.askEachTime", defaultValue: "Ask which bot"))]
    let known = session.bots.bots.filter(bots)
    choices += known.map { ($0.id, $0.name) }
    if let current, !known.contains(where: { $0.id == current }) {
      choices.append((current, ConnectorAccountText.defaultBot(current, session: session)))
    }
    return [
      Section(
        rows: choices.map { choice in
          .check(title: choice.name, checked: choice.id == current, enabled: route.online) { [weak self] in
            guard let self else { return }
            self.navigationController?.popViewController(animated: true)
            if choice.id != current { self.onPick(choice.id) }
          }
        })
    ]
  }
}
