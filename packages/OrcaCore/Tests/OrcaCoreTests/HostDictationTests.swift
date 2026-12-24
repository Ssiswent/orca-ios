import Foundation
import Testing

@testable import OrcaCore

@Suite struct HostDictationTests {
  private static func chunks(_ host: FakeHost) -> [JSONValue] {
    host.seenRequests.filter { $0["method"]?.stringValue == "speech.dictation.chunk" }.compactMap { $0["params"] }
  }

  private static func host(
    dedupes: Bool = true, onChunk: @escaping @Sendable (Int, JSONValue, FakeHostSocket) -> Bool = { _, _, _ in true }
  ) -> FakeHost {
    let seen = Counter()
    return FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "speech.dictation.start":
        socket.succeed(request, dedupes ? ["dedupesResentChunks": true] : [:])
      case "speech.dictation.chunk":
        guard onChunk(seen.next(), request, socket) else { return }
        socket.succeed(request, ["text": "hello", "revision": 1])
      case "speech.dictation.finish":
        socket.succeed(request, ["text": " hello world "])
      default:
        socket.succeed(request, [:])
      }
    }
  }

  private func connect(_ host: FakeHost) async -> OrcaConnection {
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    await waitFor(.connected, on: connection)
    return connection
  }

  @Test func holdsAudioUntilTheHostStartsThenSplitsItInOrder() async throws {
    let host = Self.host()
    let connection = await connect(host)
    let dictation = HostDictation(connection: connection)
    // Twelve seconds, heard before the host agreed: three chunks, none over five seconds.
    await dictation.hear(Data(repeating: 1, count: 32_000 * 12))
    #expect(Self.chunks(host).isEmpty)
    // Stopped before the host has answered: the finish still goes last.
    async let text = dictation.finish()
    try await dictation.start(worktreeId: "w1")
    #expect(try await text == "hello world")
    let methods = host.seenRequests.compactMap { $0["method"]?.stringValue }.filter { $0.hasPrefix("speech.") }
    #expect(methods.first == "speech.dictation.start" && methods.last == "speech.dictation.finish")
    let sent = Self.chunks(host).sorted { $0["seq"]!.doubleValue! < $1["seq"]!.doubleValue! }
    #expect(sent.map { $0["seq"]?.doubleValue } == [0, 1, 2])
    #expect(sent.map { Data(base64Encoded: $0["audioBase64"]!.stringValue!)!.count } == [160_000, 160_000, 64_000])
    #expect(sent.allSatisfy { $0["sampleRate"]?.doubleValue == 16_000 })
    await connection.close()
  }

  @Test func resendsTheSameNumberAfterADropOnlyWhenTheHostDedupes() async throws {
    for dedupes in [true, false] {
      let host = Self.host(dedupes: dedupes) { count, _, socket in
        if count == 1 {
          socket.drop()
          return false
        }
        return true
      }
      let connection = await connect(host)
      let dictation = HostDictation(connection: connection)
      try await dictation.start()
      await dictation.hear(Data(repeating: 0, count: 3_200))
      #expect(try await dictation.finish() == "hello world")
      #expect(Self.chunks(host).map { $0["seq"]?.doubleValue } == (dedupes ? [0, 0] : [0]))
      await connection.close()
    }
  }

  @Test func givesUpWhenTheConnectionFallsBehind() async throws {
    let host = Self.host { _, _, _ in false }
    let connection = await connect(host)
    let dictation = HostDictation(connection: connection)
    try await dictation.start()
    for _ in 0..<31 { await dictation.hear(Data(repeating: 0, count: 32_000)) }
    var last: HostDictation.Event?
    for await event in dictation.events { last = event }
    #expect(last == .failed(.connectionTooSlow, message: nil))
    await connection.close()
  }

  @Test func readsSilenceAndSpellingsLeniently() {
    #expect(DictationSetup([:]).stopAfterSilenceSeconds == 60)
    #expect(DictationSetup(["stopAfterSilenceSeconds": .null]).stopAfterSilenceSeconds == nil)
    #expect(DictationSetup(["stopAfterSilenceSeconds": 120]).stopAfterSilenceSeconds == 120)
    #expect(DictationSetup(["stopAfterSilenceSeconds": 7]).stopAfterSilenceSeconds == 60)
    #expect(DictationSetup(["dictationTerms": [["term": " Orca "], ["term": "Orca"], ["heardAs": "x"], 3]]).dictationTerms == ["Orca"])
  }

  @Test func tellsSpeechFromSilence() {
    #expect(!DictationAudio.isSpeech(Data(repeating: 0, count: 3_200)))
    #expect(DictationAudio.isSpeech(Data((0..<1_600).flatMap { _ in [UInt8(0), UInt8(0x10)] })))
  }
}

private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0
  func next() -> Int {
    lock.withLock {
      value += 1
      return value
    }
  }
}
