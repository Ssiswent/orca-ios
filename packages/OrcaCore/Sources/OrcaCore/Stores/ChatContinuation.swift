import Foundation

/// Going on after a turn was cut: by a usage limit, or by Orca itself stopping.
extension ChatSessionModel {
  struct AutoContinueChange: Equatable {
    var turnItemId: String
    var on: Bool
  }

  /// The words an agent is sent to go on after a usage limit. Asking for the same models stops it reading the
  /// old limit line as one model's quota (native-chat-usage-limit-cut.ts).
  static let usageLimitContinueMessage =
    "Continue where you left off. Retry with the same models you were using, including for subagents."

  /// The newest turn when something cut it and nothing was asked since; nil while the chat works or sends.
  public var cut: ChatCut? {
    guard !isTerminalChat, !isWorking, pending.isEmpty else { return nil }
    return ChatCut.latest(in: transcript.items, submissions: transcript.submissions.values)
  }

  /// Whether this host can carry on a reply Orca itself cut.
  public var continuesInterrupted: Bool { capabilities.contains(HostCapability.continueInterrupted) }

  /// The Orca-stopped turn Continue is offered on.
  public var interruptedTurn: String? {
    guard continuesInterrupted, let cut, case .orcaStop = cut.cause, continueAsked != cut.turnItemId else { return nil }
    return cut.turnItemId
  }

  /// The last Continue came to nothing.
  public var interruptedContinueFailed: Bool {
    continueFailed != nil && continueFailed == cut?.turnItemId
  }

  /// The host checks the cut again under its own lock before it sends anything.
  public func continueInterrupted() async {
    guard let turn = interruptedTurn else { return }
    continueAsked = turn
    continueFailed = nil
    let reply = try? await api.connection.request(
      "agentSession.continueInterrupted", ["sessionId": .string(sessionId), "turnItemId": .string(turn)])
    guard reply == nil || reply?["outcome"]?.stringValue == "refused" else { return }
    if continueAsked == turn { continueAsked = nil }
    continueFailed = turn
  }

  // MARK: Usage limits

  /// What can be done about the usage limit that stopped the chat; nil when none did, or the chat moved on.
  public struct UsageLimitState: Sendable, Equatable {
    public var turnItemId: String
    public var noticeId: String
    public var limit: ChatNotice.UsageLimit
    /// The host's own continue: on, off, or nil where it has none for this cut.
    public var autoContinue: Bool?
    /// A phone may change it now.
    public var canChangeAuto: Bool
    public var isChangingAuto: Bool
    /// When the chat can go on: the limit's own reset, or what the host waits for after a move of account.
    public var resumesAt: Double?
    /// The time to name on the card.
    public var shownAt: Double?
    /// The account the chat moved to, itself out of quota.
    public var limitedAccount: String?
  }

  public var usageLimit: UsageLimitState? {
    guard let cut, case .usageLimit(let limit) = cut.cause else { return nil }
    let published = host?.chatStatuses[sessionId]?.usageLimitContinue.flatMap { found in
      found.turnItemId == cut.turnItemId && (limit.resetsAt == nil || limit.resetsAt == found.resetsAt) ? found : nil
    }
    let resetsAt = limit.resetsAt ?? published?.resetsAt
    let auto: Bool? =
      switch published?.state {
      case .scheduled: true
      case .cancelled, .failed: false
      case .off, nil: nil
      }
    let change = autoContinuePending.flatMap { $0.turnItemId == cut.turnItemId ? $0.on : nil }
    let continueAt = published?.continueAt ?? resetsAt
    let moved = published?.limitedAccount
    return UsageLimitState(
      turnItemId: cut.turnItemId, noticeId: cut.noticeId, limit: limit, autoContinue: change ?? auto,
      canChangeAuto: change == nil && resetsAt != nil
        && ((published?.state == .scheduled && capabilities.contains(HostCapability.usageLimitCancel))
          || (published?.state == .cancelled && capabilities.contains(HostCapability.usageLimitResume))),
      isChangingAuto: change != nil,
      resumesAt: moved != nil ? continueAt : [resetsAt, continueAt].compactMap { $0 }.min(),
      shownAt: auto != nil || moved != nil ? continueAt : resetsAt, limitedAccount: moved)
  }

  public func continueAfterUsageLimit() async {
    guard let state = usageLimit else { return }
    // A host that knows the cut refuses it once the chat has moved on; an older one takes a plain message.
    await send(
      text: Self.usageLimitContinueMessage, attachments: [],
      continuing: capabilities.contains(HostCapability.usageLimitContinuation) ? state.turnItemId : nil)
  }

  /// Turns the host's own continue on or off. False when it refused or never answered.
  public func setAutoContinue(_ on: Bool) async -> Bool {
    guard let state = usageLimit, state.canChangeAuto,
      let published = host?.chatStatuses[sessionId]?.usageLimitContinue
    else { return false }
    let change = AutoContinueChange(turnItemId: state.turnItemId, on: on)
    autoContinuePending = change
    let method = on ? "agentSession.resumeUsageLimitContinue" : "agentSession.cancelUsageLimitContinue"
    let accepted =
      (try? await api.connection.request(
        method,
        [
          "sessionId": .string(sessionId), "turnItemId": .string(state.turnItemId),
          "resetsAt": .number(state.limit.resetsAt ?? published.resetsAt),
        ])) != nil
    // The switch holds until the feed shows the change, so it doesn't bounce back; a host that never says so
    // gives it up after five seconds.
    for _ in 0..<50 where accepted && host?.chatStatuses[sessionId]?.usageLimitContinue?.state == published.state {
      try? await Task.sleep(for: .milliseconds(100))
    }
    if autoContinuePending == change { autoContinuePending = nil }
    return accepted
  }

  /// Setup failures no later turn that went through has settled (agent-session-visible-failures.ts).
  public var unresolvedFailures: Set<String> {
    var rows = Set<String>()
    for item in transcript.items.reversed() {
      if case .turn(let turn) = item.body, item.agentId == nil, turn.verdict == .success { break }
      if item.notice?.failure?.isSetup == true { rows.insert(item.id) }
    }
    return rows
  }
}

/// Going back to an earlier message (agent-session-rewind-request.ts).
extension ChatSessionModel {
  struct Rewinding: Equatable {
    var epoch: String
    var sequence: Int?
    var since: Date
  }

  /// Why the conversation can't go back, in the host's own reason codes.
  public enum RewindNotice: Equatable, Sendable {
    case reason(String)
    /// The host took it and couldn't put the files back; `partial` when undoing that failed too.
    case filesKept(partial: Bool)
  }

  public enum RewindResult: Equatable, Sendable {
    case done(RewindNotice?)
    /// The host may or may not have gone back: the message still returns to the composer.
    case unknown
    case refused(RewindNotice)
  }

  /// Whether files can go back with the conversation, and why not.
  public enum RewindFiles: Equatable, Sendable {
    case available
    case unavailable(String)
  }

  public var rewindsFiles: Bool { capabilities.contains(HostCapability.rewindFiles) }

  /// Why going back is off right now; nil when it can be asked for.
  public var rewindBlock: String? {
    if !capabilities.contains(HostCapability.rewind) { return "unsupported" }
    if rewinding != nil { return "pending" }
    guard let options, transcript.fence != nil, transcript.cursor != nil else { return "unavailable" }
    if !options.canRewind { return options.rewindRefusal ?? "unsupported" }
    let waits = transcript.actionablePromptIds.map { !$0.isEmpty } ?? false
    if isWorking || waits || !transcript.backgroundTasks.isEmpty || transcript.hasUnlistedTasks || !transcript.queuedMessages.isEmpty || !pending.isEmpty { return "busy" }
    return nil
  }

  /// The person's own messages that opened a turn the agent still remembers.
  public var rewindTargets: Set<String> {
    let floor = max(
      options?.contextFloor.flatMap { $0.epoch == transcript.cursor?.epoch ? $0.sequence : nil } ?? 0,
      transcript.items.last { item in
        if item.clearsContext { return true }
        if case .forkedFrom? = item.notice?.look { return true }
        return false
      }?.sequence ?? 0)
    let openers = Set(
      transcript.items.compactMap { item -> String? in
        if case .turn(let turn) = item.body { return turn.userItemId }
        return nil
      })
    return Set(
      transcript.items.compactMap { item in
        guard item.agentId == nil, item.sequence > floor, item.turnItemId == nil, openers.isEmpty || openers.contains(item.id),
          case .message(let message) = item.body, message.role == "user", message.commandName == nil,
          message.agentSenders == nil, message.origin == nil,
          message.blocks.allSatisfy({ if case .image(let path, _) = $0 { path != nil } else { true } })
        else { return nil }
        return item.id
      })
  }

  /// Whether a new chat can hold this one through a reply: nil where it isn't offered, false while the host
  /// can't say yet (native-chat-fork-offer.ts).
  public func forkOffer(_ itemId: String) -> Bool? {
    guard !isTerminalChat, options?.forkSupport != "unsupported", let item = transcript.item(itemId), item.agentId == nil else { return nil }
    let floor = max(
      options?.contextFloor.flatMap { $0.epoch == transcript.cursor?.epoch ? $0.sequence : nil } ?? 0,
      transcript.items.last(where: \.clearsContext)?.sequence ?? 0)
    guard item.sequence > floor else { return nil }
    return options != nil && options?.forkSupport != "unknown"
  }

  /// Read-only: can the workspace's files go back to how they were at this message?
  public func rewindFilesState(_ itemId: String) async -> RewindFiles {
    guard
      let reply = try? await api.connection.request(
        "agentSession.rewindCheckpoint", ["sessionId": .string(sessionId), "itemId": .string(itemId)])
    else { return .unavailable("checkpoint-unavailable") }
    return reply["canRestoreFiles"]?.boolValue == true
      ? .available : .unavailable(reply["reason"]?.stringValue ?? "checkpoint-unavailable")
  }

  /// `from` is where the conversation stood when the person asked: anything newer needs another look first.
  public func rewind(to itemId: String, restoringFiles: Bool = false, from: TranscriptCursor?) async -> RewindResult {
    if let block = rewindBlock { return .refused(.reason(block)) }
    guard let now = transcript.cursor, from == nil || from == now else { return .refused(.reason("stale-epoch")) }
    var fields: [String: JSONValue] = ["itemId": .string(itemId), "expectedEpoch": .string(now.epoch)]
    if restoringFiles, rewindsFiles { fields["restoreFiles"] = true }
    let mutation = AgentSessionMutation(
      method: "agentSession.rewind", sessionId: sessionId, fields: fields, expectedRuntimeFence: transcript.fence)
    rewinding = Rewinding(epoch: now.epoch, sequence: nil, since: .now)
    do {
      let reply = try await api.connection.request(mutation.method, mutation.params, timeout: .seconds(200))
      switch AgentSessionMutationResult(result: reply) {
      case .accepted(let value, let fence, _):
        noteFence(fence)
        rewinding?.sequence = value["sequence"]?.intValue
        settleRewind()
        if let waiting = rewinding { giveUp(on: waiting) }
        if restoringFiles, value["filesRestored"]?.boolValue == false {
          return .done(.filesKept(partial: value["filesRollbackIncomplete"]?.boolValue ?? false))
        }
        return .done(nil)
      case .refused(let code, _, _):
        rewinding = nil
        if code == "agent_session_operation_unknown" { return .unknown }
        let reason = reply["refusal"]?["details"]?["rewindReason"]?.stringValue
        return .refused(.reason(code == "structured_agent_session_unsupported" ? "unsupported" : reason ?? "refused"))
      }
    } catch {
      rewinding = nil
      return .unknown
    }
  }

  /// A journal that never shows it must not hold the chat for good.
  private func giveUp(on waiting: Rewinding, after: Duration = .seconds(120)) {
    Task { [weak self] in
      try? await Task.sleep(for: after)
      guard let self, rewinding == waiting else { return }
      rewinding = nil
      onRewindStalled?()
    }
  }

  /// The chat takes messages again once the journal shows the conversation went back.
  func settleRewind() {
    guard let waiting = rewinding, let cursor = transcript.cursor else { return }
    if cursor.epoch != waiting.epoch || waiting.sequence.map({ cursor.sequence >= $0 }) ?? false { rewinding = nil }
  }
}
