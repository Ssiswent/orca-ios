import Foundation
import Testing

@testable import OrcaCore

struct ChatReadTests {
  private func row(_ sequence: Int, epoch: String = "e", body: JSONValue? = nil) -> JSONValue {
    [
      "itemId": .string("i\(sequence)"), "sequence": .number(Double(sequence)), "revision": 1,
      "body": body ?? ["kind": "message", "role": "assistant", "blocks": [["type": "text", "text": .string("\(sequence)")]]],
    ]
  }

  private func cursor(_ sequence: Int, _ epoch: String = "e") -> JSONValue {
    ["epoch": .string(epoch), "sequence": .number(Double(sequence))]
  }

  private func page(_ range: ClosedRange<Int>, epoch: String = "e", older: Bool = true) -> JSONValue {
    [
      "epoch": .string(epoch), "liveCursor": cursor(range.upperBound, epoch), "hasOlder": .bool(older),
      "window": ["oldest": cursor(range.lowerBound, epoch), "newest": cursor(range.upperBound, epoch)],
      "items": .array(range.map { row($0) }),
    ]
  }

  @Test func reconnectKeepsPagesItsSnapshotJoins() {
    var transcript = ChatTranscript()
    transcript.apply(["type": "snapshot", "page": page(10...12)])
    transcript.prepend(page: page(5...9, older: false))
    #expect(transcript.items.count == 8 && !transcript.hasOlder)
    transcript.apply(["type": "snapshot", "page": page(12...15)])
    #expect(transcript.items.map(\.sequence) == Array(5...15) && !transcript.hasOlder)
    // A gap, or another numbering, starts over.
    transcript.apply(["type": "snapshot", "page": page(20...21)])
    #expect(transcript.items.map(\.sequence) == [20, 21] && transcript.hasOlder)
    transcript.apply(["type": "snapshot", "page": page(21...22, epoch: "f")])
    #expect(transcript.items.map(\.sequence) == [21, 22])
  }

  @Test func aClearEndsTheHistory() {
    var transcript = ChatTranscript()
    transcript.apply(["type": "snapshot", "page": page(1...3)])
    #expect(transcript.clearSequence == 0 && transcript.hasOlder)
    let divider = row(4, body: ["kind": "status", "text": "Context cleared", "contextClear": ["state": "applied"]])
    transcript.apply(["type": "batch", "batch": ["cursor": cursor(4), "items": [divider]]])
    #expect(transcript.clearSequence == 4 && !transcript.hasOlder)
  }

  @Test func tellsALastingReadRefusalFromAPassingOne() {
    func failure(_ code: String, _ reason: String? = nil) -> ChatReadFailure {
      var refusal: [String: JSONValue] = ["code": .string(code)]
      if let reason { refusal["details"] = ["reason": .string(reason)] }
      return ChatReadFailure(RPCError(code: "runtime_error", message: code, data: ["refusal": .object(refusal)]))
    }
    #expect(failure("agent_session_journal_unreadable", "journalCorrupt").isFinal)
    #expect(failure("agent_session_journal_unreadable", "journalWrittenByNewerOrca").isFinal)
    #expect(!failure("agent_session_journal_unreadable", "journalUnavailable").isFinal)
    #expect(failure("agent_session_ownership_unknown").isPassing)
    #expect(failure("agent_session_journal_unreadable").message.isEmpty)
    #expect(ChatReadFailure(RPCError(code: "runtime_error", message: "agent_session_ownership_unknown", data: nil)).isPassing)
  }
}
