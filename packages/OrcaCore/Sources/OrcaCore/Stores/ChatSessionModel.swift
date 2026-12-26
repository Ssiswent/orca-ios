import Foundation
import Observation

/// A message this phone has sent that the journal does not show yet.
public struct PendingSend: Sendable, Equatable, Identifiable {
  public enum State: Sendable, Equatable {
    case uploading(progress: Double)
    case sending
    /// The reply was lost: the host may or may not have taken it. Never offered as "failed".
    case unconfirmed
    case failed(reason: String)
    /// An attachment didn't get to the computer, so nothing was sent.
    case notUploaded(UploadProblem)
    /// The host turned it down.
    case refused(ChatWriteRefusal)
  }

  public enum UploadProblem: Sendable, Equatable {
    case tooLarge, tooMany, unsupported, disconnected
    case failed(name: String)
  }

  /// The send's operation id, which the journal's submission row echoes.
  public let id: String
  public var text: String
  public var attachments: [OutgoingAttachment]
  public var skills: [PickedSkill] = []
  public var state: State
  /// When the send started, in the journal's epoch milliseconds.
  public var createdAt: Double = Date().timeIntervalSince1970 * 1000
  /// Where its images went on the host, once uploaded: what a message of only images is known by.
  public var imagePaths: [String] = []
  /// Sent to wait for the turn's end: it stands in the queue from the start, never in the conversation.
  var queues = false
  /// The host took it into its queue, which is still to say so.
  var isHeld = false
  /// A queued message on its way out: the conversation shows it until the journal does.
  var isHandedOff = false

  /// Still on its way into the queue. One that failed goes back to the conversation, with its retry.
  var isJoiningQueue: Bool {
    guard queues else { return false }
    switch state {
    case .uploading, .sending: return true
    default: return false
    }
  }
}

struct SendWrite {
  var body: JSONValue
  var queue: Bool
  var target: ChatTargetSelection?
  var continuing: String?
}

/// One row of the conversation screen.
public enum ChatRow: Sendable, Equatable, Identifiable {
  case item(TranscriptItem)
  case pending(PendingSend)

  public var id: String {
    switch self {
    case .item(let item):
      return item.id
    case .pending(let send):
      return "pending:" + send.id
    }
  }
}

/// One open chat: its live transcript, the sends in flight, and the writes a screen can make.
@MainActor
@Observable
public final class ChatSessionModel {
  public enum Phase: Sendable, Equatable {
    case loading
    case ready
    case failed(String)
  }

  public let sessionId: String
  public private(set) var transcript = ChatTranscript()
  public private(set) var pending: [PendingSend] = []
  /// Messages written while the computer can't be reached, in the order they go out.
  public internal(set) var offline: [OfflineSend] = []
  /// A message nobody can say was taken, given back for the composer to show again.
  public internal(set) var handedBack: PendingSend?
  /// Messages sent while the agent works wait for the turn's end, as the desktop is set (`nativeChatQueueFollowUps`).
  public internal(set) var queuesFollowUps = true
  /// This phone's own choice over the desktop's.
  @ObservationIgnored public var followUpOverride: Bool?
  /// A bot's chat has a follow-up setting of its own.
  @ObservationIgnored public var isBotChat = false
  /// A question asked in passing that was skipped here.
  var skippedQuestion: String?
  /// The queued message being changed in the composer.
  public internal(set) var queueEdit: QueueEdit?
  public private(set) var phase: Phase = .loading
  public private(set) var isLoadingOlder = false
  public internal(set) var options: ChatOptions?
  public var contextUsage: ChatOptions.ContextUsage? {
    transcript.contextUsage(whole: options?.contextFacts, floor: options?.contextFloor)
  }
  /// Picks the host hasn't answered for: on their way, or held until the computer is reachable again.
  public internal(set) var pickedOptions: [String: String] = [:]
  /// A held pick the chat refused once it was sent.
  public internal(set) var refusedPick: RefusedPick?
  var sendingPicks = false
  public private(set) var commands: [ChatCommand] = []
  /// The session said what it offers; before that, its folders say.
  private(set) var reportsCommands = false
  var scannedSkills: [ChatSkill] = []
  @ObservationIgnored var skillScan: (agent: String, at: Date, snapshot: String?)?
  public private(set) var workers: [ChatWorker] = []
  /// Reading this chat's history can't work however often it is tried: it is damaged, or a newer Orca wrote it.
  public private(set) var readFailure: ChatReadFailure?
  /// When what shows was kept, while the host hasn't confirmed it since this chat opened.
  public private(set) var savedAt: Date?
  private var clearSent: (epoch: String?, tail: Int)?
  /// Its workers' open permission requests, oldest first.
  public internal(set) var workerApprovals: [WorkerApproval] = []
  /// The closed ones, for their lines in the transcript; kept through a reconnect.
  public internal(set) var workerReceipts: [WorkerReceipt] = []
  /// What agents on paired servers ask of this bot, oldest first.
  public internal(set) var pairedAsks: [PairedServerAsk] = []
  /// The Slack thread this bot chat came from.
  public internal(set) var slackMirror: SlackMirror?
  /// Its workers as their computer lists them: the live ones and recent failures.
  public internal(set) var dockWorkers: [DockWorker] = []
  /// A Stop is on its way to the host.
  public private(set) var isStopping = false
  /// The stop hasn't reached the host yet.
  public private(set) var isStopRequested = false

  /// Why the page before the oldest row isn't there; reading stops until the person asks again.
  public private(set) var olderFailure: OlderFailure?
  public enum OlderFailure: Sendable { case retryable, permanent }

  @ObservationIgnored public let api: HostAPI
  @ObservationIgnored var flushingOffline = false
  @ObservationIgnored lazy var store = ComposerStore(sessionId: sessionId)
  @ObservationIgnored var preferencesTask: Task<Void, Never>?
  @ObservationIgnored var editLease: Task<Void, Never>?
  /// What each send wrote, kept while it is unsettled so it can be written again.
  @ObservationIgnored private var writes: [String: SendWrite] = [:]
  @ObservationIgnored private var writing: Set<String> = []
  @ObservationIgnored private var resent: Set<String> = []
  /// An image this phone sent, with the host path its message will name: the chat keeps it as the
  /// message's preview (imagePreviewsByMessageId), since the host may refuse to send a large one back.
  @ObservationIgnored public var onImageUploaded: ((String, Data) -> Void)?
  /// The host's now: an Orca updated while the chat is open can do more than the one it was opened on.
  public var capabilities: Set<String> { host?.status?.capabilities ?? openedCapabilities }
  @ObservationIgnored private let openedCapabilities: Set<String>
  /// The SSH connection of the workspace's project, which image uploads name.
  @ObservationIgnored private let connectionId: String?
  @ObservationIgnored let terminalSource: TerminalChatSource?
  /// What a terminal chat's agent runs with, where that can be changed from here.
  @ObservationIgnored public let terminalSettings: TerminalChatSettings?
  /// A terminal chat's agent, as its tab reports it.
  var terminalStatus: Worktree.Agent?
  var hasTerminalInput = false
  @ObservationIgnored private var inputTask: Task<Void, Never>?
  @ObservationIgnored private var terminalRowsBefore: [String: Set<String>] = [:]
  var answeredTerminalPrompt: (key: String, startedAt: Double?)?
  /// Why the last message didn't go to the terminal.
  public var terminalFailure: TerminalWriteFailure?
  @ObservationIgnored private var terminalTranscript = TerminalChatTranscript()
  @ObservationIgnored private var streamTask: Task<Void, Never>?
  /// What the chat waits on, whole, as last read for the version the host named.
  var requests: [TranscriptItem] = []
  @ObservationIgnored var requestsRead: (version: String, task: Task<Void, Never>)?
  @ObservationIgnored var asksTasks: [Task<Void, Never>] = []
  @ObservationIgnored var lapseTask: Task<Void, Never>?
  @ObservationIgnored private var workersTask: Task<Void, Never>?

  /// Where the host's own word on this chat is read: its agent, and the one picked for the next message.
  @ObservationIgnored public private(set) weak var host: HostSession?
  @ObservationIgnored private let openedWith: String?
  /// Messages read whole after the stream carried only their head.
  private var wholes: [String: TranscriptItem] = [:]
  private var wholeStates: [String: WholeState] = [:]
  /// The cut this phone asked to continue, hidden until the journal shows what came of it.
  var continueAsked: String?
  var continueFailed: String?
  /// Where a change of the automatic continue still on its way is taking it.
  var autoContinuePending: AutoContinueChange?
  /// The journal position a rewind waits for before the chat takes messages again.
  var rewinding: Rewinding?
  /// The host went back to a message, yet the chat never showed it.
  @ObservationIgnored public var onRewindStalled: (() -> Void)?
  /// A pick made here that the host's status doesn't show yet, or never will on hosts that don't hold one.
  private var localPick: LocalPick?

  private struct LocalPick {
    var from: String
    /// Nil: a cancelled switch.
    var target: ChatTargetSelection?
    var pending: Bool
    /// What the host's status said when it was made; anything newer replaces the pick.
    var baseline: ChatTargetSelection?
  }

  private init(
    api: HostAPI, sessionId: String, capabilities: Set<String>, connectionId: String?, terminalSource: TerminalChatSource?,
    host: HostSession? = nil, agent: String? = nil
  ) {
    self.host = host
    openedWith = agent
    self.api = api
    self.sessionId = sessionId
    openedCapabilities = capabilities
    self.connectionId = connectionId
    self.terminalSource = terminalSource
    terminalSettings = terminalSource.flatMap(TerminalChatSettings.of)
    terminalTranscript.agent = terminalSource?.agent
  }

  public convenience init(
    api: HostAPI, sessionId: String, capabilities: Set<String>, connectionId: String?, host: HostSession? = nil,
    agent: String? = nil
  ) {
    self.init(
      api: api, sessionId: sessionId, capabilities: capabilities, connectionId: connectionId, terminalSource: nil, host: host,
      agent: agent)
    if capabilities.contains(HostCapability.stagedAgent) { host?.watchChatStatuses() }
  }

  public convenience init(api: HostAPI, terminal source: TerminalChatSource) {
    self.init(api: api, sessionId: source.sessionId, capabilities: [], connectionId: nil, terminalSource: source, agent: source.agent)
  }

  public var isTerminalChat: Bool { terminalSource != nil }

  deinit {
    if terminalSource != nil { streamTask?.cancel() }
    inputTask?.cancel()
  }

  /// The transcript rows worth drawing, then the sends still in flight.
  public var rows: [ChatRow] {
    // A subagent's rows share the session's journal; the chat draws only its own agent's, and a subagent's
    // work is read from its task in the dock (`subagentItems`).
    // A `/clear` starts the chat over: what came before its divider stays in the journal, not here.
    let floor = clearedTail.map { $0 + 1 } ?? transcript.clearSequence
    return transcript.items.filter { $0.sequence >= floor && $0.agentId == nil && Self.isDrawable($0) }.map { ChatRow.item(wholes[$0.id] ?? $0) }
      + (steeringIn + unqueued).map(ChatRow.pending)
  }

  /// The sends the conversation shows: not those the queue has, or is about to.
  private var unqueued: [PendingSend] {
    guard !pending.isEmpty else { return [] }
    let queued = Set(transcript.queuedMessages.map(\.id))
    return pending.filter { !$0.isJoiningQueue && ($0.isHandedOff || !queued.contains($0.id)) }
  }

  /// Messages on their way into the queue, before the host lists them there under the same ids.
  public var joiningQueue: [PendingSend] {
    guard pending.contains(where: \.isJoiningQueue) else { return [] }
    let queued = Set(transcript.queuedMessages.map(\.id))
    return pending.filter { $0.isJoiningQueue && !queued.contains($0.id) }
  }

  /// Messages the host holds only until the running turn takes them in: shown as sent, not as queued.
  private var steeringIn: [PendingSend] {
    transcript.queuedMessages.filter { transcript.isSteeringIn($0) }.map { message in
      var send = PendingSend(id: message.id, text: message.text, attachments: [], state: .sending)
      send.imagePaths = message.imagePaths
      return send
    }
  }

  /// The newest row there was when `/clear` went out, until its divider lands: those rows hide at once.
  private var clearedTail: Int? {
    guard let sent = clearSent, sent.epoch == transcript.epoch, transcript.clearSequence <= sent.tail,
      let first = transcript.items.first, first.sequence <= sent.tail
    else { return nil }
    return sent.tail
  }

  /// A `/clear` is on its way and hid what was here.
  public var isClearing: Bool { clearedTail != nil }

  /// What one subagent wrote and ran, in order.
  public func subagentItems(_ agentId: String) -> [TranscriptItem] {
    transcript.items.filter { $0.agentId == agentId && Self.isDrawable($0) }
  }

  /// The thread's goal as of now (agent-session-goal-check-display.ts): the newest goal transition in the
  /// loaded journal wins over the options read when the chat opened, so a goal met, paused or cleared shows
  /// at once; a context clear after the last transition leaves none.
  public var goal: ChatOptions.Goal? {
    var checks = 0
    var lastCheck: String?
    func shown(_ goal: ChatOptions.Goal?) -> ChatOptions.Goal? {
      guard var goal, goal.status != "complete" else { return nil }
      goal.hostChanges = goalChanges == .host
      goal.checks = checks
      goal.lastCheck = lastCheck
      return goal
    }
    for item in transcript.items.reversed() where item.agentId == nil {
      if item.clearsContext { return nil }
      if let notice = item.notice, notice.presentation == "goal-check" {
        checks += 1
        let lead = "Stop hook feedback: "
        lastCheck = lastCheck ?? (notice.text.hasPrefix(lead) ? String(notice.text.dropFirst(lead.count)) : notice.text)
      }
      switch item.goalChange {
      case .set(let goal)?: return shown(goal)
      case .cleared?: return nil
      case nil: continue
      }
    }
    return shown(options?.goal)
  }

  public var isWorking: Bool {
    transcript.isWorking
  }

  var apiForTests: HostAPI { api }

  // MARK: Switching agents

  /// The agent this chat runs now.
  public var agent: String? { host?.chatStatuses[sessionId]?.agent ?? openedWith }

  /// The chat can go to another agent with its next message.
  /// One Stop for everything in the background; work the host can't name only ends with the agent, once its turn is over.
  public var stopsBackgroundTasks: Bool { transcript.stopsBackgroundTasks || (transcript.hasUnlistedTasks && !isWorking) }

  public var canSwitchAgent: Bool { !isTerminalChat && agent != nil && capabilities.contains(HostCapability.switchAgent) }

  private var hostHoldsPick: Bool { capabilities.contains(HostCapability.stagedAgent) }

  /// The other agent the next message goes to; nil when it stays on this one.
  public var pendingSwitch: ChatTargetSelection? {
    guard canSwitchAgent, let agent else { return nil }
    let staged = host?.chatStatuses[sessionId]?.stagedTarget
    var target = staged
    if let localPick, localPick.from == agent, localPick.pending || !hostHoldsPick || localPick.baseline == staged {
      target = localPick.target
    }
    return target?.agent == agent ? nil : target
  }

  public func chatAgents(worktreeId: String) async -> [String]? { await api.chatAgents(worktreeId: worktreeId) }

  public func modelCatalog(agent: String, worktree selector: String?) async throws -> ChatOptions {
    try await api.modelCatalog(agent: agent, worktree: selector)
  }

  /// A pick is on its way to the host.
  public var isSwitchingAgent: Bool { localPick?.pending == true }

  /// Picks the agent for the next message; nil goes back to this one. Returns the refusal when the host declines.
  public func pickAgent(_ target: ChatTargetSelection?) async -> ChatWriteRefusal? {
    guard canSwitchAgent, let from = agent else { return nil }
    let target = target?.agent == from ? nil : target
    let staged = host?.chatStatuses[sessionId]?.stagedTarget
    guard hostHoldsPick else {
      localPick = target.map { LocalPick(from: from, target: $0, pending: false) }
      return nil
    }
    let before = localPick
    localPick = LocalPick(from: from, target: target, pending: true, baseline: staged)
    if let refusal = await write("agentSession.setTargetSelection", ["targetSelection": target?.json ?? .null]).refusal {
      localPick = before
      return refusal
    }
    // A later pick is settling on its own.
    if localPick?.target == target { localPick?.pending = false }
    return nil
  }

  public var acceptsFiles: Bool {
    capabilities.contains(HostCapability.phoneAttachments)
  }

  // MARK: Stream

  /// The last frames this session showed, kept across launches (`FrameCache`).
  @ObservationIgnored private lazy var cache = api.answers?.cache("chat-" + sessionId) ?? FrameCache(name: "chat-" + sessionId)

  @ObservationIgnored private lazy var reader = ChatStreamReader(api: api, sessionId: sessionId)

  /// Whether the chat is on screen: its replies only stream word by word while it is.
  public func setOnScreen(_ shown: Bool) {
    if !isTerminalChat { reader.setShown(shown) }
  }

  public func start() {
    guard streamTask == nil else {
      return
    }
    if let terminalSource {
      startTerminalChat(terminalSource)
      return
    }
    // What was here last time shows at once; the live snapshot replaces it when it arrives.
    if transcript.items.isEmpty {
      let cached = cache.load()
      for frame in cached { transcript.apply(frame) }
      transcript.forgetLiveState()
      if !transcript.items.isEmpty {
        phase = .ready
        savedAt = cache.savedAt
      }
    }
    if offline.isEmpty { offline = store.sends() }
    watchPreferences()
    watchAsks()
    streamTask = Task { [weak self] in
      var delay: Duration = .milliseconds(500)
      var refusedSince: Date?
      while !Task.isCancelled {
        guard let self else {
          return
        }
        // Every open starts from a snapshot, which replaces what is held.
        let subscription = await self.reader.open(capabilities: self.capabilities)
        do {
          for try await frame in subscription.events {
            guard let frame = self.reader.read(frame) else { break }
            self.apply(frame)
            delay = .milliseconds(500)
            refusedSince = nil
          }
        } catch let error as RPCError {
          if self.reader.refused(error) { continue }
          let failure = ChatReadFailure(error)
          let since = refusedSince ?? Date()
          refusedSince = since
          // A chat being attached or closed refuses for a moment; only a lasting refusal is worth saying.
          if !failure.isPassing || Date().timeIntervalSince(since) >= ChatReadFailure.grace {
            self.readFailure = failure
            if failure.isFinal || self.transcript.items.isEmpty { self.phase = .failed(failure.message) }
          }
          if failure.isFinal { return }
        } catch {
          // A dropped socket: the connection replays or the loop reopens below.
        }
        guard (try? await Task.sleep(for: delay)) != nil else {
          return
        }
        delay = min(delay * 2, .seconds(10))
      }
    }
  }

  public func stop() {
    streamTask?.cancel()
    streamTask = nil
    optionsRetry?.cancel()
    optionsRetry = nil
    if !isTerminalChat { reader.close() }
    preferencesTask?.cancel()
    preferencesTask = nil
    lapseTask?.cancel()
    stopWatchingAsks()
    if isTerminalChat { applyTerminal(["type": "end"]) }
    inputTask?.cancel()
    inputTask = nil
    hasTerminalInput = false
    stopWatchingWorkers()
  }

  /// Orca's dispatched workers have their own lifecycle outside the provider's journal.
  public func watchWorkers() {
    guard !isTerminalChat, workersTask == nil else { return }
    let api = self.api
    let sessionId = self.sessionId
    workersTask = Task { [weak self] in
      while !Task.isCancelled {
        do {
          let reply = try await api.connection.request("orchestration.sessionWorkers", ["session": .string(sessionId)], timeout: .seconds(8))
          guard !Task.isCancelled else { return }
          if let rows = reply["workers"]?.arrayValue {
            let workers = rows.compactMap(ChatWorker.init)
            if self?.workers != workers { self?.workers = workers }
          }
        } catch let error as RPCError where ["method_not_found", "forbidden"].contains(error.code) {
          return
        } catch {
          // A reconnect can recover this read. Keep the last reported state in the meantime.
        }
        let active = self?.workers.contains(where: { $0.state == "working" || $0.state == "unverifiable" }) ?? false
        guard self != nil, (try? await Task.sleep(for: .seconds(active ? 4 : 12))) != nil else { return }
      }
    }
  }

  public func stopWatchingWorkers() {
    workersTask?.cancel()
    workersTask = nil
  }

  public func workerReport(_ dispatchId: String) async -> String? {
    guard !isTerminalChat else { return nil }
    let reply = try? await api.connection.request(
      "orchestration.workerDockResult",
      ["party": .string("orca_session_id:" + sessionId), "dispatch": .string(dispatchId)], timeout: .seconds(8))
    return reply?["body"]?.stringValue
  }

  /// The host came back as another version, with other choices to offer.
  public func hostChanged() async {
    if capabilities.contains(HostCapability.stagedAgent) { host?.watchChatStatuses() }
    await loadOptions()
  }

  /// Reads the model choices and the slash commands. Both are best effort: a chat works without them.
  public func loadOptions() async {
    guard !isTerminalChat else { return }
    await refreshOptions()
    if let reply = try? await api.connection.request("agentSession.commands", ["sessionId": .string(sessionId)], timeout: .seconds(10)) {
      commands = (reply["commands"]?.arrayValue ?? []).compactMap(ChatCommand.init)
      reportsCommands = reply["commands"]?.arrayValue != nil
    }
    if options == nil { retryOptions() }
  }

  /// The waits between further reads of the choices after one that failed.
  @ObservationIgnored var optionsRetryWaits: [Duration] = [.seconds(2), .seconds(5), .seconds(15), .seconds(30)]
  @ObservationIgnored private var optionsRetry: Task<Void, Never>?

  /// The first read can fall into a connection that is going down. Until one succeeds the chip offers only
  /// the agent, and the next read would otherwise wait for a turn to end.
  private func retryOptions() {
    guard optionsRetry == nil else { return }
    optionsRetry = Task { [weak self] in
      for wait in self?.optionsRetryWaits ?? [] {
        guard (try? await Task.sleep(for: wait)) != nil, let self, self.options == nil else { break }
        await self.refreshOptions()
      }
      self?.optionsRetry = nil
    }
  }

  /// Switches model, effort, fast mode or plan mode. Returns the refusal when the host declines.
  public func setOption(_ key: String, _ value: String) async -> ChatWriteRefusal? {
    pickedOptions[key] = value
    guard isReachable else { return nil }
    let refusal = await sendOption(key, value)
    if pickedOptions[key] == value { pickedOptions[key] = nil }
    return refusal
  }

  func sendOption(_ key: String, _ value: String) async -> ChatWriteRefusal? {
    if let refusal = await write("agentSession.setOption", ["key": .string(key), "value": .string(value)]).refusal { return refusal }
    await refreshOptions()
    return nil
  }

  public enum GoalChange: Sendable, Equatable {
    case pause, resume, clear
    case set(String)
  }

  /// Pauses, resumes or clears the thread's goal: through the host when it keeps the goal
  /// (agentSession.threadGoal), else by sending the agent its own `/goal clear`.
  public func changeGoal(_ change: GoalChange) async -> ChatWriteRefusal? {
    guard goalChanges == .host else {
      let command: String? =
        switch change {
        case .clear: "/goal clear"
        case .set(let objective): "/goal " + objective
        case .resume where agent == "grok": "/goal resume"
        case .pause, .resume: nil
        }
      if let command { await send(text: command, attachments: []) }
      return nil
    }
    let wire: JSONValue =
      switch change {
      case .pause: ["kind": "status", "status": "paused"]
      case .resume: ["kind": "status", "status": "active"]
      case .clear: ["kind": "clear"]
      case .set(let objective): ["kind": "set", "objective": .string(objective)]
      }
    let result = await write("agentSession.threadGoal", ["change": wire])
    guard let refusal = result.refusal else {
      await refreshOptions()
      return nil
    }
    return refusal
  }

  /// `/clear` or `/compact`, which the host runs itself.
  public func runConversationCommand(_ command: String, instructions: String?) async -> ChatWriteRefusal? {
    var fields: [String: JSONValue] = ["command": .string(command)]
    if let instructions, !instructions.isEmpty {
      fields["instructions"] = .string(instructions)
    }
    if command == "compact", isWorking, capabilities.contains(HostCapability.queuedCommands) { fields["delivery"] = "queue-if-active" }
    if command == "clear" { clearSent = (transcript.epoch, transcript.items.last?.sequence ?? 0) }
    // The host may first start an agent at rest.
    let result = await write("agentSession.conversationCommand", fields, timeout: .seconds(195))
    if case .failure = result { clearSent = nil }
    switch result {
    case .success(let value):
      // The host words an outcome of its own; one it can't know is only that.
      if let error = value["error"]?.stringValue { return .init(code: ChatWriteRefusal.said, message: error) }
      return value["state"]?.stringValue == "unknown" ? .init(code: ChatWriteRefusal.unknownOutcome, message: "") : nil
    case .failure(let refusal): return refusal
    }
  }

  /// Sends a composed message, turning a leading `/clear` or `/compact` into the host's own command.
  /// `alternate`: the send button's hold menu, which steers where a send would queue and queues where it would steer.
  public func submit(
    text: String, attachments: [OutgoingAttachment], skills: [PickedSkill] = [], alternate: Bool = false
  ) async -> ChatWriteRefusal? {
    if isTerminalChat {
      await sendToTerminal(text, attachments: attachments)
      return nil
    }
    guard isReachable, offline.isEmpty else {
      sendLater(OfflineSend(text: text, attachments: attachments, skills: skills, alternate: alternate))
      return nil
    }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if attachments.isEmpty, trimmed.hasPrefix("/") {
      let parts = trimmed.dropFirst().split(separator: " ", maxSplits: 1).map(String.init)
      if let name = parts.first, ChatCommand.conversationCommands.contains(name) {
        return await runConversationCommand(name, instructions: parts.count > 1 ? parts[1] : nil)
      }
    }
    await send(text: text, attachments: attachments, skills: skills, queue: queues(alternate: alternate))
    return nil
  }

  /// Reads the page before the oldest row. After a failure only `retrying`, the person's own tap, reads again.
  public func loadOlder(retrying: Bool = false) async {
    guard transcript.hasOlder, !isLoadingOlder, let cursor = transcript.oldestCursor,
      olderFailure == nil || (retrying && olderFailure == .retryable)
    else { return }
    olderFailure = nil
    isLoadingOlder = true
    defer {
      isLoadingOlder = false
    }
    if let terminalSource {
      guard let page = terminalTranscript.nextPage else { return }
      guard let reply = try? await api.terminalChatHistory(terminalSource, page: page) else {
        olderFailure = .retryable
        return
      }
      terminalTranscript.prepend(reply, requested: page)
      terminalTranscript.update(&transcript)
      reconcileTerminalSends()
      return
    }
    do {
      guard let page = try await api.history(sessionId: sessionId, before: cursor) else {
        olderFailure = .retryable
        return
      }
      transcript.prepend(page: page)
    } catch let error as RPCError {
      let refusal = error.data?["refusal"] ?? error.data
      let unreadable = ["journalCorrupt", "journalWrittenByNewerOrca"].contains(refusal?["details"]?["reason"]?.stringValue ?? "")
      olderFailure = unreadable ? .permanent : .retryable
    } catch {
      olderFailure = .retryable
    }
  }

  private func startTerminalChat(_ source: TerminalChatSource) {
    let api = api
    inputTask?.cancel()
    inputTask = holdTerminalInput(source)
    streamTask = Task { [weak self] in
      var delay: Duration = .milliseconds(500)
      while !Task.isCancelled {
        let subscription = await api.terminalChat(source)
        var refused = false
        do {
          for try await frame in subscription.events {
            guard !Task.isCancelled, let self else { break }
            self.applyTerminal(frame)
            if frame["type"] == "end" { break }
            delay = .milliseconds(500)
          }
        } catch {
          if !Task.isCancelled {
            self?.applyTerminal(["type": "end"])
            self?.phase = .failed(HostSession.describe(error))
            if let error = error as? RPCError {
              refused = ["method_not_found", "forbidden", "invalid_argument"].contains(error.code)
            }
          }
        }
        await api.connection.unsubscribe(subscription.requestId)
        guard !refused, !Task.isCancelled, (try? await Task.sleep(for: delay)) != nil else { return }
        delay = min(delay * 2, .seconds(10))
      }
    }
  }

  /// The rows already there, so the same words sent twice settle one each.
  func hold(_ send: PendingSend) {
    pending.append(send)
    terminalRowsBefore[send.id] = Set(transcript.items.map(\.id))
  }

  /// The agent's transcript is the only word on what was typed into its terminal.
  func reconcileTerminalSends() {
    func parts(_ text: String) -> [Substring] {
      ChatSkillName.short(text.trimmingCharacters(in: .whitespacesAndNewlines)).split(whereSeparator: \.isWhitespace)
    }
    guard !pending.isEmpty else { return }
    var taken: Set<String> = []
    pending = pending.filter { send in
      let before = terminalRowsBefore[send.id] ?? []
      let text = parts(send.text)
      let row = transcript.items.first { item in
        guard !before.contains(item.id), !taken.contains(item.id), case .message(let message) = item.body, message.role == "user" else {
          return false
        }
        // The agent may write a picture's place in among the words.
        let words = parts(message.text)
        return words == text || (!send.attachments.isEmpty && (text.isEmpty || words.count > text.count && Array(words.suffix(text.count)) == text))
      }
      guard let row else { return true }
      taken.insert(row.id)
      terminalRowsBefore[send.id] = nil
      return false
    }
  }

  private func applyTerminal(_ frame: JSONValue) {
    terminalTranscript.apply(frame)
    terminalTranscript.update(&transcript)
    reconcileTerminalSends()
    if let error = frame["error"]?.stringValue {
      phase = .failed(error)
    } else if frame["pending"] == true || frame["type"] == "end" {
      phase = .loading
    } else if frame["messages"]?.arrayValue != nil {
      phase = .ready
    }
  }

  private func apply(_ frame: JSONValue) {
    let queued = transcript.queuedMessages
    transcript.apply(frame)
    noteHandOffs(from: queued)
    noteRequests(frame)
    let type = frame["type"]?.stringValue
    if type != "end" { cache.record(frame, isSnapshot: type == "snapshot") }
    if type != "end" {
      if phase != .ready { phase = .ready }
      if readFailure != nil { readFailure = nil }
      if savedAt != nil { savedAt = nil }
    }
    if clearSent != nil, !isClearing { clearSent = nil }
    if !transcript.isWorking {
      isStopping = false
    }
    if type == "snapshot" || type == "reset" { olderFailure = nil }
    settleRewind()
    reconcilePending()
    // A snapshot follows a reconnect: what it doesn't name, the host never took.
    if type == "snapshot" {
      resendUnconfirmed(reconnected: true)
      sendHeldPicks()
      sendOffline()
      // The choices were asked for over a connection that has since been replaced.
      if options == nil, !isTerminalChat, optionsRetry == nil { Task { await loadOptions() } }
    }
  }

  /// A queued message handed to the agent leaves the queue before the journal has its row.
  private func noteHandOffs(from queued: [QueuedMessage]) {
    for message in queued where !message.steers && !message.isAgentMail && !message.isCommand && !message.isAutomationRun {
      guard let submission = transcript.submissions.values.first(where: { $0.queuedMessageId == message.id }),
        ["pending", "accepted"].contains(submission.dispatchState),
        !pending.contains(where: { $0.id == submission.clientMessageId })
      else { continue }
      var send = PendingSend(id: submission.clientMessageId, text: message.text, attachments: [], state: .sending)
      send.imagePaths = message.imagePaths
      send.isHandedOff = true
      pending.append(send)
    }
  }

  /// The journal is the truth about a send once it names it.
  private func reconcilePending() {
    let queued = Set(transcript.queuedMessages.map(\.id))
    pending = pending.compactMap { send in
      // Listed, it is the queue's, whether or not the reply to the send came.
      if !send.isHandedOff, queued.contains(send.id) { return nil }
      // The person's own message in the journal settles the send, whatever the submission row says: a
      // host may name the provider's item rather than the journal's, so the ids need not match.
      if Self.arrivedWithoutSubmission(send, in: transcript) { return nil }
      guard let submission = transcript.submissions[send.id] else { return send }
      // The journal's row for this send goes by the send's own id, while `providerItemId` may name the agent's item. A message
      // of only files has no words or images to be known by, so without this its bubble would stay under the row.
      if transcript.items.contains(where: { $0.id == submission.itemId }) { return nil }
      var send = send
      // The turn had ended by the time it got there: it went straight to the agent.
      send.queues = false
      switch submission.dispatchState {
      case "rejected" where send.isHandedOff, "unknown" where send.isHandedOff:
        return nil
      case "accepted":
        // Keep the local bubble until the journal's own row can take its place.
        let arrived = submission.providerItemId.map { id in transcript.items.contains { $0.id == id } } ?? true
        return arrived ? nil : send
      // The host put it back as a card, where Send tries again.
      case "rejected" where submission.keptAsQueuedMessageId != nil:
        return nil
      case "rejected":
        send.state = .failed(reason: submission.reason ?? "This message was not delivered.")
      case "unknown":
        send.state = .unconfirmed
      default:
        break
      }
      return send
    }
  }

  static func arrivedWithoutSubmission(_ send: PendingSend, in transcript: ChatTranscript) -> Bool {
    let text = ChatSkillName.short(send.text.trimmingCharacters(in: .whitespacesAndNewlines))
    // Words, or else the images it carried.
    guard !text.isEmpty || !send.imagePaths.isEmpty else { return false }
    // A little slack for clock skew between the phone and the desktop.
    let earliest = send.createdAt - 5_000
    return transcript.items.contains { item in
      guard item.agentId == nil, item.observedAt >= earliest, case .message(let message) = item.body,
        message.role == "user", message.agentSenders == nil, item.card == nil else {
        return false
      }
      let words = ChatSkillName.short(message.text.trimmingCharacters(in: .whitespacesAndNewlines))
      // A file goes as an @path reference after the words, so the journal's text runs on past them.
      if !text.isEmpty { return words == text || words.hasPrefix(text + "\n") || words.hasPrefix(text + " ") }
      return words.isEmpty && (message.imagePaths == send.imagePaths || message.imagePaths.count == send.imagePaths.count)
    }
  }

  // MARK: Writes

  func noteFence(_ fence: Int?) { transcript.noteFence(fence) }

  var hasUnsettledSends: Bool {
    pending.contains { send in
      switch send.state {
      case .failed, .notUploaded, .refused: false
      default: true
      }
    }
  }

  /// One write and its answer: the value, or why the host declined.
  func write(_ method: String, _ fields: [String: JSONValue], timeout: Duration = .seconds(15)) async -> Result<JSONValue, ChatWriteRefusal> {
    let kind = ChatWriteKind(method: method, fields: fields)
    let mutation = AgentSessionMutation(method: method, sessionId: sessionId, fields: fields, expectedRuntimeFence: transcript.fence)
    do {
      switch try await perform(mutation, timeout: timeout) {
      case .accepted(let value, let fence, _):
        transcript.noteFence(fence)
        return .success(value)
      case .refused(let code, let message, let details):
        return .failure(.init(code: code, message: message, details: details, write: kind))
      }
    } catch {
      return .failure(.init(error, write: kind))
    }
  }

  func perform(_ mutation: AgentSessionMutation, timeout: Duration = .seconds(15)) async throws -> AgentSessionMutationResult {
    guard !isTerminalChat else { return .refused(code: "read_only", message: "Read-only chat") }
    return try await api.perform(mutation, timeout: timeout)
  }

  /// Sends a message. The bubble appears at once and follows the upload, the write and the journal.
  /// `continuing` names the turn a usage limit ended, when the message only asks to go on from it.
  public func send(
    text: String, attachments: [OutgoingAttachment], skills: [PickedSkill] = [], queue: Bool = false, continuing: String? = nil,
    id operationId: String = AgentSessionMutation.newOperationId()
  ) async {
    if isTerminalChat {
      await sendToTerminal(text, attachments: attachments, id: operationId)
      return
    }
    let uploads = !attachments.isEmpty
    var send = PendingSend(
      id: operationId, text: text, attachments: attachments, skills: skills, state: uploads ? .uploading(progress: 0) : .sending)
    send.queues = joinsQueue(queue)
    pending.append(send)

    var imagePaths: [String] = []
    var filePaths: [String] = []
    do {
      for (index, attachment) in attachments.enumerated() {
        let report: @Sendable (Double) -> Void = { [weak self] fraction in
          let overall = (Double(index) + fraction) / Double(attachments.count)
          Task { @MainActor in self?.update(operationId) { $0.state = .uploading(progress: overall) } }
        }
        let path: String
        if let uploaded = attachment.uploadedPath { path = uploaded } else { path = try await upload(attachment, progress: report) }
        switch attachment.kind {
        case .image: imagePaths.append(path)
        case .file: filePaths.append(path)
        }
      }
    } catch {
      // Nothing was sent yet, so this is a definite failure.
      let failed = attachments[min(imagePaths.count + filePaths.count, attachments.count - 1)].name
      update(operationId) { $0.state = .notUploaded(Self.problem(error, name: failed)) }
      return
    }

    guard let body = ChatMessageBody.send(text: text, filePaths: filePaths, imagePaths: imagePaths, skills: capabilities.contains(HostCapability.sendSkills) ? skills : [])
    else {
      pending.removeAll { $0.id == operationId }
      return
    }
    update(operationId) {
      $0.state = .sending
      $0.imagePaths = imagePaths
    }
    // A message for another agent never joins the running agent's turn.
    let target = pendingSwitch
    let queue = capabilities.contains(HostCapability.queuedMessages) && (queue || target != nil)
    writes[operationId] = SendWrite(body: body, queue: queue, target: target, continuing: continuing)
    await write(operationId: operationId, body: body, queue: queue, target: target, continuing: continuing, retryOnStaleFence: true)
  }

  /// Writes a send again that failed or was never confirmed. It keeps its operation id, so a host that
  /// did take it the first time doesn't take it twice.
  public func retry(_ id: String) async {
    if isTerminalChat {
      guard let send = discard(id) else { return }
      await sendToTerminal(send.text, attachments: send.attachments)
      return
    }
    guard let send = pending.first(where: { $0.id == id }), let write = writes[id], !writing.contains(id) else { return }
    switch send.state {
    case .failed, .notUploaded, .refused, .unconfirmed: break
    default: return
    }
    update(id) { $0.state = .sending }
    await self.write(operationId: id, body: write.body, queue: write.queue, target: write.target, continuing: write.continuing, retryOnStaleFence: true)
  }

  /// Sends whose reply was lost (the app left the screen, the connection dropped) and that the journal
  /// doesn't name go out again: once shortly after the loss, and once each time the chat reconnects.
  /// Past that it is the person's call.
  private func resendUnconfirmed(reconnected: Bool = false) {
    for send in pending where send.state == .unconfirmed && transcript.submissions[send.id] == nil {
      guard reconnected || resent.insert(send.id).inserted, !writing.contains(send.id) else { continue }
      let id = send.id
      Task { await self.retry(id) }
    }
  }

  /// Uploads one attachment to the host and returns where it put it. The composer calls this as soon as
  /// something is attached, so the send itself doesn't wait on it.
  public func upload(_ attachment: OutgoingAttachment, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
    switch attachment.kind {
    case .image:
      let path = try await api.uploadImage(attachment.data, fileName: attachment.name, connectionId: connectionId, progress: progress)
      onImageUploaded?(path, attachment.data)
      return path
    case .file:
      guard acceptsFiles else {
        throw AttachmentError.unsupportedByHost
      }
      return try await api.uploadFile(attachment.data, name: attachment.name, sessionId: sessionId, progress: progress)
    }
  }

  /// A stored attachment, such as an image a queued message holds.
  public func attachmentData(_ path: String) async -> Data? { try? await api.readAttachment(path: path) }

  private func write(
    operationId: String, body: JSONValue, queue: Bool, target: ChatTargetSelection?, continuing: String?,
    retryOnStaleFence: Bool
  ) async {
    writing.insert(operationId)
    defer { writing.remove(operationId) }
    var fields: [String: JSONValue] = ["body": body]
    if queue { fields["delivery"] = "queue-if-active" }
    if let target { fields["targetSelection"] = target.json }
    if let continuing { fields["usageLimitContinuationOfTurnItemId"] = .string(continuing) }
    let mutation = AgentSessionMutation(
      method: "agentSession.send", sessionId: sessionId, fields: fields,
      expectedRuntimeFence: transcript.fence, clientOperationId: operationId)
    do {
      switch try await perform(mutation) {
      case .accepted(let value, let fence, _):
        transcript.noteFence(fence)
        // The pick went with this message.
        if target != nil, localPick?.target == target { localPick = nil }
        // Held for after the turn: it shows in the queue, not as a bubble.
        if let queued = value["queued"], queued != .null {
          if queued["state"]?.stringValue == "withdrawn" {
            update(operationId) { $0.state = .failed(reason: "") }
          } else {
            // Kept until the queue lists it, so it doesn't leave the screen in between.
            update(operationId) { $0.isHeld = true }
            Task { [weak self] in
              try? await Task.sleep(for: .seconds(3))
              self?.pending.removeAll { $0.id == operationId && $0.isHeld }
            }
          }
        } else {
          update(operationId) { $0.queues = false }
        }
        reconcilePending()
      case .refused(let code, let message, let details):
        if code == "agent_session_checkpoint_stale", retryOnStaleFence {
          // The stream carries the new fence; give it a moment to land, then try once more.
          try? await Task.sleep(for: .milliseconds(400))
          writing.remove(operationId)
          await write(operationId: operationId, body: body, queue: queue, target: target, continuing: continuing, retryOnStaleFence: false)
        } else {
          update(operationId) { $0.state = .refused(.init(code: code, message: message, details: details, write: .send)) }
        }
      }
    } catch {
      // Unknown, not failed: the journal's submission row settles it.
      update(operationId) { $0.state = .unconfirmed }
      // The reply can be lost after the chat is already back (a request left hanging while the app was
      // away): no snapshot is coming to prompt another try, so one follows shortly.
      Task { [weak self] in
        try? await Task.sleep(for: .seconds(2))
        self?.resendUnconfirmed()
        await self?.settleUnconfirmed(operationId)
      }
    }
  }

  /// What reading a message the host shortened came to.
  public enum WholeState: Equatable, Sendable { case available, loading, failed, partial }

  /// Whether a message's whole text is still to be read; nil when the chat has all of it.
  public func wholeState(_ itemId: String) -> WholeState? {
    if let state = wholeStates[itemId] { return state }
    if wholes[itemId] != nil { return nil }
    return transcript.item(itemId)?.shortened == true ? .available : nil
  }

  /// A shortened message's words once they were read whole.
  public func wholeText(_ itemId: String) -> String? {
    if case .message(let message)? = wholes[itemId]?.body { message.text } else { nil }
  }

  /// Reads a shortened message whole, in place of the copy the stream carried.
  public func loadWhole(_ itemId: String) async {
    guard [.available, .failed].contains(wholeState(itemId)) else { return }
    wholeStates[itemId] = .loading
    guard let item = await fullItem(itemId) else {
      wholeStates[itemId] = .failed
      return
    }
    wholes[itemId] = item
    wholeStates[itemId] = item.shortened ? .partial : nil
  }

  /// What a message of the person's says under it about its delivery.
  public enum DeliveryMark: Equatable, Sendable {
    case unread, notAnswered(beforeStop: Bool), rejected(String), unconfirmed
    /// A Stop took it back before the agent began.
    case stopped
  }

  public func deliveryMark(_ item: TranscriptItem) -> DeliveryMark? {
    guard let submission = transcript.submissions.values.first(where: { $0.itemId == item.id }) else { return nil }
    if let why = submission.notAnswered { return .notAnswered(beforeStop: why == "stop") }
    switch submission.dispatchState {
    case "rejected" where submission.isWithdrawn:
      return submission.queuedMessageId == nil && !transcript.openedTurn(item, submission) ? .stopped : nil
    case "rejected": return .rejected(submission.reason ?? "")
    case "unknown": return .unconfirmed
    // Antigravity takes a message mid-turn at once and reads it only between its replies.
    case "pending" where isWorking && item.turnItemId?.hasPrefix("legacy:antigravity:") == true: return .unread
    default: return nil
    }
  }

  /// Drops a failed bubble, handing its content back so the composer can offer it again.
  @discardableResult
  public func discard(_ id: String) -> PendingSend? {
    guard let index = pending.firstIndex(where: { $0.id == id }) else {
      return nil
    }
    writes[id] = nil
    return pending.remove(at: index)
  }

  /// Stops the running turn. Each press is a new operation.
  @discardableResult
  public func stopTurn() async -> ChatWriteRefusal? {
    // A second press while the first is on its way says nothing new; after it, a host that takes repeats stops harder.
    guard !isStopRequested, !isStopping || capabilities.contains(HostCapability.repeatedStop) else { return nil }
    isStopRequested = true
    defer { isStopRequested = false }
    var fields: [String: JSONValue] = [:]
    if !capabilities.contains(HostCapability.conversationStop) {
      guard let turnId = transcript.runningTurnId else { return nil }
      fields["turnId"] = .string(turnId)
    }
    isStopping = true
    let refusal = await write("agentSession.cancel", fields).refusal
    // A lost answer leaves it stopping: the turn's own end says how it went.
    if let refusal, refusal.code != ChatWriteRefusal.unknownOutcome { isStopping = false }
    return refusal
  }

  /// One item as the host keeps it, when the transcript carried only its head (agentSession.item).
  /// Nil when it is gone or the host predates the call.
  public func fullItem(_ itemId: String) async -> TranscriptItem? {
    guard !isTerminalChat else { return nil }
    let result = try? await api.connection.request(
      "agentSession.item", ["sessionId": .string(sessionId), "itemId": .string(itemId)])
    return result?["item"].flatMap(TranscriptItem.init)
  }

  /// Stops one background task, or all of them.
  public func stopBackgroundTask(_ taskId: String? = nil) async -> ChatWriteRefusal? {
    var fields: [String: JSONValue] = ["turnId": "background-tasks", "scope": "background-tasks"]
    if let taskId { fields["taskId"] = .string(taskId) }
    return await write("agentSession.cancel", fields).refusal
  }

  /// Re-reads the options, for the goal's time and status between turns.
  public func refreshOptions() async {
    guard !isTerminalChat else { return }
    guard let reply = try? await api.chatOptions(sessionId: sessionId) else { return }
    var read = ChatOptions(reply)
    if !read.modelsKnown, let known = options?.models, !known.isEmpty { read.models = known }
    options = read
  }

  func update(_ id: String, _ change: (inout PendingSend) -> Void) {
    guard let index = pending.firstIndex(where: { $0.id == id }) else {
      return
    }
    change(&pending[index])
  }

  private static func isDrawable(_ item: TranscriptItem) -> Bool {
    if let card = item.card { return card != .hidden }
    switch item.body {
    case .message(let message):
      // Orca's own prompt to go on after a restart; the note beside it says so.
      if message.role == "user", message.origin == "restart-continuation" { return false }
      return !message.blocks.isEmpty || message.commandName != nil || message.tookOver != nil
    case .status(let text, _):
      return !text.isEmpty || item.notice?.failure != nil
    // A turn's record draws nothing itself: it says which rows are the turn's, how long it took and how it ended.
    case .toolCall, .diff, .approval, .question, .agentStarted, .turn:
      return true
    case .other:
      return false
    }
  }

  public static func problem(_ error: Error, name: String) -> PendingSend.UploadProblem {
    switch error {
    case AttachmentError.tooLarge: .tooLarge
    case AttachmentError.tooMany: .tooMany
    case AttachmentError.unsupportedByHost: .unsupported
    case is ConnectionError: .disconnected
    default: .failed(name: name)
    }
  }
}
