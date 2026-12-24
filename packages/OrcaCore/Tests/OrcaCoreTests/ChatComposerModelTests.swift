import Foundation
import Testing

@testable import OrcaCore

/// The writes behind the composer, against a host that answers them.
@MainActor
@Suite struct ChatComposerModelTests {
  nonisolated static func item(_ id: String, _ body: JSONValue) -> JSONValue { ["itemId": .string(id), "revision": 3, "sequence": 1, "body": body] }

  static func open(_ capabilities: Set<String>, items: [JSONValue] = [], _ reply: @escaping @Sendable (JSONValue) -> JSONValue) async
    -> (ChatSessionModel, FakeHost)
  {
    let host = FakeHost { request, socket in
      if request["method"] == "agentSession.subscribe" {
        socket.stream(request, ChatSessionModelTests.snapshot(items: items))
      } else {
        socket.succeed(request, reply(request))
      }
    }
    let model = await ChatSessionModelTests.model(host, capabilities: capabilities)
    model.store = ComposerStore(sessionId: "session-1", root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    model.start()
    await eventually("the snapshot") { model.phase == .ready }
    return (model, host)
  }

  nonisolated static func ok(_ value: JSONValue = [:]) -> JSONValue { ["ok": true, "replayed": false, "fence": 3, "value": value] }

  @Test func followsTheDesktopsFollowUpSetting() async throws {
    let (model, host) = await Self.open([HostCapability.queuedMessages]) { request in
      request["method"] == "settings.get" ? ["settings": ["nativeChatQueueFollowUps": false]] : Self.ok()
    }
    await eventually("the setting") { !model.queuesFollowUps }
    model.followUpOverride = true
    _ = await model.submit(text: "later", attachments: [])
    let send = try #require(host.seenRequests.first { $0["method"] == "agentSession.send" })
    #expect(send["params"]?["delivery"] == "queue-if-active")
    await model.stopAndClose()
  }

  @Test func aQueuedMessageStandsInTheQueueFromTheStart() async throws {
    let id = AgentSessionMutation.newOperationId()
    let stream = LockedBox<(@Sendable (JSONValue) -> Void)?>(nil)
    let host = FakeHost { request, socket in
      switch request["method"] {
      case "agentSession.subscribe":
        stream.set { socket.stream(request, $0) }
        socket.stream(request, ChatSessionModelTests.snapshot())
        socket.stream(request, ["type": "batch", "batch": [:], "working": true])
      case "agentSession.send":
        socket.succeed(request, Self.ok(["clientMessageId": .string(id), "queued": ["messageId": .string(id), "position": 0, "state": "waiting"]]))
      default: socket.succeed(request, Self.ok())
      }
    }
    let model = await ChatSessionModelTests.model(host, capabilities: [HostCapability.queuedMessages])
    model.start()
    await eventually("the turn") { model.isWorking }
    model.followUpOverride = true
    #expect(model.waitsOverComposer(alternate: false) && !model.waitsOverComposer(alternate: true))
    await model.send(text: "later", attachments: [], queue: true, id: id)
    // Taken, but not listed yet: over the composer, not in the conversation.
    #expect(model.joiningQueue.map(\.id) == [id])
    #expect(!model.rows.contains { $0.id == "pending:" + id })
    let send = try #require(stream.get())
    send(["type": "batch", "batch": [:], "queuedMessages": [ChatQueueTests.card(id, 0)]])
    await eventually("the card") { model.composerCards.map(\.id) == [id] }
    #expect(model.joiningQueue.isEmpty && !model.rows.contains { $0.id == "pending:" + id })
    // Handed to the agent: the conversation has it before the journal's row comes.
    send([
      "type": "batch", "queuedMessages": [],
      "batch": ["submissions": [["clientMessageId": "out", "dispatchState": "pending", "queuedMessageId": .string(id)]]],
    ])
    await eventually("the bubble") { model.rows.contains { $0.id == "pending:out" } }
    #expect(model.composerCards.isEmpty)
    await model.stopAndClose()
  }

  @Test func aDeletedMessageThatHadGoneSaysSo() async throws {
    let (model, _) = await Self.open([]) { _ in Self.ok(["deleted": false, "messageId": "m", "disposition": "dispatched"]) }
    #expect(await model.deleteQueued("m") == .alreadySent)
    await model.stopAndClose()
  }

  @Test func anEditKeepsTheImagesItWasGiven() async throws {
    let (model, host) = await Self.open([HostCapability.queuedMessageEdit, HostCapability.queuedMessageImageEdit]) { request in
      request["method"] == "agentSession.queuedMessageEditHold"
        ? ["status": "held", "fingerprint": "f"] : Self.ok(["status": "updated", "messageId": "m", "fingerprint": "g"])
    }
    let image: JSONValue = ["type": "image-ref", "path": "/i.png", "width": 4]
    let message = try #require(QueuedMessage(ChatQueueTests.card("m", 0, body: ["blocks": [["type": "text", "text": "a"], image]])))
    guard case .editing = await model.beginQueueEdit(message) else {
      Issue.record("not held")
      return
    }
    #expect(await model.saveQueueEdit(text: "b", filePaths: [], imagePaths: ["/i.png", "/new.png"]) == .saved)
    let update = try #require(host.seenRequests.first { $0["method"] == "agentSession.queuedMessageUpdate" })
    #expect(update["params"]?["images"] == [image, ["type": "image-ref", "path": "/new.png"]])
    #expect(update["params"]?["expectedBodyFingerprint"]?.stringValue == message.bodyFingerprint(sessionId: "session-1"))
    #expect(model.queueEdit == nil)
    await model.stopAndClose()
  }

  @Test func aFailedWaitingSendHoldsThoseBehindIt() async throws {
    let refuse = LockedBox(true)
    let (model, host) = await Self.open([]) { request in
      guard request["method"] == "agentSession.send" else { return .null }
      return refuse.get() ? ["ok": false, "refusal": ["code": "no", "message": "No"]] : Self.ok()
    }
    model.sendLater(OfflineSend(id: "1", text: "one", attachments: []))
    model.sendLater(OfflineSend(id: "2", text: "two", attachments: []))
    await eventually("the refusal") { model.offline.first?.hold == .failed }
    #expect(model.offline.map(\.text) == ["one", "two"] && model.pending.isEmpty)
    refuse.set(false)
    model.retryOffline("1")
    await eventually("both sent") { model.offline.isEmpty }
    let sent = host.seenRequests.filter { $0["method"] == "agentSession.send" }
    #expect(sent.map { $0["params"]?["envelope"]?["clientOperationId"]?.stringValue } == ["1", "1", "2"])
    await model.stopAndClose()
  }

  @Test func wordsForADeclineGoWithItOrAfterIt() async throws {
    func requests(_ takesWords: Bool) async -> [JSONValue] {
      var body: [String: JSONValue] = [
        "kind": "approval", "title": "Allow Bash?", "options": [ChatPromptTests.option("deny", "Deny", "reject_once")],
        "resolution": ["state": "pending"],
      ]
      if takesWords { body["declineFeedback"] = true }
      let (model, host) = await Self.open([], items: [Self.item("p", .object(body))]) { _ in Self.ok() }
      #expect(await model.respond(to: model.waitingPrompts[0], optionId: "deny", words: " use rg ") == nil)
      await model.stopAndClose()
      return host.seenRequests.filter { ["agentSession.respondToApproval", "agentSession.send"].contains($0["method"]?.stringValue ?? "") }
    }
    let together = await requests(true)
    #expect(together.count == 1 && together[0]["params"]?["feedback"] == "use rg")
    let after = await requests(false)
    #expect(after.count == 2 && after[0]["params"]?["feedback"] == nil)
    #expect(after.last?["params"]?["body"]?["blocks"]?[0]?["text"] == "use rg")
  }
}
