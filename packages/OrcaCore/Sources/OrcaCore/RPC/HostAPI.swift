import Foundation

/// Capability strings a host advertises in `status.get`, for the features this client gates on them.
public enum HostCapability {
  public static let botGroups = "bots.groups.v1"
  public static let botsOnPhone = "bots.mobile.v1"
  public static let botChatMentions = "bots.chat-mentions.v1"
  public static let botGroupAttachments = "bots.group-attachments.v1"
  public static let structuredChat = "agent-session.structured.v1"
  public static let phoneAttachments = "agent-session.attachments.phone.v1"
  public static let conversationStop = "agent-session.conversation-stop.v1"
  public static let queuedMessages = "agent-session.queued-messages.v2"
  public static let agentLaunch = "agent.launch.v2"
  public static let agentLaunchReplay = "agent.launch.replay-required.v1"
  public static let sessionHandoff = "aiVault.session-handoff.v1"
  public static let switchAgent = "agent-session.switch-provider.v2"
  public static let stagedAgent = "agent-session.staged-target-selection.v1"
  public static let resumeConversation = "agent-session.structured.resume-history.v1"
  public static let resumeCopilot = "agent-session.structured.copilot-resume.v1"
  public static let terminalToChat = "session-tabs.continue-terminal-in-chat.v1"
  public static let chatToTerminal = "session.tabs.chat-fork-cli.v1"
  /// A new chat can adopt the conversation of a pane that keeps running.
  public static let terminalSource = "agent-session.structured.cli-source.v1"
  public static let chatPlacement = "agentSession.create.tab-placement.v1"
  public static let restartResume = "agent-session.restart-resume.phone.v1"
  public static let continueInterrupted = "agent-session.continue-interrupted.phone.v1"
  public static let statusFeed = "agent-session.status-feed.v1"
  public static let usageLimitAutoContinue = "agent-session.usage-limit-auto-continue.v1"
  public static let usageLimitCancel = "agent-session.usage-limit-auto-continue.phone-cancel.v1"
  public static let usageLimitResume = "agent-session.usage-limit-auto-continue.phone-resume.v1"
  public static let usageLimitContinuation = "agent-session.send-usage-limit-continuation.v1"
  public static let rewind = "agent-session.rewind.phone.v1"
  public static let rewindFiles = "agent-session.rewind-files.v1"
  public static let deviceKey = "pairing.device-key.v1"
  public static let deviceLabelRefresh = "pairing.device-label-refresh.v1"
  public static let remotePush = "notifications.remote-push.v1"
  /// A phone may run Claude's or Codex's sign-in on the host.
  public static let accountSignIn = "accounts.mobile-host-sign-in.v1"
  public static let codexResetCredit = "accounts.codex-reset-credit.v1"
  /// A phone may switch OpenCode, Devin and Antigravity accounts.
  public static let providerSwitch = "accounts.phone-provider-switch.v1"
  public static let antigravityAccounts = "accounts.antigravity-native.v1"
  public static let ticketExchange = "pairing.ticket-exchange.v1"
  /// Phones may call `updater.*`; installing also needs the remote-control capability.
  public static let updaterFromPhone = "updater.mobile.v1"
  public static let updaterRemoteControl = "updater.remote-control.v1"
  public static let agentCLIUpdates = "agent-cli-update.mobile.v1"
  public static let queuedCommands = "agent-session.queued-commands.v1"
  public static let queueBatch = "agent-session.queue-batch.v1"
  public static let queueBatchLive = "agent-session.queue-batch-live.v1"
  public static let queuedMessageEdit = "agent-session.queued-message-edit.v1"
  public static let queuedMessageImageEdit = "agent-session.queued-message-image-edit.v1"
  public static let queuedMessageReorder = "agent-session.queued-message-reorder.v1"
  public static let sendRecorded = "agent-session.send-recorded.v1"
  public static let sendSkills = "agent-session.send-skills.v1"
  public static let promptSuggestions = "agent-session.prompt-suggestions.v1"
  public static let repeatedStop = "agent-session.repeated-stop.v1"
  public static let promptCancel = "agent-session.prompt-cancel.v1"
  public static let questionAnswers = "agent-session.question-answers.v1"
  public static let questionAnswerAttachments = "agent-session.question-answer-attachments.v1"
  public static let skipAsyncQuestions = "agent-session.skip-async-questions.v1"
  public static let permissionModes = "agent-session.permission-modes.v1"
  public static let permissionOwn = "agent-session.permission-own.v1"
  public static let phoneThreadGoal = "agent-session.thread-goal.phone.v1"
  public static let chatMCP = "agent-session.mcp.v1"
  public static let accountUsage = "agent-session.account-usage.phone.v1"
  public static let workerApprovals = "orchestration.paired-worker-approvals.v1"
  public static let agentAsks = "orchestration.client-agent-asks.v1"
  public static let compactSkills = "skills.discover-compact.v1"
  public static let discoverWorkspaceSkills = "skills.discover-workspace.v1"
}

/// The bot features a host may or may not have (shared/bot-runtime-capabilities.ts).
extension HostCapability {
  public static let botCreate = "bots.create.v1"
  public static let botItems = "bots.items.v1"
  public static let mcpServers = "mcp-servers.v1"
  public static let botToolSignIn = "bots.tools.owned-sign-in.v1"
  public static let botConnectors = "bots.connectors.v1"
  public static let botTemplates = "bots.templates.v2"
  public static let botAvatarColor = "bots.avatar-color.v1"
  public static let botAvatarOutfit = "bots.avatar-outfit.v1"
  public static let botAvatarRevision = "bots.avatar-revision.v3"
  public static let botItemAttachments = "bots.item-comment-attachments.v1"
  public static let botItemStaging = "bots.item-attachment-staging.v1"
  public static let botItemRequestId = "bots.item-comment-request-id.v1"
  public static let botItemQuestionId = "bots.item-comment-question-id.v1"
  public static let botItemPlain = "bots.item-comment-plain.v1"
  public static let botItemSkipped = "bots.item-comment-skipped.v1"
  public static let botItemWaiting = "bots.item-waiting.v1"
  public static let botItemCancelNoReason = "bots.item-cancel-no-reason.v1"
  public static let botItemMarkPrune = "bots.item-mark-prune.v1"
  public static let botTidyUpTime = "bots.tidy-up-time.v1"
  public static let botSlackPostAs = "bots.slack-post-as.v1"
  public static let botSlackScopedRemove = "bots.slack.scoped-remove.v1"
  public static let botChatAppPeople = "bots.chat-app-people.v1"
  public static let googlePhoneSignIn = "bots.google-phone-sign-in.v1"
  public static let connectorSignInOnPhone = "connectors.sign-in-on-phone.v1"
}

/// What this client tells the host it can read. Each string is a promise to understand a newer wire
/// shape, so the list holds only what is implemented here.
public enum ClientCapability {
  public static let all = [
    "agent-session.structured.v1",
    "agent-session.structured.claude.v1",
    "agent-session.structured.registered-agents.v1",
    "agent-session.turn-item.v1",
    "agent-session.pending-send-result.v1",
    "agent-session.queued-image-cards.v1",
    "agent.launch.v2",
    "agent.launch.unstarted-tab.v1",
    "terminal.host-pane-respawn.v1",
    "accounts.usage-updates.v1",
    "agent-cli-update.finish-event.v1",
    "bots.item-waiting.v1",
    "bots.persistent-needs-you.v1",
    "items.wait-ended.v1",
    "bots.chat-tree-connector-origins.v1",
  ]
}

/// The application-level calls, typed. One per paired host, over its connection.
/// See `docs/protocol/rpc-surface.md` for the wire shapes.
public struct HostAPI: Sendable {
  public let connection: OrcaConnection
  /// Names the phone as a terminal viewer and input driver: this install's id, or the id the host gave
  /// this device when it signs in with its own key, by which the host names that socket.
  public let clientId: String

  public init(connection: OrcaConnection, clientId: String) {
    self.connection = connection
    self.clientId = clientId
  }

  var client: JSONValue {
    ["id": .string(clientId), "type": "mobile"]
  }

  // MARK: Host

  public func status() async throws -> HostStatus {
    HostStatus(try await connection.request("status.get", [:]))
  }

  /// Invalidation hints: none carries data, each says what to read again.
  public func clientEvents() async -> RPCSubscription {
    await connection.subscribe(
      "runtime.clientEvents.subscribe", nil, release: .readyId(method: "runtime.clientEvents.unsubscribe"))
  }

  // MARK: Workspaces

  /// Reads the workspace list into `catalog`, falling back to one full read when a delta does not fit.
  public func refresh(_ catalog: inout WorktreeCatalog) async throws {
    if catalog.apply(try await connection.request("worktree.ps", catalog.requestParams)) == .needsFullRead {
      _ = catalog.apply(try await connection.request("worktree.ps", catalog.requestParams))
    }
  }

  public func repos() async throws -> [Repo] {
    try await reposReply().repos
  }

  /// The repos and the reply they came from, for caching.
  public func reposReply() async throws -> (repos: [Repo], raw: JSONValue) {
    let reply = try await connection.request("repo.list", [:])
    return ((reply["repos"]?.arrayValue ?? []).compactMap(Repo.init), reply)
  }

  /// Makes a workspace in a project (`worktree.create`) and returns its id. A name the user typed is kept as
  /// its display name; an agent, when given, starts in it.
  public func createWorktree(repoId: String, name: String, agent: String?) async throws -> String? {
    var params: [String: JSONValue] = [
      "repo": .string("id:\(repoId)"), "name": .string(name), "displayName": .string(name),
      "displayNameKind": "user", "activate": .bool(true),
    ]
    if let agent {
      params["startupAgent"] = .string(agent)
      params["createdWithAgent"] = .string(agent)
    }
    let result = try await connection.request("worktree.create", .object(params))
    return result["worktree"]?["id"]?.stringValue
  }

  public func setPinned(_ pinned: Bool, worktree selector: String) async throws {
    _ = try await connection.request("worktree.set", ["worktree": .string(selector), "isPinned": .bool(pinned)])
  }

  /// Deletes a workspace, as the official phone does (worktree-remove-request.ts): a git worktree with
  /// `worktree.rm`, uncommitted work and all; a folder workspace leaves Orca and its folder stays on disk.
  /// The repository's archive hook doesn't run from the phone. Throws the desktop's refusal.
  public func removeWorkspace(id: String) async throws {
    if id.hasPrefix("folder:") {
      _ = try await connection.request(
        "folderWorkspace.delete",
        [
          "folderWorkspaceId": .string(String(id.dropFirst("folder:".count))), "requireUniqueId": true,
          "runHooks": false,
        ], timeout: .seconds(60))
    } else {
      _ = try await connection.request(
        "worktree.rm", ["worktree": .string("id:\(id)"), "force": true, "runHooks": false], timeout: .seconds(60))
    }
  }

  // MARK: Tabs

  public func tabs(worktree selector: String) async -> RPCSubscription {
    await connection.subscribe(
      "session.tabs.subscribe", ["worktree": .string(selector)],
      // Older hosts only register the stream with its first snapshot.
      release: .requestKeyed(method: "session.tabs.unsubscribe", afterFirstFrame: true) { openerId in
        ["worktree": .string(selector), "subscriptionId": .string(openerId)]
      })
  }

  /// Opens a new agent chat tab (`agentSession.create`) and returns its session id; throws `ChatCreateFailure`.
  /// With `forkFrom` it starts as a copy of another chat through one of its items; with `resumeFrom` it takes over
  /// a terminal's conversation. `firstMessage` goes in as its first question (`/btw`, on hosts with
  /// `agentSession.create.message.v1`); `after` places its tab, on hosts with `chatPlacement`.
  @discardableResult
  public func createChat(
    agent: String, worktree selector: String, forkFrom: (sessionId: String, throughItemId: String)? = nil,
    resumeFrom: JSONValue? = nil, firstMessage: String? = nil, after tabId: String? = nil
  ) async throws -> String {
    var fields: [String: JSONValue] = ["worktree": .string(selector), "agent": .string(agent)]
    if let forkFrom {
      fields["forkFrom"] = ["sessionId": .string(forkFrom.sessionId), "throughItemId": .string(forkFrom.throughItemId)]
    }
    if let resumeFrom { fields["resumeFrom"] = resumeFrom }
    if let firstMessage, let body = ChatMessageBody.send(text: firstMessage, filePaths: [], imagePaths: []) {
      fields["firstMessage"] = ["clientMessageId": .string(AgentSessionMutation.newOperationId()), "body": body]
    }
    if let tabId { fields["tabPlacement"] = ["afterTabId": .string(tabId)] }
    let sessionId = UUID().uuidString.lowercased()
    let mutation = AgentSessionMutation(
      method: "agentSession.create", sessionId: sessionId, fields: fields, expectedRuntimeFence: nil)
    let result: JSONValue
    var replayed = false
    do {
      do {
        result = try await connection.request("agentSession.create", mutation.params, timeout: .seconds(15))
      } catch is ConnectionError {
        // The reply was lost; the same envelope makes the host answer for the first write, never open a second chat.
        replayed = true
        result = try await connection.request("agentSession.create", mutation.params, timeout: .seconds(15))
      }
    } catch let error as RPCError {
      throw ChatCreateFailure(code: error.code, message: error.message, reason: nil, beforeCommit: false)
    } catch {
      throw ChatCreateFailure.unconfirmed(nil)
    }
    guard result["ok"]?.boolValue != false else {
      let refusal = result["refusal"]
      throw ChatCreateFailure(
        code: refusal?["code"]?.stringValue ?? "", message: refusal?["message"]?.stringValue ?? "",
        reason: refusal?["details"]?["reason"]?.stringValue,
        beforeCommit: !replayed && refusal?["createAttemptRefusedBeforeCommit"]?.boolValue == true)
    }
    return result["value"]?["sessionId"]?.stringValue ?? sessionId
  }

  /// The agents installed where a workspace runs (`preflight.detectAgents`), in the host's order.
  public func detectAgents(worktreeId: String) async throws -> [String] {
    let reply = try await connection.request("preflight.detectAgents", ["worktreeId": .string(worktreeId)], timeout: .seconds(30))
    return Self.agentIds(reply)
  }

  public enum ChatReveal: Sendable, Equatable {
    case shown(workspaceId: String)
    /// `gone`, `unknown`, `unsupported` or `unreachable`.
    case refused(String)
  }

  /// Brings a chat with no tab back as one, wherever on this host it lives (`agentSession.reveal`).
  public func revealChat(_ sessionId: String) async -> ChatReveal {
    do {
      let reply = try await connection.request(
        "agentSession.reveal", ["sessionId": .string(sessionId), "navigation": "caller"], timeout: .seconds(15))
      if reply["ok"]?.boolValue == true, let workspace = reply["workspaceId"]?.stringValue { return .shown(workspaceId: workspace) }
      let code = reply["refusal"]?["code"]?.stringValue ?? ""
      let reason = ["agent_session_identity_required": "gone", "structured_agent_session_unsupported": "unsupported"][code]
      return .refused(reason ?? "unknown")
    } catch let error as RPCError where ["method_not_found", "forbidden", "invalid_argument"].contains(error.code) {
      return .refused("unsupported")
    } catch {
      return .refused("unreachable")
    }
  }

  /// A new Markdown note opened as a tab, as the official New tab sheet makes one: `untitled.md`, or the first
  /// free `untitled-N.md`, created with `files.createFile` and opened with `files.open`. Answers with its path.
  @discardableResult
  public func createMarkdownNote(worktree selector: String) async throws -> String? {
    for attempt in 1...100 {
      let path = attempt == 1 ? "untitled.md" : "untitled-\(attempt).md"
      do {
        _ = try await connection.request(
          "files.createFile",
          ["worktree": .string(selector), "relativePath": .string(path), "expectedExecutionHostId": "local"])
      } catch let error as RPCError where error.message.lowercased().contains("exist") && attempt < 100 {
        continue
      }
      _ = try await connection.request("files.open", ["worktree": .string(selector), "relativePath": .string(path)])
      return path
    }
    return nil
  }

  // MARK: Chat

  /// Opens a chat's stream. Without `capabilities` the host sends whole items every time.
  public func chat(sessionId: String, resumingFrom cursor: TranscriptCursor?, capabilities: JSONValue? = nil) async -> RPCSubscription {
    await connection.subscribe(
      "agentSession.subscribe", chatParams(sessionId: sessionId, resumingFrom: cursor, capabilities: capabilities),
      // Without the opener's id the host would end every stream of this session on the socket.
      release: .requestKeyed(method: "agentSession.unsubscribe") { openerId in
        ["sessionId": .string(sessionId), "subscriptionId": .string(openerId)]
      })
  }

  func chatParams(sessionId: String, resumingFrom cursor: TranscriptCursor?, capabilities: JSONValue?) -> JSONValue {
    var params: [String: JSONValue] = ["sessionId": .string(sessionId)]
    params["cursor"] = cursor?.json
    params["capabilities"] = capabilities
    return .object(params)
  }

  /// An older page, or nil when the host answered with a reset instead.
  public func history(sessionId: String, before cursor: TranscriptCursor) async throws -> JSONValue? {
    let reply = try await connection.request(
      "agentSession.history",
      ["sessionId": .string(sessionId), "direction": "before", "cursor": cursor.json, "limit": 200])
    return reply["ok"]?.boolValue == true ? reply["page"] : nil
  }

  /// A page an agent wrote for its reply (agent-session-visual-params.ts).
  public enum VisualRead: Sendable {
    case page(html: String, revision: String)
    case unchanged
    /// The host won't show it, or is too old to: asking again won't help.
    case refused
  }

  public func readVisual(sessionId: String, file: String, knownRevision: String?) async throws -> VisualRead {
    var params: [String: JSONValue] = ["sessionId": .string(sessionId), "file": .string(file)]
    if let knownRevision { params["knownRevision"] = .string(knownRevision) }
    let reply: JSONValue
    do {
      reply = try await connection.request("agentSession.readVisual", .object(params))
    } catch let error as RPCError where ["method_not_found", "forbidden"].contains(error.code) {
      return .refused
    }
    guard reply["ok"]?.boolValue == true, let revision = reply["revision"]?.stringValue else { return .refused }
    if reply["unchanged"]?.boolValue == true { return .unchanged }
    guard let html = reply["html"]?.stringValue else { return .refused }
    return .page(html: html, revision: revision)
  }

  public enum VisualImage: Sendable {
    case image(Data, mimeType: String)
    /// `not_found`, `not_an_image`, `too_large`…
    case failed(String)
  }

  /// A picture such a page names, a range at a time, every range from the same revision of the file.
  public func readVisualImage(sessionId: String, source: String, maxBytes: Int = 8 * 1024 * 1024) async throws -> VisualImage {
    var data = Data()
    var revision: String?
    var mimeType = ""
    while true {
      let reply = try await connection.request(
        "agentSession.readVisualImage",
        ["sessionId": .string(sessionId), "src": .string(source), "offset": .number(Double(data.count)), "maxBytes": .number(Double(maxBytes))])
      guard reply["ok"]?.boolValue == true, let size = reply["sizeBytes"]?.intValue,
        let piece = reply["base64"]?.stringValue.flatMap({ Data(base64Encoded: $0) })
      else { return .failed(reply["error"]?.stringValue ?? "unavailable") }
      guard size <= maxBytes else { return .failed("too_large") }
      guard revision == nil || revision == reply["revision"]?.stringValue, !piece.isEmpty || size == 0 else { return .failed("unavailable") }
      revision = reply["revision"]?.stringValue
      mimeType = reply["mimeType"]?.stringValue ?? "application/octet-stream"
      data += piece
      if data.count >= size { return .image(data, mimeType: mimeType) }
    }
  }

  func terminalChat(_ source: TerminalChatSource) async -> RPCSubscription {
    let subscriptionId = "\(source.agent):\(source.sessionId):\(UUID().uuidString)"
    var params = terminalChatParams(source, limit: TerminalChatTranscript.initialLimit)
    params["subscriptionId"] = .string(subscriptionId)
    params["capabilities"] = ["transcriptPending": 1, "transcriptSourceOrder": 1]
    return await connection.subscribe(
      "nativeChat.subscribe", .object(params),
      release: .requestKeyed(method: "nativeChat.unsubscribe") { _ in ["subscriptionId": .string(subscriptionId)] })
  }

  func terminalChatHistory(_ source: TerminalChatSource, page: TerminalChatTranscript.Page) async throws -> JSONValue {
    var params = terminalChatParams(source, limit: page.limit)
    params["capabilities"] = ["transcriptSourceOrder": 1]
    if let before = page.before { params["beforeOffset"] = .number(Double(before)) }
    return try await connection.request("nativeChat.readSession", .object(params), timeout: .seconds(15))
  }

  private func terminalChatParams(_ source: TerminalChatSource, limit: Int) -> [String: JSONValue] {
    var params: [String: JSONValue] = [
      "agent": .string(source.agent), "sessionId": .string(source.sessionId), "limit": .number(Double(limit)),
    ]
    if let path = source.transcriptPath { params["transcriptPath"] = .string(path) }
    return params
  }

  /// Sends one chat write. A thrown error means the outcome is unknown, not that it failed:
  /// replay the identical mutation or reconcile from the stream, never retry under a new id.
  public func perform(_ mutation: AgentSessionMutation, timeout: Duration = .seconds(15)) async throws -> AgentSessionMutationResult {
    AgentSessionMutationResult(result: try await connection.request(mutation.method, mutation.params, timeout: timeout))
  }

  public func chatOptions(sessionId: String) async throws -> JSONValue {
    try await connection.request("agentSession.options", ["sessionId": .string(sessionId)])
  }

  /// A stored attachment or chat image, as base64.
  public func readAttachment(path: String) async throws -> Data? {
    let reply = try await connection.request("agentSessionAttachment.read", ["path": .string(path)])
    return reply["content"]?.stringValue.flatMap { Data(base64Encoded: $0) }
  }

  public func readChatImage(path: String, worktree selector: String) async throws -> Data? {
    let reply = try await connection.request("files.readChatImage", ["worktree": .string(selector), "path": .string(path)])
    return reply["content"]?.stringValue.flatMap { Data(base64Encoded: $0) }
  }
}
