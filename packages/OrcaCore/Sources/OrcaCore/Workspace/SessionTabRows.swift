import CryptoKit
import Foundation

/// The desktop's name for one agent's place: `<tab>:<leaf>` (shared/panes/pane-key.ts).
public struct PaneKey: Sendable, Equatable {
  public var tabId: String
  public var leafId: String

  private static let chatPrefix = "structured-agent-session-"

  public init?(_ text: String) {
    guard let separator = text.lastIndex(of: ":"), separator != text.startIndex else { return nil }
    tabId = String(text[..<separator])
    leafId = String(text[text.index(after: separator)...])
    guard !leafId.isEmpty else { return nil }
  }

  /// The chat the pane stands for.
  public var chatSessionId: String? {
    guard tabId.hasPrefix(Self.chatPrefix), tabId.count > Self.chatPrefix.count else { return nil }
    return String(tabId.dropFirst(Self.chatPrefix.count))
  }

  /// A chat has no pane; the host derives a leaf from its session id (structured-session-pane-key.ts).
  static func chat(_ sessionId: String) -> String {
    let hash = SHA256.hash(data: Data(sessionId.utf8)).map { String(format: "%02x", $0) }.joined()
    func part(_ range: Range<Int>) -> Substring {
      hash[hash.index(hash.startIndex, offsetBy: range.lowerBound)..<hash.index(hash.startIndex, offsetBy: range.upperBound)]
    }
    return "\(chatPrefix)\(sessionId):\(part(0..<8))-\(part(8..<12))-4\(part(13..<16))-a\(part(17..<20))-\(part(20..<32))"
  }
}

extension SessionTab {
  public var chatSessionId: String? {
    if case .agentSession(let id, _) = kind { return id }
    return nil
  }

  var isTerminal: Bool {
    if case .terminal = kind { return true }
    return false
  }

  public var isDocument: Bool {
    switch kind {
    case .file, .markdown: true
    default: false
    }
  }

  /// The desktop tab this is, or sits in: the phone lists each pane of a split on its own.
  public var desktopKey: String { isTerminal ? parentTabId ?? id : id }

  /// How the desktop's Agents list names this tab's agent; nil when it can't hold one.
  public var paneKey: String? {
    if let chatSessionId { return PaneKey.chat(chatSessionId) }
    guard isTerminal, let leafId else { return nil }
    return "\(desktopKey):\(leafId)"
  }

  /// Still its agent's tab, not the shell the agent returned to, which keeps the finished status.
  public var holdsAgent: Bool {
    if chatSessionId != nil { return true }
    guard isTerminal else { return false }
    if status?.state == "done", Self.isShell(title) || title.range(of: #"^\s*claude agents\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
      return false
    }
    return agentId != nil
  }

  /// The agent whose mark the tab wears.
  public var agentId: String? {
    if case .agentSession(_, let agent) = kind { return agent }
    guard isTerminal else { return nil }
    if let type = status?.agentType, !type.isEmpty, type != "unknown" { return type }
    return launchAgent
  }

  static func isShell(_ title: String) -> Bool {
    let name = title.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")).lowercased()
      .split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
    let bare = name.replacingOccurrences(of: #"\.(?:exe|cmd|bat|ps1)$"#, with: "", options: .regularExpression)
    return ["bash", "zsh", "sh", "fish", "dash", "ksh", "nu", "xonsh", "elvish", "tcsh", "csh", "pwsh", "powershell", "cmd", "wsl"]
      .contains(bare.hasPrefix("-") ? String(bare.dropFirst()) : bare)
  }

  /// The title without the status glyph an agent's CLI puts before it, empty when that was all of it.
  public var plainTitle: String {
    let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard isTerminal, holdsAgent else { return text }
    return text.replacingOccurrences(of: #"^(?:[✳✦⏲◇✋▲⠀-⣿◐-◓]+|[.*]\s)\s*"#, with: "", options: .regularExpression)
  }

  /// A path reads from its end. A page title that only contains a slash keeps its head.
  public var titleIsPath: Bool {
    guard title.contains(where: { $0 == "/" || $0 == "\\" }) else { return false }
    return title.range(of: #"^(~|\.{0,2}[\\/]|[A-Za-z]:\\)"#, options: .regularExpression) != nil
      || !title.contains(where: \.isWhitespace)
  }

  public func state(now: Double) -> AgentListState? { status?.listedState(now: now) }

  /// When its agent entered that state, epoch milliseconds.
  public var stateAt: Double? { status?.listedAt }

  public enum Stop: Sendable, Equatable { case working, waiting }

  /// What closing the tab would cut short, which asks first.
  public func stop(now: Double) -> Stop? {
    switch state(now: now)?.group {
    case .working: .working
    case .needsYou: .waiting
    default: nil
    }
  }

  /// What its agent waits on, when the host said (mobile-session-tab-rows.ts mobileAgentAskLine).
  public func ask(now: Double) -> TabAsk? {
    isTerminal ? status?.ask(now: now) : nil
  }
}

/// A waiting agent's question, or the tool it needs allowed.
public enum TabAsk: Sendable, Equatable {
  case question(String)
  case allow(tool: String, detail: String)

  init?(prompt: String?, agent: Worktree.Agent, state: AgentListState) {
    let json = prompt.flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
    let input = AgentRowText.oneLine(agent.toolInput ?? "")
    if let question = json?["questions"]?[0]?["question"]?.stringValue, !question.isEmpty {
      self = .question(AgentRowText.oneLine(question))
    } else if let tool = json?["approval"]?["tool"]?.stringValue, !tool.isEmpty {
      let summary = json?["approval"]?["summary"]?.stringValue ?? ""
      self = .allow(tool: tool, detail: summary.isEmpty ? input : AgentRowText.oneLine(summary))
    } else {
      let tool = agent.toolName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let asks = AgentAsk.questionTools.contains(tool.lowercased()) || tool.lowercased() == "ask"
      guard !tool.isEmpty, !asks, state == .blocked || state == .permission else { return nil }
      self = .allow(tool: tool, detail: input)
    }
  }
}

/// One desktop tab in the phone's list: a lone tab, or a split with the panes the phone lists one by one.
public struct SessionTabEntry: Sendable, Equatable, Identifiable {
  public enum Group: Sendable, CaseIterable { case needsYou, working, other }

  public var id: String { panes[0].desktopKey }
  public var panes: [SessionTab]
  /// The most urgent pane's.
  public var state: AgentListState?

  public var unread: Bool { panes.contains(where: \.unread) }
  public var group: Group {
    switch state?.group {
    case .needsYou: .needsYou
    case .working: .working
    default: .other
    }
  }

  /// The pane a split opens on: the desktop's active one, else its focused leaf, else the first.
  public var defaultPane: SessionTab {
    panes.first(where: \.isActive) ?? panes.first(where: \.isFocusedLeaf) ?? panes[0]
  }

  static let dayMilliseconds = 86_400_000.0

  /// A finished agent nobody touched for a day.
  func isOlder(now: Double, shown tabId: String?) -> Bool {
    guard panes.count == 1, let tab = panes.first, tab.id != tabId, !tab.unread, tab.holdsAgent,
      state == .done || state == .idle, let at = tab.stateAt
    else { return false }
    return now - at >= Self.dayMilliseconds
  }
}

/// The rules the tabs sheet, the strip and the menus share (mobile-session-tab-rows.ts, mobile-tab-close-selection.ts).
extension Array where Element == SessionTab {
  /// Tabs as the desktop counts them, each split at its first pane's place.
  public func entries(now: Double) -> [SessionTabEntry] {
    var order: [String] = []
    var panes: [String: [SessionTab]] = [:]
    for tab in self {
      if panes[tab.desktopKey] == nil { order.append(tab.desktopKey) }
      panes[tab.desktopKey, default: []].append(tab)
    }
    return order.compactMap { key in
      panes[key].map { panes in
        SessionTabEntry(panes: panes, state: panes.compactMap { $0.state(now: now) }.min { $0.rank < $1.rank })
      }
    }
  }

  /// Entries that fold away, once there are enough tabs to need it.
  public func older(now: Double, shown tabId: String?) -> Set<String> {
    let entries = entries(now: now)
    guard entries.count >= 10 else { return [] }
    return Set(entries.filter { $0.isOlder(now: now, shown: tabId) }.map(\.id))
  }

  /// Agent tabs that finished and were read: not pinned, not the open tab.
  public func finished(now: Double, shown tabId: String?) -> [SessionTab] {
    filter { $0.state(now: now) == .done && !$0.unread && $0.id != tabId && !$0.isPinned && $0.holdsAgent }
  }

  /// What "Close other tabs" closes: nothing pinned or unsaved, and none of the anchor's own panes.
  public func closableOthers(than tabId: String) -> [SessionTab] {
    guard let anchor = first(where: { $0.id == tabId }) else { return [] }
    return filter { $0.desktopKey != anchor.desktopKey && !$0.isDirty && !$0.isPinned }
  }

  public var desktopCount: Int { Set(map(\.desktopKey)).count }

  /// The tab a swipe lands on, wrapping at both ends. A split is one stop, on the pane last open in it;
  /// `lastPane` (by desktop tab) is kept here.
  public func neighbor(of tabId: String?, step: Int, lastPane: inout [String: String]) -> SessionTab? {
    let entries = entries(now: 0)
    let splits = Set(entries.filter { $0.panes.count > 1 }.map(\.id))
    lastPane = lastPane.filter { splits.contains($0.key) }
    guard let tabId, let index = entries.firstIndex(where: { $0.panes.contains { $0.id == tabId } }) else { return nil }
    if splits.contains(entries[index].id) { lastPane[entries[index].id] = tabId }
    guard entries.count > 1 else { return nil }
    let entry = entries[(index + step + entries.count) % entries.count]
    return entry.panes.first { $0.id == lastPane[entry.id] } ?? entry.defaultPane
  }
}

/// Another workspace on this computer, as the tabs sheet lists it.
public struct OtherWorkspace: Sendable, Equatable, Identifiable {
  public var id: String
  public var name: String
  public var needsYou: Int
  /// The agent that started waiting last; a tap lands on it.
  public var waiting: Worktree.Agent?
  public var activityAt: Double?

  /// The three to show: any with an agent waiting first, then the most recently active.
  public static func rows(_ worktrees: [Worktree], current: String, now: Double) -> [OtherWorkspace] {
    let rows = worktrees.filter { $0.id != current && !$0.isArchived && $0.hostId?.hasPrefix("runtime:") != true }.map { worktree in
      let waiting = worktree.agents.filter { $0.listedState(now: now).group == .needsYou }
      return OtherWorkspace(
        id: worktree.id, name: worktree.displayName.isEmpty ? worktree.repo : worktree.displayName, needsYou: waiting.count,
        waiting: waiting.max { ($0.stateStartedAt ?? 0) < ($1.stateStartedAt ?? 0) },
        activityAt: worktree.lastActivityAt.flatMap { $0 > 0 ? $0 : nil })
    }
    let sorted = rows.sorted {
      ($0.needsYou > 0) != ($1.needsYou > 0) ? $0.needsYou > 0 : ($0.activityAt ?? 0) > ($1.activityAt ?? 0)
    }
    return Array(sorted.prefix(3))
  }
}

extension Worktree.Agent {
  /// What it waits on, as a tab's row says it.
  public func ask(now: Double) -> TabAsk? {
    let state = listedState(now: now)
    return state.group == .needsYou ? TabAsk(prompt: interactivePrompt, agent: self, state: state) : nil
  }
}
