import Foundation

extension HostCapability {
  public static let terminalQueryReply = "terminal.query-reply-input.v1"
  /// The host orders sends by a sequence number, so several can be in flight.
  public static let terminalOrderedInput = "terminal.ordered-input.v1"
  /// The host understands the emulator's OSC 7501 answers.
  public static let terminalProgramStatus = "terminal.program-status.v1"
}

/// Where a screen stopped on a credited stream, so the next subscribe brings only what it missed.
public struct TerminalResumePosition: Sendable, Equatable {
  public let streamToken: String
  /// UTF-16 code units of output applied since that stream's snapshot.
  public let units: Int
}

/// Who decides the PTY's size: `phone` is only ever observed, never requested.
public enum TerminalDisplayMode: String, Sendable, Equatable {
  case auto
  case phone
  case desktop
}

public struct TerminalViewport: Sendable, Equatable {
  public var cols: Int
  public var rows: Int

  public init(cols: Int, rows: Int) {
    self.cols = cols
    self.rows = rows
  }

  var json: JSONValue {
    ["cols": .number(Double(cols)), "rows": .number(Double(rows))]
  }
}

extension HostAPI {
  /// The stream ends with `ConnectionError.interrupted` on a drop: what the next subscribe asks for depends
  /// on how much of this one was shown.
  func terminal(_ params: JSONValue, handle: String) async -> RPCBinarySubscription {
    await connection.subscribeWithBinary(
      "terminal.subscribe", params,
      release: .requestKeyed(method: "terminal.unsubscribe") { [clientId] openerId in
        ["subscriptionId": .string("\(handle):\(clientId)"), "client": ["id": .string(clientId)], "requestId": .string(openerId)]
      }, replays: false)
  }

  /// `openedByUser` clears a desktop's hold on the size without overriding a mode it pinned.
  func terminalSubscribeParams(
    handle: String, viewport: TerminalViewport, resume: TerminalResumePosition? = nil, openedByUser: Bool = false
  ) -> JSONValue {
    var params: [String: JSONValue] = [
      "terminal": .string(handle),
      "client": client,
      // Sent so the host fits the PTY before it serialises the snapshot.
      "viewport": viewport.json,
      "capabilities": ["terminalBinaryStream": 1, "outputAck": 1],
    ]
    if let resume {
      params["resume"] = ["streamToken": .string(resume.streamToken), "units": .number(Double(resume.units))]
    }
    if openedByUser {
      params["intent"] = "user"
    }
    return .object(params)
  }

  /// `updated`: the host took the size in place. `applied`: the PTY has it now.
  func updateTerminalViewport(handle: String, viewport: TerminalViewport, claim: Bool = false) async throws -> (updated: Bool, applied: Bool) {
    var params: [String: JSONValue] = ["terminal": .string(handle), "client": client, "viewport": viewport.json]
    if claim {
      params["claim"] = true
    }
    let reply = try await connection.requestIfConnected("terminal.updateViewport", .object(params))
    return (reply["updated"]?.boolValue == true, reply["applied"]?.boolValue == true)
  }

  /// Credit for output this client has taken, without which the host stops sending.
  func ackTerminalOutput(streamToken: String, units: Int) async {
    await connection.notify("terminal.ackOutput", ["streamToken": .string(streamToken), "units": .number(Double(units))])
  }

  /// Nil when the host does not order this client's input.
  func openTerminalInputSession(handle: String) async throws -> String? {
    try await connection.requestIfConnected("terminal.openInputSession", ["terminal": .string(handle), "client": client])["inputSessionId"]?
      .stringValue
  }

  /// Whether the PTY took the text. Raw keystrokes, escape sequences included.
  func sendTerminalInput(_ text: String, handle: String, sequence: (sessionId: String, seq: Int)? = nil) async throws -> Bool {
    var params: [String: JSONValue] = ["terminal": .string(handle), "text": .string(text), "enter": false, "client": client]
    if let sequence {
      params["inputSequence"] = ["sessionId": .string(sequence.sessionId), "seq": .number(Double(sequence.seq))]
    }
    let reply = try await connection.requestIfConnected("terminal.send", .object(params))
    return reply["send"]?["accepted"]?.boolValue == true
  }

  /// What the emulator produced on its own to answer a program, which the host orders apart from typing.
  func sendTerminalQueryReply(_ text: String, handle: String) async {
    _ = try? await connection.requestIfConnected(
      "terminal.send",
      ["terminal": .string(handle), "text": .string(text), "enter": false, "client": client, "inputKind": "query-reply"])
  }

  /// `auto` lets the phone size the PTY while it watches; `desktop` only looks. The new size arrives on the stream.
  func setTerminalDisplayMode(_ mode: TerminalDisplayMode, handle: String, viewport: TerminalViewport) async throws {
    var params: [String: JSONValue] = ["terminal": .string(handle), "mode": .string(mode.rawValue), "client": client]
    if mode == .auto {
      params["viewport"] = viewport.json
    }
    _ = try await connection.requestIfConnected("terminal.setDisplayMode", .object(params))
  }

  func clearTerminalBuffer(handle: String) async throws -> Bool {
    try await connection.requestIfConnected("terminal.clearBuffer", ["terminal": .string(handle)])["clear"]?["cleared"]?.boolValue == true
  }

  /// Puts text at a terminal's prompt without pressing Enter. False when another client holds the keyboard.
  public func typeIntoTerminal(_ text: String, handle: String) async throws -> Bool {
    try await sendTerminalInput(text, handle: handle)
  }

  /// A blank title gives the terminal its own name back.
  public func renameTerminal(handle: String, title: String) async throws {
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    _ = try await connection.request("terminal.rename", ["terminal": .string(handle), "title": title.isEmpty ? .null : .string(title)])
  }

  /// The agent each live terminal says it runs, by handle; empty values for shells.
  public func terminalAgentIdentities(worktree selector: String) async throws -> [String: String] {
    let reply = try await connection.request("terminal.list", ["worktree": .string(selector)])
    var identities: [String: String] = [:]
    for row in reply["terminals"]?.arrayValue ?? [] {
      if let handle = row["handle"]?.stringValue {
        identities[handle] = row["agentIdentity"]?.stringValue ?? ""
      }
    }
    return identities
  }
}
