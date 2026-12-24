import Testing

@testable import OrcaCore

struct ChatRecordTests {
  private func item(_ body: JSONValue) -> TranscriptItem? { TranscriptItem(["itemId": "row", "body": body]) }

  @Test func namesWhoAnsweredAnApproval() throws {
    func receipt(_ intent: String?, by: String, picked: String = "a") throws -> PromptReceipt {
      var option: [String: JSONValue] = ["id": "a", "label": "Stop"]
      if let intent { option["intent"] = .string(intent) }
      return try #require(
        item([
          "kind": "approval", "title": "Allow Bash?", "toolName": "Bash", "detail": #"{"command":"ls\npwd"}"#,
          "options": [.object(option)],
          "resolution": ["state": "resolved", "selectedOptionId": .string(picked), "resolvedBy": .string(by), "resolvedAt": 5],
        ])?.receipt)
    }
    let mine = try receipt("allow_once", by: "device:1")
    #expect(mine.sentence == .youAllowed && mine.tone == .allowed && mine.tool == "Bash" && mine.command == "ls\npwd")
    #expect(try receipt("reject_once", by: "trusted-local:orchestration:approval:coordinator:x").sentence == .coordinatorDenied)
    #expect(try receipt("allow_once", by: "trusted-local:orchestration:approval:").sentence == .allowed)
    #expect(try receipt("allow_once", by: "trusted-local:orchestration:approval:person:x").sentence == .youAllowed)
    #expect(try receipt("allow_always", by: "").sentence == .youAllowedForSession)
    #expect(try receipt(nil, by: "").sentence == .youAnswered("Stop"))
    #expect(try receipt(nil, by: "", picked: "gone").sentence == .youAnswered(nil))
  }

  @Test func readsAnswersAndLeavesOutSkippedQuestions() throws {
    let options: JSONValue = [["id": "x", "label": "Red (Recommended)"], ["id": "y", "label": "Blue"]]
    let receipt = try #require(
      item([
        "kind": "question", "question": "Pick",
        "questions": [
          ["id": "1", "question": "Colour?", "options": options], ["id": "2", "question": "Size?", "options": []],
          ["id": "3", "question": "Files?", "options": []],
        ],
        "resolution": [
          "state": "resolved",
          "answers": [
            ["questionId": "1", "optionIds": ["x", "y"], "other": "both"], ["questionId": "2", "optionIds": []],
            ["questionId": "3", "optionIds": [], "attachments": ["/a/b.png"]],
          ],
        ],
      ])?.receipt)
    #expect(receipt.answers.map(\.text) == ["Red · Blue · both", ""])
    #expect(receipt.answers.map(\.question) == ["Colour?", "Files?"])
    #expect(receipt.answers[1].files == ["/a/b.png"])
  }

  @Test func countsASubagentGroupsWorkOnce() throws {
    func agent(_ id: String, _ state: String, _ start: Double, _ end: Double?) throws -> ChatSubagent {
      var json: [String: JSONValue] = ["id": .string(id), "state": .string(state), "startedAt": .number(start)]
      if let end { json["settledAt"] = .number(end) }
      return try #require(ChatSubagent(.object(json)))
    }
    let done = SubagentSummary([try agent("a", "completed", 0, 100), try agent("b", "failed", 50, 150), try agent("c", "completed", 300, 400)])
    #expect(done.verdict == "failed" && done.verdictCount == 1 && done.alert == nil)
    // Two overlap and one came later: 150 + 100 of work, not the 400 between first and last.
    #expect(done.startedAt == 150 && done.settledAt == 400)
    let live = SubagentSummary([try agent("a", "failed", 0, 100), try agent("b", "working", 200, nil)])
    #expect(live.verdict == "working" && live.alert == "failed" && live.startedAt == 100 && live.settledAt == nil)
    #expect(SubagentSummary([try agent("a", "completed", 0, nil)]).startedAt == nil)
  }

  @Test func readsMailBetweenAgents() throws {
    let text = "──── From: A (a) (worker_done) ────\nSubject: Re: re: Build\nAll green\n{\"botRequest\":1}"
    func range(_ part: String) throws -> JSONValue {
      let found = try #require(text.range(of: part))
      let start = text.utf16.distance(from: text.startIndex, to: found.lowerBound)
      return [.number(Double(start)), .number(Double(start + part.utf16.count))]
    }
    let sender: (String) -> JSONValue = { ["party": ["address": .string($0)], "name": .null, "relation": "worker"] }
    let body: JSONValue = [
      "kind": "message", "role": "user", "blocks": [["type": "text", "text": .string(text)]],
      "from": [
        "kind": "agent", "senders": [sender("dispatch:d1"), sender("qa-gate")],
        "orchestration": [
          "message": "mail-notice", "mailbox": "m", "dispatchId": .null,
          "messages": [
            [
              "messageId": "1", "from": "dispatch:d1",
              "content": ["subject": try range("Re: re: Build"), "body": try range("All green"), "payload": try range("{\"botRequest\":1}")],
            ],
            ["messageId": "2", "from": "qa-gate"],
          ],
        ],
      ],
    ]
    let mail = try #require(item(body)?.mail)
    #expect(mail.heading == .worker && mail.letters.count == 2)
    #expect(mail.letters[0].subject == "Re: Build" && mail.letters[0].body == "All green" && mail.letters[0].type == "worker_done")
    #expect(mail.senders.map(\.shownName) == ["d1", "qa-gate"])
    #expect(!mail.senders[0].isScript && mail.senders[1].isScript)
  }

  @Test func aLetterKeepsTheSenderItNames() throws {
    let sender: (String) -> JSONValue = { ["party": ["address": "term_1"], "name": .string($0), "relation": "worker"] }
    func names(_ indexes: [JSONValue]) throws -> [String?] {
      let mail = try #require(
        item([
          "kind": "message", "role": "user", "blocks": [["type": "text", "text": "x"]],
          "from": [
            "kind": "agent", "senders": [.null, sender("Ava"), sender("Ben")],
            "orchestration": [
              "message": "mail-notice", "mailbox": "m",
              "messages": .array(indexes.enumerated().map { ["messageId": .string("\($0.offset)"), "from": "term_1", "senderIndex": $0.element] }),
            ],
          ],
        ])?.mail)
      #expect(Set(mail.senders.map(\.key)).count == 2)
      return mail.letters.map { $0.sender.name }
    }
    #expect(try names([2, 1]) == ["Ben", "Ava"])
    // Without a place that fits, the first sender at the address.
    #expect(try names([.null, 9]) == ["Ava", "Ava"])
  }

  @Test func readsTasksStartsAndHandOffs() throws {
    let brief = "You are working inside Orca, a multi-agent IDE.\nQuote: === TASK ===\n=== TASK ===\nFix the test"
    let task = item([
      "kind": "message", "role": "user", "blocks": [["type": "text", "text": .string(brief)]],
      "from": ["kind": "agent", "senders": [], "orchestration": ["message": "task", "runId": "r", "taskId": "t", "dispatchId": "d"]],
    ])?.mail
    #expect(task?.heading == .task && task?.text == "Fix the test")
    let worker: JSONValue = ["party": ["address": "dispatch:d"], "name": "Ava"]
    #expect(item(["kind": "agent-start", "dispatchId": "d", "worker": worker, "task": "Go"])?.mail?.heading == .started)
    #expect(
      item(["kind": "agent-start", "dispatchId": "d", "worker": worker, "task": "Go", "followUp": ["of": "c", "reopened": false]])?.mail?.heading
        == .followedUp)
    #expect(item(["kind": "agent-handoff", "launchId": "l", "agent": worker, "task": "Go"])?.mail?.heading == .handedOff)
    #expect(item(["kind": "agent-handoff", "launchId": "l", "agent": worker, "task": ""])?.mail?.heading == .startedAgent)
  }

  @Test func previewsTheFirstLineWithWords() {
    #expect(AgentMail.firstLine("```\ncode\n```\n---\n## **Done**: see [notes](a(b).md) and `x`") == "Done: see notes and x")
    #expect(AgentMail.firstLine("[^1] > [!WARNING]\n> Careful") == "Careful" || !AgentMail.firstLine("> Careful").contains(">"))
    #expect(AgentMail.firstLine("keep src/**/*.ts") == "keep src/**/*.ts")
  }
}
