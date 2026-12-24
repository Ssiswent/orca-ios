import OrcaCore
import UIKit

/// The bot in one Linear workspace (connectors/MobileBotLinearPage.tsx).
final class BotLinearViewController: BotConnectorPageController {
  private let workspaceId: String

  init(route: BotRoute, workspaceId: String) {
    self.workspaceId = workspaceId
    super.init(route: route)
    title = "Linear"
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    route.connectors.open()
  }

  private var linked: BotLinearState.Workspace? { route.connectors.linear.value?.workspace(workspaceId) }

  override func build(_ bot: Bot) -> [Section] {
    guard let link = bot.linearWorkspaces.first(where: { $0.workspaceId == workspaceId }) else {
      if !busy { goBackSoon() }
      return []
    }
    let read = route.connectors.linear
    let linked = linked
    let place = link.name.isEmpty ? "Linear" : link.name
    navigationItem.subtitle = link.name
    var actions = [
      menuAction(
        String(localized: "bots.connectors.addAnotherWorkspace", defaultValue: "Add another workspace"), .plus, enabled: route.online
      ) { [weak self] in self?.setUp(nil) }
    ]
    if linked != nil {
      actions += [
        menuAction(String(localized: "bots.linear.account.reconnect", defaultValue: "Reconnect"), .logIn, enabled: route.online) {
          [weak self] in self?.unlink(reconnect: true)
        },
        menuAction(String(localized: "bots.linear.account.unlink", defaultValue: "Unlink Linear account"), .unlink, enabled: route.online) {
          [weak self] in self?.unlink(reconnect: false)
        },
      ]
    }
    setMenu("Linear", actions)

    var sections = [
      note(
        String(
          localized: "bots.linear.howToAskPlain",
          defaultValue: "Mention @Orca \(bot.folder) on an issue, or add the label bot:\(bot.folder)."))
    ]
    if read.value != nil, linked?.installed != true {
      sections.append(
        Section(rows: [
          .value(
            title: String(localized: "bots.linear.connection.finishSetup", defaultValue: "Finish setup"),
            value: linked == nil ? ConnectorAccountText.linearNotLinked : ConnectorAccountText.linearNotInstalled, navigates: true,
            enabled: route.online
          ) { [weak self] in self?.setUp(self?.workspaceId) }
        ]))
    }
    if let failure = read.failure, read.value == nil {
      sections.append(errorSection(ConnectorAccountText.failure(failure, .linear, session: session)))
    }
    if let linked {
      sections.append(
        accountSection(linked.userName.isEmpty ? linked.userId : linked.userName, defaultBot: linked.defaultBotId) { [weak self] in
          self?.pickDefault()
        })
    }
    addPeople(
      bot, bot.members(from: "linear", in: workspaceId),
      requests: session.botReads.access.filter { $0.botId == bot.id && $0.source == "linear" && $0.workspaceId == workspaceId },
      to: &sections)
    let workspace = ConnectorAccountText.linearWorkspace(link.name, link.urlKey)
    sections.append(
      removeSection(
        from: place, bot,
        message: String(
          localized: "bots.linear.connection.removeNote",
          defaultValue:
            "People in \(workspace) can no longer hand it issues, and its Linear people are cleared. Orca stays installed there."),
        confirmLabel: String(localized: "bots.linear.connection.removeConfirm", defaultValue: "Remove")
      ) { [weak self] in
        guard let self else { return }
        self.leave(removing: bot.members(from: "linear", in: self.workspaceId), then: bot.linear(removing: self.workspaceId))
      })
    return sections
  }

  private func setUp(_ workspaceId: String?, signIn: Bool = false) {
    guard presentedViewController == nil else { return }
    let from = self.workspaceId
    present(
      Self.sheet(
        BotLinearSetupViewController(route: route, workspaceId: workspaceId, signIn: signIn) { [weak self] done in
          guard let self, done != from else { return }
          self.push(BotLinearViewController(route: self.route, workspaceId: done))
        }), animated: true)
  }

  private func words(_ error: Error) -> String {
    ConnectorAccountText.failure(error as? ConnectorFailure ?? ConnectorFailure(code: "failed"), .linear, session: session)
  }

  /// A wrong user is fixed by signing in again as the right one.
  private func unlink(reconnect: Bool) {
    call { [weak self] in self?.words($0) ?? "" } _: { [weak self] in
      guard let self else { return }
      try await self.session.api.unlinkLinear(workspaceId: self.workspaceId)
      if reconnect, self.navigationController?.topViewController === self { self.setUp(self.workspaceId, signIn: true) }
      await self.route.connectors.rereadLinear()
    }
  }

  private func pickDefault() {
    push(
      ConnectorDefaultBotViewController(
        route: route,
        bots: { [workspaceId] bot in bot.linearWorkspaces.contains { $0.workspaceId == workspaceId } },
        current: { [weak self] in self?.linked?.defaultBotId }
      ) { [weak self] botId in
        self?.call { [weak self] in self?.words($0) ?? "" } _: { [weak self] in
          guard let self else { return }
          try await self.session.api.setLinearDefaultBot(workspaceId: self.workspaceId, botId: botId)
          await self.route.connectors.rereadLinear()
        }
      })
  }
}

extension BotConnectorPageController {
  func accountSection(_ name: String, defaultBot: String?, pick: @escaping () -> Void) -> Section {
    Section(
      header: String(localized: "bots.connect.account", defaultValue: "Account"),
      rows: [
        .value(title: String(localized: "bots.connect.linkedAs", defaultValue: "Linked as"), value: name),
        .value(
          title: String(localized: "bots.connect.defaultBot", defaultValue: "Default bot for my requests"),
          value: ConnectorAccountText.defaultBot(defaultBot, session: session), navigates: true, enabled: route.online, action: pick),
      ])
  }
}

/// Connect Linear: sign in, pick the workspace, wait for its admin, turn the bot on, then Try it
/// (connectors/MobileBotLinearSetup.tsx).
final class BotLinearSetupViewController: BotConnectorSetupController {
  private enum Step {
    case checking
    case failed(ConnectorFailure)
    case connect(ConnectorFailure?)
    case pick([BotLinearState.Workspace])
    case waiting(since: Date)
    case needsAdmin(BotLinearState.Workspace, installUrl: String)
    case turnOn(BotLinearState.Workspace)
  }

  private let workspaceId: String?
  /// Opens on Linear's sign-in with the account picker, only to link again.
  private let signIn: Bool
  private let onDone: (String) -> Void
  private var picked: String?
  private var saving = false
  private var done: String?
  private var resumed = false
  private let follower = HostFollower()
  private var clock: Timer?

  /// `onDone` runs once this page has gone, with the workspace the bot is on in.
  init(route: BotRoute, workspaceId: String?, signIn: Bool = false, onDone: @escaping (String) -> Void) {
    self.workspaceId = workspaceId
    self.signIn = signIn
    self.onDone = onDone
    super.init(route: route)
    title = String(localized: "bots.linear.setup.connectTitle", defaultValue: "Connect Linear")
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var trip: ConnectorTrip { route.connectors.trip }

  override func viewDidLoad() {
    super.viewDidLoad()
    trip.show(.linear)
    route.connectors.readLinear()
    if signIn, trip.state(of: .linear) == .idle { trip.start(.linear, switchAccount: true) }
  }

  override func left() {
    follower.stop()
    clock?.invalidate()
    trip.leave(.linear)
    if let done { onDone(done) }
  }

  private func step(_ bot: Bot) -> Step {
    let state = trip.state(of: .linear)
    if case .waiting(let since, _, _) = state { return .waiting(since: since) }
    let read = route.connectors.linear
    guard let value = read.value else { return read.failure.map(Step.failed) ?? .checking }
    var error: ConnectorFailure?
    if case .failed(let failure) = state { error = failure }
    // A sign-in this page opened for that failed shows its error, not the link it replaced.
    if signIn, let error { return .connect(error) }
    // The sign-in's workspace first, then the row's own, then the only one linked.
    var wanted = picked ?? workspaceId
    if case .linked(let account) = state { wanted = account?.workspaceId }
    let taken = workspaceId == nil ? bot.linearWorkspaces.map(\.workspaceId) : []
    let open = value.workspaces.filter { !taken.contains($0.workspaceId) }
    guard
      let workspace = value.workspaces.first(where: { $0.workspaceId == wanted }) ?? (workspaceId == nil && open.count == 1 ? open[0] : nil)
    else { return open.count > 1 ? .pick(open) : .connect(error) }
    return workspace.installed ? .turnOn(workspace) : .needsAdmin(workspace, installUrl: value.installUrl)
  }

  private func turnOn(_ workspace: BotLinearState.Workspace, _ bot: Bot) {
    saving = true
    refresh()
    Task {
      let saved = await route.save(bot.linear(adding: workspace.workspaceId, name: workspace.name, urlKey: workspace.urlKey))
      saving = false
      if saved { done = workspace.workspaceId }
      refresh()
    }
  }

  override func build(_ bot: Bot) -> [Section] {
    var sections: [Section] = []
    if done != nil {
      title = "Linear"
      navigationItem.subtitle = String(localized: "bots.linear.setup.isOn", defaultValue: "\(bot.name) is on Linear")
      setBar(primary: (String(localized: "common.done", defaultValue: "Done"), { [weak self] in self?.finish() }))
      let mention = "@Orca \(bot.folder)"
      addTryIt(
        String(localized: "bots.linear.setup.tryIt", defaultValue: "Try it on any Linear issue"), prompt: mention, copy: mention,
        footer: String(localized: "bots.linear.setup.orLabelLine", defaultValue: "Or add the label \("bot:\(bot.folder)")."), to: &sections)
      return sections
    }
    let step = step(bot)
    if case .waiting = step {} else { dismissSignIn() }
    if case .needsAdmin = step { follow(true) } else { follow(false) }
    setBar(
      cancel: { if case .waiting = step { { [weak self] in self?.trip.cancel(.linear) } } else { nil } }(),
      primary: {
        if case .turnOn(let workspace) = step {
          (String(localized: "bots.connect.turnOnShort", defaultValue: "Turn on"), { [weak self] in self?.turnOn(workspace, bot) })
        } else {
          nil
        }
      }(), busy: saving)
    let another = outside(
      String(localized: "bots.linear.connect.another", defaultValue: "Use another workspace"), enabled: route.online
    ) { [weak self] in self?.trip.start(.linear, switchAccount: true) }
    func workspaceRow(_ workspace: BotLinearState.Workspace) -> Styled {
      let who = workspace.userName.isEmpty ? workspace.userId : workspace.userName
      return marked(
        .value(title: workspace.name, subtitle: String(localized: "bots.connect.signedInAs", defaultValue: "Signed in as \(who)")), "linear")
    }

    switch step {
    case .checking: sections.append(checking(String(localized: "bots.linear.setup.checking", defaultValue: "Checking Linear…")))
    case .failed(let failure):
      sections.append(
        failed(
          ConnectorAccountText.failure(failure, .linear, session: session),
          retry: ConnectorAccountText.isOff(failure) ? nil : { [weak self] in self?.route.connectors.readLinear() }))
    case .connect(let failure):
      add(
        [
          marked(
            .value(
              title: "Linear",
              subtitle: String(localized: "bots.linear.connect.pickSubtitle", defaultValue: "Pick the workspace \(bot.name) works in")),
            "linear"),
          outside(
            failure == nil
              ? String(localized: "bots.linear.connect.signIn", defaultValue: "Sign in to Linear")
              : String(localized: "bots.linear.setup.retry", defaultValue: "Try again"), enabled: route.online
          ) { [weak self] in self.map { $0.trip.start(.linear, switchAccount: $0.signIn) } },
        ],
        footer: failure == nil
          ? String(localized: "bots.connect.opensOnHost", defaultValue: "Opens in Orca’s browser on \(session.name).") : nil, to: &sections)
      if let failure { sections.append(errorSection(ConnectorAccountText.failure(failure, .linear, session: session))) }
    case .waiting(let since):
      let stuck = -since.timeIntervalSinceNow > 30
      if !stuck, clock?.isValid != true {
        clock = .scheduledTimer(withTimeInterval: 31, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
      }
      addHandoff(
        .linear,
        message: String(localized: "bots.linear.connect.handoffPick", defaultValue: "Pick the workspace and choose Authorize."),
        stuck: stuck
          ? String(
            localized: "bots.linear.connect.stuck",
            defaultValue:
              "Stuck on a Linear page that says “Could not find OAuth client”? Orca’s Linear app isn’t open to this workspace yet. An admin of the workspace that owns the app must make it public."
          ) : nil, to: &sections)
    case .pick(let workspaces):
      if case .failed(let failure) = trip.state(of: .linear) {
        sections.append(errorSection(ConnectorAccountText.failure(failure, .linear, session: session)))
      }
      add(
        workspaces.map { workspace in
          marked(
            .value(title: ConnectorAccountText.linearWorkspace(workspace.name, workspace.urlKey), navigates: true) { [weak self] in
              self?.picked = workspace.workspaceId
              self?.refresh()
            }, "linear")
        } + [another], header: String(localized: "bots.linear.connect.pick", defaultValue: "Choose a Linear workspace."), to: &sections)
    case .needsAdmin(let workspace, let installUrl):
      let label = ConnectorAccountText.linearWorkspace(workspace.name, workspace.urlKey)
      add(
        [
          workspaceRow(workspace),
          (
            .value(
              title: String(localized: "bots.linear.setup.copyForAdmin", defaultValue: "Copy admin link"),
              subtitle: String(localized: "bots.linear.setup.installing", defaultValue: "Waiting for the install…")
            ) {
              UIPasteboard.general.string = installUrl
              Toast.shared.show(String(localized: "common.copied", defaultValue: "Copied"))
            }, Decor(titleColor: Palette.accentBlue)
          ), another,
        ],
        footer: String(
          localized: "bots.linear.setup.install",
          defaultValue: "Orca is not installed in \(label) yet. A Linear admin installs it once for everyone."), to: &sections)
    case .turnOn(let workspace):
      add([workspaceRow(workspace), another], to: &sections)
      if case .linked = trip.state(of: .linear), !resumed {
        // The sign-in was for turning the bot on; one that only links again leaves the bot as it is.
        resumed = true
        DispatchQueue.main.async { [weak self] in self.map { $0.signIn ? $0.finish() : $0.turnOn(workspace, bot) } }
      }
    }
    return sections
  }

  /// An admin installs whenever they get to it.
  private func follow(_ on: Bool) { follower.set(on) { [weak self] in await self?.route.connectors.rereadLinear() } }
}
