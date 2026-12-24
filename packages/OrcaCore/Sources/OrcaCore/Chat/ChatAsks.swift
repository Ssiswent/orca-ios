import Foundation

/// A worker's permission request, sent to the chat that dispatched it (`orchestration.workerApprovalsSubscribe`).
public struct WorkerApproval: Sendable, Equatable, Identifiable {
  public enum Decision: String, Sendable { case allow, allowForSession, deny }

  public var id: String
  public var dispatchId: String
  /// One worker, however many of its helpers ask.
  public var workerKey: String
  public var worker: String
  public var title: String
  public var tool: String?
  public var detail: String?
  public var reason: String?
  public var decisions: [Decision]
  /// When the worker's agent decides by itself.
  public var expiresAt: Date?

  /// Nil for one that is closed, or that Orca can't answer: it would hold the card before the ones behind it.
  init?(_ entry: JSONValue) {
    guard let approval = entry["approval"], approval["state"] == "open", let id = approval["approvalId"]?.stringValue,
      let dispatchId = approval["worker"]?["dispatchId"]?.stringValue
    else { return nil }
    let actions = (approval["allowedActions"]?.arrayValue ?? []).compactMap(\.stringValue)
    decisions = []
    if actions.contains("allow") { decisions.append(.allow) }
    if approval["allowForSession"]?.boolValue == true { decisions.append(.allowForSession) }
    if actions.contains("deny") { decisions.append(.deny) }
    guard !actions.isEmpty, !decisions.isEmpty else { return nil }
    self.id = id
    self.dispatchId = dispatchId
    worker = entry["worker"]?["label"]?.stringValue ?? ""
    workerKey = entry["worker"]?["partyKey"]?.stringValue ?? dispatchId
    let summary = approval["summary"]
    title = summary?["title"]?.stringValue ?? ""
    let named = summary?["tool"]?.stringValue?.trimmingCharacters(in: .whitespaces)
    tool = named?.isEmpty == false ? named : nil
    detail = summary?["detail"]?.stringValue
    reason = summary?["reason"]?.stringValue
    expiresAt = approval["expiresAt"]?.stringValue.flatMap(Self.date)
  }

  /// The agent's own closing report can lag its countdown.
  static let grace: TimeInterval = 15
  func hasLapsed(at now: Date) -> Bool { expiresAt.map { $0.addingTimeInterval(Self.grace) <= now } ?? false }

  static func date(_ text: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: text) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: text)
  }
}

/// An agent on a paired server wanting to message a bot here (`pairedServerAsks.*`).
public struct PairedServerAsk: Sendable, Equatable, Identifiable {
  public var id: String
  /// The server's name in this computer's own list.
  public var server: String?
  public var bot: String
  public var chatSessionId: String?
  public var from: String
  /// The message, from an older host that asks once per message.
  public var words: String
  /// One question for the whole server, without any of its words.
  public var isServerAccess: Bool

  init?(_ json: JSONValue) {
    guard let id = json["messageId"]?.stringValue else { return nil }
    self.id = id
    server = json["serverName"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    bot = json["botName"]?.stringValue ?? json["botId"]?.stringValue ?? ""
    chatSessionId = json["botChatSessionId"]?.stringValue
    let sender = json["from"]?["sender"]
    from = sender?["bot"]?["name"]?.stringValue ?? sender?["name"]?.stringValue ?? json["from"]?["label"]?.stringValue ?? ""
    words = [json["subject"]?.stringValue, json["body"]?.stringValue].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    isServerAccess = json["kind"] == "server_access"
  }
}

/// A worker this chat dispatched, as its computer lists the current ones (`orchestration.workerDockSubscribe`).
public struct DockWorker: Sendable, Equatable, Identifiable {
  public var id: String
  public var dispatchId: String
  public var name: String
  public var agent: String?
  /// starting, running, waiting, saving, failed, unexpected, stopping, unavailable, needs-you, idle, coordinator.
  public var state: String
  public var startedAt: Date?
  public var reason: String?
  public var note: String?
  var isSettled: Bool

  /// Failed for good; an unexpected exit whose work is still open hasn't settled.
  public var hasFailed: Bool { state == "failed" || (state == "unexpected" && isSettled) }
  public var needsYou: Bool { !hasFailed && state == "needs-you" }

  /// The listed workers, each with its identity's state: a row's own can lag it.
  static func list(_ snapshot: JSONValue) -> [DockWorker] {
    guard snapshot["unavailable"]?.boolValue != true else { return [] }
    let rows = Dictionary(
      (snapshot["rows"]?.arrayValue ?? []).compactMap { row in row["id"]?.stringValue.map { ($0, row) } }, uniquingKeysWith: { first, _ in first })
    return (snapshot["identities"]?.arrayValue ?? []).compactMap { identity in
      guard let id = identity["id"]?.stringValue, let row = rows[id], let dispatchId = row["dispatchId"]?.stringValue else { return nil }
      let title = row["title"]?.stringValue ?? ""
      return DockWorker(
        id: id, dispatchId: dispatchId, name: title.isEmpty ? row["name"]?.stringValue ?? "" : title, agent: row["agent"]?.stringValue,
        state: identity["state"]?.stringValue ?? "unavailable",
        startedAt: row["startedAt"]?.doubleValue.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil },
        reason: row["reason"]?.stringValue, note: row["progressNote"]?.stringValue,
        isSettled: identity["settlement"]?.stringValue?.isEmpty == false)
    }
  }
}
