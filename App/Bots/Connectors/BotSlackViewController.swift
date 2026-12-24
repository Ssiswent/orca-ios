import OrcaCore
import UIKit

/// The bot in one Slack workspace (connectors/MobileBotSlackPage.tsx). No team: its app was removed, but its Slack
/// people remain.
final class BotSlackViewController: BotConnectorPageController {
  private let teamId: String?

  init(route: BotRoute, teamId: String?) {
    self.teamId = teamId
    super.init(route: route)
    title = "Slack"
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    route.connectors.open()
  }

  private var model: BotConnectorsModel { route.connectors }

  override func build(_ bot: Bot) -> [Section] {
    let gone = teamId.map { !bot.slackTeamIds.contains($0) } ?? !bot.members.contains { $0.source == "slack" }
    if gone, !busy { goBackSoon() }
    let face = teamId.map { BotSlackFace(model.slack.value, failure: model.slack.failure, teamId: $0) }
    let team = teamId.flatMap { model.slack.value?.team($0) }
    let installed = team?.installed == true && face?.workspace != nil ? team : nil
    navigationItem.subtitle = face?.workspace
    setMenu("Slack", actions(installed))

    var sections: [Section] = []
    if installed != nil {
      sections.append(
        note(String(localized: "bots.slack.mentionLinePlain", defaultValue: "Mention @\(bot.name) in a channel or DM.")))
    } else if let face {
      sections.append(note(SlackText.line(face, session: session)))
    }
    if let teamId, let face, let next = face.next {
      sections.append(
        Section(rows: [
          .value(title: SlackText.fix(next), value: SlackText.status(face), navigates: next != .retry, enabled: route.online) {
            [weak self] in next == .retry ? self?.model.readSlack() : self?.setUp(teamId)
          }
        ]))
    }
    let requests = installed == nil
      ? [] : session.botReads.access.filter { $0.botId == bot.id && $0.source == "slack" && $0.workspaceId == installed?.teamId }
    addPeople(
      bot, teamId.map { bot.members(from: "slack", in: $0) } ?? bot.members.filter { $0.source == "slack" }, requests: requests,
      to: &sections)
    if let installed, let postAs = installed.postAs {
      let can = session.status?.supports(HostCapability.botSlackPostAs) == true
      let waits = installed.postAsPending != nil && installed.postAsPending != postAs
      sections.append(
        Section(
          header: String(localized: "bots.slack.replies", defaultValue: "Replies"),
          rows: [
            .value(
              title: String(localized: "bots.slack.postAs.title", defaultValue: "Post as"),
              value: BotSlackPostAsViewController.name(postAs, installed, session: session),
              subtitle: !can
                ? String(localized: "bots.slack.postAs.changeOn", defaultValue: "Change it on \(session.name)")
                : waits ? String(localized: "bots.slack.setup.waiting", defaultValue: "Waiting for Slack…") : nil, navigates: can,
              action: can
                ? { [weak self] in self.map { $0.push(BotSlackPostAsViewController(route: $0.route, teamId: installed.teamId ?? "")) } }
                : nil)
          ]))
    }
    if let teamId, session.status?.supports(HostCapability.botSlackScopedRemove) == true || team?.teamId != nil {
      sections.append(
        removeSection(
          from: face?.workspace ?? "Slack", bot,
          message: String(
            localized: "bots.slack.connection.removeNote",
            defaultValue: "Removing stops new work from Slack. It does not delete the app in Slack."),
          confirmLabel: String(localized: "bots.slack.connection.removeConfirm", defaultValue: "Remove")
        ) { [weak self] in self?.remove(teamId) })
    }
    return sections
  }

  private func actions(_ installed: BotSlackState?) -> [UIAction] {
    guard let installed else { return [] }
    var actions = [
      menuAction(
        String(localized: "bots.connectors.addAnotherWorkspace", defaultValue: "Add another workspace"), .plus, enabled: route.online
      ) { [weak self] in self?.setUp(nil) }
    ]
    if let appId = installed.appId?.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
      actions.append(
        menuAction(String(localized: "bots.slack.connection.appSettings", defaultValue: "Slack app settings"), .externalLink) {
          [weak self] in self?.openLink("https://api.slack.com/apps/\(appId)")
        })
    }
    if installed.updateAvailable, !installed.updateNeeded {
      actions.append(
        menuAction(
          String(localized: "bots.slack.connection.updatePermissions", defaultValue: "Update Slack permissions…"), .refreshCw,
          enabled: route.online
        ) { [weak self] in self?.setUp(installed.teamId) })
    }
    return actions
  }

  private func setUp(_ teamId: String?) {
    let from = self.teamId
    present(
      Self.sheet(
        BotSlackSetupViewController(route: route, teamId: teamId) { [weak self] installed in
          guard let self, installed != from else { return }
          self.push(BotSlackViewController(route: self.route, teamId: installed))
        }), animated: true)
  }

  private func remove(_ teamId: String) {
    busy = true
    refresh()
    Task {
      do {
        try await session.api.removeBotSlack(botId: route.botId, teamId: teamId)
        await model.rereadSlack()
        await session.refresh()
        busy = false
        goBack()
      } catch {
        Toast.shared.show(SlackText.error(error, session: session), kind: .error)
        await model.rereadSlack()
        busy = false
        refresh()
      }
    }
  }
}

/// Whose name replies from Orca carry in Slack (connectors/MobileSlackPostAsPage.tsx).
final class BotSlackPostAsViewController: BotConnectorPageController {
  private let teamId: String
  /// The pick before it is sent for approval.
  private var asked: String?
  private var opened = false
  private let follower = HostFollower()

  init(route: BotRoute, teamId: String) {
    self.teamId = teamId
    super.init(route: route)
    title = String(localized: "bots.slack.postAs.title", defaultValue: "Post as")
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  static func name(_ choice: String, _ installed: BotSlackState, session: HostSession) -> String {
    if choice == "computer" { return installed.computerName ?? session.name }
    return installed.poster.flatMap { $0.name.isEmpty ? nil : $0.name }
      ?? String(localized: "bots.slack.postAs.orcaUser", defaultValue: "Orca user")
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if navigationController == nil { follower.stop() }
  }

  override func build(_ bot: Bot) -> [Section] {
    guard let installed = route.connectors.slack.value?.team(teamId), installed.installed, let current = installed.postAs else {
      goBackSoon()
      return []
    }
    navigationItem.subtitle = installed.teamName
    // Once the desktop reports the change waiting or made, it speaks for it.
    if asked != nil, installed.postAs == asked || installed.postAsPending == asked { asked = nil }
    let waiting = [asked, installed.postAsPending].compactMap { $0 }.first { $0 != current }
    let sent = waiting != nil && (opened || installed.postAsPending == waiting)
    follower.set(sent) { [weak self] in await self?.route.connectors.rereadSlack() }
    func name(_ choice: String) -> String { Self.name(choice, installed, session: session) }

    var sections: [Section] = []
    let rows: [Styled] = ["person", "computer"].map { choice in
      let shown = name(choice)
      return (
        .check(
          title: String(localized: "bots.slack.postAs.viaOrca", defaultValue: "\(shown) (via Orca)"),
          subtitle: String(localized: "bots.slack.postAs.sample", defaultValue: "Ship it after that"), checked: choice == (waiting ?? current),
          enabled: route.online && !busy
        ) { [weak self] in self?.pick(choice, current: current, sent: sent) },
        Decor(fill: { cell in
          if choice == "person" {
            BotPersonFace.fill(cell, name: shown, kind: nil, url: installed.poster?.avatarUrl)
          } else {
            BotPersonFace.fill(cell, name: "", kind: "computer", url: nil)
          }
        })
      )
    }
    add(
      rows,
      footer: String(
        localized: "bots.slack.postAs.linePlain",
        defaultValue: "When you reply to a Slack thread from Orca, it posts as \(name(current))."), to: &sections)
    if let waiting {
      add(
        [
          outside(
            String(localized: "bots.slack.postAs.approve", defaultValue: "Approve in Slack"),
            subtitle: sent ? String(localized: "bots.slack.setup.waiting", defaultValue: "Waiting for Slack…") : nil, waiting: sent,
            enabled: route.online && !busy
          ) { [weak self] in self?.write(waiting) }
        ],
        footer: installed.installerName.map {
          String(
            localized: "bots.slack.postAs.waitingOn",
            defaultValue: "Switching to \(name(waiting)) needs \($0) to approve in Slack.")
        } ?? String(localized: "bots.slack.postAs.waiting", defaultValue: "Switching to \(name(waiting)) needs approval in Slack."),
        to: &sections)
    }
    return sections
  }

  private func pick(_ choice: String, current: String, sent: Bool) {
    opened = false
    asked = choice == current ? nil : choice
    refresh()
    // Picking what it already posts as takes a sent change back.
    if choice == current, sent { write(nil) }
  }

  private func write(_ postAs: String?) {
    call { [session] in SlackText.error($0, session: session) } _: { [weak self] in
      guard let self else { return }
      do {
        let link = try await self.session.api.setBotSlackPostAs(botId: self.route.botId, teamId: self.teamId, postAs: postAs)
        if let link, self.viewIfLoaded?.window != nil {
          self.opened = true
          self.openLink(link.authorizeUrl)
        }
      } catch {
        await self.route.connectors.rereadSlack()
        throw error
      }
      await self.route.connectors.rereadSlack()
    }
  }
}
