import OrcaCore
import UIKit

/// What Google's pages say (connectors/google-host-copy-text.ts, MobileGoogleReadinessGroup.tsx).
@MainActor
enum GoogleText {
  /// Where to get a Desktop app client file; the page is always Orca's own constant.
  private static let steps = String(
    localized: "hostCopy.desktopClientSteps",
    defaultValue:
      "In Google Cloud Console, open Credentials (\("https://console.cloud.google.com/apis/credentials")), choose Create credentials › OAuth client ID › Desktop app, then click Download JSON in the \"OAuth client created\" dialog.")

  /// The host's code for what went wrong, in this phone's language; nil for any other code.
  static func code(_ code: String?) -> String? {
    switch code {
    case "googleSignInNetwork":
      String(
        localized: "hostCopy.googleSignInNetwork",
        defaultValue: "Orca couldn’t reach Google from this computer. Check your VPN, proxy or HTTPS inspection, then try again.")
    case "googleSignInInvalidClient":
      String(
        localized: "hostCopy.googleSignInInvalidClient",
        defaultValue: "Google rejected this app’s client secret. Download the client file again and import it in Orca.")
    case "googleSignInInvalidGrant":
      String(
        localized: "hostCopy.googleSignInInvalidGrant",
        defaultValue: "Google says this sign-in was already used or has expired. Start again in Orca.")
    case "googleSignInRefused":
      String(localized: "hostCopy.googleSignInRefused", defaultValue: "Google didn’t finish the sign-in. Start again in Orca.")
    case "googleSignInNoAccount":
      String(localized: "hostCopy.googleSignInNoAccount", defaultValue: "Google didn’t say which account signed in. Try again.")
    case "googleSignInNoRefreshToken":
      String(localized: "hostCopy.googleSignInNoRefreshToken", defaultValue: "Google didn’t return a lasting sign-in. Try again.")
    case "googleSignInSaveFailed":
      String(
        localized: "hostCopy.googleSignInSaveFailed", defaultValue: "Orca couldn’t save the Google account on this computer. Try again.")
    case "googleSignInExpired":
      String(localized: "hostCopy.googleSignInExpired", defaultValue: "The Google sign-in expired. Start again in Orca.")
    case "googleSignInCancelled":
      String(localized: "hostCopy.googleSignInCancelled", defaultValue: "The Google sign-in was cancelled.")
    case "googleSignInPortUnavailable":
      String(
        localized: "hostCopy.googleSignInPortUnavailable", defaultValue: "Orca couldn't open a local port for Google to return to.")
    case "googleSignInFailed":
      String(localized: "hostCopy.googleSignInFailed", defaultValue: "The Google sign-in failed. Start again in Orca.")
    case "googleSignInNotStarted":
      String(localized: "hostCopy.googleSignInNotStarted", defaultValue: "The Google sign-in did not start.")
    case "googleClientFileTooLarge":
      String(
        localized: "hostCopy.googleClientFileTooLarge", defaultValue: "This file is too large to be a Google client file. \(steps)")
    case "googleClientFileNotJson":
      String(
        localized: "hostCopy.googleClientFileNotJson", defaultValue: "This isn't a Google client file (it isn't JSON). \(steps)")
    case "googleClientFileNotClient":
      String(localized: "hostCopy.googleClientFileNotClient", defaultValue: "This isn't a Google client file. \(steps)")
    case "googleClientFileServiceAccount":
      String(
        localized: "hostCopy.googleClientFileServiceAccount",
        defaultValue: "This is a service-account key, which can't sign a person in. Choose a Desktop app client instead. \(steps)")
    case "googleClientFileSavedSignIn":
      String(
        localized: "hostCopy.googleClientFileSavedSignIn",
        defaultValue: "This is a saved Google sign-in, not a client file. Don't share it; Orca signs you in itself. \(steps)")
    case "googleClientFileWebClient":
      String(
        localized: "hostCopy.googleClientFileWebClient", defaultValue: "This is a Web app client. Choose a Desktop app client. \(steps)")
    case "googleClientFileNotOAuth":
      String(localized: "hostCopy.googleClientFileNotOAuth", defaultValue: "This isn't a Google OAuth client file. \(steps)")
    case "googleClientFileNoSecret":
      String(
        localized: "hostCopy.googleClientFileNoSecret",
        defaultValue:
          "This Desktop app client file has no client secret. Google includes it only in the file you download right after creating a client. \(steps)"
      )
    case "googleClientFileDamaged":
      String(localized: "hostCopy.googleClientFileDamaged", defaultValue: "This Desktop app client file is damaged. \(steps)")
    case "googleReadinessUnreachable":
      String(localized: "hostCopy.googleReadinessUnreachable", defaultValue: "Couldn't reach Google.")
    default: nil
    }
  }

  static func use(_ key: String) -> (label: String, icon: Lucide) {
    switch key {
    case "gmail": (String(localized: "chat.botCards.google.choice.gmail", defaultValue: "Gmail"), .mail)
    case "calendar": (String(localized: "chat.botCards.google.choice.calendar", defaultValue: "Calendar"), .calendarDays)
    case "files": (String(localized: "chat.botCards.google.choice.files", defaultValue: "Drive, Docs and Sheets"), .folder)
    default: (String(localized: "bots.google.service.contacts", defaultValue: "Find people by name"), .users)
    }
  }

  static func state(_ service: GoogleStatus.Service, signsIn: Bool, host: String) -> String {
    switch service.state {
    case "ready": String(localized: "bots.google.state.ready", defaultValue: "Ready")
    case "api-disabled": String(localized: "bots.google.state.apiOff", defaultValue: "Turned off in Google Cloud")
    case "needs-permission":
      signsIn
        ? String(localized: "bots.google.state.notAllowed", defaultValue: "You didn’t allow it")
        : String(localized: "bots.google.state.allowOnHost", defaultValue: "Allow again on \(host)")
    case "blocked-by-admin":
      String(localized: "bots.google.state.adminBlocked", defaultValue: "Your company’s Google admin blocked it")
    default:
      code(service.detailCode) ?? service.detail ?? String(localized: "bots.google.state.error", defaultValue: "Couldn’t check")
    }
  }

  static func toFix(_ count: Int) -> String {
    count == 1
      ? String(localized: "bots.google.headline.toFixOne", defaultValue: "Almost there: 1 thing to fix")
      : String(localized: "bots.google.headline.toFix", defaultValue: "Almost there: \(count) things to fix")
  }

  static func ended(_ account: GoogleStatus.Account, signsIn: Bool, host: String) -> String {
    let line = signsIn
      ? String(localized: "bots.google.headline.ended", defaultValue: "Google access ended.")
      : String(localized: "bots.google.headline.endedOnHost", defaultValue: "Google access ended. Sign in again on \(host).")
    return account.reason.map { "\(line)\n\($0)" } ?? line
  }

  static func signInError(_ failure: ConnectorFailure, session: HostSession) -> String {
    if session.connectionState != .connected || failure.code == ConnectorTrip.notRouted {
      return ConnectorAccountText.failure(failure, .google, session: session)
    }
    return code(failure.code) ?? failure.detail
      ?? String(localized: "bots.google.signInRun.failed", defaultValue: "The Google sign-in failed. Try again.")
  }

  /// Nil when nobody but the owner can ask; else what turning it on lets the others do.
  static func warning(_ bot: Bot) -> String? {
    let askers = bot.otherAskers
    guard !askers.isEmpty else { return nil }
    let who = ConnectorText.names(askers)
    return String(
      localized: "bots.google.turnOn.warning",
      defaultValue: "\(who) will be able to have \(bot.name) read and send your email, calendar and files.")
  }
}
