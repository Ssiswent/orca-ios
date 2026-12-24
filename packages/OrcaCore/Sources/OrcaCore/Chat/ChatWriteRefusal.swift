import Foundation

/// One of the official app's sentences, by its key, and what fills it in order.
public struct HostSentence: Sendable, Equatable {
  public var key: String
  public var values: [String]

  init(_ key: String, _ values: [String] = []) {
    self.key = key
    self.values = values
  }

  static func notice(_ name: String) -> Self { .init("session.writeNotice." + name) }
  static func failure(_ name: String, _ values: String...) -> Self { .init("session.failure." + name, values) }
}

/// What a refused write was for (AgentSessionWriteKind).
public enum ChatWriteKind: Sendable, Equatable {
  case send, stop, stopTask, stopTasks, answer, option, command, queuedEdit, clear, compact, goal

  init(method: String, fields: [String: JSONValue]) {
    self =
      switch method {
      case "agentSession.send", "agentSession.queuedMessageSend", "agentSession.queuedMessagesSendAll": .send
      case "agentSession.cancel":
        fields["scope"]?.stringValue != "background-tasks" ? .stop : fields["taskId"]?.stringValue == nil ? .stopTasks : .stopTask
      case "agentSession.setOption", "agentSession.setTargetSelection": .option
      case "agentSession.threadGoal": .goal
      case "agentSession.queuedMessageUpdate": .queuedEdit
      case "agentSession.conversationCommand" where fields["command"]?.stringValue == "clear": .clear
      case "agentSession.conversationCommand" where fields["command"]?.stringValue == "compact": .compact
      case _ where method.hasPrefix("agentSession.respondTo"): .answer
      default: .command
      }
  }

  var notDone: String {
    switch self {
    case .send: "notDoneSend"
    case .stop: "notDoneStop"
    case .stopTask: "notDoneStopTask"
    case .stopTasks: "notDoneStopTasks"
    case .answer: "notDoneAnswer"
    case .option: "notDoneOption"
    case .command, .clear, .compact: "notDoneCommand"
    case .queuedEdit: "notDoneQueuedEdit"
    case .goal: "notDoneGoalChangeIncomplete"
    }
  }
}

/// Why the host declined a write. Its `message` is written for logs; `sentences` is what a person reads
/// (agent-session-refusal-notice.ts).
public struct ChatWriteRefusal: Error, Sendable, Equatable {
  /// The answer was lost: it may have happened.
  public static let unknownOutcome = "outcome_unknown"
  /// The host worded the outcome itself; `message` is for the person.
  public static let said = "said"
  public var code: String
  public var message: String
  public var details: JSONValue?
  public var write: ChatWriteKind

  public init(code: String, message: String, details: JSONValue? = nil, write: ChatWriteKind = .command) {
    self.code = code
    self.message = message
    self.details = details
    self.write = write
  }

  /// A write that threw. Only an answer from before the method ran proves nothing happened.
  init(_ error: any Error, write: ChatWriteKind) {
    let error = error as? RPCError
    let named = error?.data?["refusal"]
    self.init(code: Self.unknownOutcome, message: error?.message ?? "", write: write)
    if let code = named?["code"]?.stringValue {
      self.code = code
      details = named?["details"]
    } else if let error, error.isMethodUnavailable {
      code = "structured_agent_session_unsupported"
    } else if ["invalid_argument", "unauthorized"].contains(error?.code ?? "") {
      code = "agent_session_operation_invalid"
    }
  }

  /// `agent`: the chat's, by its id. `hasRetry`: a control beside the words already tries again.
  public func sentences(agent: String?, hasRetry: Bool = false, name: @escaping (String) -> String) -> [HostSentence] {
    guard code != Self.unknownOutcome else { return [.notice("outcomeUnknown")] }
    if let said = byReason(agent: agent, hasRetry: hasRetry, name: name) { return said }
    let notDone = HostSentence.notice(write.notDone)
    switch code {
    case "agent_session_owner_restart_failed": return [.notice("restartFailed"), notDone]
    case "agent_session_operation_capacity": return [notDone, .notice("capacity")]
    case "agent_session_operation_unknown": return [.notice("outcomeUnknown")]
    case "agent_session_item_revision_stale", "agent_session_already_resolved": return because("questionChanged")
    case "agent_session_journal_unreadable": return because("historyUnreadable")
    case "structured_agent_session_unsupported": return [.notice("unsupported")]
    default: return [notDone]
    }
  }

  /// Why a chat didn't start, for a toast or a run's row that is tried again by asking again.
  public func startSentences(agent: String?, name: @escaping (String) -> String) -> [HostSentence] {
    let refusal = ChatWriteRefusal(code: code, message: message, details: details, write: .send)
    let cause = refusal.byReason(agent: agent, hasRetry: true, name: name)?.filter { $0 != .notice("notDoneSend") } ?? []
    guard cause.isEmpty else { return cause }
    let failed = HostSentence.failure("couldNotStart", agent.map(name) ?? "")
    let isOver = ["structured_agent_session_unsupported", "agent_session_identity_required"].contains(code)
    let said = agent == nil ? [.notice("restartFailed")] : [failed]
    return isOver ? said + [.failure("startNewChat")] : said
  }

  /// The refusal an error's data names, whatever its own code says.
  public init?(named error: any Error) {
    guard (error as? RPCError)?.data?["refusal"]?["code"]?.stringValue != nil else { return nil }
    self.init(error, write: .send)
  }

  /// A cause, and that the request didn't happen unless the cause already says so.
  private func because(_ cause: String, _ step: String? = nil) -> [HostSentence] {
    var said = [HostSentence.notice(cause)]
    switch cause {
    case "notAvailable": break
    case "mailOwnerUnconfirmed": said.append(.notice("notDoneSend"))
    case "questionChanged" where write == .answer, "cancelNotSaved" where write == .stop, "goalsDisabled" where write == .goal: break
    default: said.append(.notice(write.notDone))
    }
    if let step { said.append(.notice(step)) }
    return said
  }

  private func byReason(agent: String?, hasRetry: Bool, name: @escaping (String) -> String) -> [HostSentence]? {
    let reason = details?["reason"]?.stringValue ?? ""
    let notDone = HostSentence.notice(write.notDone)
    let named = details?["agent"]?.stringValue ?? agent
    let start = ChatStartFailure(agent: agent.map(name) ?? "", provider: agent, details: details, hasRetry: hasRetry, name: name)
    if write == .send, let old = start.tooOld { return [notDone, old] }
    if code == "structured_agent_session_unsupported" {
      return switch reason {
      case "clientCapabilityMissing", "hostDisabled": because("notAvailable")
      case "hostUnsupported": because("cannotRunHere")
      default: nil
      }
    }
    if code == "agent_session_identity_required", details?["otherFolder"]?.boolValue == true { return because("savedInOtherFolder") }
    if code == "agent_session_operation_invalid" {
      if write == .send, let problem = start.savedArguments { return [notDone] + problem }
      let expired = (details?["expiredAttachments"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }
      if !expired.isEmpty {
        return [
          .failure("attachmentsExpired", expired.formatted(.list(type: .and))), notDone,
          .notice(expired.count > 1 ? "reattachFiles" : "reattachFile"),
        ]
      }
      if reason == "pickUnavailable", let target = details?["targetAgent"]?.stringValue, let named {
        return [.failure("agentSwitchUnavailable", name(target), name(named)), notDone]
      }
      if write == .clear || write == .compact {
        let clears = write == .clear
        switch reason {
        case "turnActive", "messagesUnsettled":
          return [.notice("agentStillWorking"), .notice(clears ? "runClearWhenDone" : "runCompactWhenDone")]
        case "promptPending": return [.notice(clears ? "clearAfterAnswer" : "compactAfterAnswer")]
        default: break
        }
      }
      if reason == "stopFailed" {
        guard write == .stop else { return nil }
        let failed = named.map { HostSentence.failure("couldNotStop", name($0)) } ?? .failure("couldNotStopTheAgent")
        return hasRetry ? [failed] : [failed, .notice("tryAgain")]
      }
      if write == .answer, reason == "promptOwnerEnded", let agent { return [.failure("providerExitedAnswer", name(agent))] }
      if write == .option, reason == "autoPermissionUnavailable", let named {
        return [.failure("autoPermissionUnavailable", name(named))]
      }
      // A failed start says nothing the person can use after any other write.
      if write == .send, let why = start.sentences(reason) { return [notDone] + why }
    }
    guard let words = Self.causes["\(code).\(reason)"] ?? Self.causes[reason] else { return nil }
    return because(words.cause, words.retries && hasRetry ? nil : words.step)
  }

  /// What stopped the write and the step past it; `retries` marks a step a Retry button already is.
  private static let causes: [String: (cause: String, step: String?, retries: Bool)] = [
    "journalWriteFailed": ("recordFailed", nil, true),
    "cancelNotSaved": ("cancelNotSaved", "tryAgain", true),
    "attachmentExpired": ("attachmentExpired", "reattachFile", false),
    "conversationCleared": ("conversationCleared", "openCurrentConversation", false),
    "clearUnconfirmed": ("clearUnfinished", "startNewChat", false),
    "conversationCommandInFlight": ("commandRunning", "waitForCommand", false),
    "agent_session_operation_invalid.handoffInFlight": ("agentStarting", "waitForStart", false),
    "providerStarting": ("agentStarting", "waitForStart", false),
    "chatStarting": ("agentStarting", "waitForStart", false),
    "continuationSuperseded": ("continuationSuperseded", nil, false),
    "turnActive": ("turnActive", "waitForTurn", false),
    "promptPending": ("promptPending", "answerFirst", false),
    "backgroundTasksRunning": ("backgroundTasksRunning", "waitForBackgroundTasks", false),
    "workerTaskOpen": ("workerTaskOpen", "waitForWorkerTask", false),
    "messagesUnsettled": ("messagesUnsettled", "settleEarlierMessage", false),
    "queueTooLarge": ("queueTooLarge", "shrinkQueue", false),
    "promptGone": ("questionChanged", nil, false),
    "optionRejected": ("optionRejected", nil, true),
    "pickDropsApprovals": ("pickDropsApprovals", nil, false),
    "pickUnavailable": ("pickUnavailable", nil, false),
    "goalsUnsupported": ("goalsUnsupported", nil, false),
    "goalsDisabled": ("goalsDisabled", nil, false),
    "providerRejected": ("agentRefused", nil, true),
    "ownerUnproven": ("ownerUnproven", "reopenChat", false),
    "previousExitUnverifiable": ("ownerUnproven", nil, true),
    "claimConflicted": ("terminalAgentHoldsChat", "quitTerminalAgent", false),
    "hostReconciling": ("hostReconciling", "waitMoment", false),
    "recordUnreadable": ("recordUnreadable", nil, false),
    "mailOwnerUnconfirmed": ("mailOwnerUnconfirmed", "tryAgain", false),
    "agent_session_identity_required.recordMissing": ("chatNotFound", "startNewChat", false),
    "transcriptNotFound": ("historyUnavailable", "tryAgain", true),
    "transcriptUnreadable": ("historyUnavailable", "tryAgain", true),
    "journalCorrupt": ("historyUnusable", nil, false),
    "journalUnavailable": ("historyUnavailable", "tryAgain", true),
    "journalStorageFull": ("diskFull", "freeDiskSpace", false),
    "journalWrittenByNewerOrca": ("savedByNewerOrca", "updateOrcaToKeepUsing", false),
  ]
}

/// A chat whose agent couldn't start, from what its refusal carries (agent-session-start-failure-copy.ts).
struct ChatStartFailure {
  var agent: String
  var provider: String?
  var details: JSONValue?
  var hasRetry: Bool
  var name: (String) -> String

  /// The installed release is older than chats need, or Codex isn't there at all.
  var tooOld: HostSentence? {
    let problem = details?["agentInstallation"] ?? details?["codexInstallation"]
    guard let problem, let minimum = problem["minimumVersion"]?.stringValue else { return nil }
    let id = problem["agent"]?.stringValue ?? "codex"
    guard let installed = problem["installedVersion"]?.stringValue else { return .failure("cliMissing", name(id)) }
    return .failure("cliTooOld", name(id), installed, minimum)
  }

  /// Settings > Agents > Arguments holds something a chat can't start with.
  var savedArguments: [HostSentence]? {
    guard let problem = details?["argumentProblem"], let kind = problem["problem"]?.stringValue else { return nil }
    let option = problem["option"]?.stringValue ?? ""
    let said: HostSentence? =
      switch kind {
      case "unsupportedOption": .failure("argumentsUnsupportedOption", option)
      case "missingValue": .failure("argumentsMissingValue", option)
      case "multipleValues": .failure("argumentsMultipleValues", option)
      case "positionalPrompt": .failure("argumentsPositionalPrompt")
      default: nil
      }
    guard let said else { return nil }
    let who = problem["agent"]?.stringValue.map(name) ?? agent
    return [.failure("couldNotStart", who), said, .failure("editSavedArguments")] + again
  }

  private var again: [HostSentence] { hasRetry ? [] : [.failure("sendAgainToTryOnceMore")] }

  func sentences(_ reason: String) -> [HostSentence]? {
    guard !agent.isEmpty else { return nil }
    switch reason {
    case "promptOwnerEnded": return [.failure("providerExitedRejection", agent)]
    case "providerStartFailed": return [.failure("providerStartFailed", agent)] + (hasRetry ? [] : [.failure("sendToTryAgain")])
    case "savedConversationMissing": return [.failure("savedConversationMissing", agent), .failure("startNewChat")]
    case "claudeBackgroundSessionOwned": return [.failure("claudeBackgroundSessionOwned")] + (hasRetry ? [] : [.failure("sendToTryAgain")])
    case "notSignedIn": return signIn
    case "antigravityAuthUnreachable": return [.failure(reason)] + (hasRetry ? [] : [.failure("sendToTryAgain")])
    case "historyTooLarge": return [.failure(reason), .failure("startNewChat")]
    case "launchPreparationFailed": return [.failure(reason, agent)] + (hasRetry ? [] : [.failure("sendToTryAgain")])
    case "managedAccountUnsupported":
      return [.failure(reason), .failure(hasRetry ? "chooseClaudeAccount" : "chooseClaudeAccountThenSend")]
    case "managedAccountEnvOverride", "launchFolderMissing", "historyInOtherAccount", "claudeAccountFolderMissing",
      "claudeAccountSetupFailed", "codexSystemHomeMissing", "conversationOpenElsewhere":
      return [.failure(reason)]
    case "cliMissing", "accountSwitchInProgress", "agentCommandNotRunnable", "runtimeNotInstalled", "autoPermissionUnavailable",
      "fullAccessAsRoot", "botToolsNeedStatusHooks", "botToolsGatewayOutdated", "conversationOpenInTerminal":
      return [.failure(reason, agent)]
    default: return nil
    }
  }

  private var signIn: [HostSentence] {
    let isManaged = details?["account"]?.stringValue == "managed"
    switch provider {
    case "claude" where isManaged: return [.failure("claudeManagedNotSignedIn")]
    case "claude": return [.failure("claudeSystemNotSignedIn", "claude auth login")]
    case "codex" where isManaged: return [.failure("codexManagedNotSignedIn")]
    case "codex": return [.failure("codexSystemNotSignedIn", "codex login")]
    case "antigravity":
      return [.failure(details?["account"]?.stringValue == "system" ? "antigravitySystemNotSignedIn" : "antigravityNotSignedIn")]
    default: break
    }
    guard let provider, let setup = AgentSetupCommand.all[provider] else {
      return [.failure("notSignedIn", agent)] + (hasRetry ? [] : [.failure("signInThenSend")])
    }
    let how = setup.slash.map { HostSentence.failure("interactiveAgentNotSignedIn", agent, setup.login, $0) }
      ?? .failure("agentCommandNotSignedIn", agent, setup.login)
    return [how] + (hasRetry ? [] : [.failure("thenSendAgain")])
  }
}

/// How an agent is signed in on its computer (agent-session-setup-commands.ts).
enum AgentSetupCommand {
  static let all: [String: (login: String, slash: String?)] = [
    "grok": ("grok login", nil), "opencode": ("opencode auth login", nil), "opencode2": ("opencode2 auth login", nil),
    "pi": ("pi", "/login"), "omp": ("omp", "/login"), "copilot": ("copilot login", nil), "kimi": ("kimi login", nil),
    "cursor": ("cursor-agent login", nil), "hermes": ("hermes model", nil), "kiro": ("kiro-cli login", nil),
    "goose": ("goose configure", nil), "aug": ("auggie auth login --headless", nil), "kilo": ("kilo auth login", nil),
    "mimo-code": ("mimo auth login", nil), "gemini": ("gemini", "/auth"), "droid": ("droid", "/login"),
    "qwen-code": ("qwen", "/auth"), "cline": ("cline auth", nil), "devin": ("devin auth login", nil),
    "codebuddy": ("codebuddy", "/login"), "muse": ("muse login", nil), "dsh": ("dsh web", nil), "qoder-cn": ("qoderclicn", "/login"),
  ]
}
