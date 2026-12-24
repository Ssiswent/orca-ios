import Foundation
import Testing

@testable import OrcaCore

/// A host with one terminal, whose stream each test scripts.
@MainActor
@Suite struct TerminalStreamTests {
  private typealias Frames = TerminalSessionModelTests

  private func model(_ host: FakeHost, features: TerminalHostFeatures = TerminalHostFeatures(), cols: Int = 40, rows: Int = 20) async
    -> TerminalSessionModel
  {
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    return TerminalSessionModel(
      api: HostAPI(connection: connection, clientId: "phone"), handle: "t", cols: cols, rows: rows, features: features)
  }

  private nonisolated static func open(
    _ request: JSONValue, _ socket: FakeHostSocket, cols: Int = 40, rows: Int = 20, resumed: Bool = false, mode: String = "auto"
  ) {
    let stream = UInt8(socket.serial)
    socket.stream(
      request,
      ["type": "subscribed", "streamId": .number(Double(stream)), "outputAck": true, "streamToken": .string("token-\(stream)"),
       "resumed": .bool(resumed), "cols": .number(Double(cols)), "rows": .number(Double(rows))])
    guard !resumed else { return }
    socket.binary(Frames.frame(2, stream: stream, #"{"cols":\#(cols),"rows":\#(rows),"displayMode":"\#(mode)","cwd":"/w"}"#))
    socket.binary(Frames.frame(3, stream: stream, "screen-\(stream)"))
    socket.binary(Frames.frame(4, stream: stream))
  }

  @Test func aDropBringsOnlyWhatWasMissed() async throws {
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "terminal.subscribe":
        let resumes = request["params"]?["resume"] != nil
        Self.open(request, socket, resumed: resumes)
        socket.binary(Frames.frame(1, stream: UInt8(socket.serial), resumes ? " more" : "é😀"))
      default:
        socket.succeed(request, .object([:]))
      }
    }
    let model = await model(host)
    var log: [String] = []
    model.onSnapshot = { log.append("screen:" + String(decoding: $0, as: UTF8.self)) }
    model.onOutput = { log.append(String(decoding: $0, as: UTF8.self)) }
    model.start()
    await eventually("the first output") { log.count == 2 }
    #expect(model.cwd == "/w")

    host.lastSocket?.drop()
    await eventually("the rest") { log == ["screen:screen-1", "é😀", " more"] }
    let second = try #require(host.seenRequests.last { $0["method"] == "terminal.subscribe" })
    #expect(second["params"]?["resume"] == ["streamToken": "token-1", "units": 3])
    #expect(model.phase == .live)

    // Leaving the tab and coming back resumes too, unless the screen is no longer trusted.
    model.stop()
    model.forgetPosition()
    model.start()
    await eventually("a third subscribe") { host.seenRequests.filter { $0["method"] == "terminal.subscribe" }.count == 3 }
    #expect(host.seenRequests.last { $0["method"] == "terminal.subscribe" }?["params"]?["resume"] == nil)
    await eventually("credit") {
      host.seenRequests.contains { $0["method"] == "terminal.ackOutput" && $0["params"] == ["streamToken": "token-2", "units": 5] }
    }
    model.stop()
  }

  @Test func asksForItsSizeUnlessTheDesktopKeepsIts() async throws {
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "terminal.subscribe":
        Self.open(request, socket, cols: 120, rows: 40, mode: socket.serial == 1 ? "auto" : "desktop")
      case "terminal.updateViewport":
        socket.succeed(request, ["updated": true, "applied": true])
        socket.binary(Frames.frame(5, stream: UInt8(socket.serial), #"{"cols":40,"rows":20,"seq":9}"#))
        // An older layout that lost the race.
        socket.binary(Frames.frame(5, stream: UInt8(socket.serial), #"{"cols":120,"rows":40,"seq":8}"#))
      default:
        socket.succeed(request, .object([:]))
      }
    }
    let model = await model(host)
    var sizes: [Int] = []
    model.onHostSize = { cols, _ in sizes.append(cols) }
    model.start()
    await eventually("the phone's size") { sizes.last == 40 }
    try await Task.sleep(for: .milliseconds(50))
    #expect(sizes.last == 40)

    host.lastSocket?.drop()
    model.forgetPosition()
    await eventually("desktop mode") { model.displayMode == .desktop }
    model.resize(cols: 60, rows: 20)
    try await Task.sleep(for: .milliseconds(200))
    #expect(host.seenRequests.filter { $0["method"] == "terminal.updateViewport" }.count == 1)

    model.toggleDisplayMode()
    await eventually("the toggle") { host.seenRequests.contains { $0["method"] == "terminal.setDisplayMode" } }
    let toggle = host.seenRequests.last { $0["method"] == "terminal.setDisplayMode" }?["params"]
    #expect(toggle?["mode"] == "auto")
    #expect(toggle?["viewport"] == ["cols": 60, "rows": 20])
    model.stop()
  }

  @Test func ordersInputWithoutWaitingForEachReply() async throws {
    let held = Held()
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "terminal.subscribe": Self.open(request, socket)
      case "terminal.openInputSession": socket.succeed(request, ["inputSessionId": "in-1"])
      case "terminal.send":
        // Nothing is answered until all three are here, so a sender that waits would never get there.
        held.add { socket.succeed(request, ["send": ["accepted": true]]) }
      default: socket.succeed(request, .object([:]))
      }
    }
    var features = TerminalHostFeatures()
    features.orderedInput = true
    let model = await model(host, features: features)
    model.start()
    await eventually("a live screen") { model.phase == .live }
    model.send("a")
    model.send("\u{1b}[A")
    model.send("\u{1b}[B")
    await eventually("three sends in flight") { held.count == 3 }
    let sent = host.seenRequests.filter { $0["method"] == "terminal.send" }
      .sorted { ($0["params"]?["inputSequence"]?["seq"]?.intValue ?? 0) < ($1["params"]?["inputSequence"]?["seq"]?.intValue ?? 0) }
    #expect(sent.map { $0["params"]?["text"] } == ["a", "\u{1b}[A", "\u{1b}[B"])
    #expect(sent.map { $0["params"]?["inputSequence"]?["seq"]?.intValue } == [1, 2, 3])
    #expect(sent.first?["params"]?["inputSequence"]?["sessionId"] == "in-1")
    held.release()
    model.stop()
  }

  @Test func aPasteCutShortIsClosed() async throws {
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "terminal.subscribe":
        Self.open(request, socket)
        socket.binary(Frames.frame(1, stream: UInt8(socket.serial), "\u{1b}[?2004h"))
      case "terminal.send":
        let text = request["params"]?["text"]?.stringValue ?? ""
        socket.succeed(request, ["send": ["accepted": .bool(text.hasPrefix("\u{1b}[200~") || text == "\u{1b}[201~")]])
      default: socket.succeed(request, .object([:]))
      }
    }
    let model = await model(host)
    #expect(await model.paste("x") == .disconnected)
    model.start()
    await eventually("paste mode") { model.modes.bracketedPaste }
    #expect(await model.paste("ls") == .sent)
    #expect(await model.paste(String(repeating: "a", count: 100_000)) == .refused)
    await eventually("the end of the paste") {
      host.seenRequests.last { $0["method"] == "terminal.send" }?["params"]?["text"] == "\u{1b}[201~"
    }
    #expect(await model.paste(String(repeating: "a", count: TerminalInput.pasteMaxBytes + 1)) == .tooLarge)
    model.stop()
  }
}

private final class Held: @unchecked Sendable {
  private let lock = NSLock()
  private var replies: [() -> Void] = []

  var count: Int { lock.withLock { replies.count } }
  func add(_ reply: @escaping () -> Void) { lock.withLock { replies.append(reply) } }
  func release() { lock.withLock { replies }.forEach { $0() } }
}
