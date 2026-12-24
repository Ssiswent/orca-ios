import Foundation

/// A project set up on a host, where an automation can run (`projectHostSetup.list`, ready rows only).
public struct AutomationSetup: Sendable, Equatable, Identifiable {
  public var id: String
  public var projectId: String
  /// `local`, `ssh:<target>` or `runtime:<id>`.
  public var hostId: String
  public var repoId: String
  public var path: String
  public var displayName: String
  /// The project's name when `project.list` has it, else the setup's.
  public var label: String
  /// `folder` for a plain folder, which can only run in an existing workspace.
  public var kind: String?

  public var isFolder: Bool { kind == "folder" }
  public var isSSH: Bool { hostId.hasPrefix("ssh:") }
  /// The SSH target id an `ssh:` host id names (URI-encoded on the wire).
  public var sshTargetId: String? {
    isSSH ? String(hostId.dropFirst(4)).removingPercentEncoding : nil
  }

  init?(_ json: JSONValue, projects: [String: String]) {
    guard let id = json["id"]?.stringValue, let projectId = json["projectId"]?.stringValue,
      let hostId = json["hostId"]?.stringValue, let repoId = json["repoId"]?.stringValue,
      let path = json["path"]?.stringValue, json["setupState"]?.stringValue == "ready"
    else { return nil }
    self.id = id
    self.projectId = projectId
    self.hostId = hostId
    self.repoId = repoId
    self.path = path
    displayName = json["displayName"]?.stringValue ?? path
    label = projects[projectId] ?? displayName
    kind = json["kind"]?.stringValue
  }
}

/// Where automations on this host can run, as the official editor loads them.
public struct AutomationTargets: Sendable, Equatable {
  public var setups: [AutomationSetup]
  /// SSH target id → generation, which a write to an SSH-hosted automation must name.
  public var sshGenerations: [String: Int]
  /// SSH targets that run their own Orca server; their automations live there, not here.
  public var managedSSHTargets: Set<String>

  /// The setup a saved automation runs in; nil when its owner is gone or more than one could be meant.
  public func setup(of automation: Automation) -> AutomationSetup? {
    let host: String
    switch automation.ownerKind {
    case "self": host = "local"
    case "ssh":
      guard let target = automation.sshTargetId, sshGenerations[target] == automation.owner?["targetGeneration"]?.intValue else { return nil }
      host = "ssh:\(target)"
    default: return nil
    }
    let matches = setups.filter { setup in
      guard (setup.sshTargetId.map { "ssh:\($0)" } ?? setup.hostId) == host else { return false }
      guard let context = automation.runContext else { return setup.repoId == automation.projectId }
      return setup.projectId == context.projectId && setup.id == context.setupId && setup.path == context.path
    }
    return matches.count == 1 ? matches.first : nil
  }
}

/// The fields of a saved automation the editor needs beyond the list row (`automation.show`).
public struct AutomationDetail: Sendable, Equatable {
  public var projectId: String
  public var workspaceMode: String
  public var workspaceId: String?
  public var timezone: String
  /// The setup it runs in; nil for an automation saved before run contexts.
  public var setupId: String?
  public var hostId: String?
  public var repoId: String?
  public var path: String?
  public var baseBranch: String?
  /// `inherit`, `run` or `skip`.
  public var setupDecision: String
  public var reuseSession: Bool
  public var extraAgentArgs: String?
  public var precheckCommand: String?
  public var precheckTimeoutSeconds: Int?
  public var missedRunGraceMinutes: Int?
}

/// What the editor saves: the fields the phone writes (automation-draft.ts AutomationDraft).
public struct AutomationDraft: Sendable, Equatable {
  public var name: String
  public var prompt: String
  public var agentId: String
  public var rrule: String
  public var timezone: String
  public var setup: AutomationSetup?
  /// `new_per_run` or `existing`.
  public var workspaceMode: String
  public var workspaceId: String?
  public var baseBranch = ""
  /// `inherit`, `run` or `skip`.
  public var setupDecision = "inherit"
  /// Set only by an approval that can't trust the repository: the host runs only this setup content.
  public var setupTrustHash: String?
  /// The person picked the target or the setup choice, even one that reads the same as before.
  public var targetEdited = false
  public var setupDecisionEdited = false
  public var reuseSession = false
  public var extraAgentArgs = ""
  public var precheckCommand = ""
  /// Seconds, as typed.
  public var precheckTimeout = "60"
  /// Missed-run grace in minutes, as typed.
  public var grace = "720"

  public init(
    name: String, prompt: String, agentId: String, rrule: String, timezone: String, setup: AutomationSetup?,
    workspaceMode: String, workspaceId: String?
  ) {
    self.name = name
    self.prompt = prompt
    self.agentId = agentId
    self.rrule = rrule
    self.timezone = timezone
    self.setup = setup
    self.workspaceMode = workspaceMode
    self.workspaceId = workspaceId
  }

  /// Fills the run target and advanced fields from a saved automation.
  public mutating func apply(_ detail: AutomationDetail) {
    timezone = detail.timezone
    workspaceMode = detail.workspaceMode
    workspaceId = detail.workspaceId
    baseBranch = detail.baseBranch ?? ""
    setupDecision = detail.setupDecision
    reuseSession = detail.reuseSession
    extraAgentArgs = detail.extraAgentArgs ?? ""
    precheckCommand = detail.precheckCommand ?? ""
    precheckTimeout = String(detail.precheckTimeoutSeconds ?? 60)
    grace = String(detail.missedRunGraceMinutes ?? 720)
  }
}

public enum AutomationEditError: Error, Sendable, Equatable {
  /// The SSH host the project lives on isn't known here, so a write can't name it.
  case unknownDestination
  /// Only the computer's own projects can be asked for their agents.
  case agentDiscoveryUnavailable
  /// The computer is too old to say which agents a project can run.
  case agentCheckUnavailable
}

extension Automation {
  /// The owner precondition a write echoes: `{ selector }`, without the orphan's display-only `issue`.
  public var expectedOwner: JSONValue? {
    guard let owner, let kind = owner["kind"]?.stringValue else { return nil }
    if kind == "ssh", let targetId = owner["targetId"]?.stringValue, let generation = owner["targetGeneration"] {
      return ["selector": ["kind": "ssh", "targetId": .string(targetId), "targetGeneration": generation]]
    }
    return ["selector": ["kind": .string(kind)]]
  }
}

extension HostAPI {
  /// Projects set up on this host, for an automation's "where it runs".
  public func automationTargets() async throws -> AutomationTargets {
    async let projectsReply = connection.request("project.list", [:])
    async let setupsReply = connection.request("projectHostSetup.list", [:])
    async let sshReply = connection.request("ssh.listTargetSummaries", [:])
    var projects: [String: String] = [:]
    for project in try await projectsReply["projects"]?.arrayValue ?? [] {
      if let id = project["id"]?.stringValue, let name = project["displayName"]?.stringValue { projects[id] = name }
    }
    var generations: [String: Int] = [:]
    var managed: Set<String> = []
    // An old host without SSH summaries has no SSH projects to name.
    for target in (try? await sshReply)?["targets"]?.arrayValue ?? [] {
      guard let id = target["id"]?.stringValue else { continue }
      if let generation = target["generation"]?.intValue { generations[id] = generation }
      if target["managedServer"]?.boolValue == true { managed.insert(id) }
    }
    let setups = (try await setupsReply["setups"]?.arrayValue ?? []).compactMap { AutomationSetup($0, projects: projects) }
      .filter { setup in
        // A managed SSH host's automations live on its own Orca server.
        !(setup.sshTargetId.map(managed.contains) ?? false)
      }
    return AutomationTargets(setups: setups, sshGenerations: generations, managedSSHTargets: managed)
  }

  /// Agents found on this host for a project (`preflight.detectAgents`), in the host's reply order.
  public func automationAgents(repoId: String) async throws -> [String] {
    let reply = try await connection.request("preflight.detectAgents", ["repoId": .string(repoId)])
    return (reply.arrayValue ?? reply["agents"]?.arrayValue ?? []).compactMap(\.stringValue)
  }

  /// The agents an automation can run with there, the host's default first (loadAutomationAgents).
  public func automationAgents(_ setup: AutomationSetup, workspaceId: String?, status: HostStatus?) async throws -> [String] {
    guard setup.hostId == "local" else { throw AutomationEditError.agentDiscoveryUnavailable }
    let scoped = status?.capabilities.contains("preflight.workspace-scoped.v1") == true
      || status?.capabilities.contains("preflight.host-qualified.v1") == true
    // A Windows computer that can't look inside a project would answer for the wrong one.
    guard scoped || status?.hostPlatform.map({ $0 != "win32" }) == true else { throw AutomationEditError.agentCheckUnavailable }
    let params: JSONValue = !scoped ? [:] : workspaceId.map { ["worktreeId": .string($0)] } ?? ["repoId": .string(setup.repoId)]
    async let policy = agentLaunchPolicy()
    let reply = try await connection.request("preflight.detectAgents", params, timeout: .seconds(30))
    let detected = (reply.arrayValue ?? reply["agents"]?.arrayValue ?? []).compactMap(\.stringValue)
    let launch = await policy
    return Self.listed(detected, defaultAgent: launch?.defaultAgent, disabled: launch?.disabled ?? [])
  }

  /// The host's default agent and the ones turned off (`settings.getAgentLaunch`); nil from an old host.
  public func agentLaunchPolicy() async -> (defaultAgent: String?, disabled: Set<String>)? {
    guard let reply = try? await connection.request("settings.getAgentLaunch", [:]) else { return nil }
    let settings = reply["settings"]
    let disabled = Set((settings?["disabledTuiAgents"]?.arrayValue ?? []).compactMap(\.stringValue))
    return (settings?["defaultTuiAgent"]?.stringValue, disabled)
  }

  /// The saved automation's run target and time zone.
  public func automationDetail(_ automation: Automation) async throws -> AutomationDetail {
    var params: [String: JSONValue] = ["id": .string(automation.id)]
    if let owner = automation.expectedOwner { params["expectedOwner"] = owner }
    let json = try await connection.request("automation.show", .object(params))["automation"] ?? .null
    let context = json["runContext"]
    return AutomationDetail(
      projectId: json["projectId"]?.stringValue ?? "",
      workspaceMode: json["workspaceMode"]?.stringValue ?? "new_per_run",
      workspaceId: json["workspaceId"]?.stringValue,
      timezone: json["timezone"]?.stringValue ?? TimeZone.current.identifier,
      setupId: context?["projectHostSetupId"]?.stringValue,
      hostId: context?["hostId"]?.stringValue,
      repoId: context?["repoId"]?.stringValue,
      path: context?["path"]?.stringValue,
      baseBranch: json["baseBranch"]?.stringValue,
      setupDecision: json["setupDecision"]?.stringValue ?? "inherit",
      reuseSession: json["reuseSession"]?.boolValue ?? false,
      extraAgentArgs: json["extraAgentArgs"]?.stringValue,
      precheckCommand: json["precheck"]?["command"]?.stringValue,
      precheckTimeoutSeconds: json["precheck"]?["timeoutSeconds"]?.intValue,
      missedRunGraceMinutes: json["missedRunGraceMinutes"]?.intValue)
  }

  /// What a create sends. A retry after a lost answer sends the same again, so its `creationKey` makes one automation.
  public func automationCreateParams(_ draft: AutomationDraft, targets: AutomationTargets, creationKey: String?) throws -> JSONValue {
    guard let setup = draft.setup else { throw AutomationEditError.unknownDestination }
    var params = editableFields(draft)
    for (key, value) in try target(draft, setup: setup, targets: targets) { params[key] = value }
    params["dtstart"] = .number((Date().timeIntervalSince1970 * 1000).rounded())
    // A new automation starts on; the list's switch turns it off.
    params["enabled"] = .bool(true)
    // An unset base branch is left out of a create, not sent as null.
    if draft.baseBranch.isEmpty { params["baseBranch"] = nil }
    // A zone picked for it stays when the computer's own changes.
    if draft.timezone != TimeZone.current.identifier { params["timezoneExplicit"] = .bool(true) }
    if let creationKey { params["creationKey"] = .string(creationKey) }
    return .object(params)
  }

  /// Creates an automation and returns its id.
  public func createAutomation(_ params: JSONValue) async throws -> String? {
    try await connection.request("automation.create", params)["automation"]?["id"]?.stringValue
  }

  /// Writes the fields that differ from `original`, and the target when it moved.
  public func updateAutomation(
    _ automation: Automation, draft: AutomationDraft, original: AutomationDraft, targets: AutomationTargets
  ) async throws {
    guard let params = try automationUpdateParams(automation, draft: draft, original: original, targets: targets) else { return }
    _ = try await connection.request("automation.update", params)
  }

  func automationUpdateParams(
    _ automation: Automation, draft: AutomationDraft, original: AutomationDraft, targets: AutomationTargets
  ) throws -> JSONValue? {
    let fields = editableFields(draft)
    let before = editableFields(original)
    var updates = fields.filter { before[$0.key] != $0.value }
    // The host keeps the saved pin unless a write names the choice, so a setup decided again always names it.
    if draft.setupRedecided(from: original) {
      updates["setupDecision"] = fields["setupDecision"]
      updates["setupTrustHash"] = fields["setupTrustHash"]
    }
    if updates["timezone"] != nil { updates["timezoneExplicit"] = .bool(true) }
    var params: [String: JSONValue] = ["id": .string(automation.id)]
    if let owner = automation.expectedOwner { params["expectedOwner"] = owner }
    if draft.targetEdited || draft.moved(from: original), let setup = draft.setup {
      var target = try target(draft, setup: setup, targets: targets)
      params["destination"] = target.removeValue(forKey: "destination")
      for (key, value) in target { updates[key] = value }
    }
    guard !updates.isEmpty else { return nil }
    params["updates"] = .object(updates)
    return .object(params)
  }

  public func deleteAutomation(_ automation: Automation) async throws {
    var params: [String: JSONValue] = ["id": .string(automation.id)]
    if let owner = automation.expectedOwner { params["expectedOwner"] = owner }
    _ = try await connection.request("automation.delete", .object(params))
  }

  /// Starts a run now, outside the schedule; the run the host started, when it reads.
  @discardableResult
  public func runAutomationNow(_ automation: Automation) async throws -> AutomationRun? {
    var params: [String: JSONValue] = ["id": .string(automation.id)]
    if let owner = automation.expectedOwner { params["expectedOwner"] = owner }
    return try await connection.request("automation.runNow", .object(params))["run"].flatMap(AutomationRun.init)
  }

  private func editableFields(_ draft: AutomationDraft) -> [String: JSONValue] {
    let precheck = draft.precheckCommand.trimmingCharacters(in: .whitespacesAndNewlines)
    var fields: [String: JSONValue] = [
      "name": .string(draft.name.trimmingCharacters(in: .whitespacesAndNewlines)),
      "prompt": .string(draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines)),
      "agentId": .string(draft.agentId),
      "rrule": .string(draft.rrule),
      "timezone": .string(draft.timezone),
      "baseBranch": draft.baseBranch.isEmpty ? .null : .string(draft.baseBranch),
      "setupDecision": .string(draft.setupDecision),
      "reuseSession": .bool(draft.workspaceMode == "existing" && draft.reuseSession),
      "extraAgentArgs": .string(draft.extraAgentArgs),
      "precheck": precheck.isEmpty
        ? .null
        : ["command": .string(draft.precheckCommand), "timeoutSeconds": .number(Double(Int(draft.precheckTimeout) ?? 60))],
      "missedRunGraceMinutes": .number(Double(Int(draft.grace) ?? 720)),
    ]
    if draft.setupDecision == "run", let hash = draft.setupTrustHash { fields["setupTrustHash"] = .string(hash) }
    return fields
  }

  /// `repo`, `workspaceMode`, `workspace`, `runContext` and `destination`, as automation-draft.ts builds them.
  private func target(_ draft: AutomationDraft, setup: AutomationSetup, targets: AutomationTargets) throws
    -> [String: JSONValue]
  {
    var fields: [String: JSONValue] = [
      "repo": .string("id:\(setup.repoId)"),
      "workspaceMode": .string(draft.workspaceMode),
      "runContext": [
        "kind": "workspace-run", "projectId": .string(setup.projectId), "hostId": .string(setup.hostId),
        "projectHostSetupId": .string(setup.id), "repoId": .string(setup.repoId), "path": .string(setup.path),
      ],
    ]
    if draft.workspaceMode == "existing", let workspaceId = draft.workspaceId {
      fields["workspace"] = .string("id:\(workspaceId)")
    }
    if setup.hostId == "local" {
      fields["destination"] = ["selector": ["kind": "self"]]
    } else if let targetId = setup.sshTargetId {
      guard let generation = targets.sshGenerations[targetId] else { throw AutomationEditError.unknownDestination }
      fields["destination"] = [
        "selector": ["kind": "ssh", "targetId": .string(targetId), "targetGeneration": .number(Double(generation))]
      ]
    } else {
      throw AutomationEditError.unknownDestination
    }
    return fields
  }
}
