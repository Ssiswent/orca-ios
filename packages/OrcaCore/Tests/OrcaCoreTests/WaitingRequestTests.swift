import Foundation
import Testing

@testable import OrcaCore

@Suite struct WaitingRequestTests {
  private func piece(_ version: String, _ json: String?, next: Int? = nil, session: String = "s") -> JSONValue {
    var piece: [String: JSONValue] = ["marker": ["sessionId": .string(session), "version": .string(version)]]
    if let json { piece["json"] = .string(json) } else { piece["restart"] = true }
    piece["nextCursor"] = next.map { .number(Double($0)) } ?? .null
    return .object(piece)
  }

  private let row = #"[{"itemId":"a","revision":2,"body":{"kind":"approval","title":"Run?","options":[{"id":"allow","label":"Allow"}],"resolution":{"state":"pending"}}}]"#

  @Test func putsPiecesTogetherUnderTheHostsVersion() throws {
    var reader = CurrentRequestsReader(sessionId: "s")
    #expect(try reader.take(piece("v1", nil)) == nil)
    #expect(reader.version == "v1")
    let half = row.index(row.startIndex, offsetBy: 40)
    #expect(try reader.take(piece("v1", String(row[..<half]), next: 40)) == nil)
    #expect(reader.cursor == 40)
    let items = try reader.take(piece("v1", String(row[half...])))
    #expect(items?.map(\.id) == ["a"])
    #expect(items?.first?.revision == 2)
  }

  @Test func startsAgainWhenTheRequestsMoveOn() throws {
    var reader = CurrentRequestsReader(sessionId: "s")
    _ = try reader.take(piece("v1", nil))
    _ = try reader.take(piece("v1", "[{", next: 2))
    #expect(try reader.take(piece("v2", nil)) == nil)
    #expect(reader.cursor == 0)
    #expect(try reader.take(piece("v2", "[]")) == [])
  }

  @Test func refusesWhatDoesNotFit() throws {
    var reader = CurrentRequestsReader(sessionId: "s")
    #expect(throws: (any Error).self) { try reader.take(piece("v1", "[]")) }
    #expect(throws: (any Error).self) { try reader.take(piece("v1", nil, session: "other")) }
    _ = try reader.take(piece("v1", nil))
    #expect(throws: (any Error).self) { try reader.take(piece("v1", nil)) }
    #expect(throws: (any Error).self) { try reader.take(piece("v1", "x", next: 0)) }
  }

  @Test func aNewRevisionIsAnotherRequest() throws {
    let item = try #require(TranscriptItem(try JSONDecoder().decode([JSONValue].self, from: Data(row.utf8))[0]))
    let seen = WaitingRequest(fence: 3, item: item)
    var changed = item
    changed.revision = 3
    #expect(seen.isSame(as: seen))
    #expect(!seen.isSame(as: WaitingRequest(fence: 4, item: item)))
    #expect(!seen.isSame(as: WaitingRequest(fence: 3, item: changed)))
    #expect(!seen.isSame(as: WaitingRequest(fence: 3, item: nil)))
  }

  @Test func aChatTakesInRequestsItsRowsLeaveOut() throws {
    let request = try #require(TranscriptItem(try JSONDecoder().decode([JSONValue].self, from: Data(row.utf8))[0]))
    func chat(_ rows: [JSONValue], actionable: [JSONValue]) -> ChatTranscript {
      var transcript = ChatTranscript()
      transcript.apply(["type": "snapshot", "page": ["items": .array(rows)], "actionablePromptIds": .array(actionable)])
      return transcript
    }
    #expect(ChatSessionModel.waiting(in: chat([], actionable: ["a"]), requests: [request]).map(\.id) == ["a"])
    #expect(ChatSessionModel.waiting(in: chat([], actionable: []), requests: [request]).isEmpty)
    let cut: JSONValue = [
      "itemId": "a", "revision": 2, "shortened": true,
      "body": ["kind": "approval", "title": "Ru…", "options": [], "resolution": ["state": "pending"]],
    ]
    let waiting = ChatSessionModel.waiting(in: chat([cut], actionable: ["a"]), requests: [request])
    #expect(waiting.map { $0.prompt?.title } == ["Run?"])
  }
}
