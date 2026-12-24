import Testing

@testable import OrcaCore

struct ChatContextUsageTests {
  private func turn(_ id: String, _ sequence: Int, _ usage: JSONValue, revision: Int = 1) -> JSONValue {
    [
      "itemId": .string(id), "sequence": .number(Double(sequence)), "sequenceIndex": 0, "revision": .number(Double(revision)), "observedAt": 1,
      "body": ["kind": "turn", "turnId": .string(id), "state": "completed", "contextUsage": usage],
    ]
  }

  private func estimate(_ tokens: Int, at: Double) -> JSONValue {
    ["kind": "estimate", "usage": ["inputTokens": .number(Double(tokens)), "cacheCreationInputTokens": 0, "cacheReadInputTokens": 0, "outputTokens": 5], "capturedAt": .number(at)]
  }

  private func report(_ tokens: Int, at: Double) -> JSONValue {
    [
      "kind": "report", "model": "m", "usedTokens": .number(Double(tokens)), "windowTokens": 200_000, "percentage": .number(Double(tokens) / 2000),
      "categories": [["name": "Messages", "tokens": .number(Double(tokens))]], "capturedAt": .number(at),
    ]
  }

  private func batch(_ items: [JSONValue], extra: [String: JSONValue] = [:]) -> JSONValue {
    var frame: [String: JSONValue] = ["type": "batch", "batch": ["items": .array(items)]]
    frame.merge(extra) { $1 }
    return .object(frame)
  }

  private var window: JSONValue { ["tokens": 200_000, "capturedAt": 1] }

  /// What the host said as the chat opened: 80% used.
  private var opened: ChatContextFacts? { ChatContextFacts(["used": estimate(160_000, at: 1), "window": window]) }

  @Test func compactingReplacesWhatTheChatOpenedWith() {
    var chat = ChatTranscript()
    #expect(chat.contextUsage(whole: opened, floor: nil)?.percentLeft == 20)

    // Just compacted, nobody knows yet: no old number stands in.
    chat.apply(batch([turn("t1", 5, ["used": ["kind": "unknown", "capturedAt": 2]])]))
    #expect(chat.contextUsage(whole: opened, floor: nil) == nil)

    // The provider's own report brings the breakdown with it.
    chat.apply(batch([turn("t1", 5, ["used": report(20_000, at: 3), "window": window], revision: 2)]))
    let usage = chat.contextUsage(whole: opened, floor: nil)
    #expect(usage?.percentLeft == 90)
    #expect(usage?.estimated == false)
    #expect(usage?.categories.map(\.name) == ["Messages"])
  }

  @Test func theNewestTurnSpeaksAndOlderOnesFillTheWindow() {
    var chat = ChatTranscript()
    chat.apply(batch([
      turn("t1", 1, ["used": estimate(20_000, at: 1), "window": window]), turn("t2", 2, ["used": estimate(50_000, at: 2)]),
    ]))
    #expect(chat.contextUsage(whole: nil, floor: nil)?.percentLeft == 75)
  }

  @Test func aRunningTurnsReadingLeadsUntilItIsCleared() {
    var chat = ChatTranscript()
    chat.apply(batch([turn("t1", 1, ["used": estimate(20_000, at: 1), "window": window])], extra: ["contextUsage": ["used": estimate(100_000, at: 5)]]))
    #expect(chat.contextUsage(whole: nil, floor: nil)?.percentLeft == 50)
    chat.apply(batch([], extra: ["working": true]))
    #expect(chat.contextUsage(whole: nil, floor: nil)?.percentLeft == 50)
    chat.apply(batch([], extra: ["contextUsage": .null]))
    #expect(chat.contextUsage(whole: nil, floor: nil)?.percentLeft == 90)
  }

  @Test func aClearForgetsEverythingBeforeIt() {
    var chat = ChatTranscript()
    chat.apply(batch([
      turn("t1", 1, ["used": estimate(20_000, at: 1), "window": window]),
      ["itemId": "c", "sequence": 3, "sequenceIndex": 0, "revision": 1, "observedAt": 1, "body": ["kind": "status", "text": "Cleared", "contextClear": ["kind": "clear"]]],
    ]))
    #expect(chat.contextUsage(whole: opened, floor: nil) == nil)
  }

  @Test func aShareOfTheWindowAloneStillReads() {
    let usage = ChatTranscript().contextUsage(whole: ChatContextFacts(["used": ["kind": "percentage", "percentage": 41.6, "capturedAt": 1]]), floor: nil)
    #expect(usage?.percentage == 42)
    #expect(usage?.windowTokens == 0)
  }
}
