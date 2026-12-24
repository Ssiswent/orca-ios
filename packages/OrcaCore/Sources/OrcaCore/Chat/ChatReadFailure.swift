import Foundation

/// Why the host wouldn't read a chat out (structured-agent-session-read-refusal.ts).
public struct ChatReadFailure: Sendable, Equatable {
  public let code: String
  /// The refusal's own cause, such as `journalCorrupt`.
  public let reason: String?
  public let message: String

  /// How long a chat may refuse while it is being attached or closed.
  static let grace: TimeInterval = 5

  init(_ error: RPCError) {
    let refusal = error.data?["refusal"]
    // The transport may carry the bare refusal code as the message.
    let bare = error.message.hasPrefix("agent_session_") ? error.message : error.code
    code = refusal?["code"]?.stringValue ?? bare
    reason = refusal?["details"]?["reason"]?.stringValue ?? error.data?["details"]?["reason"]?.stringValue
    message = error.message.isEmpty || error.message == code ? "" : error.message
  }

  /// Trying again won't help: the history is damaged, or in a format only a newer Orca reads.
  public var isFinal: Bool {
    code == "agent_session_journal_unreadable" && (reason == "journalCorrupt" || reason == "journalWrittenByNewerOrca")
  }

  /// The chat is being attached or closed; it usually answers within a second.
  var isPassing: Bool { code == "agent_session_ownership_unknown" }
}
