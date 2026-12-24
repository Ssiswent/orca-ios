import Foundation

/// A provider's child agent, recorded as an individual or grouped block in the journal.
public struct ChatSubagent: Sendable, Equatable, Identifiable {
  public var id: String
  public var label: String
  public var state: String
  public var parentId: String?
  /// The turn's agents share one.
  public var groupId: String?
  public var tokens: Int?
  public var startedAt: Double?
  public var settledAt: Double?
  /// How long it worked before a follow-up woke it again.
  public var earlierRunsMs: Double = 0
  public var agentType: String?
  public var model: String?
  public var effort: String?
  public var operation: String?
  public var lastMessage: String?

  init(id: String, label: String = "", state: String = "unverifiable") {
    self.id = id
    self.label = label
    self.state = state
  }

  init?(_ json: JSONValue) {
    guard let id = json["id"]?.stringValue, !id.isEmpty else { return nil }
    self.init(id: id, label: json["label"]?.stringValue ?? "", state: json["state"]?.stringValue ?? "unverifiable")
    parentId = json["parentId"]?.stringValue
    groupId = json["groupId"]?.stringValue
    tokens = json["tokens"]?.intValue
    startedAt = json["startedAt"]?.doubleValue
    settledAt = json["settledAt"]?.doubleValue
    earlierRunsMs = json["earlierRunsMs"]?.doubleValue ?? 0
    agentType = json["agentType"]?.stringValue
    model = json["model"]?.stringValue
    effort = json["effort"]?.stringValue
    if let name = json["operation"]?["toolName"]?.stringValue {
      operation = [name, json["operation"]?["input"]?.stringValue].compactMap { $0 }.joined(separator: " ")
    }
    lastMessage = json["lastMessage"]?.stringValue
  }
}

extension ChatSubagent {
  /// A state this build doesn't know never reads as working: nothing would settle it.
  public var knownState: String {
    ["working", "idle", "completed", "failed", "stopped"].contains(state) ? state : "unverifiable"
  }

  public var isWorking: Bool { state == "working" }

  /// Its clock starts here: earlier runs count as worked just before the latest one.
  public var workStartedAt: Double? { startedAt.map { $0 - earlierRunsMs } }
}

extension ChatSubagent {
  /// The task's own name: empty when the host had none and wrote its `subagent` placeholder, whose number stays.
  public var givenName: String {
    label.trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: #"(?i)^subagent(?=\s+\d+$|$)"#, with: "", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

/// What one line says about a turn's subagents (native-chat-subagent-summary.ts).
public struct SubagentSummary: Sendable, Equatable {
  public var total: Int
  public var working: Int
  /// The state the line names, and how many are in it.
  public var verdict: String
  public var verdictCount: Int
  /// What already went wrong while others still work.
  public var alert: String?
  public var alertCount = 0
  /// Epoch ms the group's clock counts from; nil when a run's length is unknown.
  public var startedAt: Double?
  public var settledAt: Double?

  public init(_ agents: [ChatSubagent]) {
    total = agents.count
    let counts = Dictionary(grouping: agents, by: \.knownState).mapValues(\.count)
    working = counts["working"] ?? 0
    let ended = agents.filter { !$0.isWorking }
    settledAt = working > 0 ? nil : ended.compactMap(\.settledAt).max()
    verdict = working > 0
      ? "working" : ["failed", "stopped", "unverifiable", "idle", "completed"].first { counts[$0] != nil } ?? "idle"
    verdictCount = counts[verdict] ?? 0
    if working > 0, let worst = ["failed", "stopped", "unverifiable"].first(where: { counts[$0] != nil }) {
      alert = worst
      alertCount = counts[worst] ?? 0
    }
    // One that ended without a time makes the length unknown; another's time would stand for a run nobody saw end.
    if !ended.contains(where: { $0.settledAt == nil }), working > 0 || settledAt != nil {
      startedAt = Self.clockStart(agents, settledAt: settledAt)
    }
  }

  /// Overlapping runs count once and idle gaps not at all.
  private static func clockStart(_ agents: [ChatSubagent], settledAt: Double?) -> Double? {
    let live = agents.filter(\.isWorking).compactMap(\.startedAt).min()
    let runs = agents.filter { !$0.isWorking }.compactMap { agent in
      agent.startedAt.flatMap { start in agent.settledAt.map { (start, max(start, $0)) } }
    }.sorted { $0.0 < $1.0 }
    var covered = 0.0
    var reach = -Double.infinity
    for (start, end) in runs {
      covered += max(0, min(end, live ?? .infinity) - max(start, reach))
      reach = max(reach, end)
    }
    guard var start = live.map({ $0 - covered }) ?? (runs.isEmpty ? nil : settledAt.map { $0 - covered }) else { return nil }
    // The group reads at least as long as any one agent worked.
    for agent in agents where agent.earlierRunsMs > 0 {
      guard let own = agent.workStartedAt else { continue }
      if agent.isWorking {
        start = min(start, own)
      } else if let end = agent.settledAt {
        let worked = max(0, end - own)
        if let live { start = min(start, live - max(0, worked - max(0, end - live))) }
        else if let settledAt { start = min(start, settledAt - worked) }
      }
    }
    return start
  }
}

/// An Orca orchestration worker owned by this chat. Its dispatch ID is also the key for its report.
public struct ChatWorker: Sendable, Equatable, Identifiable {
  public var id: String
  public var title: String
  public var agent: String?
  public var state: String
  public var activity: String?
  public var pendingQuestion: Bool
  public var backgroundWait: Bool
  public var summary: String?
  /// Where its mail comes from: its terminal's or chat's address.
  public var address: String?
  public var sessionId: String?
  public var startedAt: Double?

  public var isWorking: Bool {
    state == "working" && !pendingQuestion && !backgroundWait
      && (activity == nil || activity == "working" || activity == "unknown")
  }

  public var displayState: String {
    guard state == "working", !isWorking else { return state }
    if activity == "blocked" { return "blocked" }
    return pendingQuestion || backgroundWait || activity == "waiting" ? "waiting" : "idle"
  }

  init?(_ json: JSONValue) {
    guard let id = json["dispatchId"]?.stringValue, !id.isEmpty else { return nil }
    self.id = id
    title = json["title"]?.stringValue ?? ""
    agent = json["agent"]?.stringValue
    state = json["state"]?.stringValue ?? "unverifiable"
    activity = json["activity"]?.stringValue
    pendingQuestion = json["pendingQuestion"]?.boolValue ?? false
    backgroundWait = json["backgroundWait"]?.objectValue != nil
    summary = json["summary"]?.stringValue
    address = json["address"]?.stringValue
    sessionId = json["chatSessionId"]?.stringValue
    startedAt = json["startedAt"]?.doubleValue
  }
}
