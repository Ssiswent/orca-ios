import Foundation

/// Whether the host starts an agent as a chat or as its CLI, when the phone picks neither.
public enum HostChatDefaults: Sendable, Equatable {
  /// The host predates the setting and decides each launch itself.
  case unknown
  /// A host with no window has no choice of its own: chats.
  case unset
  case set(chatFirst: Bool, agents: [String: Bool])

  init(settings: JSONValue?) {
    switch settings?["nativeChatDefaults"] {
    case nil: self = .unknown
    case .null?: self = .unset
    case let defaults?:
      self = .set(
        chatFirst: defaults["agentDefaultSurface"]?.stringValue == "chat",
        agents: (defaults["nativeChatProviders"]?.objectValue ?? [:]).compactMapValues(\.boolValue))
    }
  }

  func startsAsChat(_ agent: String) -> Bool {
    switch self {
    case .unknown: false
    case .unset: true
    case .set(let chatFirst, let agents): agents[agent] ?? chatFirst
    }
  }
}

/// What the New tab sheet can start in a workspace, and as what (mobile new-tab-agent-surface.ts).
public struct NewTabAgents: Sendable, Equatable {
  public enum Surface: String, Sendable { case chat, terminal }

  /// Installed CLIs, the host's default first.
  public var clis: [String]
  /// Agents this computer can only run as a chat: their terminal program isn't installed.
  public var chatOnly: [String]
  /// The agents the host runs as chats; nil until it has said.
  public var chats: Set<String>?
  public var defaults: HostChatDefaults
  /// The host runs structured chats at all.
  public var hostsChats: Bool

  public init(clis: [String], chatOnly: [String] = [], chats: Set<String>?, defaults: HostChatDefaults, hostsChats: Bool) {
    self.clis = clis
    self.chatOnly = chatOnly
    self.chats = chats
    self.defaults = defaults
    self.hostsChats = hostsChats
  }

  public var isEmpty: Bool { clis.isEmpty && chatOnly.isEmpty }

  public func canChat(_ agent: String) -> Bool { chats?.contains(agent) ?? true }

  /// The Chat | CLI switch only shows where it changes something.
  public var offersSurface: Bool { hostsChats && defaults != .unknown && clis.contains(where: canChat) }

  /// The switch's segment; nil when the host's own choice differs between agents.
  public func surface(picked: Surface?) -> Surface? {
    let surfaces = Set(clis.filter(canChat).map { startsAsChat($0, picked: picked) })
    return surfaces.count == 1 ? (surfaces.first == true ? .chat : .terminal) : nil
  }

  /// What a tap sends as the launch's preference; nil leaves it to the host that owns that default.
  public func asChat(_ agent: String, picked: Surface?) -> Bool? {
    if chatOnly.contains(agent) { return true }
    guard offersSurface, picked != nil || defaults == .unset else { return nil }
    return startsAsChat(agent, picked: picked)
  }

  private func startsAsChat(_ agent: String, picked: Surface?) -> Bool {
    canChat(agent) && (picked.map { $0 == .chat } ?? defaults.startsAsChat(agent))
  }
}

public enum NewTabAgentsFailure: Error, Sendable, Equatable {
  /// The workspace runs on another server this computer is paired with.
  case otherServer
  case unavailable
}

extension HostAPI {
  func chatDefaults() async -> HostChatDefaults {
    let reply = try? await connection.request("settings.get", [:], timeout: .seconds(8))
    return HostChatDefaults(settings: reply?["settings"])
  }

  /// Everything the New tab sheet lists. `rescan` makes the host look for agents installed since it last did.
  public func newTabAgents(worktree id: String, repo: Repo?, capabilities: Set<String>, rescan: Bool = false) async throws
    -> NewTabAgents
  {
    guard repo?.executionHostId?.hasPrefix("runtime:") != true else { throw NewTabAgentsFailure.otherServer }
    let hostsChats = capabilities.contains(HostCapability.structuredChat)
    async let found = detect(worktree: id, connectionId: repo?.connectionId, rescan: rescan)
    async let policy = agentLaunchPolicy()
    async let defaults = chatDefaults()
    async let chats = hostsChats ? registeredChats() : nil
    async let available = chatPrograms(worktree: id, repo: repo, capabilities: capabilities)
    guard let detected = await found else { throw NewTabAgentsFailure.unavailable }
    let launch = await policy
    let clis = Self.listed(detected, defaultAgent: launch?.defaultAgent, disabled: launch?.disabled ?? [])
    let extra = Self.listed(await available, defaultAgent: nil, disabled: launch?.disabled ?? []).filter { !detected.contains($0) }
    return NewTabAgents(clis: clis, chatOnly: extra, chats: await chats, defaults: await defaults, hostsChats: hostsChats)
  }

  private func detect(worktree id: String, connectionId: String?, rescan: Bool) async -> [String]? {
    if let connectionId, !connectionId.isEmpty {
      let reply = try? await connection.request(
        "preflight.detectRemoteAgents", ["connectionId": .string(connectionId)], timeout: .seconds(30))
      return reply.map(Self.agentIds)
    }
    // The Floating Workspace belongs to the computer itself and has no project to look in.
    let params: JSONValue = id == Worktree.floatingId ? [:] : ["worktreeId": .string(id)]
    if rescan, let reply = try? await connection.request("preflight.refreshAgents", params, timeout: .seconds(30)) {
      return Self.agentIds(reply)
    }
    return (try? await connection.request("preflight.detectAgents", params, timeout: .seconds(30))).map(Self.agentIds)
  }

  static func agentIds(_ reply: JSONValue) -> [String] {
    (reply.arrayValue ?? reply["agents"]?.arrayValue ?? reply["detectedAgents"]?.arrayValue ?? []).compactMap(\.stringValue)
  }

  private func registeredChats() async -> Set<String>? {
    let reply = try? await connection.request("agentSession.agents", [:], timeout: .seconds(15))
    return reply?["agents"]?.arrayValue.map { Set($0.compactMap { $0["agent"]?.stringValue }) }
  }

  /// Agents whose chat program is installed. Only asked for a plain local git workspace: elsewhere the program may
  /// have to run on another system than the one that answers.
  private func chatPrograms(worktree id: String, repo: Repo?, capabilities: Set<String>) async -> [String] {
    let needed = [HostCapability.structuredChat, HostCapability.launchSurface, HostCapability.phoneAvailability, HostCapability.agentLaunch]
    let windows = repo?.path?.range(of: #"^([A-Za-z]:[\\/]|\\\\)"#, options: .regularExpression) != nil
    let local = id == Worktree.floatingId || (repo?.path != nil && repo?.connectionId == nil && repo?.isFolder == false && !windows)
    guard needed.allSatisfy(capabilities.contains), local, !id.hasPrefix("folder:"),
      repo?.executionHostId?.hasPrefix("ssh:") != true
    else { return [] }
    let connection = connection
    return await withTaskGroup(of: [String].self) { group in
      group.addTask {
        let feed = await connection.subscribe("agentSession.subscribeAvailability", [:])
        do {
          for try await frame in feed.events where frame["type"]?.stringValue == "availability" {
            return (frame["agents"]?.arrayValue ?? []).filter {
              $0["state"]?.stringValue != "refused" && $0["chatProgram"]?.stringValue == "available"
            }.compactMap { $0["agent"]?.stringValue }
          }
        } catch {}
        return []
      }
      group.addTask {
        try? await Task.sleep(for: .seconds(5))
        return []
      }
      let first = await group.next() ?? []
      group.cancelAll()
      return first
    }
  }
}
