import Foundation
import OrcaCore

/// What an automation's rows and their sheets say (automation-run-row-words.ts).
enum AutomationCardWords {
  static func time(_ milliseconds: Double) -> String { ChatNoticeWords.clock(milliseconds) }

  static func mark(_ automation: AutomationFacts) -> ChatCardLook.Mark {
    automation.on.first.map { source($0.source) } ?? .icon(automation.isWait ? .hourglass : .clock)
  }

  static func mark(_ run: AutomationRunMessage) -> ChatCardLook.Mark {
    if let from = run.source { return source(from) }
    if run.automation.isWait || run.wait != nil { return .icon(.hourglass) }
    return .icon(run.trigger == "manual" ? .play : run.trigger == "event" ? .zap : .clock)
  }

  private static func source(_ source: String) -> ChatCardLook.Mark {
    switch source {
    case "github", "slack", "linear": .source(source)
    case "gmail", "calendar": .source("google")
    case "webhook": .icon(.webhook)
    default: .icon(.zap)
    }
  }

  /// What started a run: "Wait over", "Run now", the connector, or "Scheduled".
  static func label(_ run: AutomationRunMessage) -> String {
    if run.automation.isWait || run.wait != nil { return waitOver }
    if run.trigger == "manual" { return String(localized: "automations.mobile.runNow", defaultValue: "Run now") }
    guard run.trigger == "event" || run.event != nil else {
      return String(localized: "orcaios.card.scheduled", defaultValue: "Scheduled")
    }
    return switch run.source {
    case "github": "GitHub"
    case "slack": "Slack"
    case "linear": "Linear"
    case "webhook": "Webhook"
    case "gmail": "Gmail"
    case "calendar": "Calendar"
    default: String(localized: "orcaios.card.event", defaultValue: "Event")
    }
  }

  static var waitOver: String { String(localized: "components.native-chat.botFold.waitOver", defaultValue: "Wait over") }
  static var couldNotStart: String { String(localized: "orcaios.card.couldNotStart", defaultValue: "Couldn't start") }

  /// "Weekdays at 9:00 AM · On a Slack message"; empty when nothing on record starts it.
  @MainActor static func when(_ automation: AutomationFacts) -> String {
    // An event automation keeps a schedule that never comes due.
    let scheduled = !automation.rrule.isEmpty && (automation.dtstart ?? 0) < 253_370_764_800_000
    return ((scheduled ? [AutomationWhenRows.label(automation.rrule)] : [])
      + automation.on.map { BotAutomationText.event(source: $0.source, event: $0.event) }).joined(separator: " · ")
  }

  // MARK: Waits

  enum Wait: Equatable {
    case waiting(by: Double?)
    case cancelled(at: Double)
    case ended(WaitEnding)
    case past(at: Double)
  }

  /// "Waiting until 5 PM", "Wait over · Nora replied", "Cancelled".
  static func wait(_ automation: AutomationFacts, _ state: Wait) -> String {
    switch state {
    case .waiting(let by?):
      return String(localized: "chat.automation.waitingUntil", defaultValue: "Waiting until \(time(by))")
    case .waiting(nil):
      return String(localized: "bots.items.status.waiting", defaultValue: "Waiting") + " · "
        + String(localized: "orcaios.card.noDeadline", defaultValue: "No deadline")
    case .cancelled: return String(localized: "orcaios.chat.cancelled", defaultValue: "Cancelled")
    case .past: return waitOver
    case .ended(let ending): return [waitOver, ended(automation, ending)].compactMap { $0 }.joined(separator: " · ")
    }
  }

  private static func ended(_ automation: AutomationFacts, _ ending: WaitEnding) -> String? {
    switch ending.kind {
    case "event":
      if automation.waitsForReply, let actor = ending.actor {
        return String(localized: "orcaios.card.replied", defaultValue: "\(actor) replied")
      }
      return String(localized: "orcaios.card.happened", defaultValue: "Happened")
    case "deadline":
      if automation.isReminder { return nil }
      return automation.waitsForReply
        ? String(localized: "orcaios.card.noReplyBy", defaultValue: "No reply by \(time(ending.at))")
        : String(localized: "orcaios.card.nothingBy", defaultValue: "Nothing by \(time(ending.at))")
    case "expired": return String(localized: "orcaios.card.afterThirtyDays", defaultValue: "After 30 days")
    default: return nil
    }
  }

  /// What a wait still open does when it ends.
  static func then(_ automation: AutomationFacts, by: Double?) -> String {
    guard let by else { return String(localized: "orcaios.card.thenOnce", defaultValue: "Runs once, when it happens") }
    return automation.isReminder
      ? String(localized: "orcaios.card.thenAt", defaultValue: "Runs once at \(time(by))")
      : String(localized: "orcaios.card.thenOnceBy", defaultValue: "Runs once; at \(time(by)) if nothing came")
  }

  // MARK: The event behind a run

  static func what(_ event: AutomationRunMessage.Event) -> String {
    switch (event.source, event.event) {
    case ("github", "issue_opened"): String(localized: "orcaios.card.what.issueOpened", defaultValue: "Issue opened")
    case ("github", "pr_opened"): String(localized: "orcaios.card.what.prOpened", defaultValue: "Pull request opened")
    case ("github", "pr_pushed"): String(localized: "orcaios.card.what.prPushed", defaultValue: "Push")
    case ("github", "pr_merged"): String(localized: "orcaios.card.what.prMerged", defaultValue: "Merged")
    case ("github", "comment"): String(localized: "orcaios.card.what.comment", defaultValue: "Comment")
    case ("github", "review_comment"): String(localized: "orcaios.card.what.reviewComment", defaultValue: "Review comment")
    case ("github", "review"): String(localized: "orcaios.card.what.review", defaultValue: "Review")
    case ("github", "review_requested"): String(localized: "orcaios.card.what.reviewRequested", defaultValue: "Review requested")
    case ("github", "ci_failed"): String(localized: "orcaios.card.what.ciFailed", defaultValue: "CI failed")
    case ("github", "ci_passed"): String(localized: "orcaios.card.what.ciPassed", defaultValue: "CI passed")
    case ("github", "ci_finished"): String(localized: "orcaios.card.what.ciFinished", defaultValue: "CI finished")
    case ("github", "pr_conflicted"): String(localized: "orcaios.card.what.prConflicted", defaultValue: "Conflicts")
    case ("github", "pr_closed"): String(localized: "orcaios.card.what.prClosed", defaultValue: "Closed")
    case ("github", "pr_ready"): String(localized: "orcaios.card.what.prReady", defaultValue: "Ready for review")
    case ("github", "labeled"): String(localized: "orcaios.card.what.labeled", defaultValue: "Labeled")
    case ("github", "issue_closed"): String(localized: "orcaios.card.what.issueClosed", defaultValue: "Issue closed")
    case ("github", "deploy_finished"): String(localized: "orcaios.card.what.deployFinished", defaultValue: "Deploy finished")
    case ("github", "security_alert"): String(localized: "orcaios.card.what.securityAlert", defaultValue: "Security alert")
    case ("github", "workflow_finished"): String(localized: "orcaios.card.what.workflowFinished", defaultValue: "Workflow run finished")
    case ("github", "mentioned"), ("slack", "mentioned"), ("linear", "mentioned"):
      String(localized: "orcaios.card.what.mentioned", defaultValue: "Mention")
    case ("github", "assigned"), ("linear", "assigned"): String(localized: "orcaios.card.what.assigned", defaultValue: "Assigned")
    case ("slack", "message"): String(localized: "orcaios.card.what.message", defaultValue: "Message")
    case ("slack", "reaction"): String(localized: "orcaios.card.what.reaction", defaultValue: "Reaction")
    case ("linear", "issue_created"): String(localized: "orcaios.card.what.issueCreated", defaultValue: "Issue created")
    case ("linear", "issue_moved"): String(localized: "orcaios.card.what.issueMoved", defaultValue: "Issue moved")
    case ("gmail", "new_email"): String(localized: "orcaios.card.what.newEmail", defaultValue: "New email")
    case ("calendar", "starting_soon"): String(localized: "orcaios.card.what.startingSoon", defaultValue: "Meeting starting soon")
    case ("webhook", _) where event.isSample: String(localized: "orcaios.card.what.sampleCall", defaultValue: "Sample call")
    case ("webhook", _): String(localized: "orcaios.card.what.webhookCall", defaultValue: "Webhook call")
    default: String(localized: "orcaios.card.event", defaultValue: "Event")
    }
  }

  /// What happened, where and when, or how a run without an event came to start.
  static func facts(_ run: AutomationRunMessage, ranAt: Double) -> String? {
    if let event = run.event {
      let place = event.source == "slack" ? event.place : event.shortPlace
      let happened = [what(event), place].compactMap { $0 }.joined(separator: " · ")
      let clock = time(event.occurredAt)
      return event.replayed
        ? String(localized: "orcaios.card.reusedEvent", defaultValue: "Reused event: \(happened) · from \(clock)") : "\(happened) · \(clock)"
    }
    if let wait = run.wait, wait.kind == "deadline" {
      return String(localized: "orcaios.card.deadlineReached", defaultValue: "Deadline reached") + " · " + time(wait.at)
    }
    if run.ranLate(at: ranAt), let due = run.scheduledFor {
      return String(localized: "orcaios.card.ranLate", defaultValue: "Due \(time(due)), ran \(time(ranAt))")
    }
    return nil
  }

  static func link(_ event: AutomationRunMessage.Event) -> String {
    switch event.source {
    case "github": String(localized: "orcaios.card.openGitHub", defaultValue: "Open on GitHub")
    case "slack": String(localized: "orcaios.card.openSlack", defaultValue: "Open in Slack")
    case "linear": String(localized: "orcaios.card.openLinear", defaultValue: "Open in Linear")
    default: String(localized: "orcaios.card.openLink", defaultValue: "Open link")
    }
  }

  static func author(_ event: AutomationRunMessage.Event) -> String {
    if let actor = event.actor { return String(localized: "orcaios.card.wrote", defaultValue: "\(actor) wrote") }
    return event.source == "webhook"
      ? String(localized: "orcaios.card.callerSent", defaultValue: "The caller sent")
      : String(localized: "orcaios.card.someoneWrote", defaultValue: "Someone wrote")
  }

  static func access(_ event: AutomationRunMessage.Event) -> String? {
    switch event.asker {
    case "owner": String(localized: "orcaios.card.access.owner", defaultValue: "From the bot's owner.")
    case "member":
      event.actor.map { String(localized: "orcaios.card.access.member", defaultValue: "\($0) was on Who can ask when this ran.") }
        ?? String(localized: "orcaios.card.access.someMember", defaultValue: "Someone on Who can ask sent this when it ran.")
    case "other": String(localized: "orcaios.card.access.other", defaultValue: "Not on Who can ask, or access unknown.")
    default: nil
    }
  }
}

/// What an item's line in a chat says.
enum BotNoteWords {
  static func act(_ row: BotItemNote.Row) -> String {
    let status = row.status.map(BotItemStatusText.name) ?? ""
    return switch row.act {
    case .added: String(localized: "bots.items.chat.card.newStatus", defaultValue: "New · \(status)")
    case .commented: String(localized: "bots.items.chat.card.commented", defaultValue: "Commented · \(status)")
    case .linked(let name?): String(localized: "bots.items.chat.card.linkedTo", defaultValue: "Linked \(name) · \(status)")
    case .linked(nil): String(localized: "bots.items.chat.card.linked", defaultValue: "Linked · \(status)")
    default: status
    }
  }

  /// Whose it is, and who changed it when it wasn't this chat's bot.
  static func context(_ note: BotItemNote) -> String? {
    let actor: String? =
      switch note.by {
      case .owner: String(localized: "bots.items.chat.card.byYou", defaultValue: "by you")
      case .otherAgent: String(localized: "bots.items.chat.card.byAnotherAgent", defaultValue: "by another agent")
      case .chat: chat(note).map { String(localized: "bots.items.chat.card.inChat", defaultValue: "in \($0)") }
      case .bot: nil
      }
    let owner = note.ownerName.map { String(localized: "bots.items.chat.card.forOwner", defaultValue: "for \($0)") }
    let parts = [owner, actor].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  static func chat(_ note: BotItemNote) -> String? {
    guard case .chat(_, let title, let isHome) = note.by else { return nil }
    if isHome { return String(localized: "bots.items.homeChat", defaultValue: "Home Chat") }
    return title ?? String(localized: "bots.items.chat.anotherChat", defaultValue: "Another chat")
  }

  static func state(_ row: BotItemNote.Row, _ note: BotItemNote) -> String {
    [act(row), context(note)].compactMap { $0 }.joined(separator: " · ")
  }

  /// "3 items added", "2 items done", "4 items updated".
  static func summary(_ rows: [BotItemNote.Row]) -> String? {
    guard !rows.isEmpty else { return nil }
    let count = rows.count
    if rows.allSatisfy({ $0.act == .added }) {
      return String(localized: "bots.items.chat.card.itemsAdded", defaultValue: "\(count) items added")
    }
    if rows.allSatisfy({ $0.act == .done }) {
      return String(localized: "bots.items.chat.card.itemsDone", defaultValue: "\(count) items done")
    }
    return String(localized: "bots.items.chat.card.itemsUpdated", defaultValue: "\(count) items updated")
  }
}

enum BotMemoryWords {
  static var title: String { String(localized: "components.native-chat.memoryUpdated.title", defaultValue: "Memory updated") }

  static func summary(_ update: BotMemoryUpdate) -> String {
    let count = update.count
    var parts: [String] = []
    let added = update.added.count, removed = update.removed.count, notes = update.topics.count
    if added > 0 { parts.append(String(localized: "components.native-chat.memoryUpdated.summaryAdded", defaultValue: "\(added) added")) }
    if removed > 0 { parts.append(String(localized: "components.native-chat.memoryUpdated.summaryRemoved", defaultValue: "\(removed) removed")) }
    if notes > 0 {
      parts.append(String(localized: "components.native-chat.memoryUpdated.summaryNotesChanged", defaultValue: "\(notes) notes changed"))
    }
    if update.otherChanges > 0 || parts.count > 2 {
      return String(localized: "components.native-chat.memoryUpdated.summaryChanges", defaultValue: "\(count) changes")
    }
    return parts.joined(separator: String(localized: "components.native-chat.memoryUpdated.summarySeparator", defaultValue: ", "))
  }

  static func effect(_ update: BotMemoryUpdate) -> String {
    let count = update.added.count
    return update.onlyAdded
      ? String(localized: "chat.turnEffects.remembered", defaultValue: "\(count) things remembered") : title
  }

  static func changed(_ kinds: Set<String>) -> String {
    switch (kinds.contains("soul"), kinds.contains("memory")) {
    case (true, true): String(localized: "chat.botContext.bothUpdated", defaultValue: "Soul and memory updated")
    case (true, false): String(localized: "chat.botContext.soulUpdated", defaultValue: "Soul updated")
    default: String(localized: "chat.botContext.memoryUpdated", defaultValue: "Memory updated")
    }
  }
}

/// Why a press on a card didn't go through.
enum ChatCardFailure {
  @MainActor
  static func words(_ error: Error, _ host: HostSession?) -> String {
    if let host, host.connectionState != .connected {
      return String(localized: "bots.items.write.offline", defaultValue: "\(host.name) is offline.")
    }
    switch (error as? RPCError)?.code {
    case "method_not_found", "host_needs_update": return updateNeeded(host)
    default: return String(localized: "bots.errors.generic", defaultValue: "Something went wrong. Try again.")
    }
  }

  @MainActor
  static func updateNeeded(_ host: HostSession?) -> String {
    let name = host?.name ?? "Orca"
    return String(localized: "host.updateNotice.toast", defaultValue: "Needs a newer Orca on \(name)")
  }
}
