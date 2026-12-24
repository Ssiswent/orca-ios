import Foundation

/// What a settled turn did: its kinds of step, edits first, then in the order it first used them
/// (mobile-native-chat-turn-summary.ts).
public struct TurnSummary: Sendable, Equatable {
  public struct Clause: Sendable, Equatable {
    public var category: ToolLine.Category
    public var count: Int
  }

  public var clauses: [Clause] = []
  public var failed = 0
  /// Orca workers it started.
  public var workers = 0

  public var isEmpty: Bool { clauses.isEmpty && failed == 0 && workers == 0 }

  public init(_ items: [TranscriptItem]) {
    var calls: [TranscriptItem.ToolCall] = []
    var companions: [(owner: String, call: TranscriptItem.ToolCall)] = []
    var started = Set<String>()
    for item in items {
      switch item.body {
      case .toolCall(let call): calls.append(call)
      case .diff(let diff):
        if let owner = ChatEdit.companionCallId(item.id) { companions.append((owner, diff.call)) } else { calls.append(diff.call) }
      case .agentStarted(let dispatchId, _, _): started.insert(dispatchId.isEmpty ? item.id : dispatchId)
      default: break
      }
    }
    workers = started.count
    failed = calls.reduce(0) { $0 + ($1.outcome == .failed ? 1 : 0) }

    // A file written and then edited is one file; what a failed call left behind is none.
    let landed = Set(calls.filter { $0.outcome == .done }.compactMap(\.callId))
    let known = Set(calls.compactMap(\.callId))
    let edits = calls.filter { $0.category == .fileChange && $0.outcome == .done }
    let written = edits + companions.filter { landed.contains($0.owner) || !known.contains($0.owner) }.map(\.call)
    let paths = Set(written.flatMap { ChatEdit.files(of: $0)?.map(\.path) ?? [] })
    let edited = paths.isEmpty ? edits.count : paths.count
    if edited > 0 { clauses.append(.init(category: .fileChange, count: edited)) }
    for call in calls where call.category != .fileChange {
      if let index = clauses.firstIndex(where: { $0.category == call.category }) {
        clauses[index].count += 1
      } else {
        clauses.append(.init(category: call.category, count: 1))
      }
    }
  }
}
