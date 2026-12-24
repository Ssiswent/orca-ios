import Testing

@testable import OrcaCore

struct TurnSummaryTests {
  private func call(_ id: String, _ name: String, _ input: JSONValue = [:], state: String = "completed") -> TranscriptItem {
    TranscriptItem([
      "itemId": .string(id), "revision": 1,
      "body": ["kind": "tool-call", "name": .string(name), "callId": .string(id), "input": input, "state": .string(state)],
    ])!
  }

  @Test func countsFilesOnceAndSaysEditsFirst() {
    let summary = TurnSummary([
      call("1", "Bash", ["command": "ls"]), call("2", "Read", ["file_path": "/a"]),
      call("3", "Edit", ["file_path": "/a.swift", "old_string": "a", "new_string": "b"]),
      call("4", "Edit", ["file_path": "/a.swift", "old_string": "b", "new_string": "c"]),
      call("5", "Bash", ["command": "false"], state: "failed"),
    ])
    #expect(summary.clauses == [.init(category: .fileChange, count: 1), .init(category: .command, count: 2), .init(category: .read, count: 1)])
    #expect(summary.failed == 1)
  }

  @Test func slackMarkupReadsAsWords() {
    #expect(SlackMarkup.plain("hi <@U1|Sam>, see <https://a.b|the doc> in <#C1|dev> &lt;3 <!here>") == "hi @Sam, see the doc in #dev <3 @here")
    #expect(SlackMarkup.plain("<@U1> <https://a.b>") == "@user https://a.b")
  }
}
