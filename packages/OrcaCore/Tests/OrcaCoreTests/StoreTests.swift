import Foundation
import Testing

@testable import OrcaCore

/// Waits until `condition` holds on the main actor, or records a failure after two seconds.
@MainActor
func eventually(_ what: String, _ condition: () -> Bool) async {
  for _ in 0..<400 {
    if condition() {
      return
    }
    try? await Task.sleep(for: .milliseconds(5))
  }
  Issue.record("timed out waiting for \(what)")
}

@MainActor
@Suite struct ChatSessionModelTests {
  nonisolated static func snapshot(items: [JSONValue] = [], fence: Int = 2) -> JSONValue {
    [
      "type": "snapshot", "sessionId": "session-1", "fence": .number(Double(fence)),
      "page": ["epoch": "e1", "direction": "tail", "hasOlder": false, "items": .array(items), "removedItemIds": [], "submissions": [],
               "window": ["oldest": nil, "newest": nil, "nextCursor": ["epoch": "e1", "sequence": 0]]],
    ]
  }

  static func model(_ host: FakeHost, capabilities: Set<String> = []) async -> ChatSessionModel {
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    return ChatSessionModel(
      api: HostAPI(connection: connection, clientId: "phone-1"), sessionId: "session-1", capabilities: capabilities, connectionId: nil)
  }

  @Test func readsTheChoicesAgainAfterAReadThatFailed() async throws {
    let asked = LockedBox(0)
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "agentSession.options":
        asked.set(asked.get() + 1)
        if asked.get() == 1 {
          socket.reply(["id": request["id"] ?? .null, "ok": false, "error": ["code": "internal", "message": "not yet"]])
        } else {
          socket.succeed(request, ["models": [["id": "m1", "label": "One"]], "model": "m1"])
        }
      default:
        socket.succeed(request, .null)
      }
    }
    let model = await Self.model(host)
    model.optionsRetryWaits = [.milliseconds(20), .milliseconds(20)]
    await model.loadOptions()
    #expect(model.options == nil)
    await eventually("the second read") { model.options != nil }
    #expect(model.options?.models.map(\.id) == ["m1"])
    await model.stopAndClose()
  }

  @Test func theLastPickedModelStartsTheNextChat() throws {
    let defaults = try #require(UserDefaults(suiteName: "new-chat-model-test"))
    defer { defaults.removePersistentDomain(forName: "new-chat-model-test") }
    let (host, other) = (UUID(), UUID())
    let options = ChatOptions([
      "models": [
        ["id": "opus", "label": "Opus", "efforts": [["id": "high", "value": "high", "label": "High"]]],
        ["id": "haiku", "label": "Haiku"],
      ],
      "current": ["model": "opus", "effort": "high"],
    ])
    func saved(_ host: UUID) -> [String: String] { NewChatModel.options(agent: "claude", host: host, in: defaults) }
    #expect(saved(host).isEmpty)
    NewChatModel.remember("fastMode", "on", running: options, agent: "claude", host: host, in: defaults)
    #expect(saved(host).isEmpty)
    NewChatModel.remember("effort", "high", running: options, agent: "claude", host: host, in: defaults)
    #expect(saved(host) == ["model": "opus", "effort": "high"])
    // An effort the new model doesn't have stays behind.
    NewChatModel.remember("model", "haiku", running: options, agent: "claude", host: host, in: defaults)
    #expect(saved(host) == ["model": "haiku"])
    #expect(saved(other).isEmpty)
  }

  @Test func aChatOpenedBeforeAnUpdateGainsWhatTheNewOrcaCanDo() async throws {
    let updated = LockedBox(false)
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "status.get":
        let gained: JSONValue = [.string(HostCapability.switchAgent), .string(HostCapability.stagedAgent)]
        socket.succeed(request, ["capabilities": updated.get() ? gained : []])
      default: socket.succeed(request, [:])
      }
    }
    let offer = PairingOffer(endpoint: "ws://host.test:6768", deviceToken: "token", publicKeyB64: host.publicKeyB64)
    let session = HostSession(host: PairedHost(name: "Synthetic desktop", offer: offer), clientId: "phone-1", dialer: host, logStore: nil)
    session.start()
    await eventually("the old Orca's status") { session.status != nil }
    let model = ChatSessionModel(
      api: session.api, sessionId: "session-1", capabilities: session.status?.capabilities ?? [], connectionId: nil, host: session,
      agent: "claude")
    #expect(!model.canSwitchAgent)

    updated.set(true)
    try #require(host.lastSocket).drop()
    await eventually("the new Orca's status") { model.canSwitchAgent }
    await model.hostChanged()
    await eventually("the feed of staged agents") { host.seenRequests.contains { $0["method"] == "agentSession.subscribeStatus" } }
    session.stop()
  }

  @Test func sendsShowAtOnceAndGiveWayToTheJournal() async throws {
    let subscribeRequest = LockedBox<JSONValue?>(nil)
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "agentSession.subscribe":
        subscribeRequest.set(request)
        socket.stream(request, Self.snapshot())
      case "agentSession.send":
        socket.succeed(request, ["ok": true, "replayed": false, "fence": 3, "cursor": ["epoch": "e1", "sequence": 1], "value": [:]])
      default:
        socket.succeed(request, .null)
      }
    }
    let model = await Self.model(host)
    model.start()
    await eventually("the snapshot") { model.phase == .ready }

    await model.send(text: "ship it  ", attachments: [])
    #expect(model.pending.map(\.text) == ["ship it  "])
    #expect(model.pending.first?.state == .sending)
    #expect(model.transcript.fence == 3)

    let send = try #require(host.seenRequests.first { $0["method"] == "agentSession.send" })
    let operationId = try #require(send["params"]?["envelope"]?["clientOperationId"]?.stringValue)
    #expect(send["params"]?["envelope"]?["expectedRuntimeFence"] == 2)
    #expect(send["params"]?["body"]?["blocks"] == [["type": "text", "text": "ship it"]])
    #expect(model.rows.last?.id == "pending:" + operationId)

    // The journal names the send and carries the user's row: the local bubble steps aside.
    host.lastSocket?.stream(try #require(subscribeRequest.get()), [
      "type": "batch", "sessionId": "session-1",
      "batch": [
        "cursor": ["epoch": "e1", "sequence": 1], "removedItemIds": [],
        "items": [ChatTranscriptTests.item("u1", 1, body: ChatTranscriptTests.message("user", "ship it"))],
        "submissions": [["clientMessageId": .string(operationId), "dispatchState": "accepted", "providerItemId": "u1"]],
      ],
    ])
    await eventually("the journal row") { model.pending.isEmpty }
    #expect(model.rows.map(\.id) == ["u1"])
    model.stop()
    await model.stopAndClose()
  }

  @Test(arguments: ["accepted", "pending"]) func aSendOfOnlyAFileGivesWayToTheJournal(state: String) async throws {
    let subscribeRequest = LockedBox<JSONValue?>(nil)
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "agentSession.subscribe":
        subscribeRequest.set(request)
        socket.stream(request, Self.snapshot())
      case "agentSession.send":
        socket.succeed(request, ["ok": true, "replayed": false, "fence": 3, "cursor": ["epoch": "e1", "sequence": 1], "value": [:]])
      default:
        socket.succeed(request, .null)
      }
    }
    let model = await Self.model(host)
    model.start()
    await eventually("the snapshot") { model.phase == .ready }

    let path = "/orca/agent-session-attachments/0a1b2c3d-0000-4000-8000-0123456789ab/Pasted Text.txt"
    var file = OutgoingAttachment(kind: .file, name: "Pasted Text.txt", data: Data())
    file.uploadedPath = path
    await model.send(text: "", attachments: [file])
    let operationId = try #require(model.pending.first?.id)
    host.lastSocket?.stream(try #require(subscribeRequest.get()), [
      "type": "batch", "sessionId": "session-1",
      "batch": [
        "cursor": ["epoch": "e1", "sequence": 1], "removedItemIds": [],
        "items": [ChatTranscriptTests.item("orca:" + operationId, 1, body: ChatTranscriptTests.message("user", "@\"\(path)\""))],
        "submissions": [["clientMessageId": .string(operationId), "dispatchState": .string(state), "providerItemId": "claude:s:u"]],
      ],
    ])
    await eventually("the journal row") { !model.transcript.items.isEmpty }
    #expect(model.rows.map(\.id) == ["orca:" + operationId])
    model.stop()
    await model.stopAndClose()
  }

  @Test func marksRefusedAndUnansweredSendsDifferently() async throws {
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "agentSession.subscribe":
        socket.stream(request, Self.snapshot())
      case "agentSession.send":
        if request["params"]?["body"]?["blocks"]?[0]?["text"] == "refuse me" {
          socket.succeed(request, ["ok": false, "refusal": ["code": "agent_session_conflict", "message": "Another device is driving this chat."]])
        } else {
          socket.drop()
        }
      default:
        socket.succeed(request, .null)
      }
    }
    let model = await Self.model(host)
    model.start()
    await eventually("the snapshot") { model.phase == .ready }

    await model.send(text: "refuse me", attachments: [])
    #expect(model.pending.first?.state == .refused(.init(code: "agent_session_conflict", message: "Another device is driving this chat.", write: .send)))
    #expect(model.discard(model.pending[0].id)?.text == "refuse me")

    // The socket dies with the write on the wire: unknown, never "failed".
    await model.send(text: "lost reply", attachments: [])
    #expect(model.pending.first?.state == .unconfirmed)
    await model.stopAndClose()
  }

  @Test func refusesFilesTheHostCannotTakeBeforeSendingAnything() async throws {
    let host = FakeHost { request, socket in
      if request["method"] == "agentSession.subscribe" {
        socket.stream(request, Self.snapshot())
      } else {
        socket.succeed(request, .null)
      }
    }
    let model = await Self.model(host)
    model.start()
    await eventually("the snapshot") { model.phase == .ready }
    await model.send(text: "see file", attachments: [OutgoingAttachment(kind: .file, name: "a.pdf", data: Data([1]))])
    guard case .notUploaded(.unsupported) = model.pending.first?.state else {
      Issue.record("expected a failed send")
      return
    }
    #expect(!host.seenRequests.contains { $0["method"] == "agentSession.send" })
    await model.stopAndClose()
  }

  @Test func stopsByConversationOrByTurn() async throws {
    let running = ChatTranscriptTests.item("t1", 1, body: ["kind": "turn", "turnId": "turn-9", "state": "running"])
    let host = FakeHost { request, socket in
      if request["method"] == "agentSession.subscribe" {
        socket.stream(request, Self.snapshot(items: [running]))
      } else {
        socket.succeed(request, ["ok": true, "replayed": false, "fence": 2, "value": ["cancelled": true]])
      }
    }
    let byTurn = await Self.model(host)
    byTurn.start()
    await eventually("the snapshot") { byTurn.isWorking }
    await byTurn.stopTurn()
    #expect(byTurn.isStopping)
    let cancel = try #require(host.seenRequests.first { $0["method"] == "agentSession.cancel" })
    #expect(cancel["params"]?["turnId"] == "turn-9")
    await byTurn.stopAndClose()

    let byConversation = await Self.model(host, capabilities: [HostCapability.conversationStop])
    byConversation.start()
    await eventually("the snapshot") { byConversation.isWorking }
    await byConversation.stopTurn()
    let second = try #require(host.seenRequests.last { $0["method"] == "agentSession.cancel" })
    #expect(second["params"]?["turnId"] == nil)
    await byConversation.stopAndClose()
  }
}

extension ChatSessionModel {
  /// Test teardown: ends the stream loop and the connection under it.
  func stopAndClose() async {
    stop()
    await apiForTests.connection.close()
  }
}

final class LockedBox<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value

  init(_ value: Value) {
    self.value = value
  }

  func get() -> Value {
    lock.withLock { value }
  }

  func set(_ next: Value) {
    lock.withLock { value = next }
  }
}

@MainActor
@Suite struct TerminalSessionModelTests {
  nonisolated static func frame(_ opcode: UInt8, stream: UInt8, _ payload: String = "") -> [UInt8] {
    [0x74, 1, opcode, 0, stream, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0] + Array(payload.utf8)
  }

  @Test func loadsTheSnapshotFeedsOutputAndRecoversAfterAReconnect() async throws {
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "terminal.subscribe":
        // The stream id differs per socket, as it does on a real host.
        let stream = UInt8(socket.serial)
        socket.stream(request, ["type": "subscribed", "streamId": .number(Double(stream)), "cols": 80, "rows": 24])
        socket.binary(Self.frame(2, stream: stream, #"{"cols":80,"rows":24}"#))
        socket.binary(Self.frame(3, stream: stream, "screen-\(socket.serial)"))
        socket.binary(Self.frame(4, stream: stream))
        socket.binary(Self.frame(1, stream: stream, "$ "))
      case "terminal.updateViewport":
        socket.succeed(request, ["updated": true, "applied": true])
      default:
        socket.succeed(request, ["send": ["accepted": true]])
      }
    }
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    let model = TerminalSessionModel(api: HostAPI(connection: connection, clientId: "phone-1"), handle: "term-1", cols: 40, rows: 20)
    var log: [String] = []
    var hostSize: [Int] = []
    model.onSnapshot = { log.append("snapshot:" + String(decoding: $0, as: UTF8.self)) }
    model.onOutput = { log.append("output:" + String(decoding: $0, as: UTF8.self)) }
    model.onHostSize = { hostSize = [$0, $1] }
    model.start()
    await eventually("the first screen") { log == ["snapshot:screen-1", "output:$ "] }
    #expect(model.phase == .live)
    #expect(hostSize == [80, 24])

    let subscribe = try #require(host.seenRequests.first { $0["method"] == "terminal.subscribe" })
    #expect(subscribe["params"]?["viewport"] == ["cols": 40, "rows": 20])
    #expect(subscribe["params"]?["client"] == ["id": "phone-1", "type": "mobile"])
    #expect(subscribe["params"]?["capabilities"] == ["terminalBinaryStream": 1, "outputAck": 1])
    #expect(subscribe["params"]?["intent"] == "user")

    model.send("ls")
    model.send("\u{1b}[A")
    model.resize(cols: 50, rows: 30)
    await eventually("input and resize") {
      host.seenRequests.filter { $0["method"] == "terminal.send" }.count == 2
        && host.seenRequests.contains { $0["method"] == "terminal.updateViewport" }
    }
    #expect(host.seenRequests.filter { $0["method"] == "terminal.send" }.map { $0["params"]?["text"] } == ["ls", "\u{1b}[A"])

    // After a drop the replayed subscription carries the new size and brings a fresh screen.
    host.lastSocket?.drop()
    await eventually("the replayed screen") { log.suffix(2) == ["snapshot:screen-2", "output:$ "] }
    let replay = try #require(host.seenRequests.last { $0["method"] == "terminal.subscribe" })
    #expect(replay["params"]?["viewport"] == ["cols": 50, "rows": 30])
    #expect(replay["params"]?["intent"] == nil)

    model.stop()
    try await Task.sleep(for: .milliseconds(30))
    _ = try await connection.request("flush")
    let release = try #require(host.seenRequests.last { $0["method"] == "terminal.unsubscribe" })
    #expect(release["params"]?["subscriptionId"] == "term-1:phone-1")
    await connection.close()
  }
}
