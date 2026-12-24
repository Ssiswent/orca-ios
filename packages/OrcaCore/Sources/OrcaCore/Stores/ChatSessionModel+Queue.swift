import Foundation

/// Why a chat write didn't happen.
/// A queued message open in the composer. The host holds it back while it is.
public struct QueueEdit: Sendable, Equatable {
  public var messageId: String
  let editId: String
  let fingerprint: String
  /// Its images as the host has them; an edit from an older host leaves them alone.
  public var images: [JSONValue]
  public var canChangeImages: Bool
  /// The message went out, was deleted or was changed elsewhere while it was open.
  public var isLost = false
}

/// The queue behind the running turn, and what waits for the computer.
extension ChatSessionModel {
  public var queueCards: [QueuedCard] { isTerminalChat ? [] : transcript.queueCards(agent: agent) }

  /// The cards over the composer: mail that only waits is in the chat instead (`waitingMail`).
  public var composerCards: [QueuedCard] {
    let drawn = Set(waitingMail.map(\.id))
    return queueCards.filter { !drawn.contains("orca:\($0.id)") }
  }

  /// Agent mail this chat's agent hasn't taken yet.
  public var waitingMail: [TranscriptItem] { isTerminalChat ? [] : transcript.waitingMail }

  public var isReachable: Bool { host.map { $0.connectionState == .connected } ?? true }

  /// Whether a message sent now waits for the turn to end.
  public func queues(alternate: Bool) -> Bool {
    let waiting = transcript.items.filter(transcript.isActionable)
    return FollowUp.queues(
      setting: followUpOverride ?? queuesFollowUps, commandWaiting: transcript.hasWaitingCommand,
      promptsUnanswerableHere: !waiting.isEmpty && waiting.allSatisfy(\.isUnanswerableHere), alternate: alternate,
      isWorking: isWorking, isStopping: isStopping)
  }

  /// Whether a send goes to the host's queue rather than to the agent now.
  func joinsQueue(_ queue: Bool) -> Bool {
    isWorking && capabilities.contains(HostCapability.queuedMessages) && (queue || pendingSwitch != nil)
  }

  /// Whether a message sent now waits over the composer, for the turn's end or for the computer.
  public func waitsOverComposer(alternate: Bool) -> Bool {
    guard !isTerminalChat else { return false }
    return !isReachable || !offline.isEmpty || joinsQueue(queues(alternate: alternate))
  }

  /// Follows the desktop's follow-up setting: read once, then told of each change.
  func watchPreferences() {
    guard preferencesTask == nil, !isTerminalChat else { return }
    let api = api
    let events = host?.hostEvents()
    let isBot = isBotChat
    preferencesTask = Task { [weak self] in
      let settings = (try? await api.connection.request("settings.get", nil))?["settings"]
      let read = isBot ? settings?["botFollowUps"]?.stringValue.map { $0 == "queue" } : settings?["nativeChatQueueFollowUps"]?.boolValue
      if let read { self?.queuesFollowUps = read }
      guard let events else { return }
      for await event in events {
        let told =
          switch event["type"]?.stringValue {
          case "ready": event["snapshot"]?[isBot ? "botQueueFollowUps" : "nativeChatQueueFollowUps"]
          case "nativeChatQueueFollowUpsChanged" where !isBot, "botQueueFollowUpsChanged" where isBot: event["queueFollowUps"]
          default: JSONValue?.none
          }
        if let queues = told?.boolValue { self?.queuesFollowUps = queues }
      }
    }
  }

  // MARK: Queued messages

  public func sendQueued(_ id: String) async -> ChatWriteRefusal? {
    await write("agentSession.queuedMessageSend", ["messageId": .string(id)]).refusal
  }

  public enum QueueRemoval: Sendable, Equatable {
    case removed
    /// It had already gone to the agent.
    case alreadySent
    case refused(ChatWriteRefusal)
  }

  public func deleteQueued(_ id: String) async -> QueueRemoval {
    switch await write("agentSession.queuedMessageDelete", ["messageId": .string(id)]) {
    case .success(let value): value["disposition"]?.stringValue == "dispatched" ? .alreadySent : .removed
    case .failure(let refusal): .refused(refusal)
    }
  }

  /// Deletes every card, a few at a time. Returns the first refusal.
  public func deleteAllQueued() async -> ChatWriteRefusal? {
    let ids = queueCards.map(\.id)
    var refusal: ChatWriteRefusal?
    for start in stride(from: 0, to: ids.count, by: 8) {
      let batch = ids[start..<min(start + 8, ids.count)].map { id in Task { await self.deleteQueued(id) } }
      for each in batch {
        if case .refused(let why) = await each.value, refusal == nil { refusal = why }
      }
    }
    return refusal
  }

  /// Lets a paused queue go out on its own again.
  public func resumeQueue() async -> ChatWriteRefusal? { await write("agentSession.queuedMessagesResume", [:]).refusal }

  public var canReorderQueue: Bool { capabilities.contains(HostCapability.queuedMessageReorder) && isReachable }

  /// Moves a card ahead of `next`, or to the end. False when the queue changed first.
  public func moveQueued(_ id: String, before next: String?) async -> Result<Bool, ChatWriteRefusal> {
    await write("agentSession.queuedMessageMove", ["messageId": .string(id), "beforeMessageId": next.map(JSONValue.string) ?? .null])
      .map { ["moved", "unchanged"].contains($0["status"]?.stringValue ?? "") }
  }

  /// The whole queue as one message; nil where the host can't, or there is only one card.
  public var queueBatch: Result<QueueBatch, QueueBatchRefusal>? {
    let cards = queueCards
    guard capabilities.contains(HostCapability.queueBatch), cards.count > 1 else { return nil }
    // A send whose outcome isn't known may already be in the turn.
    if hasUnsettledSends { return .failure(.init(block: .working)) }
    return transcript.queueBatch(
      cards, agent: agent, joinsTurn: capabilities.contains(HostCapability.queueBatchLive), isStopping: isStopping,
      isEditing: queueEdit != nil, isReady: isReachable && phase == .ready)
  }

  public func sendWholeQueue() async -> ChatWriteRefusal? {
    guard case .success(let batch) = queueBatch else { return nil }
    return await write("agentSession.queuedMessagesSendAll", ["batch": batch.json]).refusal
  }

  // MARK: Editing a queued message

  public enum EditStart: Sendable, Equatable {
    case editing(QueueEdit)
    /// The host can't hold a message: it was taken out of the queue for the composer to keep.
    case takenOut
    case alreadySent
    case notEditable
    case refused(ChatWriteRefusal)
  }

  public func beginQueueEdit(_ message: QueuedMessage) async -> EditStart {
    guard message.isEditable else { return .notEditable }
    guard capabilities.contains(HostCapability.queuedMessageEdit) else {
      switch await deleteQueued(message.id) {
      case .removed: return .takenOut
      case .alreadySent: return .alreadySent
      case .refused(let refusal): return .refused(refusal)
      }
    }
    endQueueEdit()
    let edit = QueueEdit(
      messageId: message.id, editId: UUID().uuidString.lowercased(), fingerprint: message.bodyFingerprint(sessionId: sessionId),
      images: message.images, canChangeImages: capabilities.contains(HostCapability.queuedMessageImageEdit))
    do {
      switch try await hold(edit, "acquire") {
      case "held":
        queueEdit = edit
        keepHold(of: edit)
        return .editing(edit)
      case "gone": return .alreadySent
      case "not-editable": return .notEditable
      default: return .refused(.init(code: "changed", message: ""))
      }
    } catch {
      return .refused(.init(error, write: .queuedEdit))
    }
  }

  private func hold(_ edit: QueueEdit, _ action: String) async throws -> String? {
    var params: [String: JSONValue] = [
      "sessionId": .string(sessionId), "messageId": .string(edit.messageId), "editId": .string(edit.editId), "action": .string(action),
    ]
    if action == "acquire" { params["expectedBodyFingerprint"] = .string(edit.fingerprint) }
    let reply = try await api.connection.request("agentSession.queuedMessageEditHold", .object(params), timeout: .seconds(10))
    return reply["status"]?.stringValue
  }

  private func keepHold(of edit: QueueEdit) {
    editLease = Task { [weak self] in
      while (try? await Task.sleep(for: .seconds(30))) != nil {
        guard let self, self.queueEdit?.editId == edit.editId else { return }
        // A dropped connection says nothing about the hold; the next round asks again.
        guard var status = try? await self.hold(edit, "renew") else { continue }
        if status == "expired", let again = try? await self.hold(edit, "acquire") { status = again }
        if ["changed", "gone", "not-editable"].contains(status), self.queueEdit?.editId == edit.editId {
          self.queueEdit?.isLost = true
          return
        }
      }
    }
  }

  /// Closes the edit without saving.
  public func endQueueEdit() {
    editLease?.cancel()
    editLease = nil
    guard let edit = queueEdit else { return }
    queueEdit = nil
    guard !edit.isLost else { return }
    Task { _ = try? await hold(edit, "release") }
  }

  public enum EditSave: Sendable, Equatable {
    case saved
    /// It went out first; the words are the composer's to keep.
    case alreadySent
    /// Changed or closed to edits elsewhere.
    case lost
    case refused(ChatWriteRefusal)
  }

  /// Saves the open edit. `images`: the ones to keep, in order, then those uploaded since.
  public func saveQueueEdit(text: String, filePaths: [String], imagePaths: [String]) async -> EditSave {
    guard let edit = queueEdit else { return .lost }
    var fields: [String: JSONValue] = [
      "messageId": .string(edit.messageId), "expectedBodyFingerprint": .string(edit.fingerprint),
      "text": .string(ChatMessageBody.text(text, filePaths: filePaths)),
    ]
    if edit.canChangeImages {
      fields["images"] = .array(imagePaths.map { path in
        edit.images.first { $0["path"]?.stringValue == path } ?? ["type": "image-ref", "path": .string(path)]
      })
    }
    switch await write("agentSession.queuedMessageUpdate", fields) {
    case .success(let value):
      switch value["status"]?.stringValue {
      case "updated", "unchanged":
        endQueueEdit()
        return .saved
      case "gone":
        queueEdit?.isLost = true
        endQueueEdit()
        return value["disposition"]?.stringValue == "dispatched" ? .alreadySent : .lost
      default:
        queueEdit?.isLost = true
        endQueueEdit()
        return .lost
      }
    case .failure(let refusal): return .refused(refusal)
    }
  }

  // MARK: While the computer is away

  func sendLater(_ send: OfflineSend) {
    offline.append(send)
    store.save(sends: offline)
    sendOffline()
  }

  /// Sends what waited, in order. A held one keeps those behind it waiting.
  func sendOffline() {
    guard !flushingOffline, !sendingPicks, isReachable, phase == .ready else { return }
    flushingOffline = true
    Task {
      defer { flushingOffline = false }
      while let next = offline.first, next.hold == nil, isReachable {
        offline[0].isSending = true
        await send(
          text: next.text, attachments: next.attachments, skills: next.skills, queue: queues(alternate: next.alternate), id: next.id)
        let failed = pending.first { $0.id == next.id }.map { send in
          switch send.state {
          case .failed, .notUploaded, .refused: true
          default: false
          }
        } ?? false
        guard let index = offline.firstIndex(where: { $0.id == next.id }) else { continue }
        if failed {
          discard(next.id)
          offline[index].isSending = false
          // Losing the connection mid-way is no failure: it waits again.
          if isReachable { offline[index].hold = .failed }
          if !isReachable { break }
        } else {
          offline.remove(at: index)
        }
        store.save(sends: offline)
      }
    }
  }

  /// The person's Send on a held message.
  public func retryOffline(_ id: String) {
    guard let index = offline.firstIndex(where: { $0.id == id }) else { return }
    offline[index].hold = nil
    store.save(sends: offline)
    sendOffline()
  }

  /// Takes a waiting message back, to delete or to edit.
  @discardableResult
  public func takeOffline(_ id: String) -> OfflineSend? {
    guard let index = offline.firstIndex(where: { $0.id == id }), !offline[index].isSending else { return nil }
    let taken = offline.remove(at: index)
    store.save(sends: offline)
    sendOffline()
    return taken
  }

  // MARK: Sends nobody confirmed

  /// Asks the host whether it recorded a send the journal still doesn't name, after 20 connected seconds. One it
  /// never took goes back to the composer.
  func settleUnconfirmed(_ id: String) async {
    guard capabilities.contains(HostCapability.sendRecorded) else { return }
    var connected = 0
    while connected < 20 {
      guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
      guard pending.first(where: { $0.id == id })?.state == .unconfirmed else { return }
      if isReachable { connected += 1 }
    }
    let reply = try? await api.connection.request(
      "agentSession.sendRecorded", ["sessionId": .string(sessionId), "clientMessageId": .string(id)], timeout: .seconds(10))
    guard reply?["recorded"]?.boolValue == false, pending.first(where: { $0.id == id })?.state == .unconfirmed else { return }
    handedBack = discard(id)
  }

  public func clearHandedBack() { handedBack = nil }
}

extension Result where Failure == ChatWriteRefusal {
  var refusal: ChatWriteRefusal? {
    if case .failure(let refusal) = self { refusal } else { nil }
  }
}
