import Foundation

/// What a status row says beyond its text (structured-agent-session-status-block.ts): how the host presents it,
/// the failure behind it, and the provider's own frame.
public struct ChatNotice: Sendable, Equatable {
  public enum Tone: String, Sendable {
    case warning, error, notice
  }

  public struct Failure: Sendable, Equatable {
    /// `usageLimitReached`, `notSignedIn`, `providerRetrying`…; an open list.
    public var kind: String
    public var detail: String?
    /// The detail is a log tail rather than words written for a person.
    public var detailIsLog: Bool
    /// `managed` or `system`, on a not-signed-in failure.
    public var account: String?
    public var usageLimit: UsageLimit?

    init?(_ json: JSONValue?) {
      guard let kind = json?["kind"]?.stringValue else { return nil }
      self.kind = kind
      detail = json?["detail"]?["text"]?.stringValue
      detailIsLog = json?["detail"]?["audience"]?.stringValue == "log"
      account = json?["account"]?.stringValue
      usageLimit = kind == "usageLimitReached" ? UsageLimit(json?["usageLimit"]) : nil
    }

    /// A step on the computer fixes it: signing in, installing the agent, or picking a model.
    public var isSetup: Bool {
      ["notSignedIn", "claudeAccountFolderMissing", "cliMissing", "modelNotSelected"].contains(kind)
    }

    /// What its Details show; a retry's log is the raw frame the row already carries.
    public var shownDetail: String? {
      kind == "pluginInputRequired" || (detailIsLog && kind == "providerRetrying") ? nil : detail
    }
  }

  /// agent-session-usage-limit.ts
  public struct UsageLimit: Sendable, Equatable {
    public enum Window: String, Sendable {
      case session, weekly, weeklyModel, credits
    }
    public var window: Window?
    /// Epoch ms. Absent when the provider gave none.
    public var resetsAt: Double?

    init(_ json: JSONValue?) {
      func reset(_ value: JSONValue?) -> Double? {
        value?.doubleValue.flatMap { $0 > 0 && $0 <= 8.64e15 ? $0 : nil }
      }
      let blockers = json?["blockers"]?.arrayValue ?? []
      if !blockers.isEmpty, blockers.count <= 8 {
        let windows = blockers.map(Self.window)
        window = windows.allSatisfy { $0 == windows[0] } ? windows[0] : nil
        let resets = blockers.map { reset($0["resetsAt"]) }
        // One limit without a time leaves the whole wait unknown.
        resetsAt = resets.contains(nil) ? nil : resets.compactMap { $0 }.max()
        return
      }
      window = json?["window"]?.stringValue.flatMap(Window.init)
      resetsAt = reset(json?["resetsAt"])
    }

    private static func window(_ blocker: JSONValue) -> Window? {
      switch blocker["scope"]?.stringValue {
      case "5h": return .session
      case "7d": return .weekly
      case "fableWeekly", "ordinaryWeekly": return .weeklyModel
      case "credits": return .credits
      case "window":
        // Codex weeks drift by a minute, and a billing month can lose an hour to daylight saving.
        guard let minutes = blocker["minutes"]?.doubleValue, minutes < 28 * 24 * 60 - 60 else { return nil }
        return minutes >= 7 * 24 * 60 - 1 ? .weekly : .session
      default: return nil
      }
    }
  }

  public struct Frame: Sendable, Equatable {
    public var provider: String
    public var kind: String
    public var head: String
    public var byteLength: Int
    public var truncated: Bool

    init?(_ json: JSONValue?) {
      guard let provider = json?["provider"]?.stringValue, let kind = json?["kind"]?.stringValue else { return nil }
      self.provider = provider
      self.kind = kind
      head = json?["payload"]?["head"]?.stringValue ?? ""
      byteLength = json?["payload"]?["byteLength"]?.intValue ?? 0
      truncated = json?["payload"]?["truncated"]?.boolValue ?? false
    }

    /// The payload as JSON; nil when it was cut, since half of it names nothing.
    public var value: JSONValue? {
      truncated ? nil : JSONValue.parse(head)
    }
  }

  public struct ForkSource: Sendable, Equatable {
    public var sessionId: String
    public var name: String
    public var isFork: Bool
    /// The host has no readable record of it: nothing to open.
    public var isMissing: Bool
  }

  /// How a row draws (native-chat-notice.ts nativeChatNoticeLook).
  public enum Look: Sendable, Equatable {
    case hidden
    case contextCleared
    case compacted(before: Int?, after: Int?, idle: Bool)
    case compactionFailed
    case forkedFrom(ForkSource)
    case switched
    /// Orca moved a limited chat to another saved account.
    case moved(from: String?, to: String)
    /// The chat carried on in a new agent session; `lost` when its earlier messages were not carried over.
    case newSession(kind: String, lost: Bool)
    case commandOutput
    case plan
    /// The host's own line, by its presentation key.
    case hostStatus(String)
    case usageLimit
    /// Something a review settled, folded behind one sentence.
    case review(Review)
    case line(Tone?)
    /// Where a reply ends before the agent wakes again inside the same turn. It draws nothing.
    case replyBoundary
  }

  public enum Review: Sendable, Equatable {
    case approved, safetyReview, permissionDenied, configuration, deprecation
    case autoDenied(action: String)
  }

  public var text: String
  public var tone: Tone?
  public var presentation: String?
  public var failure: Failure?
  public var frame: Frame?
  /// `update`, `quit`, `crash`, `reboot`: Orca itself cut the reply.
  public var orcaStop: String?
  /// The live line already said this retry.
  public var liveRetryShown: Bool
  public var look: Look

  static let hostStatuses: Set<String> = [
    "history-repaired", "history-item-too-large", "continued-outside", "continued-outside-rewound", "continued-in-new-home",
    "antigravity-outdated", "dsh-sandbox-kept",
  ]
  static let restartNote = "Orca asked this agent to continue after a restart. Your own prompt was not re-sent."

  init?(itemId: String, _ body: JSONValue) {
    guard body["kind"]?.stringValue == "status" else { return nil }
    text = body["text"]?.stringValue ?? ""
    tone = body["tone"]?.stringValue.flatMap(Tone.init)
    presentation = body["presentation"]?.stringValue
    failure = Failure(body["failure"])
    frame = Frame(body["providerFrame"])
    orcaStop = body["orcaStop"]?["cause"]?.stringValue.flatMap { ["update", "quit", "crash", "reboot"].contains($0) ? $0 : nil }
    liveRetryShown = body["liveRetryShown"]?.boolValue ?? false
    look = .line(nil)
    look = Self.look(itemId, body, self)
  }

  /// A row that only has its text and no way to stand out: one quiet line.
  public var isQuiet: Bool {
    look == .line(nil) && failure?.shownDetail == nil && frame == nil && orcaStop == nil
  }

  private static func look(_ itemId: String, _ body: JSONValue, _ notice: ChatNotice) -> Look {
    func present(_ key: String) -> Bool { body[key].map { $0 != .null } ?? false }
    if present("turnLifecycle") || ["history-catch-up", "poisoned-session", "thread-goal"].contains(notice.presentation ?? "")
      || (notice.frame?.kind.contains("thread/goal") ?? false)
    {
      return .hidden
    }
    if notice.frame?.provider == "orca", notice.frame?.kind == "reply-boundary" { return .replyBoundary }
    let compaction = body["compaction"]
    if notice.presentation == "compaction" {
      return .compacted(
        before: compaction?["tokensBefore"]?.intValue, after: compaction?["tokensAfter"]?.intValue,
        idle: compaction?["idle"]?.boolValue ?? false)
    }
    if ["compactionFailed", "compactionUnconfirmed"].contains(notice.failure?.kind ?? "") { return .compactionFailed }
    if notice.presentation == "context-cleared" { return .contextCleared }
    if let source = body["forkedFrom"]?["sessionId"]?.stringValue {
      let lead = "Forked from "
      return .forkedFrom(
        ForkSource(
          sessionId: source, name: notice.text.hasPrefix(lead) ? String(notice.text.dropFirst(lead.count)) : notice.text,
          isFork: body["forkedFrom"]?["sourceForked"]?.boolValue ?? false,
          isMissing: body["forkedFrom"]?["sourceMissing"]?.boolValue ?? false))
    }
    if present("harnessSwitch") { return .switched }
    if let move = accountMove(itemId, notice.text) { return move }
    if notice.presentation == "command-output" { return .commandOutput }
    if let status = notice.presentation, hostStatuses.contains(status) { return .hostStatus(status) }
    if notice.presentation == "plan-document" { return .plan }
    if notice.orcaStop != nil || notice.presentation == "orca-stop" { return .line(.notice) }
    if let kind = notice.failure?.kind,
      ["sessionNotRestored", "sessionRestoredWithHistory", "sessionBackendChanged", "sessionReplacedForMcpServers"].contains(kind)
    {
      return .newSession(kind: kind, lost: kind == "sessionNotRestored")
    }
    if notice.failure?.kind == "usageLimitReached" { return .usageLimit }
    if notice.failure == nil, notice.presentation == nil, let review = review(notice) { return .review(review) }
    if notice.text == restartNote { return .line(.notice) }
    return .line(notice.tone)
  }

  /// automatic-switch-note.ts: the note's id says who wrote it, its words where the chat went.
  private static func accountMove(_ itemId: String, _ text: String) -> Look? {
    guard itemId.hasPrefix("orca:automatic-switch"), text.hasSuffix(".") else { return nil }
    if text.hasPrefix("Moved to ") { return .moved(from: nil, to: String(text.dropFirst(9).dropLast())) }
    let parts = text.dropLast().components(separatedBy: " isn't signed in. Switched to ")
    return parts.count == 2 ? .moved(from: parts[0], to: parts[1]) : nil
  }

  private static func review(_ notice: ChatNotice) -> Review? {
    guard let frame = notice.frame else { return nil }
    switch (frame.provider, frame.kind) {
    case ("codex", "notification:configWarning"): return .configuration
    case ("codex", "notification:deprecationNotice"): return .deprecation
    case ("codex", "notification:guardianWarning"):
      return notice.text.hasPrefix("Automatic approval review approved (") ? .approved : .safetyReview
    case ("claude", "message:system:permission_denied"): return .permissionDenied
    case ("codex", "notification:item/autoApprovalReview/completed"):
      guard let value = frame.value, value["review"]?["status"]?.stringValue == "denied", let action = value["action"] else { return nil }
      return .autoDenied(action: summary(action))
    default: return nil
    }
  }

  /// What Codex asked to do, worded as its own interface words it (codex-auto-review-denial.ts).
  private static func summary(_ action: JSONValue) -> String {
    let words: String? =
      switch action["type"]?.stringValue {
      case "command": action["command"]?.stringValue
      case "execve":
        action["argv"]?.arrayValue.map { $0.compactMap(\.stringValue).joined(separator: " ") } ?? action["program"]?.stringValue
      case "applyPatch":
        (action["files"]?.arrayValue ?? []).count == 1
          ? "apply_patch touching \(action["files"]?.arrayValue?.first?.stringValue ?? "1 file")"
          : "apply_patch touching \(action["files"]?.arrayValue?.count ?? 0) files"
      case "networkAccess": action["target"]?.stringValue.map { "network access to \($0)" }
      case "mcpToolCall":
        "MCP \(action["toolName"]?.stringValue ?? "") on \(action["connectorName"]?.stringValue ?? action["server"]?.stringValue ?? "")"
      case "requestPermissions": action["reason"]?.stringValue.map { "permission request: \($0)" } ?? "permission request"
      default: nil
      }
    return words.flatMap { $0.isEmpty ? nil : $0 } ?? "an action"
  }
}

/// What the live line says about a provider retry (agent-session-turn-activity-wire.ts).
public struct ChatRetry: Sendable, Equatable {
  /// `rate_limited`, `server_error`, `connection_error`, `temporary_error`.
  public var kind: String
  public var httpStatus: Int?
  public var attempt: Int?
  public var maxAttempts: Int?
  /// Epoch ms.
  public var retryAt: Double?

  init?(_ json: JSONValue?) {
    guard let kind = json?["kind"]?.stringValue else { return nil }
    self.kind = kind
    httpStatus = json?["httpStatus"]?.intValue
    attempt = json?["attempt"]?.intValue
    maxAttempts = json?["maxAttempts"]?.intValue
    retryAt = json?["retryAt"]?.doubleValue
  }
}

/// The host's automatic continue for a chat a usage limit stopped (agent-session-usage-limit-continue-wire.ts).
public struct UsageLimitContinue: Sendable, Equatable {
  public enum State: String, Sendable {
    case scheduled, cancelled, failed, off
  }
  public var turnItemId: String
  public var resetsAt: Double
  public var continueAt: Double?
  /// The account the chat moved to, itself out of quota; empty when that account has no name.
  public var limitedAccount: String?
  public var state: State

  init?(_ json: JSONValue?) {
    guard let turn = json?["turnItemId"]?.stringValue, let resetsAt = json?["resetsAt"]?.doubleValue,
      let state = json?["state"]?.stringValue.flatMap(State.init)
    else { return nil }
    turnItemId = turn
    self.resetsAt = resetsAt
    self.state = state
    continueAt = json?["continueAt"]?.doubleValue
    limitedAccount = json?["limitedAccount"]?.stringValue
  }
}

/// The turn that ended last, when nothing was asked since: what Continue and the usage-limit card act on
/// (native-chat-orca-stop-cut.ts, native-chat-usage-limit-cut.ts).
public struct ChatCut: Sendable, Equatable {
  public enum Cause: Sendable, Equatable {
    case orcaStop(String)
    case usageLimit(ChatNotice.UsageLimit)
  }
  public var turnItemId: String
  public var cause: Cause
  /// The row that states it.
  public var noticeId: String

  static func latest(in items: [TranscriptItem], submissions: some Collection<TranscriptSubmission>) -> ChatCut? {
    guard !submissions.contains(where: { $0.dispatchState == "pending" }) else { return nil }
    for item in items.reversed() where item.agentId == nil {
      // The chat went on with another agent: what stopped the old one is history.
      if let change = item.harnessSwitch, change.fromAgent != change.toAgent { return nil }
      switch item.body {
      case .message(let message) where message.role == "user" && item.turnItemId == nil:
        // Commands such as /compact ask the agent for nothing.
        if message.commandName == nil { return nil }
      case .turn(let turn):
        let opener = turn.userItemId.flatMap { id in items.last { $0.id == id } }
        if case .message(let message)? = opener?.body, message.commandName != nil { continue }
        let verdict = turn.verdict
        guard verdict == .interruption || verdict == .failure else { return nil }
        for row in items where row.turnItemId == item.id && row.agentId == nil {
          if verdict == .interruption, let cause = row.notice?.orcaStop {
            return ChatCut(turnItemId: item.id, cause: .orcaStop(cause), noticeId: row.id)
          }
          if verdict == .failure, let failure = row.notice?.failure, failure.kind == "usageLimitReached" {
            return ChatCut(turnItemId: item.id, cause: .usageLimit(failure.usageLimit ?? .init(nil)), noticeId: row.id)
          }
        }
        return nil
      default: continue
      }
    }
    return nil
  }
}
