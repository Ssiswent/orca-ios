import OrcaCore
import UIKit

/// Connect Slack: the workspace, its token or Orca's approval there, the app made for the bot, then Try it
/// (connectors/MobileBotSlackSetup.tsx, use-phone-slack-setup.ts).
final class BotSlackSetupViewController: BotConnectorSetupController {
  private struct TokenStep {
    var reconnect = false
    var error: String?
    var teamId: String?
    /// Slack refused, yet this bot's app was never made there, so no token may ever have been saved.
    var unsure = false
    var only = false
  }

  private struct OrcaStep {
    var teamId: String
    var teamName: String?
    var already: Bool
    /// Nil once opened: a link works once.
    var link: SlackApprovalLink?
    var opened = false
    var busy = false
  }

  private enum Step {
    case checking, settingUp
    case pick([String])
    case prepare(teamId: String, update: Bool, ownApproval: Bool)
    case token(TokenStep)
    case adding
    case orca(OrcaStep)
    case admin(teamId: String, SlackAdminApproval)
    case ready(teamId: String, link: SlackApprovalLink, opened: Bool)
    case expired(teamId: String)
    case otherUser(teamId: String)
    case uncertain(teamId: String)
    case installed(teamId: String)
    case failed(ConnectorFailure, teamId: String?)
  }

  private let teamId: String?
  private let onInstalled: (String) -> Void
  private var step = Step.checking { didSet { watch() } }
  private var gone = false
  private var watching: Task<Void, Never>?
  private var back: NSObjectProtocol?
  private var names: [String: String] = [:]
  private var asked: Set<String> = []
  private var accessPasted = false
  private var checked = false
  private var typed = 0
  private let field = BotFieldCell(
    placeholder: "xoxe-…", label: String(localized: "bots.slack.token.label", defaultValue: "Configuration refresh token"), code: true,
    secure: true)

  /// `onInstalled` runs once this page has gone, when the bot is in Slack.
  init(route: BotRoute, teamId: String?, onInstalled: @escaping (String) -> Void) {
    self.teamId = teamId
    self.onInstalled = onInstalled
    super.init(route: route)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var api: HostAPI { session.api }
  private var slack: BotSlackStates? { route.connectors.slack.value }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = route.bot?.slackApps.isEmpty == false && teamId == nil
      ? String(localized: "bots.slack.setup.connectAnother", defaultValue: "Connect another Slack workspace")
      : String(localized: "bots.slack.setup.connect", defaultValue: "Connect Slack")
    field.onChange = { [weak self] in self?.change($0) }
    field.onReturn = { [weak self] in self?.send() }
    back = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) {
      [weak self] _ in MainActor.assumeIsolated { if self?.watches == true { self?.route.connectors.readSlack() } }
    }
    start()
  }

  isolated deinit {
    watching?.cancel()
    if let back { NotificationCenter.default.removeObserver(back) }
  }

  override func left() {
    gone = true
    watching?.cancel()
    if case .installed(let teamId) = step { onInstalled(teamId) }
  }

  private func show(_ next: Step) {
    guard !gone else { return }
    step = next
    refresh()
  }

  // MARK: Steps

  private func start() {
    show(.checking)
    Task {
      await route.connectors.rereadSlack()
      guard !gone else { return }
      if let failure = route.connectors.slack.failure { return show(.failed(failure, teamId: nil)) }
      guard let states = slack, let bot = route.bot else { return show(.failed(ConnectorFailure(code: ""), teamId: nil)) }
      let others = bot.slackTeams(ofOthers: session.bots.bots)
      // Opened from Add a connector on a bot already in Slack: another workspace.
      if teamId == nil, !bot.slackApps.isEmpty {
        let teams = states.setupTeamIds(known: others)
        return show(teams.isEmpty ? .token(TokenStep()) : .pick(teams))
      }
      if let teamId, goOn(states, teamId) { return }
      let team = states.team(teamId)
      // Opened without a workspace, a setup left waiting in one is a choice, so another can start.
      let choose = teamId == nil && states.orcaWorkspace() != nil
      let id = team.teamId ?? teamId ?? ""
      func chooseWorkspace() {
        let known = states.setupTeamIds(known: others)
        // These are guesses, even one alone: this bot may be meant for another workspace.
        show(known.isEmpty ? .token(TokenStep()) : .pick(known))
      }
      if choose { return chooseWorkspace() }
      switch team.state {
      case "installed":
        show(team.updateNeeded || team.updateAvailable ? .prepare(teamId: id, update: true, ownApproval: false) : .installed(teamId: id))
      case "created" where teamId != nil: show(.prepare(teamId: id, update: false, ownApproval: false))
      case "uncertain": show(.uncertain(teamId: id))
      case "grant_expired": show(.token(TokenStep(reconnect: true, teamId: id)))
      default:
        if let teamId { show(.prepare(teamId: teamId, update: false, ownApproval: false)) } else { chooseWorkspace() }
      }
    }
  }

  private func goOn(_ states: BotSlackStates, _ teamId: String) -> Bool {
    guard let next = states.orcaStart(teamId) else { return false }
    move(next)
    return true
  }

  private func move(_ next: SlackOrcaStep) {
    switch next {
    case .allow(let teamId, let name, let already): show(.orca(OrcaStep(teamId: teamId, teamName: name, already: already)))
    case .adding(let teamId): setUp(teamId, unasked: true)
    case .lost(let teamId): show(.uncertain(teamId: teamId))
    }
  }

  /// `only`: this bot alone, without Orca's own approval. `unasked`: Orca goes on by itself, so no page is opened.
  /// `from`: the waiting step whose Continue was pressed: its fresh link opens at once.
  /// `asksAdmin`: has Slack ask the admin.
  private func setUp(
    _ teamId: String, only: Bool = false, unasked: Bool = false, asksAdmin: Bool = false, from orca: OrcaStep? = nil
  ) {
    guard !gone else { return }
    if var orca {
      orca.busy = true
      show(.orca(orca))
    } else {
      show(unasked ? .adding : .settingUp)
    }
    Task {
      let until = Date().addingTimeInterval(300)
      do {
        while !gone {
          switch try await api.setUpBotSlack(botId: route.botId, teamId: teamId, viaOrca: !only, asksAdmin: asksAdmin) {
          case .installed:
            await route.connectors.rereadSlack()
            return show(.installed(teamId: teamId))
          case .allow(let link):
            await route.connectors.rereadSlack()
            show(.orca(OrcaStep(teamId: teamId, already: false, link: link)))
            if orca != nil { openOrca() }
            return
          case .app(let link):
            await route.connectors.rereadSlack()
            return show(unasked ? .prepare(teamId: teamId, update: false, ownApproval: true) : .ready(teamId: teamId, link: link, opened: false))
          case .admin(let approval):
            await route.connectors.rereadSlack()
            return show(.admin(teamId: teamId, approval))
          case .adding:
            if Date() > until { return show(.failed(ConnectorFailure(code: "slack_unavailable"), teamId: teamId)) }
            show(.adding)
            try await Task.sleep(for: .seconds(3))
          }
        }
      } catch {
        await route.connectors.rereadSlack()
        let team = slack?.team(teamId)
        // Finished on another device meanwhile.
        if let team, Self.isIn(team) { return show(.installed(teamId: teamId)) }
        guard let failure = error as? ConnectorFailure, failure.code == "grant_expired" else {
          return show(
            .failed(error as? ConnectorFailure ?? ConnectorFailure(code: "failed", detail: (error as? RPCError)?.message), teamId: teamId))
        }
        // A token lapsed only where this bot's app was made with one, as its latest read says.
        let made = team.map { $0.state != "not_created" } ?? false
        show(.token(TokenStep(reconnect: true, teamId: teamId, unsure: !made, only: only)))
      }
    }
  }

  /// Slack doesn't say how a link went, so a second press gets a fresh one.
  private func openOrca() {
    guard case .orca(var orca) = step else { return }
    guard let link = orca.link, !link.expired(), let url = ConnectorLink.target(link.authorizeUrl) else {
      return setUp(orca.teamId, from: orca)
    }
    UIApplication.shared.open(url) { [weak self] opened in
      guard opened else { return }
      orca.link = nil
      orca.opened = true
      self?.show(.orca(orca))
    }
  }

  private func approve() {
    guard case .ready(let teamId, let link, _) = step, openLink(link.authorizeUrl) else { return }
    show(.ready(teamId: teamId, link: link, opened: true))
  }

  // MARK: Watching Slack

  /// Not while it is behind on permissions: the approval a setup waits for isn't in then.
  private static func isIn(_ team: BotSlackState) -> Bool { team.installed && !team.updateNeeded && !team.updateAvailable }

  private var watches: Bool {
    switch step {
    case .orca: true
    case .ready(_, _, let opened): opened
    default: false
    }
  }

  private func watch() {
    watching?.cancel()
    watching = nil
    var expires: Double?
    if case .ready(_, let link, _) = step { expires = link.expiresAt }
    guard watches || expires != nil else { return }
    let reads = watches
    let until = Date().addingTimeInterval(600)
    watching = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(3))
        guard let self, !Task.isCancelled else { return }
        if case .ready(let teamId, let link, _) = self.step, link.expired() { return self.show(.expired(teamId: teamId)) }
        if reads, Date() < until { await self.route.connectors.rereadSlack() }
      }
    }
  }

  /// What Slack says of the workspace this step waits on moves it on.
  private func advance() {
    guard let slack else { return }
    let teamId: String
    switch step {
    case .prepare(let id, _, _), .admin(let id, _): teamId = id
    case .orca(let orca): teamId = orca.teamId
    case .ready(let id, _, true): teamId = id
    default: return
    }
    let team = slack.team(teamId)
    if Self.isIn(team) {
      step = .installed(teamId: teamId)
      return
    }
    switch step {
    case .orca(let orca) where !orca.busy:
      guard let next = slack.orcaNext(teamId, hasLink: orca.link != nil) else { return }
      step = .adding
      DispatchQueue.main.async { [weak self] in self?.move(next) }
    case .prepare where team.state == "uncertain", .admin where team.state == "uncertain": step = .uncertain(teamId: teamId)
    case .ready where team.state == "created" && team.oauthFailure == "other_user": step = .otherUser(teamId: teamId)
    default: break
    }
  }

  // MARK: The token

  private func change(_ text: String) {
    // Only text that lands at once is a paste; typed text waits for Create.
    let pasted = text.count - typed > 1
    typed = text.count
    if pasted { take(text) } else if accessPasted { clearProblem() }
    bar()
  }

  private func take(_ text: String) {
    switch SlackConfigToken(text) {
    case .refresh? where route.online:
      field.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
      send()
    case .access?:
      field.text = ""
      typed = 0
      accessPasted = true
      refresh()
    default:
      field.text = text
      typed = text.count
      clearProblem()
    }
  }

  private func clearProblem() {
    guard accessPasted else { return }
    accessPasted = false
    refresh()
  }

  private func send() {
    let token = field.trimmed
    guard case .token(var from) = step, !token.isEmpty, route.online else { return }
    field.text = ""
    typed = 0
    accessPasted = false
    show(.settingUp)
    Task {
      do {
        let teamId = try await api.saveSlackGrant(refreshToken: token)
        setUp(teamId, only: from.only)
      } catch {
        from.error = SlackText.error(error, session: session)
        show(.token(from))
      }
    }
  }

  private func bar() {
    guard case .token(let token) = step else {
      if case .installed = step {
        setBar(primary: (String(localized: "common.done", defaultValue: "Done"), { [weak self] in self?.finish() }))
      } else if case .admin(_, let approval) = step, approval != .needed {
        // Slack has the request, or refused: there is nothing left to cancel.
        setBar()
      } else {
        setBar(cancel: { [weak self] in self?.finish() })
      }
      return
    }
    let title = token.unsure
      ? String(localized: "bots.slack.reconnect.continue", defaultValue: "Continue")
      : token.reconnect
        ? String(localized: "bots.slack.setup.reconnectShort", defaultValue: "Reconnect")
        : String(localized: "bots.slack.setup.createShort", defaultValue: "Create")
    setBar(cancel: { [weak self] in self?.finish() }, primary: (title, { [weak self] in self?.send() }), enabled: !field.trimmed.isEmpty)
  }

  // MARK: Rows

  override func build(_ bot: Bot) -> [Section] {
    advance()
    bar()
    let online = route.online
    let name = bot.name
    var sections: [Section] = []
    switch step {
    case .checking: sections.append(checking(String(localized: "bots.slack.setup.checking", defaultValue: "Checking Slack…")))
    case .settingUp:
      sections.append(checking(String(localized: "bots.slack.setup.settingUp", defaultValue: "Setting up your Slack app…")))
    case .adding: sections.append(checking(String(localized: "bots.slack.orca.adding", defaultValue: "Adding \(name) to Slack…")))
    case .orca(let orca): addOrca(orca, name, to: &sections)
    case .admin(let teamId, let approval): addAdmin(teamId, approval, name, to: &sections)
    case .prepare(let teamId, let update, let ownApproval):
      let own = ownApproval
        ? String(localized: "bots.slack.orca.ownApproval", defaultValue: "Slack wants \(name) approved separately.") + " " : ""
      sections.append(
        note(
          own
            + String(
              localized: "bots.slack.setup.prepare",
              defaultValue: "Continue to set up this bot’s Slack app, then approve it in Slack.")))
      sections.append(
        Section(rows: [
          .button(
            title: update ? SlackText.fix(.update) : String(localized: "bots.slack.setup.continue", defaultValue: "Continue setup"),
            enabled: online
          ) { [weak self] in self?.setUp(teamId) }
        ]))
    case .token(let token): addToken(token, to: &sections)
    case .ready(_, _, let opened):
      add(
        [
          outside(
            String(localized: "bots.slack.setup.approve", defaultValue: "Approve in Slack"), subtitle: opened ? Self.waiting : nil,
            waiting: opened, enabled: online
          ) { [weak self] in self?.approve() }
        ], header: String(localized: "bots.slack.setup.readyTitle", defaultValue: "Your Slack app is ready"),
        footer: String(
          localized: "bots.slack.setup.readyDetail",
          defaultValue:
            "Approve it in Slack to finish. Slack may ask an admin to approve \(name) first. Once they do, come back here and approve it again."),
        to: &sections)
    case .pick(let teams):
      readNames(teams)
      add(
        teams.map { id in
          marked(
            .value(title: names[id] ?? slack?.orcaWorkspace(id)?.teamName ?? id, navigates: true, enabled: online) { [weak self] in
              self?.setUp(id)
            }, "slack")
        } + [
          outside(String(localized: "bots.slack.setup.another", defaultValue: "Connect another workspace"), enabled: online) {
            [weak self] in self?.show(.token(TokenStep()))
          }
        ], header: String(localized: "bots.slack.setup.pick", defaultValue: "Choose a Slack workspace."), to: &sections)
    case .expired(let teamId): addProblem(teamId, name, other: false, to: &sections)
    case .otherUser(let teamId): addProblem(teamId, name, other: true, to: &sections)
    case .uncertain(let teamId):
      sections.append(
        note(
          String(
            localized: "bots.slack.setup.uncertain",
            defaultValue:
              "Slack may have created an app named \(name) that Orca cannot use. Delete it in Slack app settings if it is there, then set up again."
          )))
      sections.append(
        Section(rows: [
          .check(
            title: String(
              localized: "bots.slack.setup.uncertainChecked", defaultValue: "I checked Slack: there is no such app, or I deleted it"),
            checked: checked
          ) { [weak self] in
            self?.checked.toggle()
            self?.refresh()
          },
          .button(title: String(localized: "bots.slack.setup.again", defaultValue: "Set up again"), enabled: checked && online) {
            [weak self] in self?.setUp(teamId)
          },
        ]))
    case .installed(let teamId):
      let team = slack?.team(teamId)
      var more: [Styled] = []
      if let team, team.installed, let appId = team.appId {
        var url = URLComponents(string: "https://slack.com/app_redirect")
        url?.queryItems = [URLQueryItem(name: "app", value: appId), URLQueryItem(name: "team", value: team.teamId ?? teamId)]
        more.append(
          outside(String(localized: "bots.slack.setup.openInSlack", defaultValue: "Message it in Slack")) { [weak self] in
            self?.openLink(url?.string ?? "")
          })
      }
      title = "Slack"
      navigationItem.subtitle = String(localized: "bots.slack.setup.isIn", defaultValue: "\(name) is in Slack")
      addTryIt(
        String(localized: "bots.slack.setup.tryIt", defaultValue: "Try it in any channel or DM"),
        prompt: String(localized: "bots.slack.setup.preview.askPlain", defaultValue: "@\(name) summarize this thread"), copy: nil,
        footer: nil, more: more, to: &sections)
    case .failed(let failure, let teamId):
      sections.append(failed(SlackText.error(failure, session: session)) { [weak self] in self?.start() })
      if failure.isSlackOrcaLimit, let teamId { sections.append(onlyThis(teamId, name, enabled: online)) }
    }
    return sections
  }

  private static let waiting = String(localized: "bots.slack.setup.waiting", defaultValue: "Waiting for Slack…")

  private func onlyThis(_ teamId: String, _ name: String, enabled: Bool) -> Section {
    Section(rows: [
      .button(title: String(localized: "bots.slack.orca.only", defaultValue: "Connect only \(name)"), enabled: enabled) { [weak self] in
        self?.setUp(teamId, only: true)
      }
    ])
  }

  private func addOrca(_ orca: OrcaStep, _ name: String, to sections: inout [Section]) {
    let enabled = route.online && !orca.busy
    add(
      [
        outside(
          String(localized: "bots.slack.orca.continue", defaultValue: "Continue in Slack"), subtitle: orca.opened ? Self.waiting : nil,
          waiting: orca.opened, enabled: enabled
        ) { [weak self] in self?.openOrca() }
      ],
      footer: orca.already
        ? String(
          localized: "bots.slack.orca.already",
          defaultValue: "\(orca.teamName ?? orca.teamId) already has Orca in Slack. Press Allow there to add \(name).")
        : String(
          localized: "bots.slack.orca.waitingDetail",
          defaultValue: "Finish in Slack. If an admin has to approve Orca, come back here once they do."), to: &sections)
    if !orca.already || orca.teamName == nil { sections.append(onlyThis(orca.teamId, name, enabled: enabled)) }
  }

  private func addAdmin(_ teamId: String, _ approval: SlackAdminApproval, _ name: String, to sections: inout [Section]) {
    let title: String
    switch approval {
    case .needed:
      sections.append(note(String(localized: "bots.slack.orca.ownApproval", defaultValue: "Slack wants \(name) approved separately.")))
      title = String(localized: "bots.slack.admin.ask", defaultValue: "Ask your admin")
    case .requested:
      sections.append(note(String(localized: "bots.slack.admin.asked", defaultValue: "Your Slack admin has been notified.")))
      title = String(localized: "bots.slack.admin.check", defaultValue: "Check again")
    case .denied:
      sections.append(
        errorSection(
          String(localized: "bots.slack.admin.denied", defaultValue: "Slack didn’t allow this. Only your Slack admin can change that.")))
      title = String(localized: "bots.slack.setup.retry", defaultValue: "Try again")
    }
    sections.append(
      Section(rows: [
        .button(title: title, enabled: route.online) { [weak self] in self?.setUp(teamId, asksAdmin: approval == .needed) }
      ]))
  }

  private func addToken(_ token: TokenStep, to sections: inout [Section]) {
    let footer = !token.reconnect
      ? String(
        localized: "bots.slack.token.kept",
        defaultValue: "Orca Cloud keeps this token encrypted so your next bots in this workspace can reuse it.")
      : token.unsure
        ? String(localized: "bots.slack.reconnect.whyNeeded", defaultValue: "Orca has no working Slack token for this workspace.")
        : String(
          localized: "bots.slack.reconnect.stopped", defaultValue: "Slack stopped accepting the token \(session.name) uses.")
    field.setButton(String(localized: "bots.slack.token.paste", defaultValue: "Paste"), enabled: route.online) { [weak self] in
      if let text = UIPasteboard.general.string { self?.take(text) }
      self?.bar()
    }
    func step(_ number: Int, _ title: String, _ detail: String) -> Styled {
      (.custom(StepCell(number: number, done: false, title: title, detail: detail)), nil)
    }
    add(
      [
        step(
          1, String(localized: "bots.slack.token.open", defaultValue: "Get config token"),
          String(
            localized: "bots.slack.token.step1",
            defaultValue: "In Slack app settings, find “Your App Configuration Tokens” and choose Generate Token.")),
        outside(String(localized: "bots.slack.connection.appSettings", defaultValue: "Slack app settings")) { [weak self] in
          self?.openLink("https://api.slack.com/apps")
        },
        step(
          2, String(localized: "bots.slack.token.step2Title", defaultValue: "Pick the workspace"),
          String(localized: "bots.slack.token.step2", defaultValue: "Select the workspace for your bot.")),
        step(
          3, String(localized: "bots.slack.token.step3Title", defaultValue: "Paste the Refresh Token"),
          String(localized: "bots.slack.token.step3", defaultValue: "Copy the Refresh Token and paste it below.")),
        (.custom(field), nil),
      ], footer: footer, to: &sections)
    let problem = accessPasted
      ? String(
        localized: "bots.slack.token.accessPasted",
        defaultValue: "That is the Access Token. Copy the Refresh Token, the one next to it.") : token.error
    if let problem { sections.append(errorSection(problem)) }
  }

  /// What happened, one way forward, and the codes for whoever reads them to support.
  private func addProblem(_ teamId: String, _ name: String, other: Bool, to sections: inout [Section]) {
    readNames([teamId])
    var told = marked(
      .value(
        title: other
          ? String(localized: "bots.slack.problem.otherUser", defaultValue: "A different Slack account approved the connection.")
          : String(localized: "bots.slack.problem.expired", defaultValue: "Slack sign-in didn’t finish."),
        subtitle: other
          ? String(
            localized: "bots.slack.problem.otherUserNext",
            defaultValue:
              "Someone signed in to another Slack account approved the Slack link, so \(name) can’t act as you. Get a new link and approve it while signed in to your own Slack account."
          )
          : String(
            localized: "bots.slack.problem.expiredNext",
            defaultValue: "The Slack link expired before anyone approved the connection.")), "slack")
    told.decor?.lines = 0
    add(
      [
        told,
        outside(String(localized: "bots.slack.setup.newLink", defaultValue: "Get a new link"), enabled: route.online) { [weak self] in
          self?.setUp(teamId)
        },
      ], to: &sections)
    sections.append(
      Section(
        header: String(localized: "common.details", defaultValue: "Details"),
        rows: [
          .value(title: String(localized: "bots.slack.problem.code", defaultValue: "Code"), value: other ? "other_user" : "link_expired"),
          .value(title: String(localized: "bots.slack.problem.computer", defaultValue: "Computer"), value: session.name),
          .value(title: String(localized: "bots.slack.problem.workspace", defaultValue: "Workspace"), value: names[teamId] ?? teamId),
        ]))
  }

  /// Each workspace's name, as one of the desktop's bots there reads it.
  private func readNames(_ teams: [String]) {
    for teamId in teams where names[teamId] == nil && route.online && asked.insert(teamId).inserted {
      guard let reader = session.bots.bots.first(where: { $0.slackApps.contains { $0.teamId == teamId } }) else { continue }
      Task {
        guard let team = try? await api.botSlack(botId: reader.id).team(teamId), team.installed, let name = team.teamName else { return }
        names[teamId] = name
        if !gone { refresh() }
      }
    }
  }
}
