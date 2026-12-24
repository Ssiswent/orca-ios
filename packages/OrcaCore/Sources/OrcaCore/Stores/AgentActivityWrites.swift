import Foundation

/// Read and clear marks sent to each row's desktop, shown until its next list carries them
/// (mobile/src/agents/use-agent-activity-writes.ts).
@MainActor @Observable
public final class AgentActivityWrites {
  public struct Failure: Sendable, Equatable {
    public var hostName: String
    /// Only the desktop's window keeps these marks, and none is open.
    public var needsWindow: Bool
  }

  /// By row id.
  public var pending: [String: AgentActivityChange] { marks.mapValues(\.change) }
  private var marks: [String: (change: AgentActivityChange, token: Int)] = [:]
  @ObservationIgnored private var token = 0
  @ObservationIgnored private var queues: [UUID: Task<Failure?, Never>] = [:]

  public init() {}

  public func apply(
    _ kind: AgentActivityChange.Kind, to rows: [AgentListRow], session: (UUID) -> HostSession?
  ) async -> [Failure] {
    token += 1
    let token = token
    for row in rows { marks[row.id] = (AgentActivityChange(kind: kind, through: row.activityThrough), token) }
    let tasks = Dictionary(grouping: rows, by: \.hostId).map { hostId, rows in
      let session = session(hostId)
      let previous = queues[hostId]
      let connectedAt = session?.lastConnectedAt
      let task = Task { () -> Failure? in
        // A later write must not cancel the read an earlier one waits for.
        _ = await previous?.value
        let failure = await Self.send(kind, rows, session: session, connectedAt: connectedAt)
        // The next list carries the change, or what the desktop kept after a refusal.
        await session?.refresh()
        for row in rows where marks[row.id]?.token == token { marks[row.id] = nil }
        return failure
      }
      queues[hostId] = task
      return task
    }
    var failures: [Failure] = []
    for task in tasks { if let failure = await task.value { failures.append(failure) } }
    return failures
  }

  /// One cutoff covers every pane of a request, so rows are sent by theirs.
  nonisolated static func batches(_ rows: [AgentListRow]) -> [(through: Double, paneKeys: [String])] {
    Dictionary(grouping: rows, by: \.activityThrough).sorted { $0.key < $1.key }.map { ($0.key, $0.value.map(\.agent.paneKey)) }
  }

  private static func send(
    _ kind: AgentActivityChange.Kind, _ rows: [AgentListRow], session: HostSession?, connectedAt: Date?
  ) async -> Failure? {
    let name = session?.name ?? rows.first?.hostName ?? ""
    guard let session else { return Failure(hostName: name, needsWindow: false) }
    var refused = false
    for batch in batches(rows) {
      guard session.connectionState == .connected, session.lastConnectedAt == connectedAt else {
        return Failure(hostName: name, needsWindow: false)
      }
      do {
        if kind == .cleared {
          try await session.api.clearAgents(batch.paneKeys, upToTimestamp: batch.through)
        } else {
          try await session.api.setAgentsRead(batch.paneKeys, read: kind == .read, upToTimestamp: batch.through)
        }
      } catch {
        let reason = (error as? RPCError).map { "\($0.code) \($0.message)" } ?? ""
        if reason.contains("agent_activity_not_clearable") {
          refused = true
          continue
        }
        return Failure(hostName: name, needsWindow: reason.contains("agent_activity_needs_desktop_window"))
      }
    }
    return refused ? Failure(hostName: name, needsWindow: false) : nil
  }
}
