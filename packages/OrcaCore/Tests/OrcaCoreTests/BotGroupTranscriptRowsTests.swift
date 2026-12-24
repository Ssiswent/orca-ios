import Testing

@testable import OrcaCore

@Suite struct BotGroupTranscriptRowsTests {
  private static let owner: JSONValue = ["kind": "owner"]
  private static let avery: JSONValue = ["kind": "bot", "id": "avery", "name": "Avery"]
  private static let morgan: JSONValue = ["kind": "bot", "id": "morgan", "name": "Morgan"]

  @Test func keepsCompleteMarkdownAndGroupsBySenderIdentity() throws {
    let markdown = """
      ## Sample heading

      A **bold** word and `inline_code`.

      1. Ordered
      2. Example

      - Bullet

      > Quoted words

      ```swift
      let sample = 42
      ```

      [Site](https://example.com) and [item](item:42).
      Literal \\* and unmatched **marks.
      """
    let long = String(repeating: "This sample paragraph wraps across several lines.\n\n", count: 20)
    let messages = try [
      post(1, author: Self.owner, text: "Could you check **the sample**?"),
      post(2, author: Self.avery, text: markdown),
      post(3, author: Self.avery, text: long),
      post(4, author: Self.morgan, text: long),
      post(5, author: Self.morgan, text: "Morgan followed up"),
    ]
    let rows = BotGroupTranscriptRow.rows(messages: messages, replies: [])
    #expect(rows.map(\.id) == ["post:1", "post:2", "post:3", "post:4", "post:5"])
    #expect(rows[0].content == .owner(text: "Could you check **the sample**?", images: [], time: 1))
    #expect(rows[1].content == .reply(text: markdown, name: "Avery", botId: "avery", time: 2, remote: false))
    #expect(rows[2].content == .reply(text: long, name: "Avery", botId: "avery", time: 3, remote: false))
    #expect(rows[3].content == .reply(text: long, name: "Morgan", botId: "morgan", time: 4, remote: false))
    #expect(rows[4].content == .reply(text: "Morgan followed up", name: "Morgan", botId: "morgan", time: 5, remote: false))
    #expect(!rows[1].continues(rows[0]))
    #expect(rows[2].continues(rows[1]))
    #expect(!rows[3].continues(rows[2]))
  }

  @Test func rendersTypedEventsAndPreservesDetachedReplyOrder() throws {
    let reply: JSONValue = ["operationId": "answer", "botName": "Morgan", "botId": "morgan", "reply": "**Done**"]
    let detached: BotGroupReply = try JSONValue.object([
      "order": ["after": 1, "reply": 1], "turn": reply,
    ]).decode()
    let messages = try [
      post(1, author: Self.owner, text: "Please check", fields: ["turns": .array([reply])]),
      post(2, author: Self.avery, text: "fallback event prose", fields: [
        "requester": ["name": "Avery", "told": true],
        "turns": [["operationId": "later", "botName": "Morgan", "botId": "morgan"]],
      ]),
      post(3, author: Self.morgan, text: "not used", fields: ["answeredBy": ["name": "Avery"]]),
      post(4, author: Self.morgan, text: "not used", fields: ["rootRequestId": "1"]),
      post(5, author: Self.morgan, text: "not used", fields: ["fromItems": true]),
      post(6, author: Self.morgan, text: "not used", fields: ["pausedAfter": 4]),
    ]
    let rows = BotGroupTranscriptRow.rows(messages: messages, replies: [detached])
    #expect(rows.map(\.id) == [
      "post:1", "turn:answer", "turn:answer:reply", "post:2", "turn:later", "post:3", "post:4", "post:5", "post:6",
    ])
    #expect(state(rows[1]) == .ended)
    #expect(state(rows[4]) == .starting)
    #expect(rows[2].content == .reply(text: "**Done**", name: "Morgan", botId: "morgan", time: nil, remote: false))
    #expect(rows[3].content == .activity(.told(from: "Avery", to: "Morgan")))
    #expect(rows[5].content == .activity(.readReply(bot: "Morgan", peer: "Avery")))
    #expect(rows[6].content == .activity(.followedUp(bot: "Morgan")))
    #expect(rows[7].content == .activity(.readItems(bot: "Morgan")))
    #expect(rows[8].content == .activity(.paused(count: 4)))
  }

  private static func live(_ rows: [JSONValue], submissions: [JSONValue], queued: [JSONValue] = []) -> ChatTranscript {
    var transcript = ChatTranscript()
    transcript.apply([
      "type": "snapshot",
      "page": ["items": .array(rows), "submissions": .array(submissions), "hasOlder": false],
      "queuedMessages": .array(queued),
    ])
    return transcript
  }

  private static func row(_ id: String, _ sequence: Int, turn: String? = nil, body: JSONValue) -> JSONValue {
    var fields: [String: JSONValue] = [
      "itemId": .string(id), "sequence": .number(Double(sequence)), "observedAt": .number(Double(sequence)), "body": body,
    ]
    if let turn { fields["turnScope"] = ["kind": "turn", "turnItemId": .string(turn)] }
    return .object(fields)
  }

  private static func said(_ text: String, role: String = "assistant") -> JSONValue {
    ["kind": "message", "role": .string(role), "completedAt": 1, "blocks": [["type": "text", "text": .string(text)]]]
  }

  private static func turn(_ operation: String, _ fields: [String: JSONValue] = [:]) -> JSONValue {
    .object(["operationId": .string(operation), "botName": "Avery", "botId": "avery", "sessionId": "s"].merging(fields) { $1 })
  }

  private func state(_ row: BotGroupTranscriptRow) -> BotGroupTranscriptRow.Head.State? {
    if case .head(let head) = row.content { head.state } else { nil }
  }

  @Test func drawsAMembersLiveTurnAndFoldsItOnceItEnds() throws {
    func reading(_ turnState: JSONValue) -> BotGroupTranscriptRow.Reading {
      let transcript = Self.live(
        [
          Self.row("orca:op-1", 1, turn: "t1", body: Self.said("hi", role: "user")),
          Self.row("t1", 2, body: turnState),
          Self.row("a", 3, turn: "t1", body: Self.said("Looking")),
          Self.row("b", 4, turn: "t1", body: ["kind": "tool-call", "name": "Read", "state": "completed", "input": ["path": "/x"]]),
          Self.row("c", 5, turn: "t1", body: ["kind": "tool-call", "name": "Bash", "state": "running", "input": ["command": "ls"]]),
          Self.row("d", 6, turn: "t2", body: Self.said("another post's")),
        ],
        submissions: [["clientMessageId": "op-1", "dispatchState": "accepted"]], queued: [["draftId": "op-2", "id": "op-2", "text": "x"]])
      let journal = BotGroupJournal(transcript)
      var reading = BotGroupTranscriptRow.Reading()
      for id in ["op-1", "op-2"] { reading.live[id] = journal.turn(id, persons: ["op-1", "op-2"]) }
      return reading
    }
    let messages = try [post(1, author: Self.owner, text: "hi", fields: ["turns": [Self.turn("op-1")]])]
    let running = BotGroupTranscriptRow.rows(
      messages: messages, replies: [], reading: reading(["kind": "turn", "turnId": "t", "state": "running", "startedAt": 5]))
    #expect(running.map(\.id) == ["post:1", "turn:op-1", "turn:op-1:a", "turn:op-1:b"])
    #expect(state(running[1]) == .working(since: 5))
    guard case .tools(let calls, true, false) = running[3].content else { return #expect(Bool(false)) }
    #expect(calls.map(\.name) == ["Read", "Bash"])

    let ended = BotGroupTranscriptRow.rows(
      messages: messages, replies: [],
      reading: reading(["kind": "turn", "turnId": "t", "state": "completed", "outcome": "failure", "durationMs": 3000]))
    #expect(ended.map(\.id) == ["post:1", "turn:op-1", "turn:op-1:a"])
    #expect(state(ended[1]) == .worked(seconds: 3, .failed))
    #expect(!ended[2].isOpen)
  }

  @Test func aPostSteeredIntoAPersonsTurnTakesItsReplyFromThere() {
    let transcript = Self.live(
      [
        Self.row("orca:one", 1, turn: "t1", body: Self.said("one", role: "user")),
        Self.row("t1", 2, body: ["kind": "turn", "turnId": "t", "state": "running", "userItemId": "orca:one"]),
        Self.row("a", 3, turn: "t1", body: Self.said("first")),
        Self.row("orca:two", 4, turn: "t1", body: Self.said("two", role: "user")),
        Self.row("b", 5, turn: "t1", body: Self.said("second")),
      ],
      submissions: [
        ["clientMessageId": "one", "dispatchState": "accepted"],
        ["clientMessageId": "two", "dispatchState": "accepted", "answeredInTurn": ["turnItemId": "t1", "via": "steer"]],
      ])
    let journal = BotGroupJournal(transcript)
    let first = journal.turn("one", persons: ["one", "two"])
    #expect(first.isContinued)
    #expect(first.items.map(\.id) == ["orca:one", "t1", "a"])
    #expect(journal.turn("two", persons: ["one", "two"]).items.map(\.id) == ["t1", "orca:two", "b"])
    #expect(journal.turn("two", persons: ["one"]).openerKeepsTurn)
    #expect(journal.misses(["one"], persons: []) == false)
  }

  @Test func saysHowASilentTurnEndedAndHidesAQuietWake() throws {
    func only(_ fields: [String: JSONValue]) throws -> [BotGroupTranscriptRow] {
      try BotGroupTranscriptRow.rows(
        messages: [post(1, author: Self.owner, text: "", fields: ["turns": [Self.turn("x", fields)]])], replies: [])
    }
    #expect(try only(["reply": .null, "outcome": "cancellation"]).last?.content == .note(.ending(.stopped)))
    #expect(try only(["reply": .null, "durationMs": 2000]).last?.content == .note(.ending(.noReply)))
    #expect(try only(["reply": .null, "continuedBy": "y"]).last?.content == .note(.ending(.continued)))
    #expect(try state(only(["revoked": true])[0]) == .removed)
    #expect(try only(["reply": "Total 142 files", "answer": "42"]).map(\.id) == ["turn:x", "turn:x:reply", "turn:x:answer"])
    #expect(try only(["reply": "It is 42.", "answer": "42"]).map(\.id) == ["turn:x", "turn:x:reply"])

    var reading = BotGroupTranscriptRow.Reading()
    reading.live["w"] = BotGroupLiveTurn(items: [
      Self.row("t", 1, body: ["kind": "turn", "turnId": "t", "state": "completed", "outcome": "success"]),
      Self.row("m", 2, turn: "t", body: Self.said("NO_REPLY")),
    ].compactMap(TranscriptItem.init))
    let wake = try post(1, author: Self.avery, text: "", fields: ["fromItems": true, "turns": [Self.turn("w")]])
    #expect(BotGroupTranscriptRow.rows(messages: [wake], replies: [], reading: reading).isEmpty)
  }

  @Test func remoteAsksSayWhereTheyStand() throws {
    func ask(_ fields: [String: JSONValue]) throws -> BotGroupMessage.RemoteAsk {
      try JSONValue.object(["requestId": "r", "name": "Kai", "computer": "Studio", "state": "sent"].merging(fields) { $1 }).decode()
    }
    #expect(try ask([:]).status == .asked)
    #expect(try ask(["stopped": true]).status == .stopped)
    #expect(try ask(["stopped": true, "state": "unknown"]).status == .unknown)
    #expect(try ask(["state": "failed", "reply": ["kind": "notice"]]).status == .notice)
    let answered = try ask(["state": "unknown", "reply": ["kind": "answer", "text": "Yes", "truncated": true]])
    #expect(answered.status == .replied)
    #expect(answered.truncated)
  }

  private func post(_ sequence: Int, author: JSONValue, text: String, fields: [String: JSONValue] = [:]) throws -> BotGroupMessage {
    let values: [String: JSONValue] = [
      "id": .string(String(sequence)), "groupId": "synthetic", "sequence": .number(Double(sequence)),
      "createdAt": .number(Double(sequence)), "author": author, "text": .string(text), "turns": [],
    ]
    return try JSONValue.object(values.merging(fields) { _, supplied in supplied }).decode()
  }
}
