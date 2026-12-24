import Foundation

/// One tab of a workspace's session, from `session.tabs.subscribe`.
public struct SessionTab: Sendable, Equatable, Identifiable {
  public enum Kind: Sendable, Equatable {
    /// `handle` is nil while the host has listed the tab but not yet started its terminal.
    case terminal(handle: String?)
    case agentSession(sessionId: String, agent: String)
    /// `pageId`: the desktop's page, nil until it has registered one. The rest is in `browser`.
    case browser(pageId: String?)
    case file(relativePath: String, isDiff: Bool)
    case markdown(relativePath: String)
    /// A tab kind a newer host added; listed, but not openable here.
    case unknown(type: String)
  }

  public var id: String
  public var title: String
  public var kind: Kind
  public var isActive: Bool
  public var isPinned: Bool
  /// A document with edits nobody has saved.
  public private(set) var isDirty = false
  /// The desktop Agents list holds this tab's agent unread; hosts with no verdict never say.
  public private(set) var unread = false
  /// The turn the unread mark covers, epoch milliseconds.
  public private(set) var unreadAt: Double?
  /// What the tab's agent is doing; nil without one, or while a host restart left it unconfirmed.
  public private(set) var status: Worktree.Agent?
  /// The options Orca launched its agent with, while they still say what it runs.
  public private(set) var launchOptions: [String: String] = [:]
  /// For terminal tabs running an agent CLI.
  public var launchAgent: String?
  /// The agent at work in a terminal tab; nil once it has finished and left a shell behind.
  public private(set) var runningAgent: String?
  public private(set) var terminalChat: TerminalChatSource?
  /// The agent running in a terminal tab now, with what it is doing; nil for a shell.
  public private(set) var terminalAgent: TerminalAgent?
  public private(set) var prefersTerminalChat = false
  private var terminalAgentReported = false
  /// For a terminal tab: the desktop tab its pane sits in. Placing a new tab names this one.
  public private(set) var parentTabId: String?
  public private(set) var leafId: String?
  /// The pane its split last had focused on the desktop.
  private(set) var isFocusedLeaf = false
  /// For a terminal tab: the conversation its agent holds, when a chat could take it over.
  public private(set) var conversation: TerminalConversation?
  /// The chat is a fork; its title carries the mark.
  public private(set) var isFork = false
  /// The desktop's terminal palette (xterm theme keys: background, foreground, cursor, black … brightWhite).
  public var terminalColors: [String: String]?
  /// For a tab showing a working-tree or staged change: the change to read. A diff of a branch or commit has none.
  public private(set) var diffEntry: GitStatusEntry?
  /// How far the desktop pushes dim text apart from its background.
  public private(set) var terminalMinimumContrast: Double?
  /// For browser tabs: the page's address and navigation state, which change without changing the tab.
  public var browser: BrowserTabState?

  public init?(_ json: JSONValue) {
    guard let id = json["id"]?.stringValue, let type = json["type"]?.stringValue else {
      return nil
    }
    self.id = id
    isActive = json["isActive"]?.boolValue ?? false
    isPinned = json["isPinned"]?.boolValue ?? false
    isDirty = json["isDirty"]?.boolValue == true
    unread = json["unread"]?.boolValue == true
    unreadAt = json["unreadAt"]?.doubleValue
    launchAgent = json["launchAgent"]?.stringValue
    if case .object(let colors)? = json["terminalTheme"]?["theme"] {
      terminalColors = colors.compactMapValues(\.stringValue)
    }
    terminalMinimumContrast = json["terminalTheme"]?["minimumContrastRatio"]?.doubleValue
    let fallbackTitle = json["title"]?.stringValue ?? ""
    title = fallbackTitle
    switch type {
    case "terminal":
      kind = .terminal(handle: json["terminal"]?.stringValue)
      terminalChat = TerminalChatSource(tab: json)
      let left = json["agentStatus"]?["state"]?.stringValue == "done" && Self.shells.contains(fallbackTitle.lowercased())
      runningAgent = left ? nil : json["agentStatus"]?["agentType"]?.stringValue ?? launchAgent
      terminalAgent = TerminalAgent(tab: json)
      if launchAgent == json["agentStatus"]?["agentType"]?.stringValue ?? launchAgent {
        launchOptions = (json["appliedSessionOptions"]?.objectValue ?? [:]).compactMapValues(\.stringValue)
      }
      parentTabId = json["parentTabId"]?.stringValue
      leafId = json["leafId"]?.stringValue
      isFocusedLeaf = leafId != nil && json["parentLayout"]?["activeLeafId"]?.stringValue == leafId
      readStatus(json["agentStatus"])
      conversation = TerminalConversation(tab: json)
      prefersTerminalChat = json["viewMode"]?.stringValue == "chat"
      terminalAgentReported = json["agentStatus"]?.objectValue != nil
      // The host puts the tab's name in `title`; only a desktop that predates that sends it apart.
      title = [json["customTitle"]?.stringValue, fallbackTitle, json["generatedTitle"]?.stringValue]
        .compactMap { $0 }.first { !$0.isEmpty } ?? ""
    case "agent-session":
      guard let sessionId = json["sessionId"]?.stringValue else {
        return nil
      }
      kind = .agentSession(sessionId: sessionId, agent: json["agent"]?.stringValue ?? "")
      isFork = json["forked"]?.boolValue == true
      readStatus(json["chatStatus"])
    case "browser":
      let state = BrowserTabState(json)
      kind = .browser(pageId: state.pageId)
      browser = state
    case "file":
      kind = .file(relativePath: json["relativePath"]?.stringValue ?? "", isDiff: json["mode"]?.stringValue == "diff")
      if json["mode"]?.stringValue == "diff", let area = json["diffSource"] {
        diffEntry = GitStatusEntry([
          "path": json["relativePath"] ?? .null, "area": area, "oldPath": json["oldPath"] ?? .null,
        ])
      }
      title = fallbackTitle
    case "markdown":
      kind = .markdown(relativePath: json["relativePath"]?.stringValue ?? "")
    default:
      kind = .unknown(type: type)
    }
  }

  private static let shells: Set = ["bash", "zsh", "sh", "fish", "dash", "ksh", "csh", "tcsh", "nu", "pwsh", "powershell", "cmd"]
  private mutating func readStatus(_ json: JSONValue?) {
    guard case .object(var fields)? = json else { return }
    if fields["paneKey"]?.stringValue == nil { fields["paneKey"] = .string(paneKey ?? id) }
    guard let agent = Worktree.Agent(.object(fields)), !agent.restoredUnconfirmed else { return }
    status = agent
  }

  public var terminalHandle: String? {
    if case .terminal(let handle) = kind {
      return handle
    }
    return nil
  }

  fileprivate mutating func retainTerminalChat(from previous: Self) {
    guard !terminalAgentReported, let handle = terminalHandle, handle == previous.terminalHandle else { return }
    terminalChat = previous.terminalChat
  }
}

/// A workspace's tabs, in the order the desktop shows them.
public struct SessionTabs: Sendable, Equatable {
  public var tabs: [SessionTab] = []
  public var activeTabId: String?
  /// Somebody asked this device by name to go to the active tab.
  public private(set) var follow = false
  /// The workspace itself is gone.
  public var removed = false

  public init() {}

  /// Reads a `snapshot` or `updated` frame, or a `session.tabs.list` result. Both carry the full list.
  public init(_ json: JSONValue) {
    var byId: [String: SessionTab] = [:]
    var order: [String] = []
    for tab in (json["tabs"]?.arrayValue ?? []).compactMap(SessionTab.init) {
      byId[tab.id] = tab
      order.append(tab.id)
    }
    // Groups carry the visual order; tabs they do not name keep their listed order after them.
    var seen = Set<String>()
    var sorted: [SessionTab] = []
    let grouped = (json["tabGroups"]?.arrayValue ?? []).flatMap { $0["tabOrder"]?.arrayValue ?? [] }.compactMap(\.stringValue)
    for id in grouped + order where !seen.contains(id) {
      if let tab = byId[id] {
        seen.insert(id)
        sorted.append(tab)
      }
    }
    tabs = sorted
    activeTabId = json["activeTabId"]?.stringValue
    follow = json["navigationIntent"]?.stringValue == "follow"
    removed = json["removed"]?.boolValue ?? false
  }

  /// Some reconnect frames omit status. Keep the known transcript only for the same terminal handle.
  public mutating func retainTerminalChats(from previous: SessionTabs) {
    let previousById = Dictionary(previous.tabs.map { ($0.id, $0) }, uniquingKeysWith: { _, newer in newer })
    for index in tabs.indices {
      if let prior = previousById[tabs[index].id] { tabs[index].retainTerminalChat(from: prior) }
    }
  }

  /// The tab an agent's row or notification names. A chat goes by its session, since a reused tab keeps its old id;
  /// a terminal pane by its tab and leaf.
  public func agentTab(sessionId: String?, paneKey: String?) -> SessionTab? {
    let pane = paneKey.flatMap(PaneKey.init)
    if let sessionId = pane?.chatSessionId ?? sessionId, let chat = tabs.first(where: { $0.chatSessionId == sessionId }) {
      return chat
    }
    guard let pane, pane.chatSessionId == nil else { return nil }
    return tabs.first {
      // A desktop from before split panes lists no leaf.
      $0.isTerminal
        ? $0.desktopKey == pane.tabId && ($0.leafId == nil || $0.leafId == pane.leafId) : $0.id == pane.tabId
    }
  }
}

/// Whether and how the desktop can update itself (host-descriptors/host-orca-update-support.ts).
public struct HostUpdateSupport: Sendable, Equatable {
  public var installMode: String
  public var automatic: Bool
  public var reason: String
  public var manualOnly: Bool

  init?(_ json: JSONValue?) {
    guard let mode = json?["installMode"]?.stringValue, let automatic = json?["automatic"]?.boolValue,
      let reason = json?["reason"]?.stringValue
    else {
      return nil
    }
    installMode = mode
    self.automatic = automatic
    self.reason = reason
    manualOnly = json?["manualOnly"]?.boolValue == true
  }
}

/// Whether this app and the desktop understand each other (transport/connection/protocol-compat.ts).
public enum ProtocolCompatibility: Sendable, Equatable {
  /// The protocol this client speaks, and the oldest desktop it can talk to.
  public static let mobileVersion = 3
  public static let minDesktopVersion = 2

  case compatible
  case appTooOld
  case desktopTooOld
}

/// The parts of `status.get` this client reads. Every field is optional on the wire.
public struct HostStatus: Sendable, Equatable {
  public var machineName: String?
  public var appVersion: String?
  public var hostPlatform: String?
  public var hostKind: String?
  /// A marketing name such as "MacBook Pro"; nil from desktops that predate it.
  public var hostModel: String?
  public var capabilities: Set<String>
  public var pairedDeviceId: String?
  /// The desktop has its Floating Workspace turned on (host-status-gates.ts): only an explicit true counts.
  public var floatingWorkspaceEnabled: Bool
  /// How long the host recognises a repeated create, in seconds, 60 at most.
  public var createReplayWindow: Double
  public var protocolVersion: Int?
  public var minCompatibleMobileVersion: Int?
  public var runtimeId: String?
  /// The desktop's own store identity, the same however the phone reaches it.
  public var installationId: String?
  /// This phone was paired with a link for another desktop, so the host leaves every chat out of its tabs.
  public var agentSessionsHidden: Bool
  public var updateSupport: HostUpdateSupport?

  public init(_ json: JSONValue) {
    protocolVersion = json["protocolVersion"]?.intValue
    minCompatibleMobileVersion = json["minCompatibleMobileVersion"]?.intValue
    runtimeId = json["runtimeId"]?.stringValue
    installationId = json["hostDescriptor"]?["installationId"]?.stringValue
    agentSessionsHidden = json["agentSessionsHidden"]?.boolValue == true
    updateSupport = HostUpdateSupport(json["remoteUpdateSupport"])
    machineName = json["machineName"]?.stringValue
    appVersion = json["appVersion"]?.stringValue
    hostPlatform = json["hostPlatform"]?.stringValue
    hostKind = json["hostMachine"]?["kind"]?.stringValue
    hostModel = json["hostMachine"]?["model"]?.stringValue
    pairedDeviceId = json["pairedDeviceId"]?.stringValue
    floatingWorkspaceEnabled = json["floatingWorkspaceEnabled"]?.boolValue == true
    if let policy = json["worktreeCreateIdempotency"] {
      createReplayWindow = min(max(Double(policy["dedupeTtlMs"]?.intValue ?? 0), 0), 60_000) / 1000
    } else {
      createReplayWindow = 60
    }
    // One bad entry drops the whole list, as the official client does: a partial list would
    // silently disable features the host does have.
    let entries = json["capabilities"]?.arrayValue ?? []
    let strings = entries.compactMap(\.stringValue)
    capabilities = strings.count == entries.count ? Set(strings) : []
  }

  public var compatibility: ProtocolCompatibility {
    if ProtocolCompatibility.mobileVersion < minCompatibleMobileVersion ?? 0 { return .appTooOld }
    if protocolVersion ?? 0 < ProtocolCompatibility.minDesktopVersion { return .desktopTooOld }
    return .compatible
  }

  public func supports(_ capability: String) -> Bool {
    capabilities.contains(capability)
  }
}
