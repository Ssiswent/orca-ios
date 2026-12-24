import Foundation

/// Where an agent's conversation is looked at.
public enum ChatPlace: Sendable {
  case chat(worktreeId: String, sessionId: String)
  case terminal(worktreeId: String, paneKey: String)
  /// A group member answers in its group, never in a tab.
  case room(BotGroup, threadId: String?)
}

public struct ChatOpenFailure: Error, Sendable, Equatable {
  public enum Reason: Sendable, Equatable {
    case gone, unknown, unsupported, unreachable
    /// Its workspace is gone, or the whole project with it.
    case worktreeRemoved, folderRemoved, projectRemoved
  }

  public var reason: Reason
  /// It was a terminal that is gone, not a chat.
  public var wasTerminal = false

  public init(_ reason: Reason, wasTerminal: Bool = false) {
    self.reason = reason
    self.wasTerminal = wasTerminal
  }

  init(code: String?, details: JSONValue? = nil) {
    reason =
      switch code {
      case "invalid_argument", "method_not_found", "forbidden", "structured_agent_session_unsupported", "runtime_compat_block":
        .unsupported
      case "agent_session_workspace_removed":
        switch details?["workspaceKind"]?.stringValue {
        case "project": .projectRemoved
        case "folder": .folderRemoved
        default: .worktreeRemoved
        }
      case "agent_session_identity_required": .gone
      default: .unreachable
      }
  }

  init(_ error: any Error) {
    if let failure = error as? ChatOpenFailure {
      self = failure
    } else if let error = error as? RPCError {
      self.init(code: error.code, details: error.data)
    } else {
      self.init(.unreachable)
    }
  }
}

extension AgentMail.Sender {
  /// Orca can be asked where it runs (agentMessageSenderCanOpen); a dispatch names no one place.
  public var canOpen: Bool {
    !address.isEmpty && !address.hasPrefix("dispatch:")
      && !(address.hasPrefix("run:") && sessionId == nil && terminal == nil)
  }
}

extension HostAPI {
  private static let openTimeout = Duration.seconds(5)

  /// Finds a chat wherever it is on the host, and brings its tab back (open-structured-agent-session.ts).
  public func openChat(_ sessionId: String) async throws(ChatOpenFailure) -> ChatPlace {
    if Self.isGroupMember(sessionId) { return try await openRoom(of: sessionId) }
    do {
      guard let place = try await locate("orchestration.partyLocation", address: AgentMail.sessionPrefix + sessionId, messageIds: [])
      else { throw ChatOpenFailure(.unknown) }
      return place
    } catch {
      let failure = ChatOpenFailure(error)
      // A host too old to say where it is can still bring it back.
      guard failure.reason == .unsupported else { throw failure }
    }
    return try await revealChat(sessionId)
  }

  /// Opens whoever sent a message between agents. `messageIds` help the host tell apart runs that reused an address.
  public func openSender(_ sender: AgentMail.Sender, messageIds: [String] = []) async throws(ChatOpenFailure) -> ChatPlace {
    let ids = Array(messageIds.prefix(50))
    var refusal: ChatOpenFailure?
    for method in ["orchestration.partyOpen", "orchestration.partyLocation"] {
      do {
        guard let place = try await locate(method, address: sender.address, messageIds: ids) else { throw ChatOpenFailure(.unknown) }
        return place
      } catch let error as RPCError where error.code == "method_not_found" || error.code == "forbidden" {
        refusal = ChatOpenFailure(error)
      } catch {
        throw ChatOpenFailure(error)
      }
    }
    // An older host: what the message itself says about its sender.
    if let sessionId = sender.sessionId { return try await openChat(sessionId) }
    if let terminal = sender.terminal, !terminal.hasPrefix("dispatch:"), !terminal.hasPrefix("run:") {
      return try await openTerminal(terminal)
    }
    throw refusal ?? ChatOpenFailure(.unknown)
  }

  private func locate(_ method: String, address: String, messageIds: [String]) async throws -> ChatPlace? {
    var params: [String: JSONValue] = ["address": .string(address)]
    if !messageIds.isEmpty { params["messageIds"] = .array(messageIds.map(JSONValue.string)) }
    let reply = try await connection.request(method, .object(params), timeout: Self.openTimeout)
    let location = reply["location"]
    switch location?["kind"]?.stringValue {
    case "chat":
      guard let sessionId = location?["sessionId"]?.stringValue else { return nil }
      return Self.isGroupMember(sessionId) ? try await openRoom(of: sessionId) : try await revealChat(sessionId)
    case "terminal":
      guard let handle = location?["handle"]?.stringValue else { return nil }
      return try await openTerminal(handle)
    case nil:
      let lost = reply["lost"]?.stringValue
      if lost != nil { throw ChatOpenFailure(.gone, wasTerminal: lost == "terminal") }
      return nil
    default: throw ChatOpenFailure(.unsupported)
    }
  }

  private static func isGroupMember(_ sessionId: String) -> Bool { sessionId.hasPrefix("bot-group-member-") }

  private func openRoom(of sessionId: String) async throws(ChatOpenFailure) -> ChatPlace {
    do {
      guard let room = try await groupRoom(ofSession: sessionId) else { throw ChatOpenFailure(.gone) }
      return .room(room.group, threadId: room.threadId)
    } catch {
      throw ChatOpenFailure(error)
    }
  }

  /// Brings a chat's tab back. `link` is the thread a bot link named, which the host checks still leads to this chat.
  @discardableResult
  public func revealChat(_ sessionId: String, link: JSONValue? = nil) async throws(ChatOpenFailure) -> ChatPlace {
    do {
      var params: [String: JSONValue] = ["sessionId": .string(sessionId), "navigation": "caller"]
      if let link { params["botLinkTarget"] = link }
      let reply = try await connection.request("agentSession.reveal", .object(params), timeout: .seconds(15))
      guard reply["ok"]?.boolValue == true, let worktreeId = reply["workspaceId"]?.stringValue else {
        throw ChatOpenFailure(code: reply["refusal"]?["code"]?.stringValue, details: reply["refusal"]?["details"])
      }
      return .chat(worktreeId: worktreeId, sessionId: reply["sessionId"]?.stringValue ?? sessionId)
    } catch {
      throw ChatOpenFailure(error)
    }
  }

  private func openTerminal(_ handle: String) async throws(ChatOpenFailure) -> ChatPlace {
    do {
      let reply = try await connection.request(
        "terminal.focus", ["terminal": .string(handle), "navigation": "caller"], timeout: Self.openTimeout)
      guard let worktreeId = reply["focus"]?["worktreeId"]?.stringValue else { throw ChatOpenFailure(.unreachable) }
      let tabs = SessionTabs(
        try await connection.request("session.tabs.list", ["worktree": .string("id:" + worktreeId)], timeout: Self.openTimeout))
      guard let tab = tabs.tabs.first(where: { $0.terminalHandle == handle }), let leaf = tab.leafId else {
        throw ChatOpenFailure(.unreachable)
      }
      return .terminal(worktreeId: worktreeId, paneKey: "\(tab.parentTabId ?? tab.id):\(leaf)")
    } catch let error as RPCError
      where ["terminal_exited", "terminal_gone", "terminal_handle_stale", "terminal_not_found"].contains(error.code)
    {
      throw ChatOpenFailure(.gone, wasTerminal: true)
    } catch {
      throw ChatOpenFailure(error)
    }
  }
}
