import OrcaCore
import UIKit

/// Pages of a bot's Settings its chat's cards lead to.
extension SessionViewController {
  private func route(_ botId: String) -> BotRoute {
    let route = BotRoute(session: session, botId: botId)
    route.start()
    return route
  }

  func openBotPage(_ botId: String, _ page: ChatBotPage) {
    let route = route(botId)
    let push = { [weak self] (page: UIViewController) in
      self?.navigationController?.pushViewController(page, animated: true)
      return
    }
    let set = { [weak self] (setup: BotConnectorSetupController) in
      self?.present(BotConnectorPageController.sheet(setup), animated: true)
      return
    }
    switch page {
    case .soul: push(BotSoulViewController(route: route))
    case .memory: push(BotMemoryViewController(route: route))
    case .settings: push(BotSettingsViewController(route: route))
    case .tools: push(BotToolsViewController(route: route))
    case .addConnector: push(BotAddConnectorViewController(route: route))
    case .connector(let source):
      switch source {
      case "slack": set(BotSlackSetupViewController(route: route, teamId: nil) { _ in })
      case "linear": set(BotLinearSetupViewController(route: route, workspaceId: nil) { _ in })
      case "google": set(BotGoogleSetupViewController(route: route))
      // More of GitHub is picked on its install page, from Add a connector.
      case "github" where route.bot?.raw["github"]?.objectValue != nil: push(BotAddConnectorViewController(route: route))
      case "github": set(BotGitHubSetupViewController(route: route) {})
      default: push(BotConnectorsViewController(route: route))
      }
    }
  }

  /// Signs in for the setup running in the bot's chat, then turns Google on for it.
  func signInToGoogle(_ run: GoogleSetupRun) {
    present(BotConnectorPageController.sheet(BotGoogleSetupViewController(route: route(run.botId), setup: run)), animated: true)
  }
}
