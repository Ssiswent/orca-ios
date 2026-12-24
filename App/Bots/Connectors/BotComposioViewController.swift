import OrcaCore
import UIKit

@MainActor
private func composioError(_ error: Error, _ session: HostSession) -> String { ToolText.error(error, session: session) }

/// One app a bot reaches through Composio (connectors/MobileBotComposioApp.tsx).
final class BotComposioAppViewController: BotConnectorPageController {
  private let app: String
  private let label: String?

  init(route: BotRoute, app: String, label: String?) {
    self.app = app
    self.label = label
    super.init(route: route)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.subtitle = ConnectorText.viaComposio
    route.connectors.open()
  }

  override func build(_ bot: Bot) -> [Section] {
    let facts = route.connectors.composio
    guard let connection = facts.signIns.first(where: { $0.app == app && $0.label == label }) else {
      if facts.key != nil, !busy { goBackSoon() }
      return []
    }
    title = connection.name
    let state: String
    if connection.active {
      state = connection.label.map { String(localized: "bots.composio.connectedAs", defaultValue: "Connected as \($0)") }
        ?? String(localized: "bots.composio.connected", defaultValue: "Connected")
    } else {
      state = connection.label.map {
        String(localized: "bots.composio.signInAgainAs", defaultValue: "Needs you to sign in again · \($0)")
      } ?? String(localized: "bots.composio.signInAgain", defaultValue: "Needs you to sign in again")
    }
    var sections: [Section] = []
    add(
      [
        (.value(icon: .blocks, title: state), Decor(image: AppLogos.shared.image(app))),
        (
          .value(
            title: String(localized: "bots.composio.people", defaultValue: "People"),
            subtitle: String(localized: "bots.composio.peopleNote", defaultValue: "Anyone who can ask \(bot.name) can use it")), nil
        ),
        (
          .value(
            title: String(localized: "bots.composio.signInLabel", defaultValue: "Sign-in"),
            value: String(localized: "bots.composio.signInHeld", defaultValue: "Held by Composio")), nil
        ),
      ], to: &sections)
    add(
      [
        outside(
          String(localized: "bots.composio.signInAgainMenu", defaultValue: "Sign in again"), enabled: route.online && !busy
        ) { [weak self] in self?.signInAgain() }
      ], to: &sections)
    if let id = connection.id {
      sections.append(
        Section(rows: [
          .button(
            title: String(localized: "bots.composio.disconnectNamed", defaultValue: "Disconnect \(connection.name)"), destructive: true,
            enabled: route.online && !busy
          ) { [weak self] in self?.confirmDisconnect(id, connection.name, bot) }
        ]))
    }
    return sections
  }

  private func signInAgain() {
    call { [session] in composioError($0, session) } _: { [weak self] in
      guard let self else { return }
      let url = try await self.session.api.connectComposio(botId: self.route.botId, app: self.app)
      self.openLink(url)
      await self.route.connectors.rereadComposio()
    }
  }

  private func confirmDisconnect(_ id: String, _ name: String, _ bot: Bot) {
    confirm(
      title: String(localized: "bots.composio.disconnectTitle", defaultValue: "Disconnect \(name)?"),
      message: String(
        localized: "bots.composio.disconnectNote",
        defaultValue: "\(bot.name) can no longer use \(name). You can connect it again any time."),
      action: String(localized: "bots.composio.disconnect", defaultValue: "Disconnect"), at: tapped
    ) { [weak self, session] in
      self?.call { composioError($0, session) } _: { [weak self] in
        guard let self else { return }
        try await self.session.api.disconnectComposio(botId: self.route.botId, accountId: id)
        await self.route.connectors.rereadComposio()
        self.goBack()
      }
    }
  }
}

/// The desktop's Composio key: asked before an app's sign-in, or alone to replace a refused one
/// (MobileBotComposioKey).
final class BotComposioKeyViewController: BotConnectorSetupController {
  private let onSaved: () -> Void
  private var saved = false
  private var error: String?
  private let field = BotFieldCell(
    placeholder: String(localized: "bots.composio.key.placeholder", defaultValue: "Paste your key"),
    label: String(localized: "bots.composio.key.label", defaultValue: "Composio API key"), code: true, secure: true)

  /// `onSaved` runs once this page has gone, when Composio took the key.
  init(route: BotRoute, onSaved: @escaping () -> Void = {}) {
    self.onSaved = onSaved
    super.init(route: route)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.subtitle = String(localized: "bots.apps.composio.once", defaultValue: "Once, for all your bots")
    field.onChange = { [weak self] _ in self?.bar() }
    field.onReturn = { [weak self] in self?.saveKey() }
    field.setButton(String(localized: "bots.slack.token.paste", defaultValue: "Paste")) { [weak self] in
      if let text = UIPasteboard.general.string { self?.field.text = text.trimmingCharacters(in: .whitespacesAndNewlines) }
      self?.bar()
    }
  }

  override func left() { if saved { onSaved() } }

  private func bar() {
    setBar(
      cancel: { [weak self] in self?.finish() },
      primary: (String(localized: "common.save", defaultValue: "Save"), { [weak self] in self?.saveKey() }), busy: busy,
      enabled: !field.trimmed.isEmpty)
  }

  override func build(_ bot: Bot) -> [Section] {
    let rejected = route.connectors.composio.key == "rejected"
    title = rejected
      ? String(localized: "chat.botCards.composio.replaceKey", defaultValue: "Replace key")
      : String(localized: "bots.apps.composio.connectTitle", defaultValue: "Connect Composio")
    bar()
    field.field.isEnabled = !busy
    var sections: [Section] = []
    if rejected {
      sections.append(
        note(
          String(
            localized: "chat.botCards.composio.keyRejectedNote",
            defaultValue: "Composio no longer accepts the saved key. Make a new one in Composio under Settings, API Keys.")))
    }
    add(
      [
        outside(String(localized: "bots.composio.key.getKey", defaultValue: "Get a key")) { [weak self] in
          self?.openLink(ComposioApp.keysPage)
        }
      ], to: &sections)
    sections.append(
      Section(
        footer: String(
          localized: "bots.apps.composio.keyOnHost", defaultValue: "Stored on \(session.name); bots never see it."), rows: [.custom(field)]))
    if let error { sections.append(errorSection(error)) }
    return sections
  }

  private func saveKey() {
    let key = field.trimmed
    guard !key.isEmpty, !busy, route.online else { return }
    busy = true
    error = nil
    refresh()
    Task {
      do {
        try await session.api.setComposioKey(key)
        await route.connectors.rereadComposio()
        saved = true
        finish()
      } catch {
        busy = false
        self.error = composioError(error, session)
        refresh()
      }
    }
  }
}

/// Signs one Composio app in for the bot (MobileBotComposioConnect); the key comes first, on its own page.
final class BotComposioConnectViewController: BotConnectorSetupController {
  private let app: ComposioApp
  private var asked = false
  private var own = false
  private var error: String?
  /// The page that opened; with neither a wait nor a sign-in on the desktop since, it was turned down.
  private var opened: String?
  private var done = false
  private var polling: Task<Void, Never>?

  init(route: BotRoute, app: ComposioApp) {
    self.app = app
    super.init(route: route)
    title = app.name
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func left() {
    polling?.cancel()
    guard done, let bot = route.bot else { return }
    Toast.shared.show(String(localized: "bots.composio.added", defaultValue: "\(bot.name) can now use \(app.name)"))
  }

  private var facts: ComposioFacts { route.connectors.composio }

  override func build(_ bot: Bot) -> [Section] {
    setBar()
    let pending = facts.pending[app.slug]
    let connected = facts.connections.contains { $0.app == app.slug && $0.active }
    if connected, !busy, !done, opened != nil || pending == nil {
      done = true
      DispatchQueue.main.async { [weak self] in self?.finish() }
    } else if !asked, pending == nil, !connected {
      asked = true
      DispatchQueue.main.async { [weak self] in self?.connect() }
    }
    var sections: [Section] = []
    let mark = AppLogos.shared.image(app.slug)
    if own {
      add(
        [
          (
            .value(
              icon: .blocks,
              title: String(
                localized: "chat.botCards.composio.setUpTitle", defaultValue: "\(app.name) needs a one-time setup in Composio"),
              subtitle: String(
                localized: "chat.botCards.composio.setUpAuthConfig",
                defaultValue: "In Composio, open Auth Configs, add one for \(app.name), and paste your developer app’s keys.")),
            Decor(image: mark, lines: 0)
          ),
          outside(String(localized: "chat.botCards.composio.openAuthConfigs", defaultValue: "Open Auth Configs")) { [weak self] in
            self?.openLink(ComposioApp.authConfigsPage)
          },
          (
            .button(
              title: String(localized: "chat.botCards.composio.checkAgain", defaultValue: "Check again"), enabled: route.online && !busy
            ) { [weak self] in self?.connect() }, nil
          ),
        ], to: &sections)
      return sections
    }
    let ended = opened != nil && pending == nil && !connected && !busy
    let failure = error
      ?? (ended
        ? String(localized: "bots.composio.signInEnded", defaultValue: "The sign-in was turned down, failed, or took too long.") : nil)
    if let failure {
      add(
        [
          (
            .value(
              icon: .blocks, title: String(localized: "bots.apps.couldNotSignIn", defaultValue: "Couldn’t sign in to \(app.name)"),
              subtitle: failure), Decor(image: mark, lines: 0)
          ),
          (
            .button(title: String(localized: "bots.composio.tryAgain", defaultValue: "Try again"), enabled: route.online && !busy) {
              [weak self] in self?.connect()
            }, nil
          ),
        ], to: &sections)
      return sections
    }
    var rows: [Styled] = [
      (
        .value(
          icon: .blocks, title: String(localized: "bots.apps.signingIn", defaultValue: "Signing in"),
          subtitle: String(localized: "bots.composio.signInOnComposio", defaultValue: "Sign in to \(app.name) on Composio’s page.")),
        Decor(image: mark, lines: 0)
      ),
      (
        .spinner(
          String(
            localized: "chat.botCards.composio.connecting", defaultValue: "Waiting for you to finish signing in, in your browser")), nil
      ),
    ]
    if let page = pending ?? opened {
      rows.append(
        outside(String(localized: "bots.apps.openPageAgain", defaultValue: "Open page again")) { [weak self] in self?.openLink(page) })
    }
    add(
      rows,
      footer: String(
        localized: "bots.apps.closeKeepsSigningIn", defaultValue: "Sign-in continues in your browser if you close this."), to: &sections)
    return sections
  }

  /// Asks how the app signs in, then adds it or opens its page in this phone's browser.
  private func connect() {
    guard !busy else { return }
    busy = true
    error = nil
    opened = nil
    refresh()
    Task {
      do {
        let how = try await session.api.composioSignIn(botId: route.botId, app: app.slug)
        own = how == "own"
        if how == "none" {
          try await session.api.addComposio(botId: route.botId)
          await route.connectors.rereadComposio()
          done = true
          return finish()
        }
        if how != "own" {
          let url = try await session.api.connectComposio(botId: route.botId, app: app.slug)
          await route.connectors.rereadComposio()
          openLink(url)
          opened = url
          poll()
        }
      } catch {
        self.error = composioError(error, session)
      }
      busy = false
      refresh()
    }
  }

  private func poll() {
    polling?.cancel()
    polling = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(4))
        guard let self, !Task.isCancelled else { return }
        await self.route.connectors.rereadComposio()
      }
    }
  }
}
