import Foundation
import Testing

@testable import OrcaCore

@MainActor
@Suite struct DictationTests {
  /// A computer that hears a dictation: `answer` replies to one request, or nil to leave it unanswered.
  static func dictation(_ answer: @escaping @Sendable (JSONValue, FakeHostSocket) -> JSONValue?) async -> (HostDictation, FakeHost) {
    let host = FakeHost { request, socket in
      if let reply = answer(request, socket) { socket.succeed(request, reply) }
    }
    let model = await ChatSessionModelTests.model(host, capabilities: [])
    return (HostDictation(api: model.api, worktreeId: "repo::/w"), host)
  }

  static func sent(_ host: FakeHost, _ method: String) -> [JSONValue] {
    host.seenRequests.filter { $0["method"]?.stringValue == method }.compactMap { $0["params"] }
  }

  @Test func whatIsHeardBeforeTheComputerIsReadyGoesFirstAndInPieces() async throws {
    let (dictation, host) = await Self.dictation { request, _ in
      switch request["method"]?.stringValue {
      case "speech.dictation.chunk": ["text": "so far", "revision": request["params"]?["seq"] ?? .null]
      case "speech.dictation.finish": ["text": "all of it"]
      default: [:]
      }
    }
    var heard = ""
    dictation.onText = { heard = $0 }
    dictation.start(recorded: Data(repeating: 1, count: HostDictation.chunkBytes))
    dictation.append(Data(repeating: 2, count: 640))
    #expect(try await dictation.finish() == "all of it")
    #expect(heard == "so far")
    let chunks = Self.sent(host, "speech.dictation.chunk")
    let sizes = chunks.compactMap { Data(base64Encoded: $0["audioBase64"]?.stringValue ?? "")?.count }
    #expect(sizes == [HostDictation.chunkBytes, 640])
    #expect(chunks.compactMap { $0["seq"]?.doubleValue } == [0, 1])
    #expect(Self.sent(host, "speech.dictation.start").first?["worktreeId"] == "repo::/w")
  }

  @Test func aPieceLostToADropGoesAgainOnlyWhereTheComputerKnowsRepeats() async throws {
    for dedupes in [true, false] {
      let dropped = LockedBox(false)
      let (dictation, host) = await Self.dictation { request, socket in
        switch request["method"]?.stringValue {
        case "speech.dictation.start": return ["dedupesResentChunks": .bool(dedupes)]
        case "speech.dictation.finish": return ["text": "done"]
        case "speech.dictation.chunk" where !dropped.get():
          dropped.set(true)
          socket.close()
          return nil
        default: return [:]
        }
      }
      dictation.start()
      dictation.append(Data(repeating: 1, count: 320))
      let words = try? await dictation.finish()
      #expect(words == (dedupes ? "done" : nil))
      #expect(Self.sent(host, "speech.dictation.chunk").compactMap { $0["seq"]?.doubleValue } == (dedupes ? [0, 0] : [0]))
    }
  }

  @Test func refusalsThatSetupFixesAskForIt() {
    #expect(DictationFailure(RPCError(code: "runtime_error", message: "voice_dictation_disabled", data: nil)) == .needsSetup)
    #expect(DictationFailure(RPCError(code: "runtime_error", message: "voice_model_not_ready:parakeet", data: nil)) == .needsSetup)
    #expect(DictationFailure(RPCError(code: "runtime_error", message: "dictation_model_busy", data: nil)) == .refused("dictation_model_busy"))
    #expect(DictationFailure(ConnectionError.closed) == .connectionLost)
  }

  @Test func wordsLandWhereTheCaretWas() {
    let english = DictationText.insert("world", into: "hello there", at: NSRange(location: 5, length: 0))
    #expect(english.text == "hello world there")
    #expect(english.caret == 11)
    #expect(DictationText.insert("世界", into: "你好", at: NSRange(location: 2, length: 0)).text == "你好世界")
    #expect(DictationText.insert("fine", into: "I am .", at: NSRange(location: 5, length: 0)).text == "I am fine.")
  }

  @Test func wordsBeforeAPauseAreKept() {
    var transcript = DictationTranscript()
    transcript.hear("first part")
    transcript.settle()
    transcript.hear("second")
    #expect(transcript.text == "first part second")
    transcript.settle()
    transcript.hear("first part second third")
    #expect(transcript.text == "first part second third")
  }

  @Test func silenceSettingFallsBackToAMinute() {
    #expect(DictationSetup(["stopAfterSilenceSeconds": .null]).stopAfterSilenceSeconds == nil)
    #expect(DictationSetup([:]).stopAfterSilenceSeconds == 60)
    #expect(DictationSetup(["stopAfterSilenceSeconds": 30]).stopAfterSilenceSeconds == 30)
  }

  @Test func theMeterTellsSpeechFromTheRoom() {
    var meter = DictationMeter()
    for _ in 0..<20 { meter.hear([Float](repeating: 0.005, count: 800)) }
    #expect(!meter.isSpeaking)
    for _ in 0..<4 { meter.hear([Float](repeating: 0.1, count: 800)) }
    #expect(meter.isSpeaking)
  }
}
