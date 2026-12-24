import OrcaCore
import UIKit

/// The bot in one GitHub org, or GitHub as a whole until it is linked and installed
/// (connectors/MobileBotGitHubPage.tsx).
final class BotGitHubViewController: BotConnectorPageController {
  static let mention = "@orca-bots"
  private let installationId: String?
  /// The installs as they were when GitHub's page opened; followed until they change.
  private var following: [BotGitHubState.Installation]?
  private let follower = HostFollower()

  init(route: BotRoute, installationId: String?) {
    self.installationId = installationId
    super.init(route: route)
    title = "GitHub"
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    route.connectors.open()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if navigationController == nil { follower.stop() }
  }

  private var state: BotGitHubState? { route.connectors.github.value }
  private var account: BotGitHubState.Account? { installationId.map { state?.account(for: $0) } ?? state?.accounts.first }

  override func build(_ bot: Bot) -> [Section] {
    let read = route.connectors.github
    let state = state
    let org = state?.installations(of: bot).first { $0.installationId == installationId }
    // An org that left (removed, unlinked or unreadable) never turns into GitHub as a whole.
    if !busy, installationId == nil ? !bot.onGitHub : org == nil && (state != nil || read.failure != nil) {
      goBackSoon()
      return []
    }
    let account = account
    let ready = account != nil && state?.installations.isEmpty == false
    if let following, following != state?.installations { self.following = nil }
    follower.set(following != nil) { [weak self] in await self?.route.connectors.rereadGitHub() }
    navigationItem.subtitle = org?.login
    setMenu("GitHub", actions(ready: ready, org: org, account: account))

    var sections = [
      note(
        String(
          localized: "bots.github.howToAskPlain",
          defaultValue: "Mention \(Self.mention) \(bot.folder) … on an issue or pull request."))
    ]
    if state?.gh == "signed-out" {
      add([ghSignedOut()], to: &sections)
    }
    if let failure = read.failure, state == nil {
      sections.append(errorSection(ConnectorAccountText.failure(failure, .github, session: session)))
    }
    if state != nil, !ready {
      sections.append(
        Section(rows: [
          .value(
            title: String(localized: "bots.github.connection.finishSetup", defaultValue: "Finish setup"),
            value: account == nil ? ConnectorAccountText.gitHubNotLinked : ConnectorAccountText.gitHubNotInstalled, navigates: true,
            enabled: route.online
          ) { [weak self] in self?.setUp() }
        ]))
    }
    if let account {
      sections.append(accountSection("@\(account.login)", defaultBot: account.defaultBotId) { [weak self] in self?.pickDefault() })
    }
    if let org {
      let repositories = org.repositories ?? [ConnectorAccountText.allRepositories(of: org.login)]
      add(
        repositories.map { (.value(icon: .bookMarked, title: $0), nil) } + [
          outside(
            String(localized: "bots.github.addMore", defaultValue: "Add repositories or an organization"), enabled: route.online
          ) { [weak self] in self?.addRepositories() }
        ], header: String(localized: "bots.github.setup.repositories", defaultValue: "Repositories"),
        footer: following == nil
          ? nil : String(localized: "bots.github.checkingInstalls", defaultValue: "Checking GitHub for changes…"), to: &sections)
    } else if following != nil {
      sections.append(note(String(localized: "bots.github.checkingInstalls", defaultValue: "Checking GitHub for changes…")))
    }
    addPeople(bot, org.map { bot.members(from: "github", in: $0.installationId) } ?? bot.members.filter { $0.source == "github" }, to: &sections)
    if bot.onGitHub {
      sections.append(
        removeSection(
          from: org?.login ?? "GitHub", bot,
          message: String(
            localized: "bots.github.connection.removeNote",
            defaultValue: "People can no longer ask it on GitHub, and its GitHub people are cleared. The Orca app stays installed."),
          confirmLabel: String(localized: "bots.github.connection.removeConfirm", defaultValue: "Remove")
        ) { [weak self] in self?.remove(bot, org) })
    }
    return sections
  }

  private func ghSignedOut() -> Styled {
    (
      .value(
        icon: .triangleAlert,
        title: String(
          localized: "bots.github.ghSignedOut.line", defaultValue: "gh is signed out on \(session.name). Run gh auth login there.")),
      Decor(
        accessory: Self.rowButton(
          String(localized: "common.copy", defaultValue: "Copy"),
          label: String(localized: "bots.github.ghSignedOut.copy", defaultValue: "Copy \("gh auth login")")
        ) {
          UIPasteboard.general.string = "gh auth login"
          Toast.shared.show(String(localized: "common.copied", defaultValue: "Copied"))
        })
    )
  }

  private func actions(ready: Bool, org: BotGitHubState.Installation?, account: BotGitHubState.Account?) -> [UIAction] {
    let online = route.online
    var actions: [UIAction] = []
    // An org's page has its own Add row.
    if ready, org == nil {
      actions.append(
        menuAction(
          String(localized: "bots.connectors.addGitHubAccess", defaultValue: "Add repositories or organizations"), .plus, enabled: online
        ) { [weak self] in self?.addRepositories() })
    }
    // A cloud that links several logins lists them, and signs in again to add or refresh them.
    if ready, state?.severalAccounts == true {
      actions += [
        menuAction(String(localized: "bots.github.connection.addAnotherAccount", defaultValue: "Add another account"), .plus, enabled: online) {
          [weak self] in self?.setUp(signIn: true)
        },
        menuAction(String(localized: "bots.github.connection.refresh", defaultValue: "Refresh"), .refreshCw, enabled: online) {
          [weak self] in self?.setUp(signIn: true)
        },
      ]
    }
    if let account {
      actions += [
        menuAction(String(localized: "bots.github.account.reconnect", defaultValue: "Reconnect"), .logIn, enabled: online) {
          [weak self] in self?.unlink(account.userId, reconnect: true)
        },
        menuAction(String(localized: "bots.github.account.unlink", defaultValue: "Unlink GitHub account"), .unlink, enabled: online) {
          [weak self] in self?.unlink(account.userId, reconnect: false)
        },
      ]
    }
    return actions
  }

  private func addRepositories() {
    guard let state, openLink(state.installUrl, on: ConnectorLink.gitHub) else { return }
    following = state.installations
    refresh()
  }

  private func setUp(signIn: Bool = false) {
    guard presentedViewController == nil else { return }
    present(Self.sheet(BotGitHubSetupViewController(route: route, signIn: signIn) {}), animated: true)
  }

  private func words(_ error: Error) -> String {
    ConnectorAccountText.failure(error as? ConnectorFailure ?? ConnectorFailure(code: "failed"), .github, session: session)
  }

  private func unlink(_ userId: String, reconnect: Bool) {
    call { [weak self] in self?.words($0) ?? "" } _: { [weak self] in
      guard let self else { return }
      try await self.session.api.unlinkGitHub(userId: userId)
      // The sign-in opens before the read, which may drop this org's page.
      if reconnect, self.navigationController?.topViewController === self { self.setUp(signIn: true) } else {
        await self.route.connectors.rereadGitHub()
      }
    }
  }

  private func pickDefault() {
    guard let userId = account?.userId else { return }
    push(
      ConnectorDefaultBotViewController(
        route: route, bots: \.onGitHub, current: { [weak self] in self?.account?.defaultBotId }
      ) { [weak self] botId in
        self?.call { [weak self] in self?.words($0) ?? "" } _: { [weak self] in
          guard let self else { return }
          try await self.session.api.setGitHubDefaultBot(userId: userId, botId: botId)
          await self.route.connectors.rereadGitHub()
        }
      })
  }

  private func remove(_ bot: Bot, _ org: BotGitHubState.Installation?) {
    guard let org else { return leave(removing: bot.members.filter { $0.source == "github" }, then: ["github": .null]) }
    let updates = bot.gitHub(removing: org.installationId, of: state?.installations.map(\.installationId) ?? [])
    // The last org takes GitHub off the bot, and everyone on it.
    leave(
      removing: updates["github"] == .null
        ? bot.members.filter { $0.source == "github" }
        : bot.members.filter { $0.source == "github" && $0.workspaceId == org.installationId }, then: updates)
  }
}

/// Connect GitHub: sign in, install the Orca app, turn the bot on, then Try it (connectors/MobileBotGitHubSetup.tsx).
final class BotGitHubSetupViewController: BotConnectorSetupController {
  private enum Step { case waiting, checking, failed(ConnectorFailure), connect(ConnectorFailure?), install, turnOn }

  private let signIn: Bool
  private let onDone: () -> Void
  private var saving = false
  private var opened = false
  private var done = false
  private var resumed = false
  private let follower = HostFollower()

  init(route: BotRoute, signIn: Bool = false, onDone: @escaping () -> Void) {
    self.signIn = signIn
    self.onDone = onDone
    super.init(route: route)
    title = String(localized: "bots.github.setup.connectTitle", defaultValue: "Connect GitHub")
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var trip: ConnectorTrip { route.connectors.trip }
  private var state: BotGitHubState? { route.connectors.github.value }

  override func viewDidLoad() {
    super.viewDidLoad()
    trip.show(.github)
    route.connectors.readGitHub()
    if signIn, trip.state(of: .github) == .idle { trip.start(.github, switchAccount: true) }
  }

  override func left() {
    follower.stop()
    trip.leave(.github)
    route.connectors.readGitHub()
    if done { onDone() }
  }

  private var step: Step {
    let trip = trip.state(of: .github)
    if case .waiting = trip { return .waiting }
    guard let state else { return route.connectors.github.failure.map(Step.failed) ?? .checking }
    var error: ConnectorFailure?
    if case .failed(let failure) = trip { error = failure }
    if !state.linked || (signIn && error != nil) { return .connect(error) }
    return state.installations.isEmpty ? .install : .turnOn
  }

  private func turnOn() {
    guard let bot = route.bot else { return }
    saving = true
    refresh()
    Task {
      if bot.onGitHub { done = true } else { done = await route.save(["github": [:]]) }
      saving = false
      refresh()
    }
  }

  override func build(_ bot: Bot) -> [Section] {
    var sections: [Section] = []
    if done {
      title = "GitHub"
      navigationItem.subtitle = String(localized: "bots.github.setup.isOn", defaultValue: "\(bot.name) is on GitHub")
      setBar(primary: (String(localized: "common.done", defaultValue: "Done"), { [weak self] in self?.finish() }))
      let command = "\(BotGitHubViewController.mention) \(bot.folder)"
      addTryIt(
        String(localized: "bots.github.setup.tryIt", defaultValue: "Try it on any issue or PR"),
        prompt: "\(command) \(String(localized: "bots.github.setup.preview.ask", defaultValue: "review this PR"))", copy: command,
        footer: String(
          localized: "bots.github.setup.pushesOnHost", defaultValue: "\(bot.name) pushes code from \(session.name) with its git login."),
        to: &sections)
      return sections
    }
    let step = step
    var waits = false, turnsOn = false, installs = false
    switch step {
    case .waiting: waits = true
    case .turnOn: turnsOn = true
    case .install: installs = true
    default: break
    }
    if !waits { dismissSignIn() }
    follower.set(installs) { [weak self] in await self?.route.connectors.rereadGitHub() }
    let on = bot.onGitHub
      ? String(localized: "bots.github.setup.finish", defaultValue: "Done")
      : String(localized: "bots.connect.turnOnShort", defaultValue: "Turn on")
    setBar(
      cancel: waits ? { [weak self] in self?.trip.cancel(.github) } : nil,
      primary: turnsOn ? (on, { [weak self] in self?.turnOn() }) : nil, busy: saving)

    switch step {
    case .checking: sections.append(checking(String(localized: "bots.github.setup.checking", defaultValue: "Checking GitHub…")))
    case .failed(let failure):
      sections.append(
        failed(
          ConnectorAccountText.failure(failure, .github, session: session),
          retry: ConnectorAccountText.isOff(failure) ? nil : { [weak self] in self?.route.connectors.readGitHub() }))
    case .connect(let failure):
      let where_ = String(localized: "bots.connect.opensOnHost", defaultValue: "Opens in Orca’s browser on \(session.name).")
      let reads = String(localized: "bots.github.connect.readsOnly", defaultValue: "Orca only reads your GitHub username and id.")
      add(
        [
          marked(
            .value(
              title: "GitHub",
              subtitle: String(localized: "bots.github.connect.pickSubtitle", defaultValue: "Choose the repositories it can work in")),
            "github"),
          outside(
            failure == nil
              ? String(localized: "bots.github.connect.signIn", defaultValue: "Sign in to GitHub")
              : String(localized: "bots.github.setup.retry", defaultValue: "Try again"), enabled: route.online
          ) { [weak self] in self.map { $0.trip.start(.github, switchAccount: $0.signIn) } },
        ], footer: failure == nil ? HostText.join([where_, reads]) : nil, to: &sections)
      if let failure { sections.append(errorSection(ConnectorAccountText.failure(failure, .github, session: session))) }
    case .waiting:
      addHandoff(
        .github,
        message: String(localized: "bots.github.connect.handoffPick", defaultValue: "Sign in and choose the repositories."), to: &sections)
    case .install:
      var line = String(localized: "bots.github.connect.notInstalled", defaultValue: "The Orca app is not on any of your repositories yet.")
      if state?.ipAllowListBlocked == true {
        line = String(
          localized: "bots.github.connect.ipAllowList",
          defaultValue:
            "Your organization's IP allow list blocks Orca. In your GitHub organization settings, under IP allow list, turn on \"Enable IP allow list configuration for installed GitHub Apps\"."
        )
      } else if case .linked(let account) = trip.state(of: .github), account?.install == "requested" {
        line = String(
          localized: "bots.github.connect.requested",
          defaultValue: "An owner of the organization has been asked to approve the Orca app.")
      }
      add(
        [
          outside(
            String(localized: "bots.github.setup.install", defaultValue: "Install the Orca app"), subtitle: line, waiting: opened,
            enabled: route.online
          ) { [weak self] in
            guard let self, let url = self.state?.installUrl, self.openLink(url, on: ConnectorLink.gitHub) else { return }
            self.opened = true
            self.refresh()
          }
        ],
        footer: opened
          ? String(
            localized: "bots.github.setup.installing",
            defaultValue: "Waiting for the install, or for an owner of the organization to approve…") : nil, to: &sections)
    case .turnOn:
      add(
        (state?.installations ?? []).map { org in
          marked(
            .value(
              title: org.login, subtitle: org.repositories?.joined(separator: ", ") ?? ConnectorAccountText.allRepositories(of: org.login)),
            "github")
        }, header: String(localized: "bots.github.setup.repositories", defaultValue: "Repositories"),
        footer: String(
          localized: "bots.connect.signedInAs", defaultValue: "Signed in as \("@\(state?.accounts.first?.login ?? "")")"), to: &sections)
      if case .linked = trip.state(of: .github), !resumed {
        // Another account, Refresh and Reconnect only link again; the bot stays as it is.
        resumed = true
        DispatchQueue.main.async { [weak self] in self.map { $0.signIn ? $0.finish() : $0.turnOn() } }
      }
    }
    return sections
  }
}
