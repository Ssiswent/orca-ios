import OrcaCore
import UIKit

/// A bot row's words, the same in every list (shared/bots/bot-row-line.ts botRowLineText).
enum BotRowText {
  static let offline = String(localized: "agents.sections.offline", defaultValue: "Offline")

  /// The desktop's word for a bot's state (host-bot-row-facts.ts botStatusLine).
  static func statusWord(_ bot: Bot, home: Worktree?) -> String {
    if bot.paused { return String(localized: "bots.row.paused", defaultValue: "Paused") }
    switch home?.displayStatus {
    case "working": return String(localized: "sidebar.cardSlot.working", defaultValue: "Working")
    case "permission": return String(localized: "workspace.activity.permission", defaultValue: "Needs permission")
    default: return String(localized: "bots.row.idle", defaultValue: "Idle")
    }
  }

  static func text(_ line: BotRowLine) -> String {
    switch line {
    case .paused: return String(localized: "bots.row.paused", defaultValue: "Paused")
    case .replying(let place, _):
      guard let place else { return String(localized: "bots.row.replying", defaultValue: "Replying") }
      // Chat-like places are "in" a channel; issues and pull requests are "on" one.
      return place.source == "github" || place.source == "linear"
        ? String(localized: "bots.row.replyingOn", defaultValue: "Replying on \(place.label)")
        : String(localized: "bots.row.replyingIn", defaultValue: "Replying in \(place.label)")
    case .activity(let place, let text, _, _): return placed(place, MarkdownPreview.plain(text))
    case .monitoring(let place, _):
      return placed(place, String(localized: "worktree.agentRowDisplay.monitoring", defaultValue: "Monitoring background tasks"))
    case .stopping(let place, _):
      return placed(place, String(localized: "worktree.agentRowDisplay.stopping", defaultValue: "Stopping…"))
    case .needYouElsewhere(let count): return String(localized: "bots.panel.needYou", defaultValue: "\(count) need you")
    case .workingElsewhere(let count): return String(localized: "bots.panel.working", defaultValue: "\(count) working")
    case .wait(let wait, let more):
      if more > 0 { return String(localized: "bots.row.waitingCount", defaultValue: "Waiting on \(more + 1) events") }
      guard let by = wait.by else {
        return String(localized: "bots.row.waitingFor", defaultValue: "Waiting for \(wait.label)")
      }
      return String(localized: "bots.row.waitingForUntil", defaultValue: "Waiting for \(wait.label) · until \(clock(by))")
    }
  }

  private static func placed(_ place: BotRowLine.Place?, _ text: String) -> String {
    [place?.label, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
  }

  /// The row's second line: what needs the owner in words, else its usage limit, else what it is doing.
  static func line(_ facts: BotRowFacts, bot: Bot, online: Bool) -> String {
    guard online else { return offline }
    if bot.paused { return text(.paused) }
    if let ask = facts.asking.first {
      let said = ask.compactLine.map(MarkdownPreview.plain)
        ?? String(localized: "workspace.activity.permission", defaultValue: "Needs permission")
      return facts.needsYou > 1 ? "\(said)  +\(facts.needsYou - 1)" : said
    }
    if facts.needsYou > 0 {
      if facts.needsYou == 1, let request = facts.access.first {
        return String(localized: "bots.needs.access", defaultValue: "\(request.person) asked for access")
      }
      return waits(facts)
    }
    if let limit = facts.limit { return limitText(limit, homeSessionId: bot.chatSessionId) }
    return facts.line.map(text) ?? String(localized: "bots.row.idle", defaultValue: "Idle")
  }

  /// "1 question · 1 access request · 2 workers · 3 items".
  static func waits(_ facts: BotRowFacts) -> String {
    var parts: [String] = []
    if !facts.asking.isEmpty {
      parts.append(String(localized: "home.bots.waits.questions", defaultValue: "\(facts.asking.count) questions"))
    }
    if !facts.access.isEmpty {
      parts.append(String(localized: "home.bots.waits.access", defaultValue: "\(facts.access.count) access requests"))
    }
    if facts.askingWorkers > 0 {
      parts.append(String(localized: "home.bots.waits.workers", defaultValue: "\(facts.askingWorkers) workers"))
    }
    if facts.itemsNeedingYou > 0 {
      parts.append(String(localized: "home.bots.waits.items", defaultValue: "\(facts.itemsNeedingYou) items"))
    }
    return parts.joined(separator: " · ")
  }

  static func limitText(_ stop: UsageLimitStop, homeSessionId: String?) -> String {
    let time = clock(stop.at)
    let text = stop.continues
      ? String(localized: "bots.usageLimit.continues", defaultValue: "Continues \(time)")
      : String(localized: "bots.usageLimit.hitLimit", defaultValue: "Hit limit · resets \(time)")
    let name = stop.sessionId == homeSessionId ? nil : stop.name
    return [name, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
  }

  /// "1:40 AM" today, "Tue 1:40 AM" within the week, else "Nov 24".
  static func clock(_ milliseconds: Double) -> String {
    let date = Date(timeIntervalSince1970: milliseconds / 1000)
    if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
    if abs(date.timeIntervalSinceNow) < 6 * 86_400 {
      return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
    return date.formatted(.dateTime.month(.abbreviated).day())
  }

  /// The state in one word, for VoiceOver.
  static func state(_ face: BotRowFacts.Face, bot: Bot, online: Bool) -> String? {
    if !online { return offline }
    if bot.paused { return text(.paused) }
    return switch face {
    case .ask: String(localized: "agents.sections.needsYou", defaultValue: "Needs you")
    case .working: String(localized: "agents.sections.working", defaultValue: "Working")
    case .unread: String(localized: "agents.list.unread", defaultValue: "Unread")
    case .asleep, .idle, .limited: nil
    }
  }

  static func agentName(_ agent: String) -> String {
    agent == "claude" ? "Claude Code" : NewWorkspaceViewController.agentNames[agent] ?? agent
  }
}
