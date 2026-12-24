import OrcaCore
import UIKit

/// Reads the hooks again while one of their pages shows, for a call only the cloud knows of.
@MainActor
private final class WebhookTick {
  private var timer: Timer?

  func start(_ read: @escaping @MainActor () -> Void) {
    timer?.invalidate()
    timer = .scheduledTimer(withTimeInterval: 30, repeats: true) { _ in MainActor.assumeIsolated { read() } }
  }

  func stop() { timer?.invalidate() }

  isolated deinit { timer?.invalidate() }
}

/// The bot's webhooks (webhooks/MobileBotWebhooks.tsx).
final class BotWebhooksViewController: BotConnectorPageController {
  private let tick = WebhookTick()

  override func viewDidLoad() {
    super.viewDidLoad()
    title = ConnectorText.webhooks
    route.connectors.open()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    tick.start { [weak self] in self?.route.connectors.readHooks() }
    // A made secret the owner left before it arrived shows until they are done with it.
    if let hook = route.connectors.hooks?.first(where: { WebhookSecrets.shared.made($0.id) != nil }), presentedViewController == nil {
      present(Self.sheet(BotWebhookSecretViewController(route: route, hookId: hook.id), swipes: false), animated: true)
    }
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    tick.stop()
  }

  override func build(_ bot: Bot) -> [Section] {
    guard let hooks = route.connectors.hooks else { return [Section(rows: [.spinner(String(localized: "common.loading", defaultValue: "Loading…"))])] }
    if hooks.isEmpty { goBackSoon() }
    var rows: [Row] = hooks.map { hook in
      .value(
        title: hook.automation, value: WebhookText.state(hook),
        subtitle: "\(WebhookText.results(hook.resultsTo)) · \(WebhookText.lastCall(hook.lastCall?.at))", navigates: true
      ) { [weak self] in self.map { $0.push(BotWebhookViewController(route: $0.route, hookId: hook.id)) } }
    }
    rows.append(
      .value(icon: .plus, title: String(localized: "bots.webhooks.addInChat", defaultValue: "Add in chat")) { [weak self] in
        self.map {
          $0.route.ask(String(localized: "bots.webhooks.setUpDraft", defaultValue: "Set up a webhook that "), from: $0.navigationController)
        }
      })
    return [Section(rows: rows)]
  }
}

/// A hook's page: what the desktop can do with it now, and its calls (webhooks/MobileBotWebhookDetail.tsx).
final class BotWebhookViewController: BotConnectorPageController {
  private static let shownCalls = 5
  private let hookId: String
  private var calls: [WebhookCall]?
  private var callsProblem: WebhookProblem?
  private var showAll = false
  private var reads = -1
  private let tick = WebhookTick()

  init(route: BotRoute, hookId: String) {
    self.hookId = hookId
    super.init(route: route)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var hook: Webhook? { route.connectors.hooks?.first { $0.id == hookId } }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    tick.start { [weak self] in self?.reread() }
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    tick.stop()
  }

  private func reread() {
    route.connectors.readHooks()
    readCalls()
  }

  private func readCalls() {
    guard route.online else { return }
    Task {
      do {
        calls = try await session.api.webhookCalls(hookId)
        callsProblem = nil
      } catch { callsProblem = WebhookProblem(error) }
      refresh()
    }
  }

  override func build(_ bot: Bot) -> [Section] {
    guard let hook else {
      if route.connectors.hooks != nil { goBackSoon() }
      return []
    }
    if reads != route.reads {
      reads = route.reads
      readCalls()
    }
    title = hook.automation
    navigationItem.subtitle = WebhookText.status(hook)
    let problem = route.connectors.hooksProblem
    let ready = route.online && problem == nil && hook.hostOnline
    let paused = hook.state == .paused
    let pause = paused
      ? String(localized: "bots.webhooks.resume", defaultValue: "Resume") : String(localized: "bots.webhooks.pause", defaultValue: "Pause")
    setMenu(hook.automation, actions(hook, pause: pause, ready: ready))

    var sections: [Section] = []
    if hook.hostNeedsUpdate || problem == .hostNeedsUpdate {
      sections.append(
        Section(rows: [
          .status(
            icon: .circleArrowUp, color: Palette.agentQuestion,
            title: String(localized: "bots.list.updateOrcaOn", defaultValue: "Update Orca on \(session.name)"),
            detail: String(localized: "bots.webhooks.needsNewerOrca", defaultValue: "Webhooks need a newer version."))
        ]))
    } else if let problem {
      sections.append(note(WebhookText.problem(problem, bot: bot.name, session: session)))
    } else if !hook.hostOnline {
      sections.append(note(WebhookText.hostOffline(bot.name)))
    }
    if hook.state == .orphaned {
      sections.append(
        note(
          String(
            localized: "bots.webhooks.orphanedNote",
            defaultValue: "\(bot.name)’s Orca no longer lists this automation, so calls aren’t run.")))
    }
    var rows: [Styled] = [
      (
        .value(title: String(localized: "bots.webhooks.url", defaultValue: "URL"), subtitle: "\(hook.url)/••••••••"),
        Decor(
          lines: 2, code: true,
          accessory: Self.rowButton(
            String(localized: "bots.webhooks.copy", defaultValue: "Copy"), enabled: ready && !busy,
            label: String(localized: "bots.webhooks.copyUrl", defaultValue: "Copy URL")
          ) { [weak self] in self?.copyAddress(hook) })
      ),
      (
        .value(title: String(localized: "bots.webhooks.checksLabel", defaultValue: "Checks"), subtitle: WebhookText.checks(hook.sender)),
        Decor(lines: 0)
      ),
      (.value(title: String(localized: "bots.webhooks.starts", defaultValue: "Starts"), subtitle: WebhookText.starts(hook)), Decor(lines: 0)),
      (
        .value(title: String(localized: "bots.webhooks.onlyWhen", defaultValue: "Only when"), subtitle: WebhookText.onlyWhen(hook)),
        Decor(
          lines: 4,
          accessory: Self.rowButton(String(localized: "bots.webhooks.editInChat", defaultValue: "Edit in chat")) { [weak self] in
            self.map {
              $0.route.ask(
                String(localized: "bots.webhooks.editDraft", defaultValue: "Change when “\(hook.automation)” runs: "),
                from: $0.navigationController)
            }
          })
      ),
    ]
    if !hook.quotes.isEmpty {
      rows.append(
        (
          .value(title: String(localized: "bots.webhooks.quotes", defaultValue: "Quotes"), subtitle: hook.quotes.joined(separator: ", ")),
          Decor(lines: 0, code: true)
        ))
    }
    add(rows, to: &sections)
    if paused {
      sections.append(
        Section(rows: [.button(title: pause, enabled: ready && !busy) { [weak self] in self?.setPaused(false) }]))
    }
    addCalls(hook, bot, to: &sections)
    return sections
  }

  private func addCalls(_ hook: Webhook, _ bot: Bot, to sections: inout [Section]) {
    let header = String(localized: "bots.webhooks.recentCalls", defaultValue: "Recent calls")
    guard let calls else {
      if let callsProblem {
        sections.append(Section(header: header, footer: WebhookText.problem(callsProblem, bot: bot.name, session: session), rows: []))
      }
      return
    }
    guard !calls.isEmpty else {
      return sections.append(
        Section(header: header, footer: String(localized: "bots.webhooks.noCalls", defaultValue: "No calls yet."), rows: []))
    }
    let shown = showAll ? calls : Array(calls.prefix(Self.shownCalls))
    var rows: [Row] = shown.map { call in
      let line = WebhookText.call(call, bot: bot.name, resultsTo: hook.resultsTo)
      return .value(
        title: line.label,
        value: Date(timeIntervalSince1970: call.at / 1000).formatted(date: .omitted, time: .shortened),
        subtitle: line.detail.isEmpty ? nil : line.detail)
    }
    if calls.count > Self.shownCalls {
      rows.append(
        .button(
          title: showAll
            ? String(localized: "bots.webhooks.showFewer", defaultValue: "Show fewer")
            : String(localized: "bots.webhooks.showAll", defaultValue: "Show all")
        ) { [weak self] in
          self?.showAll.toggle()
          self?.refresh()
        })
    }
    sections.append(Section(header: header, rows: rows))
  }

  private func actions(_ hook: Webhook, pause: String, ready: Bool) -> [UIAction] {
    let sample = menuAction(
      String(localized: "bots.webhooks.sample.send", defaultValue: "Send a sample call"), .send, enabled: ready && !busy && hook.state == .live
    ) { [weak self] in
      self?.act(String(localized: "bots.webhooks.sample.sent", defaultValue: "Sample call sent")) { try await $0.sampleWebhook(hook.id) }
    }
    sample.subtitle = String(localized: "bots.webhooks.sample.note", defaultValue: "A sample starts a real run.")
    let delete = menuAction(String(localized: "bots.webhooks.delete.open", defaultValue: "Delete hook…"), .trash2, enabled: ready && !busy) {
      [weak self] in self?.confirmDelete(hook)
    }
    delete.attributes.insert(.destructive)
    return [
      sample,
      menuAction(pause, hook.state == .paused ? .play : .pause, enabled: ready && !busy && hook.state != .orphaned) { [weak self] in
        self?.setPaused(hook.state != .paused)
      },
      menuAction(String(localized: "bots.webhooks.rotate.open", defaultValue: "Rotate key…"), .refreshCw, enabled: ready) { [weak self] in
        self.map { page in
          page.present(
            Self.sheet(BotWebhookRotateViewController(route: page.route, hookId: hook.id) { page.reread() }), animated: true)
        }
      },
      menuAction(
        hook.sender == nil
          ? String(localized: "bots.webhooks.secret.add", defaultValue: "Add signing secret…")
          : String(localized: "bots.webhooks.secret.changeOpen", defaultValue: "Change signing secret…"), .keyRound, enabled: ready
      ) { [weak self] in
        self.map { $0.present(Self.sheet(BotWebhookSecretViewController(route: $0.route, hookId: hook.id), swipes: false), animated: true) }
      },
      delete,
    ]
  }

  private func words(_ error: Error) -> String {
    WebhookText.problem(WebhookProblem(error), bot: route.bot?.name ?? "", session: session)
  }

  private func act(_ done: String, _ run: @escaping (HostAPI) async throws -> Void) {
    call { [weak self] in self?.words($0) ?? "" } _: { [weak self] in
      guard let self else { return }
      try await run(self.session.api)
      Toast.shared.show(done)
      self.reread()
    }
  }

  private func setPaused(_ paused: Bool) {
    act(
      paused
        ? String(localized: "bots.webhooks.paused", defaultValue: "Webhook paused")
        : String(localized: "bots.webhooks.resumed", defaultValue: "Webhook resumed")
    ) { [hookId] in try await $0.pauseWebhook(hookId, paused) }
  }

  /// The address shown is masked: the one with its key is fetched and copied, never shown.
  private func copyAddress(_ hook: Webhook) {
    call { [weak self] in self?.words($0) ?? "" } _: { [weak self] in
      guard let self else { return }
      let address = try await self.session.api.webhookAddress(hook.id)
      // The key was changed, or the page left, while the desktop answered.
      guard self.view.window != nil, self.hook?.keyGeneration == hook.keyGeneration else { return }
      UIPasteboard.general.string = address
      Toast.shared.show(String(localized: "bots.webhooks.copiedUrl", defaultValue: "URL copied"))
    }
  }

  private func confirmDelete(_ hook: Webhook) {
    let both = hook.deletesAutomation
    let sheet = UIAlertController(
      title: both
        ? String(
          localized: "bots.webhooks.delete.withAutomation.title", defaultValue: "Delete “\(hook.automation)” and its webhook?")
        : String(localized: "bots.webhooks.delete.title", defaultValue: "Delete the webhook for “\(hook.automation)”?"),
      message: both
        ? String(
          localized: "bots.webhooks.delete.withAutomation.note",
          defaultValue:
            "Nothing else starts this automation, so it's deleted with its run history. The webhook's URL stops working, and calls still waiting are cancelled."
        )
        : String(
          localized: "bots.webhooks.delete.note",
          defaultValue: "Its URL stops working, and calls still waiting are cancelled. A new webhook gets a new URL."),
      preferredStyle: .actionSheet)
    sheet.addAction(
      UIAlertAction(
        title: both
          ? String(localized: "bots.webhooks.delete.withAutomation.confirm", defaultValue: "Delete both")
          : String(localized: "bots.webhooks.delete.confirm", defaultValue: "Delete webhook"), style: .destructive
      ) { [weak self] _ in
        self?.act(String(localized: "bots.webhooks.delete.done", defaultValue: "Webhook deleted")) { try await $0.deleteWebhook(hook.id) }
      })
    sheet.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    sheet.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
    present(sheet, animated: true)
  }
}

/// Rotate key…: a new key, with the old one kept a while or stopped now (webhooks/MobileBotWebhookKeyPages.tsx).
final class BotWebhookRotateViewController: BotConnectorSetupController {
  private let hookId: String
  private let onRotated: () -> Void
  private var stopNow = false

  init(route: BotRoute, hookId: String, onRotated: @escaping () -> Void) {
    self.hookId = hookId
    self.onRotated = onRotated
    super.init(route: route)
    title = String(localized: "bots.webhooks.rotate.confirm", defaultValue: "Rotate key")
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func build(_ bot: Bot) -> [Section] {
    navigationItem.subtitle = nil
    setBar(
      cancel: { [weak self] in self?.finish() },
      primary: (String(localized: "bots.webhooks.rotate.action", defaultValue: "Rotate"), { [weak self] in self?.rotate() }), busy: busy)
    let pending = route.connectors.hooks?.first { $0.id == hookId }?.pendingCalls ?? 0
    func row(_ title: String, _ detail: String, _ stops: Bool) -> Row {
      .check(title: title, subtitle: detail, checked: stopNow == stops, enabled: !busy) { [weak self] in
        self?.stopNow = stops
        self?.refresh()
      }
    }
    return [
      Section(
        footer: String(
          localized: "bots.webhooks.rotate.note", defaultValue: "The URL gets a new key. Update every sender with it."),
        rows: [
          row(
            String(localized: "bots.webhooks.rotate.overlap", defaultValue: "Keep the old key working for 24 hours"),
            String(localized: "bots.webhooks.rotate.overlapNote", defaultValue: "Senders keep working while you update them."), false),
          row(
            String(localized: "bots.webhooks.rotate.stop", defaultValue: "Stop the old key now"),
            pending > 0
              ? String(
                localized: "bots.webhooks.rotate.stopCancels",
                defaultValue: "For a leaked key. \(pending) waiting calls it let in are cancelled.")
              : String(localized: "bots.webhooks.rotate.stopNote", defaultValue: "For a leaked key."), true),
        ])
    ]
  }

  private func rotate() {
    call { [route] in WebhookText.problem(WebhookProblem($0), bot: route.bot?.name ?? "", session: route.session) } _: { [weak self] in
      guard let self else { return }
      try await self.session.api.rotateWebhook(self.hookId, stopNow: self.stopNow)
      Toast.shared.show(
        String(localized: "bots.webhooks.rotate.done", defaultValue: "Key rotated. Copy the new URL."))
      self.finish(self.onRotated)
    }
  }
}

/// A save under way, then the secret it made until its owner is done with it: both outlive the page, so leaving
/// neither loses the secret nor starts a second one.
@MainActor
final class WebhookSecrets {
  static let shared = WebhookSecrets()
  struct Made {
    var sender: Webhook.Sender
    var secret: String
  }
  private enum Save { case saving, made(Made) }
  private var saves: [String: Save] = [:]

  func saving(_ id: String) -> Bool { if case .saving? = saves[id] { true } else { false } }
  func made(_ id: String) -> Made? { if case .made(let made)? = saves[id] { made } else { nil } }
  func begin(_ id: String) { saves[id] = .saving }
  func end(_ id: String, _ made: Made?) { saves[id] = made.map(Save.made) }
}

/// Adds or changes the signing secret: the sender, then its own secret or one Orca makes.
final class BotWebhookSecretViewController: BotConnectorSetupController {
  private let hookId: String
  private var sender = Webhook.Sender.standard
  private var pastes = false
  private lazy var field = makeField()

  init(route: BotRoute, hookId: String) {
    self.hookId = hookId
    super.init(route: route)
    if let sender = route.connectors.hooks?.first(where: { $0.id == hookId })?.sender { self.sender = sender }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var generates: Bool { sender.generates && !(sender.pastes && pastes) }

  private func makeField() -> BotFieldCell {
    let label = String(localized: "bots.webhooks.secret.paste", defaultValue: "\(sender.name) secret")
    let cell = BotFieldCell(placeholder: label, label: label, code: true, secure: true)
    cell.onChange = { [weak self] _ in self?.bar() }
    return cell
  }

  private func bar() {
    let secrets = WebhookSecrets.shared
    if secrets.made(hookId) != nil {
      let done: () -> Void = { [weak self] in
        guard let self else { return }
        secrets.end(self.hookId, nil)
        self.finish()
      }
      return setBar(cancel: done, primary: (String(localized: "bots.webhooks.secret.done", defaultValue: "Done"), done))
    }
    setBar(
      cancel: { [weak self] in self?.finish() },
      primary: (
        generates
          ? String(localized: "bots.webhooks.secret.create", defaultValue: "Create")
          : String(localized: "bots.webhooks.secret.save", defaultValue: "Save"), { [weak self] in self?.saveSecret() }
      ), busy: secrets.saving(hookId), enabled: generates || !field.trimmed.isEmpty)
  }

  override func build(_ bot: Bot) -> [Section] {
    navigationItem.subtitle = nil
    bar()
    var sections: [Section] = []
    if let made = WebhookSecrets.shared.made(hookId) {
      title = String(localized: "bots.webhooks.secret.generatedTitle", defaultValue: "Signing secret ready")
      add(
        [
          (
            .value(title: String(localized: "bots.webhooks.secret.title", defaultValue: "Signing secret"), subtitle: "••••••••"),
            Decor(
              code: true,
              accessory: Self.rowButton(
                String(localized: "bots.webhooks.copy", defaultValue: "Copy"),
                label: String(localized: "bots.webhooks.secret.copy", defaultValue: "Copy secret")
              ) {
                UIPasteboard.general.string = made.secret
                Toast.shared.show(String(localized: "bots.webhooks.secret.copied", defaultValue: "Secret copied"))
              })
          )
        ],
        footer: String(
          localized: "bots.webhooks.secret.copyInto", defaultValue: "Copy it into \(made.sender.name)’s webhook settings."), to: &sections)
      return sections
    }
    let hook = route.connectors.hooks?.first { $0.id == hookId }
    title = hook?.sender == nil
      ? String(localized: "bots.webhooks.secret.addTitle", defaultValue: "Add signing secret")
      : String(localized: "bots.webhooks.secret.changeTitle", defaultValue: "Change signing secret")
    let saving = WebhookSecrets.shared.saving(hookId)
    let choosesMode = sender.generates && sender.pastes
    let makes = String(
      localized: "bots.webhooks.secret.generateNote", defaultValue: "Orca makes this secret. You copy it into \(sender.name) next.")
    var rows: [Row] = [
      .menu(
        title: String(localized: "bots.webhooks.secret.sender", defaultValue: "Sender"), value: sender.name,
        options: Webhook.Sender.allCases.map { choice in
          Option(title: choice.name, selected: choice == sender) { [weak self] in
            guard let self, choice != self.sender else { return }
            self.sender = choice
            let typed = self.field.text
            self.field = self.makeField()
            self.field.text = typed
            self.refresh()
          }
        }, enabled: !saving)
    ]
    if choosesMode {
      rows.append(
        .segmented(
          title: String(localized: "bots.webhooks.secret.title", defaultValue: "Signing secret"),
          items: [
            String(localized: "bots.webhooks.secret.modeGenerate", defaultValue: "Orca makes one"),
            String(localized: "bots.webhooks.secret.modePaste", defaultValue: "Paste the sender’s"),
          ], selected: pastes ? 1 : 0, enabled: !saving
        ) { [weak self] in
          self?.pastes = $0 == 1
          self?.refresh()
        })
    }
    if !generates { rows.append(.custom(field)) }
    field.field.isEnabled = !saving
    sections.append(Section(footer: generates ? makes : nil, rows: rows))
    return sections
  }

  private func saveSecret() {
    let secrets = WebhookSecrets.shared
    guard !secrets.saving(hookId), route.online else { return }
    let generates = generates, sender = sender, hookId = hookId
    let secret = generates ? nil : field.trimmed
    secrets.begin(hookId)
    refresh()
    Task {
      do {
        let made = try await session.api.setWebhookSecret(hookId, sender: sender, secret: secret)
        secrets.end(hookId, generates ? made.map { WebhookSecrets.Made(sender: sender, secret: $0) } : nil)
        await route.connectors.rereadHooks()
        if generates, made != nil { return refresh() }
        if !generates {
          Toast.shared.show(String(localized: "bots.webhooks.secret.saved", defaultValue: "Signing secret saved"))
        }
        finish()
      } catch {
        secrets.end(hookId, nil)
        Toast.shared.show(
          WebhookText.problem(WebhookProblem(error), bot: route.bot?.name ?? "", session: session), kind: .error)
        refresh()
      }
    }
  }
}
