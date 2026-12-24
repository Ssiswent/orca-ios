import OrcaCore
import UIKit

/// Linear's and GitHub's words for what went wrong (connectors/mobile-connector-account-copy.ts); Google shares the
/// sign-in's own.
@MainActor
enum ConnectorAccountText {
  static func name(_ source: ConnectorTrip.Source) -> String {
    switch source {
    case .linear: "Linear"
    case .github: "GitHub"
    case .google: "Google"
    }
  }

  static func failure(_ failure: ConnectorFailure, _ source: ConnectorTrip.Source, session: HostSession) -> String {
    let service = name(source)
    guard session.connectionState == .connected else {
      return ConnectorText.failure(failure, service: service, session: session)
    }
    let linear = source == .linear
    switch failure.code {
    case ConnectorTrip.notRouted:
      return String(
        localized: "bots.host.errors.notRouted",
        defaultValue:
          "\(service)’s page has to open in Orca’s browser for \(session.name). Reconnect \(session.name), then start again.")
    case ConnectorTrip.onHost:
      return String(localized: "bots.connect.finishOnHost", defaultValue: "Finish connecting \(service) in Orca on \(session.name).")
    case "linear_off": return String(localized: "bots.linear.errors.off", defaultValue: "Linear is coming soon.")
    case "github_off": return String(localized: "bots.github.errors.off", defaultValue: "GitHub is coming soon.")
    case "expired":
      return linear
        ? String(
          localized: "bots.linear.errors.replaced",
          defaultValue: "Linear didn’t finish. A newer Linear or GitHub connect may have replaced it. Start again.")
        : String(
          localized: "bots.github.errors.replaced",
          defaultValue: "GitHub didn’t finish. A newer Linear or GitHub connect may have replaced it. Start again.")
    case "wrong_account":
      return linear
        ? String(
          localized: "bots.linear.errors.wrongAccount",
          defaultValue: "This sign-in was started from another Orca account. Connect Linear again from this one.")
        : String(
          localized: "bots.github.errors.wrongAccount",
          defaultValue: "This sign-in was started from another Orca account. Sign in with GitHub again from this one.")
    case "already_linked":
      return linear
        ? String(
          localized: "bots.linear.errors.alreadyLinked",
          defaultValue:
            "This Orca account is linked to another Linear user in that workspace. Unlink it from ⋯ on the Linear page first.")
        : String(
          localized: "bots.github.errors.alreadyLinked",
          defaultValue: "This Orca account is linked to another GitHub user. Unlink it from ⋯ on the GitHub page first.")
    case "not_a_member":
      return String(
        localized: "bots.linear.errors.notAMember", defaultValue: "Only full members of the Linear workspace can pick people from it.")
    case "linear_unavailable":
      return String(localized: "bots.linear.errors.unavailable", defaultValue: "Linear did not answer. Try again.")
    case "github_unavailable":
      return String(localized: "bots.github.errors.unavailable", defaultValue: "GitHub did not answer. Try again.")
    default: return ConnectorText.failure(failure, service: service, session: session)
    }
  }

  /// Its owner sees no point in asking again: the service isn't open yet.
  static func isOff(_ failure: ConnectorFailure?) -> Bool { failure?.code == "linear_off" || failure?.code == "github_off" }

  /// "Stably (linear.app/stably)".
  static func linearWorkspace(_ name: String, _ urlKey: String?) -> String {
    urlKey.flatMap { $0.isEmpty ? nil : $0 }.map { "\(name) (linear.app/\($0))" } ?? name
  }

  static func defaultBot(_ id: String?, session: HostSession) -> String {
    guard let id else { return String(localized: "bots.connect.askEachTime", defaultValue: "Ask which bot") }
    return session.bot(id: id)?.name ?? String(localized: "bots.connect.otherComputer", defaultValue: "A bot on another computer")
  }

  static let linearNotLinked = String(localized: "settings.bots.linearStatus.unlinked", defaultValue: "Not linked")
  static let linearNotInstalled = String(localized: "settings.bots.linearStatus.notInstalled", defaultValue: "Orca not installed")
  static let gitHubNotLinked = String(localized: "settings.bots.githubStatus.unlinked", defaultValue: "Not linked")
  static let gitHubNotInstalled = String(localized: "settings.bots.githubStatus.notInstalled", defaultValue: "Orca not installed")

  static func allRepositories(of account: String) -> String {
    String(localized: "bots.github.allRepositories", defaultValue: "All repositories of \(account)")
  }
}

/// Slack's row, status and error words (connectors/mobile-slack-copy.ts).
@MainActor
enum SlackText {
  static func line(_ face: BotSlackFace, session: HostSession) -> String {
    switch face {
    case .checking: String(localized: "bots.slack.setup.checking", defaultValue: "Checking Slack…")
    case .signedOut: String(localized: "bots.cloudSignIn.paused", defaultValue: "Paused while signed out")
    case .failed(let failure): error(failure, session: session)
    case .installed(_, let installer, _):
      String(localized: "bots.slack.connection.installedBy", defaultValue: "Installed by \(installer ?? "")")
    case .waiting: String(localized: "bots.slack.connection.waiting", defaultValue: "Waiting for the install in Slack.")
    case .notCreated: String(localized: "bots.slack.connection.none", defaultValue: "Not in Slack yet.")
    case .unfinished: String(localized: "bots.slack.connection.unfinished", defaultValue: "Slack setup did not finish.")
    }
  }

  static func status(_ face: BotSlackFace) -> String? {
    switch face {
    case .checking: nil
    case .signedOut: String(localized: "bots.cloudSignIn.needsSignIn", defaultValue: "Needs sign-in")
    case .failed: String(localized: "settings.bots.slackStatus.unknown", defaultValue: "Can’t check")
    case .installed(_, _, let updateNeeded): updateNeeded ? updateNeededText : nil
    case .waiting: String(localized: "settings.bots.slackStatus.waiting", defaultValue: "Waiting for install")
    case .notCreated, .unfinished: String(localized: "settings.bots.slackStatus.notInstalled", defaultValue: "Not installed")
    }
  }

  static let updateNeededText = String(localized: "settings.bots.slackStatus.updateNeeded", defaultValue: "Update needed")

  static func fix(_ next: BotSlackFace.Next) -> String {
    switch next {
    case .retry: String(localized: "bots.slack.setup.retry", defaultValue: "Try again")
    case .add: String(localized: "bots.slack.connection.add", defaultValue: "Add to Slack")
    case .finish: String(localized: "bots.slack.connection.finish", defaultValue: "Finish setup")
    case .update: String(localized: "bots.slack.connection.update", defaultValue: "Update in Slack")
    }
  }

  static func error(_ error: Error, session: HostSession) -> String {
    let failure = error as? ConnectorFailure ?? ConnectorFailure(code: "failed", detail: (error as? RPCError)?.message)
    guard session.connectionState == .connected else {
      return String(localized: "bots.items.write.offline", defaultValue: "\(session.name) is offline.")
    }
    switch failure.code {
    case "signed_out", "account_changed", "rate_limited", "cloud_unreachable":
      return ConnectorText.failure(failure, service: "Slack", session: session)
    case "invalid_request":
      return String(
        localized: "bots.slack.errors.notAToken", defaultValue: "That is not a configuration refresh token. It starts with xoxe-.")
    case "grant_expired":
      return String(
        localized: "bots.slack.errors.grantExpired",
        defaultValue: "Slack no longer accepts this workspace’s token. Generate a new one and paste it.")
    case "slack_unavailable":
      return String(localized: "bots.slack.errors.slackUnavailable", defaultValue: "Slack did not answer. Try again.")
    case "slack_refused":
      if failure.isSlackOrcaLimit {
        return String(
          localized: "bots.slack.errors.orcaLimit",
          defaultValue: "Orca can’t add more bots to this Slack workspace right now. You can still connect only this one.")
      }
      return failure.detail.map {
        String(localized: "bots.slack.errors.slackRefusedReason", defaultValue: "Slack refused to set up the app: \($0)")
      } ?? String(localized: "bots.slack.errors.slackRefused", defaultValue: "Slack refused to set up the app.")
    case "unknown_bot":
      return String(
        localized: "bots.slack.errors.unknownBot", defaultValue: "Orca Cloud has not seen this bot yet. Try again in a minute.")
    case "wrong_workspace":
      return String(
        localized: "bots.slack.errors.wrongWorkspace",
        defaultValue: "This bot’s Slack app is in another workspace. Remove it from Slack first.")
    case "not_installed": return String(localized: "bots.slack.errors.notInstalled", defaultValue: "Add this bot to Slack first.")
    default:
      if let detail = failure.detail, !detail.isEmpty { return detail }
      let generic = String(localized: "bots.errors.generic", defaultValue: "Something went wrong. Try again.")
      return ["", "failed", "cloud_error"].contains(failure.code) ? generic : "\(generic) (\(failure.code))"
    }
  }
}
