import OrcaCore
import Foundation

/// A failure the desktop sent by code, in this phone's language; its own English otherwise (bots/bot-failure-copy.ts).
enum BotFailureText {
  static func text(_ error: Error) -> String {
    let failure = (error as? RPCError).flatMap { BotFailure($0.data?["botFailure"]) }
    return failure.flatMap(words) ?? TasksViewController.message(error)
  }

  static func text(_ message: String, _ failure: BotFailure?) -> String { failure.flatMap(words) ?? message }

  private static func words(_ failure: BotFailure) -> String? {
    func value(_ name: String) -> String { failure.params[name] ?? "" }
    let name = value("name")
    let host = value("host")
    let detail = value("detail")
    switch failure.code {
    case "groupChangedBeforeSend":
      return String(localized: "bots.failures.groupChangedBeforeSend", defaultValue: "The group changed. Review the current members before sending.")
    case "groupEmptyBeforeSend":
      return String(localized: "bots.failures.groupEmptyBeforeSend", defaultValue: "Every bot has left this group. Add a bot before sending.")
    case "groupEmptyBeforeThread":
      return String(localized: "bots.failures.groupEmptyBeforeThread", defaultValue: "Every bot has left this group. Add a bot before starting a thread.")
    case "groupRequestUnverifiable":
      return String(localized: "bots.failures.groupRequestUnverifiable", defaultValue: "The original queued group request cannot be verified.")
    case "groupTurnInactive":
      return String(localized: "bots.failures.groupTurnInactive", defaultValue: "This group request or member is no longer active.")
    case "groupBotUnavailable":
      return String(localized: "bots.failures.groupBotUnavailable", defaultValue: "This bot is paused or unavailable. No other bot was substituted.")
    case "groupBotTwice": return String(localized: "bots.failures.groupBotTwice", defaultValue: "Choose each bot once.")
    case "groupBotGone":
      return String(localized: "bots.failures.groupBotGone", defaultValue: "A selected bot is no longer available.")
    case "groupChanged":
      return String(localized: "bots.failures.groupChanged", defaultValue: "The group changed. Reopen this dialog and try again.")
    case "groupReplierGone":
      return String(localized: "bots.failures.groupReplierGone", defaultValue: "Choose a current member in Room replies.")
    case "groupReplierNotMember":
      return String(localized: "bots.failures.groupReplierNotMember", defaultValue: "Choose a room member under Replies: first.")
    case "groupNeedsLocalBot":
      return String(localized: "bots.failures.groupNeedsLocalBot", defaultValue: "This group needs at least one bot on this computer.")
    case "groupNameTaken":
      return String(localized: "bots.failures.groupNameTaken", defaultValue: "\(name) is already in this group. Members need different names so mentions stay unambiguous.")
    case "groupPeerTooOld":
      return String(localized: "bots.failures.groupPeerTooOld", defaultValue: "Update Orca on \(host) to add its bots to a group.")
    case "groupPostFromHost":
      return String(localized: "bots.failures.groupPostFromHost", defaultValue: "To post in a group with bots on other computers, use \(host).")
    case "groupMentionAmbiguous":
      return String(localized: "bots.failures.groupMentionAmbiguous", defaultValue: "Correct the ambiguous bot mention before sending.")
    case "groupMentionUnavailable":
      return String(localized: "bots.failures.groupMentionUnavailable", defaultValue: "Correct the unavailable or ambiguous bot mention before sending.")
    case "groupMailNeverStarted":
      return String(localized: "bots.failures.groupMailNeverStarted", defaultValue: "This mail never started a turn.")
    case "groupRemoteCompact":
      return String(localized: "bots.failures.groupRemoteCompact", defaultValue: "\(name) runs on \(host), so it can't be compacted from here.")
    case "groupRemoteUnreachable":
      return String(localized: "bots.failures.groupRemoteUnreachable", defaultValue: "Couldn't reach \(host). \(detail)")
    case "groupRemoteUnreachableRetry":
      return String(localized: "bots.failures.groupRemoteUnreachableRetry", defaultValue: "Couldn't reach \(host). \(detail) Post again to retry.")
    case "groupAttachmentsUnavailable":
      return String(localized: "bots.failures.groupAttachmentsUnavailable", defaultValue: "This computer can't take attachments right now. Try sending again in a moment.")
    case "groupAttachFailed":
      return String(localized: "bots.failures.groupAttachFailed", defaultValue: "Couldn't attach the files. Try sending again in a moment.")
    default: return nil
    }
  }
}
