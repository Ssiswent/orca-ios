import OrcaCore
import UIKit

/// Everything a bot is connected to, and Add a connector (connectors/connector-entry-rows.tsx).
final class BotConnectorsViewController: BotConnectorPageController {
  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "settings.bots.connectors", defaultValue: "Connectors")
    route.connectors.open()
    // Only the apps' servers are checked here.
    route.tools.open(self, scope: .apps)
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if navigationController == nil { route.tools.close(self) }
  }

  isolated deinit { route.tools.close(self) }

  override func build(_ bot: Bot) -> [Section] {
    let model = route.connectors
    let orgs = model.github.value?.installations(of: bot) ?? []
    var rows: [Styled] = []
    for entry in model.entries(bot) {
      rows.append(row(entry, bot))
      if case .github(let org) = entry.kind, org == nil || org?.installationId == orgs.last?.installationId { rows += removedOrgs(bot) }
    }
    rows.append(
      (
        .value(icon: .plus, title: String(localized: "settings.bots.addConnector", defaultValue: "Add a connector")) { [weak self] in
          self.map { $0.push(BotAddConnectorViewController(route: $0.route)) }
        }, nil
      ))
    var sections: [Section] = []
    add(rows, to: &sections)
    return sections
  }

  private func row(_ entry: BotConnectorEntry, _ bot: Bot) -> Styled {
    let model = route.connectors
    let title = ConnectorText.titled(entry.service, entry.place)
    let open: () -> Void = { [weak self] in
      guard let self else { return }
      Self.open(entry, route: self.route, from: self.navigationController)
    }
    let manage = String(localized: "bots.connectors.manageOn", defaultValue: "Manage on \(session.name)")
    switch entry.kind {
    case .slack(let teamId):
      let face = teamId.map { BotSlackFace(model.slack.value, failure: model.slack.failure, teamId: $0) }
      return marked(
        .value(
          title: title, value: face?.next == .finish ? nil : face.flatMap(SlackText.status),
          subtitle: face.map { SlackText.line($0, session: session) }, navigates: true, action: open), "slack")
    case .linear(let link):
      let linked = model.linear.value?.workspace(link.workspaceId)
      let status = model.linear.value == nil
        ? nil : linked == nil ? ConnectorAccountText.linearNotLinked : linked?.installed == true ? nil : ConnectorAccountText.linearNotInstalled
      return marked(
        .value(
          title: title, value: status,
          subtitle: link.urlKey.map { String(localized: "bots.linear.address", defaultValue: "linear.app/\($0)") }, navigates: true,
          action: open), "linear")
    case .github(let org):
      let state = model.github.value
      let status = state == nil || org != nil
        ? nil : state?.linked == true ? ConnectorAccountText.gitHubNotInstalled : ConnectorAccountText.gitHubNotLinked
      return marked(
        .value(
          title: title, value: status,
          subtitle: org.map {
            $0.repositories?.joined(separator: ", ")
              ?? String(localized: "bots.github.allRepositoriesShort", defaultValue: "All repositories")
          }, navigates: true, action: open), "github")
    case .google:
      let emails = model.googleEmails
      return marked(
        .value(title: title, subtitle: emails.isEmpty ? nil : emails.joined(separator: ", "), navigates: true, action: open), "google")
    case .webhooks:
      let hooks = model.hooks ?? []
      return (
        .value(
          icon: .webhook, title: title, value: WebhookText.rowStatus(hooks), subtitle: WebhookText.rowLine(hooks), navigates: true,
          action: open), nil
      )
    case .chatApp(let app):
      return marked(.value(title: title, subtitle: manage, navigates: true, action: open), app.source)
    case .iMessage: return marked(.value(title: title, subtitle: manage), "imessage")
    case .composio(let connection, let problem):
      let line: String
      if let problem {
        line = Self.problemLine(problem) + ConnectorText.separator + ConnectorText.viaComposio
      } else if connection.active {
        line = connection.label.map { $0 + ConnectorText.separator + ConnectorText.viaComposio }
          ?? String(localized: "bots.composio.viaComposioLine", defaultValue: "Via Composio")
      } else {
        line = String(localized: "bots.composio.signedOut", defaultValue: "Signed out · \(ConnectorText.viaComposio)")
      }
      return (
        .value(icon: .blocks, title: title, subtitle: line, navigates: problem == nil, action: open),
        Decor(
          image: AppLogos.shared.image(connection.app), lineColor: problem == nil ? nil : Palette.agentQuestion,
          accessory: problem.map(fixButton))
      )
    case .composioProblem(let problem):
      return (
        .value(icon: .blocks, title: title, subtitle: Self.problemLine(problem)) { [weak self] in self?.fix(problem) },
        Decor(lineColor: Palette.agentQuestion, accessory: fixButton(problem))
      )
    case .app(let tool, let app, let problem):
      let usual: String?
      if let app, app.signsIn, tool.signIn == nil, !tool.keyMissing, problem == nil, route.tools.checked {
        usual = ToolText.line(.signedIn, host: session.name)
      } else {
        usual = app.flatMap { ToolText.line(ofApp: $0.id) }
      }
      let face = BotToolRow(tool, problem: problem, host: session.name, usual: usual)
      return (
        .value(icon: .wrench, title: title, subtitle: face.line, navigates: true) { [weak self] in
          guard let self else { return }
          self.push(BotToolViewController(route: self.route, name: tool.name, signInFirst: face.signsIn && self.route.online))
        }, Decor(image: app.flatMap { AppLogos.shared.image($0.id) }, lineColor: face.color, lines: face.lines)
      )
    }
  }

  /// Orgs the bot was taken off that still have Orca installed.
  private func removedOrgs(_ bot: Bot) -> [Styled] {
    guard let state = route.connectors.github.value, state.linked else { return [] }
    return state.installations.filter { bot.removedGitHubInstallations.contains($0.installationId) }.map { org in
      let button = Self.rowButton(
        String(localized: "bots.connectors.addBack", defaultValue: "Add back"), enabled: !route.locked,
        label: String(localized: "bots.connectors.addBackNamed", defaultValue: "Add \(org.login) back")
      ) { [weak self] in self?.save(bot.gitHub(addingBack: org.installationId)) }
      return (
        .value(title: ConnectorText.titled("GitHub", org.login)), Decor(image: ConnectorMark.logo("github", size: 20), accessory: button)
      )
    }
  }

  static func problemLine(_ problem: ComposioProblem) -> String {
    problem == .key
      ? String(localized: "bots.composio.keyRejected", defaultValue: "Key not accepted")
      : String(localized: "bots.composio.signInsUnreadShort", defaultValue: "Couldn’t read sign-ins")
  }

  private func fixButton(_ problem: ComposioProblem) -> UIButton {
    Self.rowButton(
      problem == .key
        ? String(localized: "bots.composio.fixKey", defaultValue: "Fix key")
        : String(localized: "bots.composio.checkAgain", defaultValue: "Check again"), enabled: route.online
    ) { [weak self] in self?.fix(problem) }
  }

  private func fix(_ problem: ComposioProblem) {
    if problem == .key {
      present(BotComposioKeyViewController.sheet(BotComposioKeyViewController(route: route)), animated: true)
    } else {
      route.connectors.readComposio()
    }
  }

  /// Opens the page of one entry.
  static func open(_ entry: BotConnectorEntry, route: BotRoute, from navigation: UINavigationController?) {
    let page: UIViewController
    switch entry.kind {
    case .slack(let teamId): page = BotSlackViewController(route: route, teamId: teamId)
    case .linear(let link): page = BotLinearViewController(route: route, workspaceId: link.workspaceId)
    case .github(let org): page = BotGitHubViewController(route: route, installationId: org?.installationId)
    case .google: page = BotGoogleViewController(route: route)
    case .webhooks: page = BotWebhooksViewController(route: route)
    case .chatApp: page = BotWhoCanAskViewController(route: route, only: entry.id)
    case .composio(let connection, _): page = BotComposioAppViewController(route: route, app: connection.app, label: connection.label)
    case .composioProblem(let problem):
      guard problem == .key else {
        page = BotConnectorsViewController(route: route)
        break
      }
      navigation?.present(BotComposioKeyViewController.sheet(BotComposioKeyViewController(route: route)), animated: true)
      return
    case .app(let tool, _, _): page = BotToolViewController(route: route, name: tool.name, signInFirst: false)
    case .iMessage: return
    }
    if navigation?.topViewController is Self, page is Self { return }
    navigation?.pushViewController(page, animated: true)
  }
}
