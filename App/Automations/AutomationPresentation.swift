import OrcaCore
import UIKit

/// The words an automation page shows for runs, dates and owners (automation-run-presentation.ts,
/// automation-orphan-issue-copy.ts, automation-run-row-words.ts).
@MainActor
enum AutomationPresentation {
  static func status(_ status: String) -> String {
    switch status {
    case "pending": String(localized: "automations.mobile.pending", defaultValue: "Pending")
    case "dispatching": String(localized: "automations.mobile.starting", defaultValue: "Starting")
    case "dispatched": String(localized: "automations.mobile.dispatched", defaultValue: "Dispatched")
    case "completed": String(localized: "automations.mobile.completed", defaultValue: "Completed")
    case "skipped_precheck": String(localized: "automations.mobile.skippedPrecheck", defaultValue: "Skipped · precheck")
    case "skipped_missed":
      String(localized: "automations.mobile.skippedMissedSchedule", defaultValue: "Skipped · missed schedule")
    case "skipped_unavailable":
      String(localized: "automations.mobile.skippedHostUnavailable", defaultValue: "Skipped · host unavailable")
    case "skipped_needs_interactive_auth":
      String(localized: "automations.mobile.skippedSignInNeeded", defaultValue: "Skipped · sign-in needed")
    case "dispatch_failed": String(localized: "automations.mobile.couldNotStart", defaultValue: "Could not start")
    default: String(localized: "automations.mobile.unknownResult", defaultValue: "Unknown result")
    }
  }

  /// Medium date, short time, in the automation's own zone when it names one.
  static func date(_ milliseconds: Double?, timezone: String? = nil) -> String {
    guard let milliseconds else { return String(localized: "automations.mobile.notReported", defaultValue: "Not reported") }
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    if let timezone, let zone = TimeZone(identifier: timezone) { formatter.timeZone = zone }
    return formatter.string(from: Date(timeIntervalSince1970: milliseconds / 1000))
  }

  /// The schedule, with its time zone only when it isn't the phone's (automation-schedule-label.ts).
  static func schedule(_ automation: Automation) -> String {
    guard automation.hasSchedule else {
      return automation.once
        ? String(localized: "automations.mobile.once", defaultValue: "Once")
        : String(localized: "automations.botTarget.noSchedule", defaultValue: "Only on events")
    }
    let schedule = AutomationWhenRows.label(automation.rrule)
    return automation.timezone.isEmpty || automation.timezone == TimeZone.current.identifier
      ? schedule : "\(schedule) · \(automation.timezone)"
  }

  /// The next run in the phone's words: today, tomorrow, a weekday this week, else its date
  /// (automation-next-run-label.ts).
  static func nextRun(_ automation: Automation) -> String {
    guard automation.enabled else {
      return String(localized: "automations.mobile.noNextScheduledRun", defaultValue: "No next scheduled run")
    }
    guard let due = automation.runsNextAt else {
      return automation.hasSchedule
        ? String(localized: "automations.mobile.noNextScheduledRun", defaultValue: "No next scheduled run")
        : String(localized: "automations.botEvents.nextRun", defaultValue: "Runs on events")
    }
    let at = Date(timeIntervalSince1970: due / 1000)
    let time = at.formatted(date: .omitted, time: .shortened)
    let calendar = Calendar.current
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: .now), to: calendar.startOfDay(for: at)).day ?? 0
    switch days {
    case 0: return String(localized: "automations.mobile.nextRunToday", defaultValue: "Next run today at \(time)")
    case 1: return String(localized: "automations.mobile.nextRunTomorrow", defaultValue: "Next run tomorrow at \(time)")
    case 2...6:
      let day = at.formatted(.dateTime.weekday(.wide))
      return String(localized: "automations.mobile.nextRunWeekday", defaultValue: "Next run \(day) at \(time)")
    default: return String(localized: "automations.mobile.nextRunDate", defaultValue: "Next run \(date(due))")
    }
  }

  /// What fired a run: Run now, the event's source (in English, as the official row words), or `scheduled`.
  static func trigger(_ run: AutomationRun, scheduled: String) -> String {
    switch run.trigger {
    case "manual": String(localized: "automations.mobile.runNow", defaultValue: "Run now")
    case "event":
      switch run.eventSource {
      case "github": "GitHub"
      case "slack": "Slack"
      case "linear": "Linear"
      case "webhook": "Webhook"
      case "gmail": "Gmail"
      case "calendar": "Calendar"
      default: "Event"
      }
    default: scheduled
    }
  }

  /// A row's one line: its schedule and project, or what broke its owner (AutomationList.tsx automationRowSubtitle).
  static func line(_ automation: Automation, project: String?) -> String {
    automation.orphanIssue.map(orphanIssue) ?? [schedule(automation), project].compactMap { $0 }.joined(separator: " · ")
  }

  /// A run matches the Runs page's Outcome choice.
  static func matches(_ run: AutomationRun, outcome: String) -> Bool {
    switch outcome {
    case "all": true
    case "skipped": run.status.hasPrefix("skipped_")
    case "active": ["pending", "dispatching", "dispatched"].contains(run.status)
    default: run.status == outcome
    }
  }

  /// Why the owner can't run it, in this language when the host's English is one the official app translates.
  static func orphanIssue(_ issue: String) -> String {
    switch issue {
    case "Its SSH host is no longer registered.":
      String(localized: "automations.orphanIssues.targetMissing", defaultValue: "Its SSH host is no longer registered.")
    case "Its SSH host was removed and re-added, so it must be re-adopted.":
      String(
        localized: "automations.orphanIssues.targetReplaced",
        defaultValue: "Its SSH host was removed and re-added, so it must be re-adopted.")
    case "It is stored here but scheduled against a remote runtime.":
      String(
        localized: "automations.orphanIssues.scheduledElsewhere",
        defaultValue: "It is stored here but scheduled against a remote runtime.")
    case "Its project no longer exists, so its host cannot be resolved.":
      String(
        localized: "automations.orphanIssues.projectMissing",
        defaultValue: "Its project no longer exists, so its host cannot be resolved.")
    case "Its project could not be checked from here, so its host is unconfirmed.":
      String(
        localized: "automations.orphanIssues.projectUnverified",
        defaultValue: "Its project could not be checked from here, so its host is unconfirmed.")
    case "Its workspace spans more than one host, so it has no single owner.":
      String(
        localized: "automations.orphanIssues.workspaceHostAmbiguous",
        defaultValue: "Its workspace spans more than one host, so it has no single owner.")
    case "Its stored host record is incomplete.":
      String(localized: "automations.orphanIssues.malformed", defaultValue: "Its stored host record is incomplete.")
    case "Edit this automation and reselect its host before running it.":
      String(
        localized: "automations.orphanIssues.hostReselection",
        defaultValue: "Edit this automation and reselect its host before running it.")
    default: issue
    }
  }

  /// The computer is too old for the phone's automations (automation-error.ts automationUpdateRefusal).
  static func isOutdated(_ error: Error?) -> Bool {
    guard let error = error as? RPCError else { return false }
    return ["forbidden", "method_not_found"].contains(error.code)
  }

  /// Why an automation call failed (automation-error.ts automationErrorMessage).
  static func failure(_ error: Error) -> String {
    switch (error as? RPCError)?.code {
    case "automation_owner_changed":
      return String(
        localized: "automations.mobile.ownerChanged", defaultValue: "This automation's host changed. Reload it before continuing.")
    case "automation_target_removed":
      return String(
        localized: "automations.mobile.targetRemoved",
        defaultValue: "This automation's SSH host was removed, so it cannot run. Delete it or re-add that host.")
    case "automation_owner_fencing_required":
      return String(
        localized: "automations.mobile.fencingRequired",
        defaultValue: "This automation is pinned to an SSH host, so the request must name the host it expects.")
    case "automation_destination_invalid":
      return invalidDestination
    default: break
    }
    if isOutdated(error) {
      return String(
        localized: "automations.mobile.hostUnavailable",
        defaultValue: "Automations are unavailable on this host. Update Orca on that host and reconnect.")
    }
    switch error as? AutomationEditError {
    case .unknownDestination: return invalidDestination
    case .agentDiscoveryUnavailable:
      return String(
        localized: "automations.mobile.agentDiscoveryUnavailable",
        defaultValue: "Agent discovery is unavailable for this project host. Saved agent choices are preserved.")
    case .agentCheckUnavailable:
      return String(
        localized: "automations.mobile.agentVerificationUnavailable",
        defaultValue: "This host cannot verify agents for this project. Update the host and try again.")
    case nil: break
    }
    switch error as? ConnectionError {
    case .interrupted, .timedOut:
      return String(
        localized: "automations.mobile.outcomeUnknown",
        defaultValue: "The host may have applied this action. Refresh to check before trying again.")
    case nil: break
    default:
      return String(
        localized: "automations.mobile.hostUnreachable",
        defaultValue: "Could not reach this host. Reconnect, then refresh to check its current state.")
    }
    return String(
      localized: "automations.mobile.actionFailed", defaultValue: "Could not complete this action on the host. Refresh and try again.")
  }

  private static let invalidDestination = String(
    localized: "automations.mobile.invalidDestination",
    defaultValue: "That host is no longer available on this authority. Pick a host and try again.")

  /// A failed run's reason by its code; an unknown code, or params it can't use, keeps the host's English.
  static func runError(_ run: AutomationRun) -> String? {
    guard let error = run.error else { return nil }
    let params = run.errorParams
    guard let code = run.errorCode else { return AutomationRun.blockedPrompt(error).map(blocked) ?? error }
    switch code {
    case "noDispatchHost":
      return String(
        localized: "automations.runFailures.noDispatchHost", defaultValue: "No Orca window was available to launch the automation.")
    case "unevaluableSchedule":
      return String(
        localized: "automations.runFailures.unevaluableSchedule",
        defaultValue: "Orca could not evaluate this automation and skipped the occurrence.")
    case "noRunnableHost":
      return String(localized: "automations.runFailures.noRunnableHost", defaultValue: "This automation has no host to run on.")
    case "wslMoveInProgress":
      return String(
        localized: "automations.runFailures.wslMoveInProgress",
        defaultValue:
          "This automation's project is moving to its WSL host, so Orca skipped this run. Runs resume when the move finishes.")
    case "wslMoveOwnedByHost":
      return String(
        localized: "automations.runFailures.wslMoveOwnedByHost",
        defaultValue:
          "This automation's project now runs on its WSL host, which runs this automation there. Orca no longer runs this local copy."
      )
    case "managedHostServer":
      guard let host = params["host"] else { return error }
      return String(
        format: String(localized: "automations.runFailures.managedHostServer", defaultValue: "Needs migration to %1$@"), host)
    case "missedGraceWindow":
      return String(
        localized: "automations.runFailures.missedGraceWindow",
        defaultValue: "This run was past its missed-run grace window when Orca next checked.")
    case "targetMissing":
      return String(
        localized: "automations.runFailures.targetMissing",
        defaultValue: "The automation host is no longer registered, so this automation has nowhere to run.")
    case "targetReplaced":
      return String(
        localized: "automations.runFailures.targetReplaced",
        defaultValue:
          "The automation host was removed and re-registered, so this automation must be re-adopted before it can run.")
    case "workspaceHostAmbiguous":
      return String(
        localized: "automations.runFailures.workspaceHostAmbiguous",
        defaultValue: "The automation workspace spans more than one host, so Orca cannot tell which one to run it on.")
    case "legacyTwinHosts":
      return String(
        localized: "automations.runFailures.legacyTwinHosts",
        defaultValue:
          "This automation was saved before Orca tracked which host it runs on, and its project is on more than one host. Open the automation and pick the host it should run on."
      )
    case "targetUnavailable":
      return String(
        localized: "automations.runFailures.targetUnavailable", defaultValue: "Automation run target is no longer available.")
    case "remoteSchedulingUnavailable":
      return String(
        localized: "automations.runFailures.remoteSchedulingUnavailable",
        defaultValue:
          "Remote-server automation scheduling is not available from this Orca client yet. Run this automation on the remote server or update Orca when durable remote scheduling is available."
      )
    case "projectSetupMissing":
      return String(
        localized: "automations.runFailures.projectSetupMissing",
        defaultValue: "Project is not set up on the selected automation host anymore.")
    case "projectSetupNotReady":
      switch params["setupState"] {
      case "not-set-up":
        return String(
          localized: "automations.runFailures.projectSetupState.notSetUp",
          defaultValue: "The project is not set up on the selected automation host.")
      case "setting-up":
        return String(
          localized: "automations.runFailures.projectSetupState.settingUp",
          defaultValue: "The project is still being set up on the selected automation host.")
      case "error":
        return String(
          localized: "automations.runFailures.projectSetupState.error",
          defaultValue: "Project setup failed on the selected automation host.")
      case "unsupported":
        return String(
          localized: "automations.runFailures.projectSetupState.unsupported",
          defaultValue: "The selected automation host does not support this project.")
      default: return error
      }
    case "targetSetupMismatch":
      return String(
        localized: "automations.runFailures.targetSetupMismatch",
        defaultValue: "Automation run target no longer matches the selected project host setup.")
    case "repoUnavailable":
      return String(
        localized: "automations.runFailures.repoUnavailable",
        defaultValue: "Repository for the selected automation host is no longer available.")
    case "repoDetached":
      return String(
        localized: "automations.runFailures.repoDetached",
        defaultValue: "Repository is no longer attached to the selected automation host.")
    case "projectPathChanged":
      return String(
        localized: "automations.runFailures.projectPathChanged",
        defaultValue: "Project path for the selected automation host has changed.")
    case "automationChanged":
      return String(
        localized: "automations.runFailures.automationChanged", defaultValue: "The automation changed before this run could launch.")
    case "destinationChanged":
      return String(
        localized: "automations.runFailures.destinationChanged",
        defaultValue: "The automation destination changed before this run could launch.")
    case "hooksReviewBlocked":
      return String(
        localized: "automations.runFailures.hooksReviewBlocked",
        defaultValue:
          "The agent is waiting for someone to review new or changed hooks (\"Hooks need review\"). Open this run and trust them, or remove them. Scheduled runs keep going and succeed once nothing needs review."
      )
    case "agentNeverStarted":
      return String(
        localized: "automations.runFailures.agentNeverStarted",
        defaultValue: "Automation agent never started after the prompt was submitted.")
    case "agentNoCompletion":
      return String(
        localized: "automations.runFailures.agentNoCompletion", defaultValue: "Automation agent did not report completion.")
    case "agentInterrupted":
      return String(
        localized: "automations.runFailures.agentInterrupted",
        defaultValue: "The agent was interrupted before it finished this run.")
    case "watchTimedOut":
      return String(
        localized: "automations.runFailures.watchTimedOut",
        defaultValue: "Orca stopped watching this run after 6h without a completion signal.")
    case "wslDistroStopped":
      guard let distro = params["distro"] else { return error }
      return String(
        format: String(
          localized: "automations.runFailures.wslDistroStopped",
          defaultValue:
            "The WSL distro %1$@ is stopped, so this scheduled run did not start it. Start the distro or use Run now; later runs go ahead while it runs."
        ), distro)
    case "botsOff":
      return String(
        localized: "automations.runFailures.botsOff", defaultValue: "Bots are turned off in Settings, so Orca skipped this run.")
    case "botsOffByTeam":
      return String(
        localized: "automations.runFailures.botsOffByTeam", defaultValue: "Bots are turned off by your team, so Orca skipped this run.")
    case "botMissing":
      return String(
        localized: "automations.runFailures.botMissing", defaultValue: "The bot this automation runs as no longer exists.")
    case "botFolderMissing":
      return String(localized: "automations.runFailures.botFolderMissing", defaultValue: "The bot's folder is no longer available.")
    case "botPaused":
      guard let bot = params["bot"] else { return error }
      return String(
        format: String(localized: "automations.runFailures.botPaused", defaultValue: "%1$@ is paused, so Orca skipped this run."), bot)
    case "wslBridgeOffline":
      guard let distro = params["distro"] else { return error }
      return String(
        localized: "automations.runFailures.wslBridgeOffline",
        defaultValue: "Projects in \(distro) opened from Windows are offline. Move them to the \(distro) host, or remove them from Orca.")
    case "wslBridgeOfflineDrive":
      guard let distro = params["distro"] else { return error }
      return String(
        localized: "automations.runFailures.wslBridgeOfflineDrive",
        defaultValue: "Windows-drive projects opened through \(distro) are offline. Open them at their Windows drive path, or remove them from Orca.")
    case "earlierRunQueued":
      return String(localized: "automations.runFailures.earlierRunQueued", defaultValue: "An earlier scheduled run was still waiting to start, so Orca skipped this one.")
    case "sessionBusy":
      return String(localized: "automations.runFailures.sessionBusy", defaultValue: "Session busy")
    case "runCancelled":
      return String(localized: "automations.runFailures.runCancelled", defaultValue: "Cancelled before Orca saw it finish.")
    case "precheckDidNotExit":
      guard let seconds = params["seconds"] else { return error }
      return String(
        localized: "automations.runFailures.precheckDidNotExit",
        defaultValue: "Precheck did not exit within \(seconds) s.")
    case "newWorkspaceDidNotStart":
      guard let seconds = params["seconds"] else { return error }
      return String(
        localized: "automations.runFailures.newWorkspaceDidNotStart",
        defaultValue: "The new workspace and its agent did not start within \(seconds) s.")
    case "chatDidNotTakeRun":
      guard let seconds = params["seconds"] else { return error }
      return String(
        localized: "automations.runFailures.chatDidNotTakeRun",
        defaultValue: "The agent's chat did not take this run within \(seconds) s.")
    case "terminalDidNotStart":
      guard let seconds = params["seconds"] else { return error }
      return String(
        localized: "automations.runFailures.terminalDidNotStart",
        defaultValue: "The agent's terminal did not start within \(seconds) s.")
    case "agentDidNotReceiveQueuedPrompt":
      guard let agent = params["agent"] else { return error }
      return String(
        localized: "automations.runFailures.agentDidNotReceiveQueuedPrompt",
        defaultValue: "\(agent) did not receive this queued prompt. Open the chat before running again.")
    case "agentCouldNotConfirmPromptOpenChatRunningItAgain":
      guard let agent = params["agent"] else { return error }
      return String(
        localized: "automations.runFailures.agentCouldNotConfirmPromptOpenChatRunningItAgain",
        defaultValue: "\(agent) could not confirm this run's prompt. Open the chat before running it again.")
    case "agentCouldNotConfirmPromptOpenChat":
      guard let agent = params["agent"] else { return error }
      return String(
        localized: "automations.runFailures.agentCouldNotConfirmPromptOpenChat",
        defaultValue: "\(agent) could not confirm this run's prompt. Open the chat before running again.")
    case "agentCouldNotConfirmPromptOpenRun":
      guard let agent = params["agent"] else { return error }
      return String(
        localized: "automations.runFailures.agentCouldNotConfirmPromptOpenRun",
        defaultValue: "\(agent) could not confirm this run's prompt. Open the run before trying again.")
    case "agentInterruptedOpenChat":
      guard let agent = params["agent"] else { return error }
      return String(
        localized: "automations.runFailures.agentInterruptedOpenChat",
        defaultValue: "\(agent) was Interrupted. Open the chat or run the automation again.")
    case "agentDidNotComplete":
      guard let agent = params["agent"] else { return error }
      return String(
        localized: "automations.runFailures.agentDidNotComplete",
        defaultValue: "\(agent) did not complete this run. Open the chat and try again.")
    case "agentStoppedOnError":
      guard let agent = params["agent"] else { return error }
      return String(
        localized: "automations.runFailures.agentStoppedOnError",
        defaultValue: "\(agent) stopped on an error before it finished this run.")
    case "agentDidNotStartSlept":
      guard let agent = params["agent"] else { return error }
      return String(
        localized: "automations.runFailures.agentDidNotStartSlept",
        defaultValue: "\(agent) did not start (the machine may have slept or startup timed out), so it never received this run's prompt. Run the automation again.")
    case "agentResultNotRecorded":
      guard let agent = params["agent"] else { return error }
      return String(
        localized: "automations.runFailures.agentResultNotRecorded",
        defaultValue: "Orca restarted before this run's result was recorded. Open \(agent)'s chat to see how it ended.")
    case "agentNoResultWithin6h":
      guard let agent = params["agent"] else { return error }
      return String(
        localized: "automations.runFailures.agentNoResultWithin6h",
        defaultValue: "\(agent) did not report a result within 6 hours. Open the chat before running again.")
    case "agentUnconfirmedAfterRestart":
      guard let agent = params["agent"] else { return error }
      return String(
        localized: "automations.runFailures.agentUnconfirmedAfterRestart",
        defaultValue: "\(agent) could not confirm this run after Orca restarted. Open its workspace before running again.")
    case "agentStoppedReporting":
      guard let agent = params["agent"] else { return error }
      return String(
        localized: "automations.runFailures.agentStoppedReporting",
        defaultValue: "\(agent) stopped reporting this run's result. Open the chat before running again.")
    case "agentCommandMissing":
      guard let missingCommandLine = params["missingCommandLine"] else { return error }
      return String(
        localized: "automations.runFailures.agentCommandMissing",
        defaultValue: "Automation agent did not start; this host could not run its command (\(missingCommandLine)).")
    default: return error
    }
  }

  /// What a blocked agent waits for; the prompt's own id is an internal detector's.
  private static func blocked(_ prompt: String) -> String {
    switch prompt {
    case "trust-workspace":
      String(localized: "automations.runFailures.blocked.trustWorkspace", defaultValue: "The agent is waiting for you to trust this folder.")
    case "update-prompt":
      String(localized: "automations.runFailures.blocked.update", defaultValue: "The agent is waiting for you to answer an update prompt.")
    case "cwd-prompt":
      String(localized: "automations.runFailures.blocked.folder", defaultValue: "The agent is asking which folder to work in.")
    case "model-migration-prompt":
      String(localized: "automations.runFailures.blocked.model", defaultValue: "The agent is asking you to choose a model.")
    case "hooks-review-prompt":
      String(
        localized: "automations.runFailures.hooksReviewBlocked",
        defaultValue:
          "The agent is waiting for someone to review new or changed hooks (\"Hooks need review\"). Open this run and trust them, or remove them. Scheduled runs keep going and succeed once nothing needs review."
      )
    case "approval-prompt":
      String(localized: "automations.runFailures.blocked.approval", defaultValue: "The agent is waiting for you to approve an action.")
    case "sign-in-prompt":
      String(localized: "automations.runFailures.blocked.signIn", defaultValue: "The agent is waiting for you to sign in.")
    default:
      String(localized: "automations.runFailures.blocked.prompt", defaultValue: "The agent stopped at a prompt that needs your answer.")
    }
  }
}
