import OrcaCore
import UIKit

/// Google on the bot's desktop: what the bot can use, the accounts, and taking it off (connectors/MobileBotGooglePage.tsx).
/// `account` is one account's own page.
final class BotGoogleViewController: BotConnectorPageController {
  private let account: String?
  private var back: NSObjectProtocol?

  init(route: BotRoute, account: String? = nil) {
    self.account = account
    super.init(route: route)
    title = account == nil ? "Google" : String(localized: "bots.connect.account", defaultValue: "Account")
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    route.connectors.open()
    // Turn on opens Google Cloud in the browser; back here, Google is asked again rather than the last check.
    back = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) {
      [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.view.window != nil,
          self.status?.accounts.contains(where: { $0.services.contains { $0.state == "api-disabled" } }) == true
        else { return }
        Task { await self.route.connectors.rereadGoogle(check: true) }
      }
    }
  }

  isolated deinit { if let back { NotificationCenter.default.removeObserver(back) } }

  private var status: GoogleStatus? { route.connectors.google.value }
  /// An older desktop signs Google in only itself, so its pages say so instead.
  private var signsIn: Bool { session.status?.supports(HostCapability.googlePhoneSignIn) == true }
  private var signedInAsk: (GoogleSignInAsk) -> Void { { [weak self] in self?.signIn($0) } }

  override func build(_ bot: Bot) -> [Section] {
    if let account {
      guard let opened = status?.accounts.first(where: { $0.email == account }) else {
        if status != nil, !busy { goBackSoon() }
        return []
      }
      return buildAccount(opened)
    }
    if !bot.google, !busy {
      goBackSoon()
      return []
    }
    let read = route.connectors.google
    let accounts = status?.accounts ?? []
    let shown = status?.used
    let several = accounts.count > 1
    navigationItem.subtitle = shown?.email
    setMenu("Google", actions(shown))

    var sections: [Section] = []
    if status == nil {
      if read.checking {
        sections.append(Section(rows: [.spinner(String(localized: "bots.google.checking", defaultValue: "Checking Google…"))]))
      } else if read.failure != nil {
        sections.append(
          failedSection(String(localized: "bots.errors.generic", defaultValue: "Something went wrong. Try again."), detail: nil) {
            [weak self] in self?.route.connectors.readGoogle()
          })
      }
    } else if accounts.isEmpty {
      sections.append(
        note(String(localized: "bots.google.bot.signedOutOnHost", defaultValue: "Not connected on \(session.name)")))
      sections.append(
        Section(rows: [
          .value(title: String(localized: "bots.google.connect", defaultValue: "Connect Google"), navigates: true, enabled: route.online) {
            [weak self] in
            guard let self else { return }
            self.present(Self.sheet(BotGoogleSetupViewController(route: self.route)), animated: true)
          }
        ]))
    }
    if let shown {
      sections.append(
        note(
          shown.ended
            ? GoogleText.ended(shown, signsIn: signsIn, host: session.name)
            : shown.problems == 0
              ? String(localized: "bots.google.headline.connected", defaultValue: "Google is connected") : GoogleText.toFix(shown.problems)))
      if shown.ended { addReconnect(shown, to: &sections) } else { addUses(shown, bot, to: &sections) }
    } else if several {
      sections.append(note(String(localized: "bots.google.headline.noDefault", defaultValue: "Choose a default account")))
    }
    if !accounts.isEmpty {
      sections.append(
        Section(
          header: several
            ? String(localized: "bots.google.accounts", defaultValue: "Accounts")
            : String(localized: "bots.connect.account", defaultValue: "Account"),
          rows: accounts.map { account in
            let line = account == shown
              ? nil
              : account.ended
                ? String(localized: "bots.google.row.signedOut", defaultValue: "Signed out by Google")
                : account.problems == 0 ? nil : GoogleText.toFix(account.problems)
            let isDefault = several && status?.defaultAccount == .account(account.email)
            return .value(
              title: account.email, value: isDefault ? String(localized: "bots.google.defaultBadge", defaultValue: "Default") : nil,
              subtitle: line, navigates: true
            ) { [weak self] in self.map { $0.push(BotGoogleViewController(route: $0.route, account: account.email)) } }
          }))
    }
    sections.append(
      Section(rows: [
        .button(
          title: String(localized: "bots.google.bot.removeFrom", defaultValue: "Remove Google from \(bot.name)…"), destructive: true,
          enabled: route.online && !busy
        ) { [weak self] in self?.confirmRemove(bot) }
      ]))
    return sections
  }

  private func buildAccount(_ opened: GoogleStatus.Account) -> [Section] {
    navigationItem.subtitle = opened.email
    var sections: [Section] = []
    if opened.ended {
      sections.append(note(GoogleText.ended(opened, signsIn: signsIn, host: session.name)))
      addReconnect(opened, to: &sections)
    } else if opened != status?.used {
      addUses(opened, nil, to: &sections)
    }
    if (status?.accounts.count ?? 0) > 1, status?.defaultAccount != .unsupported, status?.defaultAccount != .account(opened.email) {
      sections.append(
        Section(rows: [
          .button(title: String(localized: "bots.google.setDefault", defaultValue: "Set as default"), enabled: route.online && !busy) {
            [weak self] in
            self?.run { page in
              try await page.session.api.setGoogleDefault(account: opened.email)
              await page.route.connectors.rereadGoogle()
              page.goBack()
            }
          }
        ]))
    }
    sections.append(
      Section(
        rows: [false, true].map { revoke in
          .button(
            title: revoke
              ? String(localized: "bots.google.disconnect.revoke", defaultValue: "Remove and revoke at Google")
              : String(localized: "bots.google.disconnect.removeFromHost", defaultValue: "Remove from \(session.name)"), destructive: true,
            enabled: route.online && !busy
          ) { [weak self] in self?.confirmDisconnect(opened.email, revoke: revoke) }
        }))
    return sections
  }

  /// `bot`: says who can use it under the group.
  private func addUses(_ account: GoogleStatus.Account, _ bot: Bot?, to sections: inout [Section]) {
    guard !account.uses.isEmpty else { return }
    var rows: [Styled] = account.uses.map { use in
      let words = GoogleText.use(use.key)
      let state = GoogleText.state(use.service, signsIn: signsIn, host: session.name)
      return (
        .value(icon: words.icon, title: words.label, value: use.service.ready ? state : nil, subtitle: use.service.ready ? nil : state),
        Decor(lines: 0, accessory: use.service.ready ? nil : fix(use.service, account.email))
      )
    }
    if signsIn, account.uses.contains(where: { $0.service.state == "needs-permission" }) {
      rows.append(
        outside(String(localized: "bots.google.fix.allowAgain", defaultValue: "Allow again"), enabled: route.online) { [weak self] in
          self?.signIn(GoogleSignInAsk(account: account.email))
        })
    }
    add(
      rows, header: String(localized: "bots.google.bot.uses", defaultValue: "What it can use"),
      footer: bot.map {
        String(
          localized: "bots.google.bot.whoNote",
          defaultValue: "Anyone who can ask \($0.name) can have it read and send your email, calendar and files.")
      }, to: &sections)
  }

  private func fix(_ service: GoogleStatus.Service, _ email: String) -> UIButton? {
    switch service.state {
    case "api-disabled":
      guard let page = service.turnOnPage else { return nil }
      return Self.rowButton(String(localized: "bots.google.fix.turnOn", defaultValue: "Turn on"), enabled: route.online) {
        if let url = ConnectorLink.googleConsole(page, account: email) { UIApplication.shared.open(url) }
      }
    case "blocked-by-admin":
      guard let client = status?.clientId else { return nil }
      return Self.rowButton(
        String(localized: "bots.google.fix.copyForAdmin", defaultValue: "Copy for your admin"), enabled: route.online
      ) {
        UIPasteboard.general.string = String(
          localized: "bots.google.adminRequest",
          defaultValue:
            "Please mark this Google app as Trusted in the Admin console (Security › API controls › Manage third-party app access): \(client)")
        Toast.shared.show(
          String(localized: "bots.google.copied", defaultValue: "Copied. Send it to your Google admin."))
      }
    case "error":
      return Self.rowButton(String(localized: "bots.google.fix.checkAgain", defaultValue: "Check again"), enabled: route.online) {
        [weak self] in self.map { page in Task { await page.route.connectors.rereadGoogle(check: true) } }
      }
    default: return nil
    }
  }

  private func addReconnect(_ account: GoogleStatus.Account, to sections: inout [Section]) {
    guard signsIn else { return }
    add(
      [
        outside(String(localized: "bots.google.reconnect", defaultValue: "Reconnect"), enabled: route.online) { [weak self] in
          self?.signIn(GoogleSignInAsk(account: account.email))
        }
      ], to: &sections)
  }

  private func actions(_ shown: GoogleStatus.Account?) -> [UIAction] {
    var actions: [UIAction] = []
    // A desktop too old to keep a default can't take a second account.
    if signsIn, status?.accounts.isEmpty == false, status?.defaultAccount != .unsupported {
      actions.append(
        menuAction(String(localized: "bots.google.addAccount", defaultValue: "Add another account"), .plus, enabled: route.online) {
          [weak self] in
          let choices = shown?.choices ?? []
          self?.signIn(GoogleSignInAsk(services: choices.isEmpty ? nil : choices))
        })
    }
    if status?.clientId != nil {
      actions.append(
        menuAction(String(localized: "bots.google.shareButton", defaultValue: "Share setup"), .share, enabled: route.online) {
          [weak self] in self?.shareSetup()
        })
    }
    return actions
  }

  private func signIn(_ ask: GoogleSignInAsk) {
    guard presentedViewController == nil else { return }
    present(Self.sheet(BotGoogleSetupViewController(route: route, signIn: ask)), animated: true)
  }

  private func run(_ work: @escaping (BotGoogleViewController) async throws -> Void) {
    call { _ in String(localized: "bots.errors.generic", defaultValue: "Something went wrong. Try again.") } _: { [weak self] in
      if let self { try await work(self) }
    }
  }

  /// The team's app file, through the share sheet.
  private func shareSetup() {
    let name = status?.exportFileName ?? GoogleStatus().exportFileName
    run { page in
      let text = try await page.session.api.exportGoogleClient()
      let file = FileManager.default.temporaryDirectory.appending(path: name)
      try Data(text.utf8).write(to: file, options: .completeFileProtection)
      let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
      sheet.popoverPresentationController?.barButtonItem = page.navigationItem.rightBarButtonItem
      sheet.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: file) }
      page.present(sheet, animated: true)
    }
  }

  private func confirmRemove(_ bot: Bot) {
    confirm(
      title: String(localized: "bots.google.bot.removeTitle", defaultValue: "Remove Google from \(bot.name)?"),
      message: String(
        localized: "bots.google.bot.removeNoteOnHost",
        defaultValue: "\(bot.name) can no longer use your Gmail, Calendar and Drive. Google stays connected on \(session.name)."),
      action: String(localized: "bots.google.bot.removeConfirm", defaultValue: "Remove"), at: tapped
    ) { [weak self] in
      self?.run { page in
        try await page.session.api.setBotGoogle(bot, on: false)
        await page.session.refresh()
        page.goBack()
      }
    }
  }

  private func confirmDisconnect(_ email: String, revoke: Bool) {
    let accounts = status?.accounts ?? []
    var note = revoke
      ? String(
        localized: "bots.google.disconnect.revokeNote",
        defaultValue: "Bots stop using this account here, and Google cancels Orca’s access everywhere it was allowed.")
      : accounts.count > 1
        ? String(localized: "bots.google.disconnect.removeOneNote", defaultValue: "Bots stop using this account here.")
        : String(
          localized: "bots.google.disconnect.removeNote",
          defaultValue: "Bots stop using this account here. Bot settings stay, so Connect Google turns it back on.")
    if status?.defaultAccount == .account(email), let next = accounts.first(where: { $0.email != email })?.email {
      note += " " + String(localized: "bots.google.disconnect.promotes", defaultValue: "\(next) becomes the default.")
    }
    confirm(
      title: String(localized: "bots.google.disconnect.title", defaultValue: "Disconnect \(email)?"), message: note,
      action: String(localized: "bots.google.disconnect.confirm", defaultValue: "Disconnect"), at: tapped
    ) { [weak self] in
      self?.run { page in
        try await page.session.api.disconnectGoogle(account: email, revoke: revoke)
        await page.route.connectors.rereadGoogle()
      }
    }
  }
}

/// Google's sign-in, alone or on the way to turning Google on for the bot
/// (connectors/MobileBotGoogleConnect.tsx, MobileBotGoogleSignIn.tsx).
final class BotGoogleSetupViewController: BotConnectorSetupController, UIDocumentPickerDelegate {
  /// Nil: turn Google on for the bot, signing in first when it must.
  private let ask: GoogleSignInAsk?
  /// Runs once this page has gone with Google on.
  private let onOn: () -> Void
  private var signing: GoogleSignInAsk?
  private var signedIn = false
  /// The status was read since this opened, not kept from another page.
  private var fresh = false
  private var started = false
  private var failed = false
  private var turnedOn = false
  private var pastedError: String?
  private var finishing = false
  private var hasText = false
  private let field = BotFieldCell(
    placeholder: String(localized: "bots.tools.signIn.pastePlaceholder", defaultValue: "Paste the address"),
    label: String(localized: "bots.tools.address", defaultValue: "Address"), code: true)

  /// The setup in the bot's chat this signs in for: its step is answered once Google is on, or left off.
  private var setup: GoogleSetupRun?

  convenience init(route: BotRoute, setup: GoogleSetupRun) {
    let services = setup.services.isEmpty ? ["gmail"] : setup.services.map(\.rawValue)
    self.init(route: route, signIn: GoogleSignInAsk(account: setup.account, services: services, currentApp: true))
    self.setup = setup
  }

  init(route: BotRoute, signIn ask: GoogleSignInAsk? = nil, onOn: @escaping () -> Void = {}) {
    self.ask = ask
    self.onOn = onOn
    super.init(route: route)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var trip: ConnectorTrip { route.connectors.trip }
  private var status: GoogleStatus? { route.connectors.google.value }

  override func viewDidLoad() {
    super.viewDidLoad()
    trip.show(.google)
    field.field.keyboardType = .URL
    field.onChange = { [weak self] text in
      guard let self else { return }
      let has = !text.trimmingCharacters(in: .whitespaces).isEmpty
      if has != self.hasText {
        self.hasText = has
        self.refresh()
      }
    }
    field.onReturn = { [weak self] in self?.sendAddress() }
    if let ask {
      signing = ask
      trip.start(ask)
    } else {
      check()
    }
  }

  override func left() {
    trip.leave(.google)
    if let setup, signedIn {
      let api = session.api
      let values = ["done", "connect"] + (turnedOn ? [] : ["google-off"])
      let continues = route.bot.map { bot in
        String(localized: "bots.google.continuesInChat", defaultValue: "Google’s setup continues in \(bot.name)’s chat.")
      }
      Task {
        do { _ = try await api.answerGoogleSetup(setup, card: "step", values: values, anyCopy: true) } catch {
          if let continues { Toast.shared.show(continues) }
        }
      }
    }
    guard turnedOn, let bot = route.bot else { return }
    Toast.shared.show(String(localized: "bots.google.isOn", defaultValue: "Google is on for \(bot.name)"))
    onOn()
  }

  private func check() {
    failed = false
    started = false
    fresh = false
    refresh()
    Task {
      await route.connectors.rereadGoogle()
      fresh = route.connectors.google.failure == nil
      failed = !fresh
      refresh()
    }
  }

  override func build(_ bot: Bot) -> [Section] {
    let state = trip.state(of: .google)
    if signing != nil {
      if case .linked = state {
        signing = nil
        signedIn = true
        if ask != nil, setup == nil {
          DispatchQueue.main.async { [weak self] in self?.finish() }
          return []
        }
        fresh = true
      } else {
        return buildSignIn(state)
      }
    }
    dismissSignIn()
    return buildConnect(bot)
  }

  // MARK: Turning it on

  private func buildConnect(_ bot: Bot) -> [Section] {
    title = String(localized: "bots.google.connect", defaultValue: "Connect Google")
    navigationItem.subtitle = nil
    let cancel: () -> Void = { [weak self] in self?.finish() }
    let host = status?.hostState
    let warning = GoogleText.warning(bot)
    if fresh, !started, !failed, route.online, let host {
      switch host {
      case .connected where warning == nil: started = true; later { $0.turnOn(bot) }
      case .signedOut, .ended:
        started = true
        let accounts = status?.accounts ?? []
        if session.status?.supports(HostCapability.googlePhoneSignIn) != true {
          later { $0.startInChat(atSignIn: true) }
        } else if !signedIn {
          // Only Google ended the sign-in: the one account signs in again.
          let ask = GoogleSignInAsk(account: accounts.count == 1 ? accounts[0].email : nil)
          later {
            $0.signing = ask
            $0.trip.start(ask)
          }
        } else {
          failed = true
        }
      default: break
      }
    }
    if failed {
      setBar(cancel: cancel)
      return [
        failed(String(localized: "bots.errors.generic", defaultValue: "Something went wrong. Try again.")) { [weak self] in
          self?.signedIn = false
          self?.check()
        }
      ]
    }
    if fresh, host == .connected, let warning {
      title = String(localized: "bots.google.turnOn.title", defaultValue: "Turn on Google for \(bot.name)?")
      setBar(
        cancel: cancel,
        primary: (String(localized: "bots.google.turnOn.confirm", defaultValue: "Turn on"), { [weak self] in self?.turnOn(bot) }), busy: busy)
      return [note(warning)]
    }
    guard fresh, host == .noApp else {
      setBar(cancel: cancel)
      return [checking(String(localized: "bots.google.checking", defaultValue: "Checking Google…"))]
    }
    setBar(
      cancel: cancel,
      primary: (
        String(localized: "bots.google.hostChoice.continue", defaultValue: "Continue"), { [weak self] in self?.startInChat(atSignIn: false) }
      ), busy: busy)
    return [
      note(
        String(
          localized: "bots.google.hostChoice.description",
          defaultValue: "Choose how \(bot.name) signs in to your Gmail, Calendar and Drive.")),
      Section(rows: [
        .check(
          title: String(localized: "bots.google.hostChoice.self", defaultValue: "Self hosted"),
          subtitle: String(localized: "bots.google.hostChoice.selfNote", defaultValue: "Your own Google app."), checked: true) {},
        .value(
          title: String(localized: "bots.google.hostChoice.orca", defaultValue: "Orca hosted"),
          value: String(localized: "bots.google.hostChoice.soon", defaultValue: "Soon"),
          subtitle: String(localized: "bots.google.hostChoice.orcaNote", defaultValue: "Sign in with Google."), enabled: false),
      ]),
      Section(rows: [
        .value(
          icon: .fileUp, title: String(localized: "bots.google.importFromTeam", defaultValue: "Import a setup file from your team"),
          enabled: route.online && !busy
        ) { [weak self] in self?.pickFile() }
      ]),
    ]
  }

  private func later(_ run: @escaping (BotGoogleSetupViewController) -> Void) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      run(self)
      self.refresh()
    }
  }

  private func attempt(_ run: @escaping () async throws -> Void) {
    guard !busy else { return }
    busy = true
    refresh()
    Task {
      do { try await run() } catch {
        failed = true
        Toast.shared.show(String(localized: "bots.errors.generic", defaultValue: "Something went wrong. Try again."), kind: .error)
      }
      busy = false
      refresh()
    }
  }

  private func turnOn(_ bot: Bot) {
    attempt { [weak self] in
      guard let self else { return }
      try await self.session.api.setBotGoogle(bot, on: true)
      await self.session.refresh()
      self.turnedOn = true
      self.finish()
    }
  }

  /// The setup carries on in the bot's chat, where its cards are.
  private func startInChat(atSignIn: Bool) {
    attempt { [weak self] in
      guard let self else { return }
      try await self.session.api.startGoogleSetup(botId: self.route.botId, atSignIn: atSignIn)
      let presenter = self.presentingViewController
      let navigation = presenter as? UINavigationController
        ?? (presenter as? UITabBarController)?.selectedViewController as? UINavigationController ?? presenter?.navigationController
      self.finish { [route = self.route] in route.ask("", from: navigation) }
    }
  }

  private func pickFile() {
    // SwiftUI's importer and an open-in-place picker fail in a self-signed app, so the file is copied in.
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json, .data], asCopy: true)
    picker.delegate = self
    present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let url = urls.first else { return }
    let data = try? Data(contentsOf: url)
    try? FileManager.default.removeItem(at: url)
    busy = true
    refresh()
    Task {
      do {
        try await session.api.importGoogleClient(file: data.map { String(decoding: $0, as: UTF8.self) } ?? "")
        busy = false
        check()
      } catch {
        busy = false
        let code = (error as? RPCError)?.data?["hostCopy"]?["code"]?.stringValue
        Toast.shared.show(
          GoogleText.code(code)
            ?? String(localized: "bots.google.file.notAFile", defaultValue: "That file isn’t a Google app file. Try another."), kind: .error)
        refresh()
      }
    }
  }

  // MARK: Signing in

  private func buildSignIn(_ state: ConnectorTrip.State) -> [Section] {
    let close: () -> Void = { [weak self] in self?.finish() }
    if case .waiting(_, _, let here?) = state { return buildPaste(here, close) }
    finishing = false
    pastedError = nil
    title = String(localized: "bots.google.signIn", defaultValue: "Sign in to Google")
    if let name = route.bot?.name { navigationItem.subtitle = String(localized: "bots.setup.for", defaultValue: "for \(name)") }
    var sections: [Section] = []
    if case .waiting = state {
      setBar(cancel: close)
      addHandoff(.google, message: String(localized: "bots.google.handoff", defaultValue: "Pick your account and choose Allow."),
        stuck: setup.flatMap { setup in
          setup.kind == "work" ? nil
            : String(
              localized: "bots.google.signInWarning",
              defaultValue:
                "Google will show a warning because this app is yours and brand new. Choose Advanced, then Go to Orca, and tick every box on the next screen.")
        }, to: &sections)
      return sections
    }
    dismissSignIn()
    setBar()
    var error: String?
    if case .failed(let failure) = state { error = GoogleText.signInError(failure, session: session) }
    add(
      [
        marked(.value(title: "Google", subtitle: signing?.account), "google"),
        outside(
          error == nil
            ? String(localized: "bots.google.signIn", defaultValue: "Sign in to Google")
            : String(localized: "bots.linear.setup.retry", defaultValue: "Try again"), enabled: route.online
        ) { [weak self] in self.map { page in page.signing.map(page.trip.start) } },
      ],
      footer: error == nil ? String(localized: "bots.connect.opensOnHost", defaultValue: "Opens in Orca’s browser on \(session.name).") : nil,
      to: &sections)
    if let error { sections.append(errorSection(error)) }
    return sections
  }

  /// The page is in this phone's browser: the address it ends on is pasted back.
  private func buildPaste(_ page: URL, _ close: @escaping () -> Void) -> [Section] {
    title = String(localized: "bots.tools.signIn.title", defaultValue: "Sign in to \("Google")")
    navigationItem.subtitle = nil
    setBar(
      cancel: close,
      primary: (String(localized: "bots.tools.signIn.finish", defaultValue: "Finish"), { [weak self] in self?.sendAddress() }), busy: finishing,
      enabled: hasText)
    field.field.isEnabled = !finishing
    let steps = [
      (
        String(localized: "bots.tools.signIn.action", defaultValue: "Sign in"),
        String(localized: "bots.tools.signIn.step1Detail", defaultValue: "Sign in to \("Google") and allow access.")
      ),
      (
        String(localized: "bots.tools.signIn.step2", defaultValue: "Copy the address"),
        String(
          localized: "bots.tools.signIn.step2Detail", defaultValue: "The last page won’t load. That’s expected. Copy its address.")
      ),
      (
        String(localized: "bots.tools.signIn.step3", defaultValue: "Paste it here"),
        String(localized: "bots.tools.signIn.step3Detail", defaultValue: "Orca finishes the sign-in on \(session.name).")
      ),
    ]
    var sections = [
      Section(
        rows: steps.enumerated().map { index, step in
          .custom(StepCell(number: index + 1, done: index < 2 && hasText, title: step.0, detail: step.1))
        }),
      Section(rows: [
        .button(title: String(localized: "bots.tools.signIn.openAgain", defaultValue: "Open page again")) { UIApplication.shared.open(page) }
      ]),
      Section(
        rows: [.custom(field)]
          + (finishing ? [.spinner(String(localized: "bots.tools.face.finishing", defaultValue: "Finishing sign-in…"))] : [])),
    ]
    if let pastedError { sections.append(errorSection(pastedError)) }
    return sections
  }

  private func sendAddress() {
    let address = field.trimmed
    guard !address.isEmpty, !finishing, route.online else { return }
    finishing = true
    pastedError = nil
    refresh()
    Task {
      // The trip's own wait ends the page once the desktop signed in; a refused address spends nothing.
      do { try await trip.paste(address) } catch {
        finishing = false
        let refusal = error as? RPCError
        pastedError = GoogleText.code(refusal?.data?["hostCopy"]?["code"]?.stringValue) ?? ToolText.error(error, session: session)
        refresh()
      }
    }
  }
}
