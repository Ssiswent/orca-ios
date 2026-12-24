import Foundation

/// A bot failure the host sent by code (bots/bot-failure-copy.ts), so the phone can say it in its own language.
public struct BotFailure: Sendable, Equatable {
  public let code: String
  public let params: [String: String]

  public init?(_ json: JSONValue?) {
    guard let code = json?["code"]?.stringValue else { return nil }
    self.code = code
    params = (json?["params"]?.objectValue ?? [:]).compactMapValues { value in
      value.stringValue ?? value.doubleValue.map { $0.rounded() == $0 ? String(Int($0)) : String($0) }
    }
  }
}

/// The rows of one member's own chat that answer one post (bot-group-journal.ts, bot-group-turn-takeovers.ts).
public struct BotGroupLiveTurn: Sendable, Equatable {
  public var items: [TranscriptItem] = []
  /// A later post joined the turn and answers from there on.
  public var isContinued = false
  /// Steered into a turn its opener keeps: only that turn's row is here.
  public var openerKeepsTurn = false
  /// Waiting in the member's chat for its running turn to end.
  public var isQueued = false

  public init(items: [TranscriptItem] = []) { self.items = items }

  var clock: (id: String, turn: TranscriptItem.Turn)? {
    for item in items { if case .turn(let turn) = item.body { return (item.id, turn) } }
    return nil
  }
}

public struct BotGroupJournal {
  private let transcript: ChatTranscript
  private let submissions: [String: TranscriptSubmission]
  private let items: [String: TranscriptItem]
  private let byTurn: [String: [TranscriptItem]]
  private let openedBy: [String: String]

  public init(_ transcript: ChatTranscript) {
    self.transcript = transcript
    var submissions: [String: TranscriptSubmission] = [:]
    for submission in transcript.submissions.values {
      submissions[submission.clientMessageId] = submission
      if let queued = submission.queuedMessageId { submissions[queued] = submission }
    }
    self.submissions = submissions
    var items: [String: TranscriptItem] = [:]
    var byTurn: [String: [TranscriptItem]] = [:]
    var openedBy: [String: String] = [:]
    var lastUser: String?
    for item in transcript.items where item.agentId == nil {
      items[item.id] = item
      if case .message(let message) = item.body, message.role == "user" { lastUser = item.id }
      if case .turn(let turn) = item.body {
        byTurn[item.id, default: []].append(item)
        // Older hosts name no opener; the words right before the turn are it.
        if let opener = turn.userItemId ?? lastUser { openedBy[opener] = openedBy[opener] ?? item.id }
      } else if let turn = item.turnItemId {
        byTurn[turn, default: []].append(item)
      }
    }
    self.items = items
    self.byTurn = byTurn
    self.openedBy = openedBy
  }

  private static func promptKey(_ id: String) -> String {
    let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.!~*'()"))
    return "orca:" + (id.addingPercentEncoding(withAllowedCharacters: unreserved) ?? id)
  }

  private func promptIds(_ operation: String) -> [String] {
    let submission = submissions[operation]
    return [Self.promptKey(submission?.clientMessageId ?? operation), submission?.providerItemId].compactMap { $0 }
  }

  private func turnId(_ operation: String) -> String? {
    let prompts = promptIds(operation)
    return prompts.lazy.compactMap { openedBy[$0] }.first
      ?? prompts.lazy.compactMap { items[$0]?.turnItemId }.first
      ?? submissions[operation]?.answeredTurnItemId
  }

  /// `persons` are the operations of a person's own posts: one steered into a turn another of them opened
  /// takes that turn's reply from its own row on. Any other steer leaves the reply with the opener.
  public func turn(_ operation: String, persons: Set<String>) -> BotGroupLiveTurn {
    var live = BotGroupLiveTurn()
    live.isQueued = transcript.queuedMessages.contains { $0.id == operation }
    let submission = submissions[operation]
    let steered = submission?.dispatchState == "accepted" && submission?.isSteer == true
    guard let id = steered ? submission?.answeredTurnItemId : turnId(operation) else { return live }
    let rows = byTurn[id] ?? []
    let takeovers = takeovers(of: id, rows: rows, persons: persons)
    let index = takeovers.firstIndex { $0.operation == operation }
    if steered, index == nil {
      live.items = items[id].map { [$0] } ?? []
      live.openerKeepsTurn = !persons.contains(operation)
      return live
    }
    let from = index.map { takeovers[$0].at } ?? 0
    let next = takeovers.dropFirst(index.map { $0 + 1 } ?? 0).first
    live.isContinued = next != nil
    live.items = rows.enumerated().filter { at, row in row.id == id || (at >= from && at < (next?.at ?? rows.count)) }.map(\.element)
    return live
  }

  private func takeovers(of turn: String, rows: [TranscriptItem], persons: Set<String>) -> [(operation: String, at: Int)] {
    let opener = submissions.values.first { submission in
      !submission.isSteer
        && (submission.answeredTurnItemId == turn
          || [Self.promptKey(submission.clientMessageId), submission.providerItemId].contains { $0.map { openedBy[$0] == turn } ?? false })
    }
    guard let opener, persons.contains(opener.queuedMessageId ?? opener.clientMessageId) else { return [] }
    var found: [String: Int] = [:]
    for submission in submissions.values
    where submission.isSteer && submission.dispatchState == "accepted" && submission.answeredTurnItemId == turn {
      let operation = submission.queuedMessageId ?? submission.clientMessageId
      guard persons.contains(operation) else { continue }
      let prompt = Self.promptKey(submission.clientMessageId)
      // Codex may reuse the opener's row id for a steer.
      let own = submission.providerItemId == opener.providerItemId ? nil : submission.providerItemId
      if let at = rows.firstIndex(where: { $0.id == prompt || $0.id == own }) { found[operation] = at }
    }
    return found.map { ($0.key, $0.value) }.sorted { $0.1 < $1.1 }
  }

  /// A post the member took whose rows are older than what is loaded.
  public func misses(_ operations: some Sequence<String>, persons: Set<String>) -> Bool {
    operations.contains { submissions[$0]?.dispatchState == "accepted" && turn($0, persons: persons).items.isEmpty }
  }
}

extension HostAPI {
  /// One settled turn's rows, once its member's own chat no longer has them loaded.
  public func botGroupTurnRows(_ room: BotGroupRoom, operationId: String) async throws -> [TranscriptItem] {
    var params = room.params
    params["operationId"] = .string(operationId)
    let reply = try await connection.request("bots.groups.turnRows", .object(params))
    return (reply["items"]?.arrayValue ?? []).compactMap(TranscriptItem.init)
  }
}
