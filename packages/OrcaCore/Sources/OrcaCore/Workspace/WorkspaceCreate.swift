import Foundation

/// What a host can do when asked to make a workspace (new-workspace/creation/worktree-create-capability.ts).
public struct WorkspaceCreateSupport: Sendable, Equatable {
  public var launch: Bool
  /// `agent.launchReplay`: the host's ledger answers a repeated launch with the first one's result.
  public var launchReplay: Bool
  public var launchReportsSetupMismatch: Bool
  public var launchDraftPrompt: Bool
  /// It can start a new branch off the one picked.
  public var branchOff: Bool
  /// It can open the picked branch itself.
  public var openBranch: Bool
  /// How long the host recognises a repeated `worktree.create`, in seconds; nil when it never does.
  public var replayWindow: Double?
  public var replayOnly: Bool

  public init(_ status: HostStatus?) {
    func has(_ capability: String) -> Bool { status?.supports(capability) == true }
    launch = has(HostCapability.agentLaunch)
    launchReplay = has(HostCapability.agentLaunchReplay)
    launchReportsSetupMismatch = has("agent.launch.setup-trust-mismatch.v1")
    launchDraftPrompt = has("agent.launch.draft-prompt.v1")
    branchOff = has("worktree.open-existing-branch.v2")
    openBranch = has("worktree.open-existing-branch.v2-request.v1")
    replayWindow = has("worktree.create-idempotency.v1") ? status?.createReplayWindow ?? 60 : nil
    replayOnly = has("worktree.create-replay-only.v1")
  }
}

/// Why no workspace opened (new-workspace-create-copy.ts). The app words each.
public enum WorkspaceCreateFailure: Error, Sendable, Equatable {
  case refused(String)
  /// The reply was lost, or a repeat was refused: it may exist, so another could be a second one.
  case uncertain
  /// The host's ledger of creates is full.
  case busy
  /// Reusing or branching off a picked branch needs a newer host.
  case branchNeedsNewerHost
}

/// What the create made.
public struct WorkspaceCreateResult: Sendable, Equatable {
  public var worktreeId: String
  public var name: String
  public var warning: String?
  /// The chat the agent opened in, when it opened as one.
  public var chatSessionId: String?
  /// The host skipped setup because the created branch's differs from the one approved.
  public var setupMismatch: SetupHookScript?
}

extension HostAPI {
  /// Clones over SSH, setup and agent start all run before the reply (WORKTREE_CREATE_TIMEOUT_MS).
  static let createTimeout: Duration = .seconds(600)

  private enum CreateRoute {
    case launch(agent: String, replay: Bool, draft: String?)
    case create
  }

  /// Makes a workspace from the New workspace form, trying the next name when the host says one is taken
  /// (worktree-create-retry.ts). A lost reply is asked for again with the same id, and never under another name.
  ///
  /// With an agent, a host that has `agent.launch.v2` gets a launch, which opens the agent as a chat when the desktop
  /// prefers chats; `worktree.create` only ever starts it in a terminal. An approved setup or an unsent draft the
  /// launch can't report or carry goes through `worktree.create`.
  public func createWorkspace(
    _ request: WorkspaceCreateRequest, support: WorkspaceCreateSupport, chatOptions: [String: String] = [:]
  ) async throws
    -> WorkspaceCreateResult
  {
    var route = CreateRoute.create
    if support.launch, let agent = request.agent, request.draftPrompt == nil || support.launchDraftPrompt,
      request.approvedSetupHash == nil || request.approvedSetupHash == OrcaHookTrust.emptyContentHash
        || support.launchReportsSetupMismatch
    {
      route = .launch(agent: agent, replay: support.launchReplay, draft: request.draftPrompt)
    }
    switch request.source {
    case .branch(_, _, let reuse) where !(reuse ? support.openBranch : support.branchOff):
      throw WorkspaceCreateFailure.branchNeedsNewerHost
    default: break
    }
    let attempts = request.hasFixedBranch ? 1 : WorkspaceCreateRetry.maxAttempts
    var lastMessage = ""
    for attempt in 0..<attempts {
      guard case .object(var params) = request.params(attempt: attempt) else { break }
      if support.replayWindow != nil {
        params["clientMutationId"] = .string(Self.createMutationId())
      }
      var sent = try await sendCreate(route, params: params, support: support, chatOptions: chatOptions)
      if case .launch = route, case .failure(let refusal) = sent.reply, !sent.replayed,
        refusal.isUnsupportedMethod || refusal.message.contains("agent_launch_unsupported")
      {
        // The method refusal means nothing ran; the rest of this create stays on worktree.create.
        route = .create
        sent = try await sendCreate(route, params: params, support: support, chatOptions: chatOptions)
      }
      switch sent.reply {
      case .success(let reply):
        return try Self.createResult(reply, launched: route, fallbackName: params["name"]?.stringValue ?? request.name)
      case .failure(let refusal):
        if refusal.code == "retry_not_replayable" { throw WorkspaceCreateFailure.uncertain }
        if refusal.code == "mutation_ledger_full" { throw WorkspaceCreateFailure.busy }
        // This refusal may follow a create that happened.
        if sent.replayed { throw WorkspaceCreateFailure.uncertain }
        lastMessage = refusal.code == Self.exactNameTaken ? refusal.code : refusal.message
        if case .launch(_, replay: true, _) = route { throw WorkspaceCreateFailure.refused(lastMessage) }
        guard WorkspaceCreateRetry.isRetryableConflict(refusal.message) else { throw WorkspaceCreateFailure.refused(lastMessage) }
      }
    }
    throw WorkspaceCreateFailure.refused(lastMessage)
  }

  private static func createResult(_ reply: JSONValue, launched route: CreateRoute, fallbackName: String) throws
    -> WorkspaceCreateResult
  {
    let mismatch = SetupHookScript(reply["setupTrustMismatch"])
    var warning = reply["warning"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if case .launch = route {
      guard let id = reply["worktreeId"]?.stringValue, !id.isEmpty else { throw WorkspaceCreateFailure.refused("") }
      if let fallback = AgentLaunchResult.chatFallbackReason(reply) {
        warning = [warning, fallback].filter { !$0.isEmpty }.joined(separator: " ")
      }
      let outcome = reply["outcome"]
      return WorkspaceCreateResult(
        worktreeId: id, name: fallbackName, warning: warning.isEmpty ? nil : warning,
        chatSessionId: outcome?["kind"]?.stringValue == "structured" ? outcome?["sessionId"]?.stringValue : nil,
        setupMismatch: mismatch)
    }
    guard let id = reply["worktree"]?["id"]?.stringValue, !id.isEmpty else { throw WorkspaceCreateFailure.refused("") }
    let name = reply["worktree"]?["displayName"]?.stringValue?.trimmingCharacters(in: .whitespaces) ?? ""
    return WorkspaceCreateResult(
      worktreeId: id, name: name.isEmpty ? fallbackName : name, warning: warning.isEmpty ? nil : warning,
      setupMismatch: mismatch)
  }

  /// A workspace on a project group's folder, with an agent or a plain terminal (group-workspace-create.ts). Never sent
  /// again: each create makes another one. No name lets the host name it after the group.
  public func createGroupWorkspace(groupId: String, name: String, agent: String?, chatOptions: [String: String] = [:]) async throws -> WorkspaceCreateResult {
    var create: [String: JSONValue] = ["projectGroupId": .string(groupId)]
    if !name.isEmpty { create["name"] = .string(name) }
    let reply: JSONValue
    do {
      if let agent {
        var params: [String: JSONValue] = [
          "agent": .string(agent), "target": ["kind": "create-folder-workspace", "create": .object(create)],
        ]
        if !chatOptions.isEmpty { params["chatOptions"] = .object(chatOptions.mapValues(JSONValue.string)) }
        reply = try await connection.request("agent.launch", .object(params), timeout: Self.createTimeout)
      } else {
        reply = try await connection.request("folderWorkspace.create", .object(create), timeout: Self.createTimeout)
      }
    } catch let refusal as RPCError {
      throw WorkspaceCreateFailure.refused(refusal.message)
    } catch let error as ConnectionError where error.leavesOutcomeUnknown {
      throw WorkspaceCreateFailure.uncertain
    }
    if let agent { return try Self.createResult(reply, launched: .launch(agent: agent, replay: false, draft: nil), fallbackName: name) }
    guard let id = reply["folderWorkspace"]?["id"]?.stringValue, !id.isEmpty else { throw WorkspaceCreateFailure.refused("") }
    return WorkspaceCreateResult(
      worktreeId: "folder:" + id, name: reply["folderWorkspace"]?["name"]?.stringValue ?? name,
      warning: reply["warning"]?.stringValue, setupMismatch: SetupHookScript(reply["setupTrustMismatch"]))
  }

  private static func createMutationId() -> String {
    let stamp = String(Int(Date().timeIntervalSince1970 * 1000), radix: 36)
    return "worktree-create:\(stamp):\(UUID().uuidString.lowercased().prefix(8))"
  }

  /// Sends one candidate. After a drop it waits up to 20 s for the connection and sends the identical request again,
  /// twice at most, while the host still knows it (replay-on-ambiguous-delivery.ts).
  private func sendCreate(
    _ route: CreateRoute, params: [String: JSONValue], support: WorkspaceCreateSupport, chatOptions: [String: String]
  ) async throws
    -> (reply: Result<JSONValue, RPCError>, replayed: Bool)
  {
    let method: String
    var body = params
    /// Seconds from the first send in which a repeat is safe; nil when it never is.
    let window: Double?
    switch route {
    case .launch(let agent, let replay, let draft):
      method = replay ? "agent.launchReplay" : "agent.launch"
      window = replay ? .infinity : nil
      for field in Self.reservedLaunchCreateFields { body[field] = nil }
      body = ["agent": .string(agent), "target": ["kind": "create-worktree", "create": .object(body)]]
      if !chatOptions.isEmpty { body["chatOptions"] = .object(chatOptions.mapValues(JSONValue.string)) }
      if let draft { body["prompt"] = ["text": .string(draft), "delivery": "draft"] }
      if replay { body["operationId"] = .string(AgentSessionMutation.newOperationId()) }
    case .create:
      method = "worktree.create"
      window = support.replayWindow.map { $0 - 10 }
    }
    let started = ContinuousClock.now
    var resends = 0
    while true {
      do {
        return (.success(try await connection.request(method, .object(body), timeout: Self.createTimeout)), resends > 0)
      } catch let refusal as RPCError {
        return (.failure(refusal), resends > 0)
      } catch let error as ConnectionError {
        let dropped: Bool
        switch error {
        case .interrupted: dropped = true
        case .timedOut: dropped = await connection.state != .connected
        case .closed where resends > 0: throw WorkspaceCreateFailure.uncertain
        default: throw error
        }
        guard let window, resends < 2 else { throw WorkspaceCreateFailure.uncertain }
        let left = window - Double((ContinuousClock.now - started).components.seconds)
        // A reply that never came on a live connection isn't a drop; only a ledger can tell what happened.
        guard left > 0, window == .infinity || dropped,
          await connection.waitUntilConnected(for: .seconds(min(20, left)))
        else { throw WorkspaceCreateFailure.uncertain }
        resends += 1
        if case .create = route, support.replayOnly { body["clientMutationReplayOnly"] = true }
      }
    }
  }

  /// Startup fields a launch refuses in its create payload (agent-launch-intent.ts).
  static let reservedLaunchCreateFields = [
    "startupAgent", "startupCommand", "startupPrompt", "startupDraft", "startupLaunchConfig", "startupEnv",
    "startupCommandDelivery", "launchSource",
  ]

  /// The agents installed on an SSH target (`preflight.detectRemoteAgents`) or, for a local project, on the desktop.
  public func detectAgents(for repo: Repo) async throws -> [String] {
    guard let connectionId = repo.connectionId else { return try await automationAgents(repoId: repo.id) }
    let reply = try await connection.request(
      "preflight.detectRemoteAgents", ["connectionId": .string(connectionId)], timeout: .seconds(60))
    return (reply.arrayValue ?? reply["agents"]?.arrayValue ?? []).compactMap(\.stringValue)
  }

  /// Whether the agent waits for setup to finish. A host too old to change the one field gets its hook settings back
  /// whole, so they are read first (setup-agent-startup-policy-save.ts).
  public func setAgentWaitsForSetup(_ waits: Bool, repoId: String) async throws {
    let policy = waits ? "wait-for-setup" : "start-immediately"
    let selector = JSONValue.string("id:\(repoId)")
    let reply = try await connection.request(
      "repo.update", ["repo": selector, "updates": ["setupAgentStartupPolicy": .string(policy)]], timeout: .seconds(15))
    if reply["repo"]?["hookSettings"]?["setupAgentStartupPolicy"]?.stringValue == policy { return }
    let rows = try await reposReply().raw["repos"]?.arrayValue ?? []
    guard let row = rows.first(where: { $0["id"]?.stringValue == repoId }) else {
      throw RPCError(code: "repo_not_listed", message: "", data: nil)
    }
    var settings = row["hookSettings"]?.objectValue ?? [:]
    if settings["setupAgentStartupPolicy"]?.stringValue == policy { return }
    settings["setupAgentStartupPolicy"] = .string(policy)
    _ = try await connection.request(
      "repo.update", ["repo": selector, "updates": ["hookSettings": .object(settings)]], timeout: .seconds(15))
  }

  /// How a reviewed setup went in a workspace that already exists (created-worktree-setup-review.ts).
  public enum ApprovedSetupOutcome: Sendable, Equatable {
    case started, changedAgain, needsNewerHost, failed
  }

  public func runReviewedSetup(worktreeId: String, contentHash: String, status: HostStatus?) async -> ApprovedSetupOutcome {
    let capability = worktreeId.hasPrefix("folder:") ? "projectGroup.folder-setup.v1" : "worktree.run-approved-setup.v1"
    guard status?.supports(capability) == true else { return .needsNewerHost }
    do {
      return try await runApprovedSetup(worktreeId: worktreeId, contentHash: contentHash) ? .started : .changedAgain
    } catch let error as RPCError where error.isUnsupportedMethod {
      return .needsNewerHost
    } catch {
      return .failed
    }
  }
}
