import OrcaCore
import UIKit

/// When a bot's automation runs, in words (bots/mobile-bot-sheet-copy.ts).
enum BotAutomationText {
  static func event(source: String, event: String?) -> String {
    switch (source, event ?? "") {
    case ("slack", "mentioned"): String(localized: "bots.events.slack.mentioned", defaultValue: "When you’re mentioned in Slack")
    case ("slack", "message"): String(localized: "bots.events.slack.message", defaultValue: "On a Slack message")
    case ("slack", "reaction"): String(localized: "bots.events.slack.reaction", defaultValue: "On a Slack reaction")
    case ("github", "issue_opened"): String(localized: "bots.events.github.issueOpened", defaultValue: "When an issue is opened")
    case ("github", "pr_opened"): String(localized: "bots.events.github.prOpened", defaultValue: "When a pull request is opened")
    case ("github", "pr_pushed"): String(localized: "bots.events.github.prPushed", defaultValue: "On a push to a pull request")
    case ("github", "pr_merged"): String(localized: "bots.events.github.prMerged", defaultValue: "When a pull request merges")
    case ("github", "comment"): String(localized: "bots.events.github.comment", defaultValue: "On a GitHub comment")
    case ("github", "review_comment"): String(localized: "bots.events.github.reviewComment", defaultValue: "On a review comment")
    case ("github", "review"): String(localized: "bots.events.github.review", defaultValue: "On a pull request review")
    case ("github", "mentioned"): String(localized: "bots.events.github.mentioned", defaultValue: "When mentioned on GitHub")
    case ("github", "review_requested"): String(localized: "bots.events.github.reviewRequested", defaultValue: "When a review is requested")
    case ("github", "assigned"): String(localized: "bots.events.github.assigned", defaultValue: "When assigned on GitHub")
    case ("github", "ci_failed"): String(localized: "bots.events.github.ciFailed", defaultValue: "When CI fails")
    case ("github", "ci_passed"): String(localized: "bots.events.github.ciPassed", defaultValue: "When CI passes")
    case ("github", "pr_conflicted"): String(localized: "bots.events.github.prConflicted", defaultValue: "When a pull request has conflicts")
    case ("github", "pr_closed"): String(localized: "bots.events.github.prClosed", defaultValue: "When a pull request is closed")
    case ("github", "pr_ready"): String(localized: "bots.events.github.prReady", defaultValue: "When a pull request is ready for review")
    case ("github", "labeled"): String(localized: "bots.events.github.labeled", defaultValue: "When a label is added")
    case ("github", "issue_closed"): String(localized: "bots.events.github.issueClosed", defaultValue: "When an issue is closed")
    case ("github", "deploy_finished"): String(localized: "bots.events.github.deployFinished", defaultValue: "When a deployment finishes")
    case ("github", "security_alert"): String(localized: "bots.events.github.securityAlert", defaultValue: "On a security alert")
    case ("github", "workflow_finished"): String(localized: "bots.events.github.workflowFinished", defaultValue: "When a workflow run finishes")
    case ("linear", "assigned"): String(localized: "bots.events.linear.assigned", defaultValue: "When assigned in Linear")
    case ("linear", "mentioned"): String(localized: "bots.events.linear.mentioned", defaultValue: "When mentioned in Linear")
    case ("linear", "issue_created"): String(localized: "bots.events.linear.issueCreated", defaultValue: "When a Linear issue is created")
    case ("linear", "issue_moved"): String(localized: "bots.events.linear.issueMoved", defaultValue: "When a Linear issue moves")
    case ("slack", _): String(localized: "bots.events.slackFallback", defaultValue: "On a Slack event")
    case ("github", _): String(localized: "bots.events.githubFallback", defaultValue: "On a GitHub event")
    case ("linear", _): String(localized: "bots.events.linearFallback", defaultValue: "On a Linear event")
    case ("webhook", _): String(localized: "bots.events.webhookFallback", defaultValue: "When its webhook is called")
    default: String(localized: "bots.events.anyFallback", defaultValue: "On an event")
    }
  }

  /// Its schedule, then each event that starts it, and Paused while it is off.
  static func when(_ row: BotAutomationRow) -> String {
    var parts = row.hasSchedule ? [AutomationEditorViewController.scheduleLabel(row.rrule)] : []
    parts += row.on.map { event(source: $0.source, event: $0.event) }
    if !row.enabled { parts.append(String(localized: "bots.automations.paused", defaultValue: "Paused")) }
    return parts.joined(separator: " · ")
  }

  /// Why its events never start it: the bot has no connector for them.
  static func wontFire(_ row: BotAutomationRow, bot: Bot) -> String? {
    let missing = row.unheardSources(bot)
    guard !missing.isEmpty else { return nil }
    let names = missing.map { ["gmail", "calendar"].contains($0) ? "Google" : BotConnectorName.names[$0] ?? $0 }
      .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    let connectors = names.formatted(.list(type: .or))
    return row.hasSchedule
      ? String(
        localized: "automations.eventsWontFire", defaultValue: "Runs on its schedule only: needs the \(connectors) connector")
      : String(localized: "automations.wontFire", defaultValue: "Won’t run: needs the \(connectors) connector")
  }
}
