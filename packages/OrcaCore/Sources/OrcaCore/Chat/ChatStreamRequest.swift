import Foundation

extension HostCapability {
  static let textAppend = "agent-session.text-append.v1"
  static let toolOutputAppend = "agent-session.tool-output-append.v1"
  static let liveTextViewer = "agent-session.live-text-viewer.v1"
  static let subscribeInstallsHost = "agent-session.subscribe-installs-host.v1"
  static let sessionHold = "agent-session.structured.hold.v1"
}

/// Growing replies arrive as only their new text; this puts the whole text back (agent-session-text-append.ts).
/// It has to forget what the host forgets, so its limits and order are the host's.
struct TextAppendReader {
  private let toolOutput: Bool
  /// Oldest first.
  private var held: [(id: String, text: String)] = []
  private var epoch: String?

  init(toolOutput: Bool) {
    self.toolOutput = toolOutput
  }

  /// The frame with whole items; nil when an append doesn't follow what is held, which only a new stream repairs.
  mutating func read(_ frame: JSONValue) -> JSONValue? {
    switch frame["type"]?.stringValue {
    case "snapshot", "reset":
      held = []
      epoch = frame["page"]?["epoch"]?.stringValue
      for item in frame["page"]?["items"]?.arrayValue ?? [] { hold(item) }
      return frame
    case "batch":
      guard case .object(var fields) = frame, case .object(var batch)? = fields["batch"] else { return frame }
      let next = batch["cursor"]?["epoch"]?.stringValue
      if next != epoch {
        held = []
        epoch = next
      }
      let removed = Set((batch["removedItemIds"]?.arrayValue ?? []).compactMap(\.stringValue))
      held.removeAll { removed.contains($0.id) }
      var items = batch["items"]?.arrayValue ?? []
      var changed = false
      for index in items.indices {
        if case .object(var item) = items[index], let append = item.removeValue(forKey: "textAppend") {
          guard let id = item["itemId"]?.stringValue, let base = held.first(where: { $0.id == id })?.text,
            let from = append["from"]?.intValue, from == base.utf16.count, let text = append["text"]?.stringValue,
            growing(.object(item)) == "", let whole = Self.with(base + text, item)
          else { return nil }
          items[index] = whole
          changed = true
        }
        hold(items[index])
      }
      guard changed else { return frame }
      batch["items"] = .array(items)
      fields["batch"] = .object(batch)
      return .object(fields)
    default:
      return frame
    }
  }

  private mutating func hold(_ item: JSONValue) {
    guard let id = item["itemId"]?.stringValue else { return }
    held.removeAll { $0.id == id }
    let body = item["body"]
    let finished = body?["kind"]?.stringValue == "tool-call"
      ? body?["state"]?.stringValue != "running" : body?["completedAt"] != nil
    guard let text = growing(item), !finished else { return }
    held.append((id, text))
    if held.count > (toolOutput ? 16 : 8) { held.removeFirst() }
  }

  /// The text of a row that can grow: a reply or its reasoning, or a tool call's output.
  private func growing(_ item: JSONValue) -> String? {
    guard item["shortened"] == nil || item["shortened"] == .null || item["shortened"]?.boolValue == false else { return nil }
    let body = item["body"]
    switch body?["kind"]?.stringValue {
    case "tool-call": return toolOutput ? body?["output"]?["head"]?.stringValue : nil
    case "message":
      guard ["assistant", "reasoning"].contains(body?["role"]?.stringValue), let blocks = body?["blocks"]?.arrayValue,
        blocks.count == 1, blocks[0]["type"]?.stringValue == "text"
      else { return nil }
      return blocks[0]["text"]?.stringValue
    default: return nil
    }
  }

  private static func with(_ text: String, _ item: [String: JSONValue]) -> JSONValue? {
    var item = item
    guard case .object(var body)? = item["body"] else { return nil }
    if body["kind"]?.stringValue == "tool-call" {
      guard case .object(var output)? = body["output"] else { return nil }
      output["head"] = .string(text)
      body["output"] = .object(output)
    } else {
      guard case .object(var block)? = body["blocks"]?[0] else { return nil }
      block["text"] = .string(text)
      body["blocks"] = [.object(block)]
    }
    item["body"] = .object(body)
    return .object(item)
  }
}

/// A chat's stream as this phone reads it: growing text as appends, and streamed live only while the chat is on
/// screen. Without the viewer a host sends just its saves, seconds apart.
@MainActor
final class ChatStreamReader {
  private let api: HostAPI
  private let sessionId: String
  private let viewerId = UUID().uuidString.lowercased()
  private let holderId = "mobile-chat:\(UUID().uuidString.lowercased())"
  private var shown = true
  private var seq = 0
  private var appends: TextAppendReader?
  private var streamId: String?
  private var reportsShown = false
  private var held = false
  /// The host couldn't be followed with appends, or refused the request: whole items from now on.
  private var plain = false
  private var fields: [String: JSONValue] = [:]
  private var reportTask: Task<Void, Never>?

  init(api: HostAPI, sessionId: String) {
    self.api = api
    self.sessionId = sessionId
  }

  func open(capabilities: Set<String>) async -> RPCSubscription {
    if !capabilities.contains(HostCapability.subscribeInstallsHost), capabilities.contains(HostCapability.sessionHold) {
      // Refused or not, the transcript still reads: an older host starts the agent on the next send.
      held = (try? await api.connection.request("agentSession.hold", holdParams, timeout: .seconds(15))) != nil
    }
    fields = [:]
    appends = nil
    reportsShown = false
    if !plain {
      if capabilities.contains(HostCapability.textAppend) {
        let toolOutput = capabilities.contains(HostCapability.toolOutputAppend)
        fields["textAppend"] = 1
        if toolOutput { fields["toolOutputAppend"] = 1 }
        appends = TextAppendReader(toolOutput: toolOutput)
      }
      if capabilities.contains(HostCapability.promptSuggestions) { fields["promptSuggestions"] = 1 }
      reportsShown = capabilities.contains(HostCapability.liveTextViewer)
    }
    let subscription = await api.chat(sessionId: sessionId, resumingFrom: nil, capabilities: requested)
    streamId = subscription.requestId
    return subscription
  }

  /// The frame with its text whole; nil when the stream has to be opened again.
  func read(_ frame: JSONValue) -> JSONValue? {
    guard appends != nil else { return frame }
    let whole = appends?.read(frame)
    if whole == nil { plain = true }
    return whole
  }

  /// True when the refusal was about what this stream asked for, so asking for less is worth a try.
  func refused(_ error: RPCError) -> Bool {
    guard error.code == "invalid_argument", !plain, requested != nil else { return false }
    plain = true
    return true
  }

  func setShown(_ next: Bool) {
    guard next != shown else { return }
    shown = next
    seq += 1
    guard reportsShown, let streamId else { return }
    let params: JSONValue = [
      "sessionId": .string(sessionId), "viewerId": .string(viewerId), "shown": .bool(shown), "seq": .number(Double(seq)),
    ]
    let replay = api.chatParams(sessionId: sessionId, resumingFrom: nil, capabilities: requested)
    let connection = api.connection
    reportTask?.cancel()
    reportTask = Task {
      // A reconnect opens the stream again with what it was opened with.
      await connection.updateReplayParams(of: streamId, replay)
      for attempt in 0..<5 {
        if (try? await connection.request("agentSession.liveTextShown", params, timeout: .seconds(10))) != nil { return }
        guard (try? await Task.sleep(for: .seconds(1 << attempt))) != nil else { return }
      }
    }
  }

  func close() {
    reportTask?.cancel()
    streamId = nil
    guard held else { return }
    held = false
    let connection = api.connection
    let params = holdParams
    Task { await connection.notify("agentSession.release", params) }
  }

  private var holdParams: JSONValue { ["sessionId": .string(sessionId), "holderId": .string(holderId)] }

  private var requested: JSONValue? {
    var fields = fields
    if reportsShown {
      fields["liveTextViewer"] = ["id": .string(viewerId), "shown": .bool(shown), "seq": .number(Double(seq))]
    }
    return fields.isEmpty ? nil : .object(fields)
  }
}
