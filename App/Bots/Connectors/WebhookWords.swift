import OrcaCore
import UIKit

extension RelativeTime {
  /// "5m ago", from an epoch-milliseconds timestamp.
  static func ago(_ milliseconds: Double) -> String {
    let minutes = Int(max(0, Date().timeIntervalSince1970 - milliseconds / 1000) / 60)
    let days = minutes / 1440
    if minutes < 1 { return String(localized: "pullRequest.commentCard.justNow", defaultValue: "just now") }
    if minutes < 60 { return String(localized: "pullRequest.commentCard.minutesAgo", defaultValue: "\(minutes)m ago") }
    if minutes < 1440 { return String(localized: "pullRequest.commentCard.hoursAgo", defaultValue: "\(minutes / 60)h ago") }
    if days < 30 { return String(localized: "pullRequest.commentCard.daysAgo", defaultValue: "\(days)d ago") }
    if days < 360 { return String(localized: "pullRequest.commentCard.monthsAgo", defaultValue: "\(days / 30)mo ago") }
    return String(localized: "pullRequest.commentCard.yearsAgo", defaultValue: "\(max(1, days / 365))y ago")
  }
}

/// What a bot's webhooks say (webhooks/mobile-webhook-copy.ts).
@MainActor
enum WebhookText {
  static func lastCall(_ at: Double?) -> String {
    guard let at, at > 0 else { return String(localized: "bots.webhooks.noCallsLower", defaultValue: "no calls yet") }
    return String(localized: "bots.webhooks.lastCallLower", defaultValue: "last call \(RelativeTime.ago(at))")
  }

  static func rowLine(_ hooks: [Webhook]) -> String {
    String(localized: "bots.webhooks.hookCount", defaultValue: "\(hooks.count) hooks") + " · " + lastCall(hooks.compactMap(\.lastCall?.at).max())
  }

  static func rowStatus(_ hooks: [Webhook]) -> String {
    if hooks.allSatisfy({ $0.state == .paused }) { return String(localized: "bots.webhooks.status.paused", defaultValue: "Paused") }
    return hooks.contains { ($0.lastCall?.at ?? 0) > 0 }
      ? String(localized: "bots.webhooks.status.receiving", defaultValue: "Receiving")
      : String(localized: "bots.webhooks.status.noCalls", defaultValue: "No calls yet")
  }

  /// Its state alone, beside a line that says when it was last called.
  static func state(_ hook: Webhook) -> String {
    switch hook.state {
    case .live: String(localized: "bots.webhooks.status.on", defaultValue: "On")
    case .paused: String(localized: "chat.botCards.webhook.paused", defaultValue: "Paused")
    case .orphaned: String(localized: "chat.botCards.webhook.orphaned", defaultValue: "Not connected")
    case .pending: String(localized: "chat.botCards.webhook.pending", defaultValue: "Setting up")
    }
  }

  static func status(_ hook: Webhook) -> String {
    guard hook.state == .live else { return state(hook) }
    guard let at = hook.lastCall?.at else { return String(localized: "chat.botCards.webhook.noCalls", defaultValue: "No calls yet") }
    return String(localized: "chat.botCards.webhook.lastCall", defaultValue: "Last call \(RelativeTime.ago(at))")
  }

  private static func place(_ to: Webhook.ResultsTo) -> String? {
    switch to {
    case .owner: "your DM"
    case .place(let name): name
    case .chat, .thread, .nowhere: nil
    }
  }

  static func results(_ to: Webhook.ResultsTo) -> String {
    switch to {
    case .chat: String(localized: "bots.webhooks.resultsToChat", defaultValue: "results to Chat")
    case .thread: String(localized: "bots.webhooks.resultsToThread", defaultValue: "results to the event's thread")
    case .nowhere: String(localized: "bots.webhooks.resultsNowhere", defaultValue: "results not sent")
    default: String(localized: "bots.webhooks.resultsToPlace", defaultValue: "results to \(place(to) ?? "")")
    }
  }

  static func starts(_ hook: Webhook) -> String {
    String(localized: "bots.webhooks.startsAutomation", defaultValue: "“\(hook.automation)” · \(results(hook.resultsTo))")
  }

  static func checks(_ sender: Webhook.Sender?) -> String {
    guard let sender else { return String(localized: "bots.webhooks.checks.key", defaultValue: "The key in the URL or header") }
    return sender.generates
      ? String(
        localized: "bots.webhooks.checks.generated", defaultValue: "\(sender.name) signature, with its signing secret")
      : String(
        localized: "bots.webhooks.checks.pasted", defaultValue: "\(sender.name) signature, with your \(sender.name) secret")
  }

  /// "level is error or fatal, and project is web", or "Every call".
  static func onlyWhen(_ hook: Webhook) -> String {
    var parts = hook.clauses.map { clause in
      let values = clause.values.formatted(.list(type: .or, width: .standard))
      let words: String =
        switch clause.test {
        case .isOne: String(localized: "bots.webhooks.where.is", defaultValue: "is \(values)")
        case .isNot: String(localized: "bots.webhooks.where.isNot", defaultValue: "isn’t \(values)")
        case .contains: String(localized: "bots.webhooks.where.contains", defaultValue: "contains \(values)")
        case .exists: String(localized: "bots.webhooks.where.exists", defaultValue: "is present")
        case .missing: String(localized: "bots.webhooks.where.missing", defaultValue: "is missing")
        }
      return "\(clause.path) \(words)"
    }
    if let text = hook.textContains, !text.isEmpty {
      parts.append(String(localized: "bots.webhooks.where.text", defaultValue: "the body contains “\(text)”"))
    }
    if let subject = hook.subject, !subject.isEmpty {
      parts.append(String(localized: "bots.webhooks.where.subject", defaultValue: "it’s about \(subject)"))
    }
    return parts.isEmpty
      ? String(localized: "bots.webhooks.everyCall", defaultValue: "Every call")
      : parts.joined(separator: String(localized: "bots.webhooks.where.and", defaultValue: ", and "))
  }

  static func problem(_ problem: WebhookProblem, bot: String, session: HostSession) -> String {
    guard session.connectionState == .connected else {
      return String(localized: "bots.items.write.offline", defaultValue: "\(session.name) is offline.")
    }
    return switch problem {
    case .deleted: String(localized: "bots.webhooks.errors.notFound", defaultValue: "This webhook was deleted.")
    case .unavailable: String(localized: "bots.webhooks.errors.unavailable", defaultValue: "Webhooks aren’t available right now.")
    case .hostOffline: hostOffline(bot)
    case .hostNeedsUpdate: String(localized: "bots.list.updateOrcaOn", defaultValue: "Update Orca on \(session.name)")
    case .failed: String(localized: "bots.errors.generic", defaultValue: "Something went wrong. Try again.")
    }
  }

  static func hostOffline(_ bot: String) -> String {
    String(localized: "bots.webhooks.hostOffline", defaultValue: "\(bot)’s computer is offline")
  }

  /// One Recent calls line: what happened, then why.
  static func call(_ call: WebhookCall, bot: String, resultsTo: Webhook.ResultsTo) -> (label: String, detail: String) {
    switch call {
    case .rollUp("refused", _, let count):
      return (
        String(localized: "bots.webhooks.calls.refused", defaultValue: "Refused ×\(count)"),
        String(localized: "bots.webhooks.calls.refusedDetail", defaultValue: "wrong key or signature · nothing kept")
      )
    case .rollUp("over_budget", _, let count):
      return (
        String(localized: "bots.webhooks.calls.overBudget", defaultValue: "Over budget ×\(count)"),
        String(localized: "bots.webhooks.calls.overBudgetDetail", defaultValue: "too many calls · nothing kept")
      )
    case .rollUp(_, _, let count):
      return (
        String(localized: "bots.webhooks.calls.duplicate", defaultValue: "Duplicate ×\(count)"),
        String(localized: "bots.webhooks.calls.duplicateDetail", defaultValue: "already received")
      )
    case .call(let state, _, let sample, let run, let reason):
      let (label, detail) = words(state, bot: bot, run: run, reason: reason, resultsTo: resultsTo)
      return (
        label,
        [detail, sample ? String(localized: "bots.webhooks.calls.sample", defaultValue: "sample") : nil].compactMap { $0 }.filter {
          !$0.isEmpty
        }.joined(separator: " · ")
      )
    }
  }

  private static func words(_ state: String, bot: String, run: Int?, reason: String?, resultsTo: Webhook.ResultsTo) -> (String, String?) {
    switch state {
    case "queued":
      (
        String(localized: "bots.webhooks.calls.queued", defaultValue: "Queued"),
        String(localized: "bots.webhooks.calls.queuedDetail", defaultValue: "waiting for \(bot)’s computer")
      )
    case "delivered":
      (
        String(localized: "bots.webhooks.calls.delivered", defaultValue: "Delivered"),
        String(localized: "bots.webhooks.calls.deliveredDetail", defaultValue: "on \(bot)’s computer")
      )
    case "ignored":
      (
        String(localized: "bots.webhooks.calls.ignored", defaultValue: "Ignored"),
        String(localized: "bots.webhooks.calls.ignoredDetail", defaultValue: "didn’t match Only when")
      )
    case "paused":
      (
        String(localized: "bots.webhooks.calls.paused", defaultValue: "Paused"),
        String(localized: "bots.webhooks.calls.pausedDetail", defaultValue: "nothing started")
      )
    case "cancelled":
      (
        String(localized: "bots.webhooks.calls.cancelled", defaultValue: "Cancelled"),
        String(localized: "bots.webhooks.calls.cancelledDetail", defaultValue: "paused, rotated or deleted first")
      )
    case "waiting_capacity":
      (
        String(localized: "bots.webhooks.calls.waiting", defaultValue: "Waiting"),
        String(localized: "bots.webhooks.calls.waitingDetail", defaultValue: "for the hourly run limit")
      )
    case "started": (String(localized: "bots.webhooks.calls.started", defaultValue: "Started"), runLine(run, resultsTo))
    case "folded":
      (
        String(localized: "bots.webhooks.calls.folded", defaultValue: "Folded"),
        String(localized: "bots.webhooks.calls.foldedDetail", defaultValue: "counted, not shown to the run")
      )
    case "refused": (String(localized: "bots.webhooks.calls.refusedOne", defaultValue: "Refused"), reason)
    case "missed":
      (
        String(localized: "bots.webhooks.calls.missed", defaultValue: "Skipped"),
        String(localized: "bots.webhooks.calls.missedDetail", defaultValue: "past the automation’s missed-run grace")
      )
    case "unavailable": (String(localized: "bots.webhooks.calls.unavailable", defaultValue: "Unavailable"), reason)
    case "completed": (String(localized: "bots.webhooks.calls.completed", defaultValue: "Done"), nil)
    case "failed": (String(localized: "bots.webhooks.calls.failed", defaultValue: "Failed"), reason)
    default:
      (
        String(localized: "bots.webhooks.calls.unverifiable", defaultValue: "Unverifiable"),
        String(localized: "bots.webhooks.calls.unverifiableDetail", defaultValue: "\(bot)’s computer can’t be reached")
      )
    }
  }

  private static func runLine(_ run: Int?, _ to: Webhook.ResultsTo) -> String? {
    guard let run else { return nil }
    let number = String(run)
    let place = to == .chat ? String(localized: "bots.webhooks.calls.chat", defaultValue: "Chat") : place(to)
    return place.map { String(localized: "bots.webhooks.calls.runIn", defaultValue: "run #\(number) in \($0)") }
      ?? String(localized: "bots.webhooks.calls.run", defaultValue: "run #\(number)")
  }
}
