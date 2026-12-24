import Foundation

/// The agent a chat's next message goes to, with the options picked for it (agent-session-provider-switch.ts).
public struct ChatTargetSelection: Sendable, Equatable {
  public var agent: String
  /// `model`, `effort`, `fastMode`, `serviceTier`.
  public var options: [String: String]
  public var permissionMode: String?
  /// The picked model's name, for a list this phone hasn't read.
  public var modelLabel: String?
  /// `composer`, `settings` or `cli`: where the pick was made.
  public var via: String?

  public init(agent: String, options: [String: String] = [:], permissionMode: String? = nil, modelLabel: String? = nil) {
    self.agent = agent
    self.options = options
    self.permissionMode = permissionMode
    self.modelLabel = modelLabel
  }

  init?(_ json: JSONValue?) {
    guard let agent = json?["agent"]?.stringValue else { return nil }
    self.agent = agent
    options = (json?["options"]?.objectValue ?? [:]).compactMapValues(\.stringValue)
    permissionMode = json?["permissionMode"]?.stringValue
    modelLabel = json?["modelLabel"]?.stringValue
    via = json?["changedBy"]?["via"]?.stringValue
  }

  var json: JSONValue {
    var fields: [String: JSONValue] = ["agent": .string(agent)]
    if !options.isEmpty { fields["options"] = .object(options.mapValues(JSONValue.string)) }
    if let permissionMode { fields["permissionMode"] = .string(permissionMode) }
    return .object(fields)
  }
}

/// A chat as the host reports it to every client, open or not (`agentSession.subscribeStatus`).
public struct ChatStatus: Sendable, Equatable {
  public var sessionId: String
  public var workspaceId: String
  public var agent: String
  /// `working`, `attention`, `idle`…; nil before the first message.
  public var status: String?
  public var model: String?
  /// The agent its next message goes to, when another is picked.
  public var stagedTarget: ChatTargetSelection?
  /// What the host will do by itself about a usage limit that stopped this chat.
  public var usageLimitContinue: UsageLimitContinue?
  /// The agent's own conversation this chat holds.
  private var provider: String?

  /// Which conversation the chat holds, and where: a new value moves rows in Agent Session History.
  var association: String { [sessionId, agent, workspaceId, provider ?? ""].joined(separator: "\u{0}") }
  /// Closing its tab leaves it running.
  public var keepsRunningOnClose: Bool
  public var conversationName: String?
  /// `user` once somebody named it; only read when the host reports it.
  public var conversationNameSource: String?
  public var reportsNameSource: Bool
  /// The newest question asked in passing that someone skipped, on any device.
  public var questionsSkippedThrough: String?
  /// The permission mode its next turn starts with, and the one its agent runs with now.
  public var permissionMode: String?
  public var runningPermissionMode: String?
  var launchPermissionMode: String?
  /// What the running agent says it uses, and the fence of the process that said it.
  private var permissionReport: (fence: Int, mode: String?)? { reportFence.map { ($0, reportMode) } }
  private var reportFence: Int?
  private var reportMode: String?

  /// Nil where there is no report from the process this chat is attached to.
  func reportedPermission(since fence: Int?) -> String? {
    guard let permissionReport, let fence, permissionReport.fence >= fence else { return nil }
    return permissionReport.mode
  }
  /// Its agent stopped on a usage limit.
  public var usageLimit: UsageLimitStop?
  /// The host runs this chat's agent, so its status is the agent's own.
  public var isOwned: Bool
  /// `starting`…
  public var phase: String?
  public var isCompacting: Bool
  /// Item events the reply under way was given.
  public var replyItemEvents: [String]
  public var statusStartedAt: Double?
  /// The tool an approval it waits on asks to run, and the command where there is one.
  public var awaitsApproval: (tool: String, input: String?)? { approvalTool.map { ($0, approvalInput) } }
  private var approvalTool: String?
  private var approvalInput: String?
  /// The question its turn stopped for.
  public var awaitsQuestion: String?
  /// Its own agent waits on the person, for whatever reason.
  public var waitsOnPerson: Bool
  /// Changes whenever what it waits on may have.
  public var waitKey: String {
    [status ?? "", statusStartedAt.map { "\($0)" } ?? "", approvalTool ?? "", approvalInput ?? "", awaitsQuestion ?? "", askedItem ?? ""]
      .joined(separator: "\u{0}")
  }
  private var askedItem: String?

  init?(_ json: JSONValue) {
    guard let sessionId = json["sessionId"]?.stringValue, let agent = json["agent"]?.stringValue else { return nil }
    self.sessionId = sessionId
    self.agent = agent
    workspaceId = json["workspaceId"]?.stringValue ?? ""
    status = json["status"]?.stringValue
    model = json["model"]?.stringValue
    stagedTarget = ChatTargetSelection(json["stagedTargetSelection"])
    usageLimitContinue = UsageLimitContinue(json["usageLimitContinue"])
    if let key = json["providerSession"]?["key"]?.stringValue, let id = json["providerSession"]?["id"]?.stringValue {
      provider = key + ":" + id
    }
    keepsRunningOnClose = json["keepRunningOnClose"]?.boolValue == true
    conversationName = json["conversationName"]?.stringValue
    conversationNameSource = json["conversationNameSource"]?.stringValue
    // The host that sends the fork field sends the source too.
    reportsNameSource = json["forkedFrom"] != nil
    questionsSkippedThrough = json["asyncQuestionsSkippedThrough"]?.stringValue
    permissionMode = json["permissionMode"]?.stringValue
    runningPermissionMode = json["runningPermissionMode"]?.stringValue
    launchPermissionMode = json["launchPermissionMode"]?.stringValue
    reportFence = json["runtimePermission"]?["fence"]?.intValue
    reportMode = json["runtimePermission"]?["mode"]?.stringValue
    isOwned = json["hostExecutionOwned"]?.boolValue == true
    phase = json["hostExecutionPhase"]?.stringValue
    isCompacting = json["compacting"] != nil && json["compacting"] != .null && json["compacting"]?.boolValue != false
    replyItemEvents = (json["replyItemEvents"]?.arrayValue ?? []).compactMap(\.stringValue)
    statusStartedAt = json["statusStartedAt"]?.doubleValue
    approvalTool = json["awaitsApproval"]?["tool"]?.stringValue
    approvalInput = json["awaitsApproval"]?["input"]?.stringValue
    awaitsQuestion = json["awaitsBlockingQuestion"]?["text"]?.stringValue
    waitsOnPerson = status == "attention" || json["awaitsAnswer"]?.boolValue == true
    askedItem = json["awaitsQuestion"]?["itemId"]?.stringValue
    if let cut = json["usageLimitContinue"], let at = cut["continueAt"]?.doubleValue ?? cut["resetsAt"]?.doubleValue {
      usageLimit = UsageLimitStop(
        sessionId: sessionId, workspaceId: workspaceId, name: json["conversationName"]?.stringValue, at: at,
        continues: cut["state"]?.stringValue == "scheduled")
    }
  }

  /// One frame of the feed over what is held: `snapshot` replaces it, `status` sets a chat, `removed` drops some.
  static func fold(_ statuses: inout [String: ChatStatus], _ frame: JSONValue) {
    var next = statuses
    switch frame["type"]?.stringValue {
    case "snapshot":
      let rows = (frame["sessions"]?.arrayValue ?? []).compactMap(ChatStatus.init)
      next = Dictionary(rows.map { ($0.sessionId, $0) }, uniquingKeysWith: { $1 })
    case "status":
      if let row = frame["session"].flatMap(ChatStatus.init) { next[row.sessionId] = row }
    case "removed":
      for id in (frame["sessionIds"]?.arrayValue ?? []).compactMap(\.stringValue) { next[id] = nil }
    default: return
    }
    if next != statuses { statuses = next }
  }
}

/// A change of agent or model written into the transcript.
public struct HarnessSwitch: Sendable, Equatable {
  public var fromAgent: String
  public var toAgent: String
  public var fromModel: String?
  public var toModel: String?
  /// When and from where, on hosts that say.
  public var changedAt: Double?
  public var via: String?

  init?(_ json: JSONValue?) {
    guard let json, let from = json["fromAgent"]?.stringValue, let to = json["toAgent"]?.stringValue else { return nil }
    fromAgent = from
    toAgent = to
    fromModel = json["fromModelLabel"]?.stringValue ?? json["fromModel"]?.stringValue
    toModel = json["toModelLabel"]?.stringValue ?? json["toModel"]?.stringValue
    changedAt = json["changedBy"]?["at"]?.doubleValue
    via = json["changedBy"]?["via"]?.stringValue
  }
}

extension HostAPI {
  /// The agents a chat here can switch to: startable in the workspace and able to run as a chat. Nil when the host
  /// couldn't be asked.
  public func chatAgents(worktreeId: String) async -> [String]? {
    async let launchable = launchableAgents(worktreeId: worktreeId)
    async let registered = try? connection.request("agentSession.agents", [:], timeout: .seconds(15))
    guard let agents = await launchable, let rows = await registered?["agents"]?.arrayValue else { return nil }
    let chats = Set(rows.compactMap { $0["agent"]?.stringValue })
    return agents.filter(chats.contains)
  }

  /// The models another agent offers in the workspace, with what a new chat there would start on
  /// (`agentSession.modelCatalog`, `agentSession.createSupport`). A listing the host is still running is waited for.
  public func modelCatalog(agent: String, worktree selector: String?) async throws -> ChatOptions {
    var params: [String: JSONValue] = ["agent": .string(agent)]
    if let selector { params["worktree"] = .string(selector) }
    async let seeds = seedOptions(agent: agent, worktree: selector)
    var catalog = try await connection.request("agentSession.modelCatalog", .object(params), timeout: .seconds(35))
    params["waitForListing"] = true
    for _ in 0..<3 where catalog["listingInProgress"]?.boolValue == true {
      catalog = try await connection.request("agentSession.modelCatalog", .object(params), timeout: .seconds(35))
    }
    var options = ChatOptions(catalog)
    let seed = await seeds
    options.model = seed?["model"]?.stringValue
    options.effort = seed?["effort"]?.stringValue
    options.fastMode = seed?["fastMode"]?.stringValue.map { $0 == "true" }
    options.serviceTier = seed?["serviceTier"]?.stringValue
    return options
  }

  /// What a new chat with the agent starts on in the workspace: the host's saved model, effort and speed.
  private func seedOptions(agent: String, worktree selector: String?) async -> JSONValue? {
    guard let selector else { return nil }
    let support = try? await connection.request(
      "agentSession.createSupport", ["worktree": .string(selector), "agent": .string(agent)], timeout: .seconds(35))
    return support?["seedOptions"]
  }
}

extension ChatOptions {
  /// These choices with a pick for the next message laid over them.
  public func applying(_ target: ChatTargetSelection) -> ChatOptions {
    var options = self
    options.model = target.options["model"] ?? model
    if target.options["model"] != nil, target.options["model"] != model {
      // The seeds belong to the model they came with.
      options.effort = nil
      options.serviceTier = nil
      options.fastMode = nil
    }
    let current = options.currentModel
    options.effort = target.options["effort"] ?? options.effort ?? current?.defaultEffort
    options.serviceTier = target.options["serviceTier"] ?? options.serviceTier
    options.fastMode = target.options["fastMode"].map { $0 == "true" } ?? options.fastMode
    return options
  }

  /// These choices with one picked and not yet answered for.
  public func setting(_ key: String, to value: String) -> ChatOptions {
    if key == "model" || key == "effort" || key == "serviceTier" || key == "fastMode" {
      return applying(ChatTargetSelection(agent: "", options: [key: value]))
    }
    var options = self
    if key == "interactionMode" { options.interactionMode = value }
    if key == "permissionMode" { options.permissionMode = value }
    return options
  }

  /// `target` with one option changed. A new model drops the picks it doesn't have.
  public func changing(_ key: String, to value: String, in target: ChatTargetSelection) -> ChatTargetSelection {
    var target = target
    target.via = nil
    if key == "permissionMode" {
      target.permissionMode = value
      return target
    }
    target.options[key] = value
    if key == "model" {
      let next = models.first { $0.id == value }
      target.modelLabel = next?.label
      if let effort = target.options["effort"], next?.efforts.contains(where: { $0.id == effort }) != true {
        target.options["effort"] = nil
      }
      if let tier = target.options["serviceTier"], tier != "default",
        next?.serviceTiers.contains(where: { $0.id == tier }) != true
      {
        target.options["serviceTier"] = nil
      }
      if next?.supportsFastMode != true { target.options["fastMode"] = nil }
    }
    return target
  }
}
