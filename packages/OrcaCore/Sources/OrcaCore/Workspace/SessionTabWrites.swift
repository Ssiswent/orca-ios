import Foundation

extension HostCapability {
  public static let workerKeepOpen = "orchestration.worker-keep-open.v1"
  public static let launchPlacement = "agent.launch.placement.v1"
  public static let launchPlainSessionId = "agent.launch.plain-session-id.v1"
  public static let launchSurface = "agent.launch.surface.v1"
  public static let launchChatOptions = "agent.launch.chat-options.v1"
  public static let phoneAvailability = "agent-session.availability.phone.v1"
  public static let terminalShells = "session-tabs.terminal-shell-choices.v1"
  public static let closeReplay = "session-tabs.close-replay-reason.v1"
  public static let renameChat = "agent-session.rename.phone.v1"
  public static let renameExpectedName = "agent-session.rename.expected-name.v1"
  public static let hardReload = "browser.stop-hard-reload.v1"
  public static let floatingBrowser = "browser.floating-workspace.v1"
}

/// What an existing tab is renamed, and closed as a worker, by.
public enum TabSubject: Sendable, Equatable {
  case terminal(String)
  case chat(sessionId: String)

  public init?(_ tab: SessionTab) {
    switch tab.kind {
    case .terminal(let handle?): self = .terminal(handle)
    case .agentSession(let sessionId, _): self = .chat(sessionId: sessionId)
    default: return nil
    }
  }

  var fields: [String: JSONValue] {
    switch self {
    case .terminal(let handle): ["terminal": .string(handle)]
    case .chat(let sessionId): ["sessionId": .string(sessionId)]
    }
  }
}

/// `terminal` is its handle, when the host already has one.
public struct CreatedTerminalTab: Sendable, Equatable {
  public var id: String?
  public var terminal: String?
}

public struct TabCloseReply: Sendable, Equatable {
  /// False when the host answered but kept the tab.
  public var closed: Bool
  /// The chat's session ended with its tab, so what was typed to it has nowhere to go.
  public var retired: Bool

  init(_ json: JSONValue) {
    closed = json["refused"]?.boolValue != true && json["closed"]?.boolValue != false
    retired = closed && json["closed"]?.boolValue == true && json["retirementConfirmed"]?.boolValue == true
  }
}

/// A temporary worker's tab, which its host closes some time after it finishes (shared/orchestration/workers/worker-auto-close.ts).
public struct WorkerAutoClose: Sendable, Equatable {
  public var kept: Bool
  /// nil while the worker runs, or works again.
  public var closesAt: Date?
  /// The terminal closes along with this worker rather than being one.
  public var isBound: Bool

  public static let keptOpen = WorkerAutoClose(kept: true, closesAt: nil, isBound: false)

  init(kept: Bool, closesAt: Date?, isBound: Bool) {
    self.kept = kept
    self.closesAt = closesAt
    self.isBound = isBound
  }

  init?(_ json: JSONValue) {
    guard let state = json["autoClose"], let kept = state["kept"]?.boolValue else { return nil }
    self.kept = kept
    let text = state["closesAt"]?.stringValue ?? ""
    closesAt = kept
      ? nil
      : (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    isBound = state["boundTo"]?["paneKey"]?.stringValue != nil
  }

  /// m:ss until the host closes it.
  public static func countdown(to date: Date, now: Date) -> String {
    let seconds = max(0, Int(date.timeIntervalSince(now).rounded(.up)))
    return "\(seconds / 60):" + (seconds % 60 < 10 ? "0" : "") + "\(seconds % 60)"
  }

  public var pollInterval: Duration { .seconds(kept ? 60 : 15) }
}

public enum ChatRenameFailure: Error, Sendable, Equatable {
  case empty, changedElsewhere, notConfirmed
  /// The host's words.
  case refused(String)
}

/// A chat's name as the host stores it (agent-session-name.ts): one line, no control characters, at most 200.
public func normalizedChatName(_ text: String) -> String? {
  let joiners: Set<Unicode.Scalar> = ["\u{200C}", "\u{200D}"]
  var name = String.UnicodeScalarView()
  for scalar in text.unicodeScalars {
    let category = scalar.properties.generalCategory
    let breaks = category == .control || (category == .format && !joiners.contains(scalar)) || scalar.properties.isWhitespace
    if !breaks {
      name.append(scalar)
    } else if let last = name.last, last != " " {
      name.append(" ")
    }
  }
  let line = String(name).trimmingCharacters(in: .whitespaces)
  let cut = String(line.prefix(200)).trimmingCharacters(in: .whitespaces)
  return cut.isEmpty ? nil : cut
}

/// The shells a Windows host starts a terminal in, by the name it is asked for.
public enum WindowsShell: String, Sendable, CaseIterable {
  case powerShell = "powershell.exe"
  case cmd = "cmd.exe"
  case gitBash = "git-bash"
  case wsl = "wsl.exe"
}

extension HostAPI {
  /// Tells the desktop this workspace was opened. False when it runs without a window and can't wake the
  /// workspace's sleeping agents.
  @discardableResult
  public func activate(worktree selector: String) async -> Bool {
    let reply = try? await connection.request(
      "worktree.activate", ["worktree": .string(selector), "notifyClients": false, "navigation": "caller"])
    return reply?["sleepingAgentWake"]?.stringValue != "unsupported-headless"
  }

  /// Opens a tab here only: other phones and the desktop stay where they are. The answer is the list as it now is,
  /// and for a tab whose terminal hasn't started, this starts it.
  @discardableResult
  public func activateTab(_ tabId: String, leaf: String? = nil, worktree selector: String) async -> SessionTabs? {
    var params: [String: JSONValue] = [
      "worktree": .string(selector), "tabId": .string(tabId), "notifyClients": false, "navigation": "caller", "intent": "user",
    ]
    if let leaf { params["leafId"] = .string(leaf) }
    guard let reply = try? await connection.request("session.tabs.activate", .object(params)), reply["tabs"]?.arrayValue != nil
    else { return nil }
    return SessionTabs(reply)
  }

  public func listTabs(worktree selector: String) async throws -> SessionTabs {
    SessionTabs(try await connection.request("session.tabs.list", ["worktree": .string(selector)]))
  }

  /// Closes a tab. `terminal`: only while it still holds this one, on hosts with `terminalToChat`. `replay`: an
  /// earlier close of it got no answer, on hosts with `closeReplay`.
  @discardableResult
  public func closeTab(_ tabId: String, worktree selector: String, terminal: String? = nil, replay: Bool = false) async throws
    -> TabCloseReply
  {
    var params: [String: JSONValue] = [
      "worktree": .string(selector), "tabId": .string(tabId), "reason": replay ? "replay" : "user",
    ]
    if let terminal { params["terminal"] = .string(terminal) }
    return TabCloseReply(try await connection.request("session.tabs.close", .object(params)))
  }

  /// A plain terminal beside the shown tab; `running` is typed once its shell is ready.
  @discardableResult
  public func createTerminalTab(
    worktree selector: String, running command: String? = nil, agent: String? = nil, shell: String? = nil, after tabId: String? = nil
  ) async throws -> CreatedTerminalTab {
    var params: [String: JSONValue] = [
      "worktree": .string(selector), "clientMutationId": .string("mobile-create:\(UUID().uuidString.lowercased())"),
      "activate": false, "select": true, "navigation": "caller",
    ]
    if let command {
      params["command"] = .string(command)
      params["startupCommandDelivery"] = "shell-ready"
    }
    // Only for a host too old to launch an agent any other way.
    if let agent { params["agent"] = .string(agent) }
    if let shell { params["shell"] = .string(shell) }
    if let tabId { params["afterTabId"] = .string(tabId) }
    let reply = try await connection.request("session.tabs.createTerminal", .object(params))
    return CreatedTerminalTab(
      id: reply["tab"]?["id"]?.stringValue ?? reply["id"]?.stringValue, terminal: reply["tab"]?["terminal"]?.stringValue)
  }

  /// A browser tab (`browser.tabCreate`); answers with its page. No `profileId` lets the host pick by desktop's rule.
  /// `pageId` is what the phone calls the page until then; older hosts ignore it.
  public func createBrowserTab(worktree selector: String, url: String, pageId: String, profileId: String? = nil) async throws
    -> String?
  {
    var params: [String: JSONValue] = [
      "worktree": .string(selector), "url": .string(url), "page": .string(pageId), "activate": true,
      "waitForRegistration": true,
    ]
    if let profileId { params["profileId"] = .string(profileId) }
    return try await connection.request("browser.tabCreate", .object(params), timeout: .seconds(30))["browserPageId"]?.stringValue
  }

  /// Loads the page again without its cache, on hosts with `hardReload`.
  public func hardReload(page: String, worktree selector: String) async throws {
    _ = try await connection.request(
      "browser.reload", ["worktree": .string(selector), "page": .string(page), "ignoreCache": true], timeout: .seconds(15))
  }

  /// The shells a Windows host would start here, its default first; empty anywhere else.
  public func terminalShells(worktree selector: String) async -> [WindowsShell] {
    let reply = try? await connection.request("session.tabs.terminalShellChoices", ["worktree": .string(selector)])
    return (reply?["shells"]?.arrayValue ?? []).compactMap { $0.stringValue.flatMap(WindowsShell.init) }
  }

  // MARK: Rename

  /// A blank title gives the terminal its own back. Sending the same title again settles a lost answer.
  public func renameTab(terminal handle: String, to title: String) async throws {
    let params: JSONValue = ["terminal": .string(handle), "title": .string(title)]
    do {
      _ = try await connection.request("terminal.rename", params)
    } catch is ConnectionError {
      _ = try await connection.request("terminal.rename", params)
    }
  }

  /// Renames a chat. After a lost answer it is only renamed again if nobody else has since: `status` is the chat as
  /// it was when the user began typing.
  public func renameTab(chat sessionId: String, to name: String, was status: ChatStatus?, capabilities: Set<String>, worktree selector: String)
    async throws
  {
    var params: [String: JSONValue] = ["sessionId": .string(sessionId), "name": .string(name)]
    do {
      _ = try Self.renameReply(await connection.request("agentSession.rename", .object(params), timeout: .seconds(15)))
      return
    } catch is ConnectionError {}
    guard capabilities.contains(HostCapability.renameExpectedName) else {
      let listed = try await listTabs(worktree: selector).tabs.first { $0.chatSessionId == sessionId }
      guard listed?.title == name else { throw ChatRenameFailure.notConfirmed }
      return
    }
    params["expectedName"] = status.map { $0.conversationName.map(JSONValue.string) ?? .null } ?? .string(name)
    if let status {
      if status.reportsNameSource { params["expectedNameSource"] = status.conversationNameSource.map(JSONValue.string) ?? .null }
    } else {
      params["expectedNameSource"] = "user"
    }
    let applied = try Self.renameReply(await connection.request("agentSession.rename", .object(params), timeout: .seconds(15)))
    if !applied { throw status == nil ? ChatRenameFailure.notConfirmed : .changedElsewhere }
  }

  private static func renameReply(_ json: JSONValue) throws -> Bool {
    guard json["ok"]?.boolValue != false else {
      throw ChatRenameFailure.refused(json["refusal"]?["message"]?.stringValue ?? "")
    }
    return (json["value"] ?? json)["applied"]?.boolValue != false
  }

  // MARK: Workers

  /// nil when nothing closes the tab, or the host couldn't be asked.
  public func workerAutoClose(_ subject: TabSubject) async -> WorkerAutoClose? {
    let reply = try? await connection.request("orchestration.workerAutoClose", .object(subject.fields), timeout: .seconds(5))
    return reply.flatMap(WorkerAutoClose.init)
  }

  @discardableResult
  public func keepWorkerOpen(_ subject: TabSubject, _ keep: Bool) async throws -> WorkerAutoClose? {
    let params = subject.fields.merging(["keep": .bool(keep)]) { $1 }
    return WorkerAutoClose(try await connection.request("orchestration.workerKeepOpen", .object(params), timeout: .seconds(5)))
  }
}
