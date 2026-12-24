import Foundation

/// A message the host holds until the running turn ends, then sends on its own
/// (agent-session-queued-message-wire.ts).
public struct QueuedMessage: Sendable, Equatable, Identifiable {
  public var id: String
  public var position: Int
  public var text: String
  /// `waiting`, or `returned` when sending it failed and it waits for the person.
  public var state: String
  /// Sent to steer the running turn; held only until the turn takes it in.
  public var steers: Bool
  /// The agent it switches the chat to when it goes out.
  public var targetAgent: String?
  /// This one card is held, whatever the queue does.
  public var isPaused: Bool
  /// `send_failed` needs the person's own Send.
  public var pausedReason: String?
  /// Whether the queue's pause holds this card; older hosts omit it.
  public var queuePaused: Bool?
  /// Background work, which a pause may let through.
  public var isUnattended: Bool
  public var returnedReason: String?
  /// `cancelled` when a Stop took it back, `unconfirmed` when nobody can say.
  public var returnedKind: String?
  /// On the first card, where the host can send the whole queue as one message.
  public var batchRevision: String?
  public var batchBlock: String?
  /// The message as the host holds it, for the fingerprint an edit names.
  public var body: JSONValue

  public var isReturned: Bool { state == "returned" }
  /// A command such as `/compact`: it waits for the agent and never joins a turn.
  public var isCommand: Bool { body["command"].map { $0 != .null } ?? false }
  public var isAutomationRun: Bool { body["origin"]?.stringValue == "automation-run" }
  /// Another agent's mail rather than the person's words.
  public var isAgentMail: Bool { body["from"].map { $0 != .null } ?? false }
  /// Another agent's message simply waiting its turn: drawn in the chat, not as a card.
  public var isWaitingMail: Bool { state == "waiting" && !isPaused && !isCommand && isAgentMail }
  public var needsAttention: Bool { isReturned || pausedReason == "send_failed" }
  public var isResumable: Bool { state == "waiting" && !isPaused }

  private var blocks: [JSONValue] { body["blocks"]?.arrayValue ?? [] }
  public var images: [JSONValue] { blocks.filter { $0["type"]?.stringValue == "image-ref" } }
  public var imagePaths: [String] { images.compactMap { $0["path"]?.stringValue } }

  /// The host refuses an edit of a command, an automation's run, or anything but words and images.
  public var isEditable: Bool {
    !isCommand && !isAutomationRun && !blocks.isEmpty
      && blocks.allSatisfy { ["text", "image-ref"].contains($0["type"]?.stringValue ?? "") }
  }

  /// Moves into the running turn mid-way, rather than waiting for it or ending it.
  public func steersIntoTurn(chatAgent: String?) -> Bool {
    !isPaused && !isReturned && !isCommand && !goesToAnotherAgent(than: chatAgent) && !interruptsTurn(chatAgent: chatAgent)
  }

  /// Hermes reads only plain words mid-turn; anything else ends the turn it runs (acp-command-text.ts).
  public func interruptsTurn(chatAgent: String?) -> Bool {
    guard chatAgent == "hermes" else { return false }
    return isAgentMail || blocks.count != 1 || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/")
  }

  public func goesToAnotherAgent(than chatAgent: String?) -> Bool {
    guard let targetAgent, let chatAgent else { return false }
    return targetAgent != chatAgent
  }

  init?(_ json: JSONValue) {
    guard let id = json["messageId"]?.stringValue else { return nil }
    self.id = id
    position = json["position"]?.intValue ?? 0
    body = json["body"] ?? .null
    let words = (body["blocks"]?.arrayValue ?? []).compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }
    text = words.joined(separator: "\n")
    state = json["state"]?.stringValue ?? "waiting"
    steers = json["steers"]?.boolValue ?? false
    targetAgent = json["targetAgent"]?.stringValue
    isPaused = json["paused"]?.boolValue ?? false
    pausedReason = json["pausedReason"]?.stringValue
    queuePaused = json["queuePaused"]?.boolValue
    isUnattended = json["unattended"]?.boolValue ?? false
    returnedReason = json["returnedReason"]?.stringValue
    returnedKind = json["returnedRejection"]?["kind"]?.stringValue
    batchRevision = json["batchRevision"]?.stringValue
    batchBlock = json["batchBlock"]?.stringValue
  }

  /// What the host adds to a held message itself, outside the fingerprint of the send it came from.
  private static let hostFields: Set<String> = [
    "from", "typedBy", "quoted", "origin", "asker", "connectorConversation", "leaveEligible", "connectorDelivery", "connectorClaim",
    "carriedCards", "carriedAskers", "memorySource", "triggeredBy", "automationRun", "itemOwner",
  ]

  /// Names the version of the message an edit starts from, so a competing edit isn't written over.
  public func bodyFingerprint(sessionId: String) -> String {
    let sent = (body.objectValue ?? [:]).filter { !Self.hostFields.contains($0.key) }
    return CanonicalJSON.sha256Hex([
      "method": "agentSession.send", "sessionId": .string(sessionId), "fields": ["body": .object(sent)],
    ])
  }
}

/// What a queued card says about why it is still there.
public enum QueuedMessageCaption: Sendable, Equatable {
  case queued, paused
  /// A Stop took it back before it went.
  case stopped
  case failed
  /// A command or a change of agent that has to wait for the turn to end before it can be tried again.
  case failedUntilIdle
  case automationFailed(retryAfterTurn: Bool)
  /// The host's own reason for handing it back.
  case returned(String)
  case switches(agent: String, waitsForBackgroundTasks: Bool)
}

/// A card of the queue as this chat shows it.
public struct QueuedCard: Sendable, Equatable, Identifiable {
  public var message: QueuedMessage
  public var caption: QueuedMessageCaption
  /// Held by the queue's pause rather than on its own.
  public var isQueuePaused: Bool
  /// No Send until the agent stops.
  public var waitsForAgent: Bool
  /// Send joins the running turn.
  public var steers: Bool

  public var id: String { message.id }
}

/// Why the queue can't be sent as one message (`queueBatch.*`).
public enum QueueBatchBlock: String, Sendable, CaseIterable {
  case changed, stopping, working, unavailable, prompt, editing, held, command, separate, settings, limits, incomplete
}

public struct QueueBatch: Sendable, Equatable {
  public var liveTurnId: String?
  public var revision: String
  public var messageIds: [String]

  var json: JSONValue {
    var fields: [String: JSONValue] = ["revision": .string(revision), "messageIds": .array(messageIds.map(JSONValue.string))]
    if let liveTurnId { fields["liveTurnId"] = .string(liveTurnId) }
    return .object(fields)
  }
}

extension ChatTranscript {
  /// Orca's own sends wait unseen; one that is held needs the person, so it shows.
  private static let orcaSends: Set<String> = ["bot-created", "card-answer", "took-over", "automation-run"]
  /// Agents whose running turn can be ended on its own to let the next message in.
  private static let interruptible: Set<String> = ["claude", "codex"]

  private func holds(_ message: QueuedMessage) -> Bool {
    queuePause != nil && (!message.isUnattended || message.queuePaused != false)
  }

  /// A message sent into the running turn, waiting only for it to be taken in: the transcript draws it.
  public func isSteeringIn(_ message: QueuedMessage) -> Bool {
    message.steers && !message.isAgentMail && message.state == "waiting" && !message.isPaused && isWorking && queuePause == nil
  }

  /// The queue as cards, in the order it goes out (structured-agent-session-queued-cards.ts).
  public func queueCards(agent: String?) -> [QueuedCard] {
    let handedOff = Set(submissions.values.filter { $0.dispatchState != "rejected" }.compactMap(\.queuedMessageId))
    let leading = queuedMessages.first { $0.isResumable && !handedOff.contains($0.id) }?.id
    var runs = agent
    return queuedMessages.compactMap { message -> QueuedCard? in
      let held = holds(message)
      let origin = message.body["origin"]?.stringValue ?? ""
      guard !isSteeringIn(message),
        message.isReturned || message.isPaused || held || !Self.orcaSends.contains(origin)
      else { return nil }
      let elsewhere = message.goesToAnotherAgent(than: agent)
      var switchesTo: String?
      if let target = message.targetAgent {
        // Only cards that go out on their own move the chat for the ones behind them.
        if let prior = message.isResumable ? runs : agent, target != prior { switchesTo = target }
        if message.isResumable { runs = target }
      }
      guard message.isReturned || !handedOff.contains(message.id) else { return nil }
      let waits = isWorking
        && (message.isCommand || (elsewhere && (message.id != leading || !Self.interruptible.contains(agent ?? ""))))
      return QueuedCard(
        message: message, caption: caption(message, held: held, waits: waits, switchesTo: switchesTo), isQueuePaused: held,
        waitsForAgent: waits || (isWorking && message.isAutomationRun),
        steers: isWorking && message.steersIntoTurn(chatAgent: agent))
    }
  }

  private func caption(_ message: QueuedMessage, held: Bool, waits: Bool, switchesTo: String?) -> QueuedMessageCaption {
    if message.isReturned {
      switch message.returnedKind {
      case "cancelled": return .stopped
      case "unconfirmed": return .queued
      default: return message.returnedReason?.nonEmpty.map(QueuedMessageCaption.returned) ?? .failed
      }
    }
    if message.isPaused {
      guard message.pausedReason == "send_failed" else { return .paused }
      if message.isAutomationRun { return .automationFailed(retryAfterTurn: isWorking) }
      return waits ? .failedUntilIdle : .failed
    }
    if let switchesTo {
      return .switches(agent: switchesTo, waitsForBackgroundTasks: !held && !isWorking && nextQueuedMessageId == message.id)
    }
    return held ? .paused : .queued
  }

  /// Other agents' messages this one hasn't taken yet, in their delivered shape and under the id their own row will
  /// have (structured-agent-session-waiting-agent-mail.ts). One held or sent back stays a card, which says why.
  public var waitingMail: [TranscriptItem] {
    let handedOff = Set(submissions.values.filter { $0.dispatchState != "rejected" }.compactMap(\.queuedMessageId))
    return queuedMessages.compactMap { message in
      guard message.isWaitingMail, !handedOff.contains(message.id) else { return nil }
      var body: [String: JSONValue] = ["kind": "message", "role": "user", "blocks": message.body["blocks"] ?? .array([])]
      body["from"] = message.body["from"]
      return TranscriptItem(["itemId": .string("orca:\(message.id)"), "body": .object(body)])
    }
  }

  /// Resume is offered only while the pause holds something it would send.
  public var canResumeQueue: Bool { queuePause != nil && queuedMessages.contains(where: \.isResumable) }

  /// A waiting command goes first, whatever the follow-up setting says.
  public var hasWaitingCommand: Bool { queuedMessages.contains { $0.isResumable && $0.isCommand } }

  /// The whole queue as one message, or why it can't go as one (structured-agent-session-queue-batch.ts).
  public func queueBatch(
    _ cards: [QueuedCard], agent: String?, joinsTurn: Bool, isStopping: Bool, isEditing: Bool, isReady: Bool
  ) -> Result<QueueBatch, QueueBatchRefusal> {
    func refuse(_ block: QueueBatchBlock) -> Result<QueueBatch, QueueBatchRefusal> { .failure(.init(block: block)) }
    if isStopping { return refuse(.stopping) }
    if items.contains(where: isActionable) { return refuse(.prompt) }
    if isEditing { return refuse(.editing) }
    // A `/compact` turn takes nothing in, and neither does a queue about to go out by itself.
    let live = joinsTurn && isWorking ? runningTurnId.flatMap { $0.hasPrefix("compact:") ? nil : $0 } : nil
    if isWorking || nextQueuedMessageId != nil, live == nil { return refuse(.working) }
    if !isReady { return refuse(.unavailable) }
    let head = queuedMessages.first
    if let block = head?.batchBlock { return refuse(QueueBatchBlock(rawValue: block) ?? .unavailable) }
    guard let revision = head?.batchRevision, cards.count > 1 else { return refuse(.changed) }
    if cards.contains(where: \.message.isPaused) { return refuse(.held) }
    if cards.contains(where: \.message.isCommand) { return refuse(.command) }
    if cards.contains(where: \.message.isAgentMail) { return refuse(.separate) }
    if live != nil, cards.contains(where: { $0.message.goesToAnotherAgent(than: agent) }) { return refuse(.settings) }
    return .success(.init(liveTurnId: live, revision: revision, messageIds: cards.map(\.id)))
  }
}

public struct QueueBatchRefusal: Error, Equatable {
  public var block: QueueBatchBlock
}

/// Whether a message sent now waits for the turn to end (native-chat-follow-up-behavior.ts).
public enum FollowUp {
  /// `alternate`: the send button's hold menu, which does the other thing while the agent works.
  public static func queues(
    setting: Bool, commandWaiting: Bool, promptsUnanswerableHere: Bool, alternate: Bool, isWorking: Bool, isStopping: Bool
  ) -> Bool {
    let normal = (setting || commandWaiting) && !promptsUnanswerableHere
    return alternate && isWorking && !isStopping ? !normal : normal
  }
}
