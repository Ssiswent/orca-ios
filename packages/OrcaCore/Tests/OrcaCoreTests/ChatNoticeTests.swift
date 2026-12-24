import Testing

@testable import OrcaCore

@Suite struct ChatNoticeTests {
  private func status(_ fields: [String: JSONValue], id: String = "s", turn: String? = nil, sequence: Int = 1) throws -> TranscriptItem {
    var item: [String: JSONValue] = ["itemId": .string(id), "sequence": .number(Double(sequence))]
    item["body"] = .object(["kind": "status", "text": "Words"].merging(fields) { $1 })
    if let turn { item["turnScope"] = ["kind": "turn", "turnItemId": .string(turn)] }
    return try #require(TranscriptItem(.object(item)))
  }

  private func look(_ fields: [String: JSONValue], id: String = "s") throws -> ChatNotice.Look? {
    try status(fields, id: id).notice?.look
  }

  @Test func classifiesRows() throws {
    #expect(try look(["presentation": "thread-goal"]) == .hidden)
    #expect(try look(["presentation": "compaction", "compaction": ["tokensBefore": 900, "idle": true]]) == .compacted(before: 900, after: nil, idle: true))
    #expect(try look(["failure": ["kind": "compactionFailed"]]) == .compactionFailed)
    #expect(try look(["presentation": "context-cleared"]) == .contextCleared)
    #expect(try look(["text": "Moved to a@b.c."], id: "orca:automatic-switch%3At1") == .moved(from: nil, to: "a@b.c"))
    #expect(try look(["text": "Moved to a@b.c."]) == .line(nil))
    #expect(try look(["failure": ["kind": "sessionNotRestored"], "tone": "warning"]) == .newSession(kind: "sessionNotRestored", lost: true))
    #expect(try look(["orcaStop": ["cause": "crash"], "tone": "error"]) == .line(.notice))
    #expect(try look(["presentation": "from-the-future", "tone": "warning"]) == .line(.warning))
    guard case .forkedFrom(let source)? = try look(["text": "Forked from Fix it", "presentation": "forked-from", "forkedFrom": ["sessionId": "x"]])
    else { throw CancellationError() }
    #expect(source.name == "Fix it" && !source.isMissing)
    let denied = #"{"threadId":"t","review":{"status":"denied"},"action":{"type":"execve","argv":["rm","x"]}}"#
    #expect(
      try look([
        "providerFrame": [
          "provider": "codex", "kind": "notification:item/autoApprovalReview/completed", "payload": ["head": .string(denied)],
        ]
      ]) == .review(.autoDenied(action: "rm x")))
  }

  @Test func readsTheLimitThatStoppedAChat() throws {
    let both = try status([
      "failure": [
        "kind": "usageLimitReached",
        "usageLimit": [
          "blockers": [
            ["provider": "claude", "scope": "5h", "resetsAt": 10], ["provider": "claude", "scope": "7d", "resetsAt": 20],
          ]
        ],
      ]
    ])
    #expect(both.notice?.failure?.usageLimit?.window == nil && both.notice?.failure?.usageLimit?.resetsAt == 20)
    let codex = try status([
      "failure": ["kind": "usageLimitReached", "usageLimit": ["blockers": [["provider": "codex", "scope": "window", "minutes": 300]]]]
    ])
    #expect(codex.notice?.failure?.usageLimit?.window == .session && codex.notice?.failure?.usageLimit?.resetsAt == nil)
  }

  @Test func onlyTheLastTurnCanGoOn() throws {
    func turn(_ id: String, _ fields: [String: JSONValue], _ sequence: Int) throws -> TranscriptItem {
      try #require(
        TranscriptItem([
          "itemId": .string(id), "sequence": .number(Double(sequence)),
          "body": .object(["kind": "turn", "turnId": .string(id)].merging(fields) { $1 }),
        ]))
    }
    let stopped = [
      try turn("t1", ["state": "interrupted"], 1), try status(["orcaStop": ["cause": "update"]], id: "n1", turn: "t1", sequence: 2),
    ]
    let none: [TranscriptSubmission] = []
    #expect(ChatCut.latest(in: stopped, submissions: none) == ChatCut(turnItemId: "t1", cause: .orcaStop("update"), noticeId: "n1"))
    let limited = [
      try turn("t2", ["state": "completed", "outcome": "failure"], 3),
      try status(["failure": ["kind": "usageLimitReached", "usageLimit": ["window": "weekly"]]], id: "n2", turn: "t2", sequence: 4),
    ]
    #expect(ChatCut.latest(in: stopped + limited, submissions: none)?.noticeId == "n2")
    let asked = try #require(
      TranscriptItem(["itemId": "u", "sequence": 5, "body": ["kind": "message", "role": "user", "blocks": [["type": "text", "text": "hi"]]]]))
    #expect(ChatCut.latest(in: stopped + limited + [asked], submissions: none) == nil)
    let done = try turn("t3", ["state": "completed", "outcome": "success"], 6)
    #expect(ChatCut.latest(in: stopped + [done], submissions: none) == nil)
    let sending = try #require(TranscriptSubmission(["clientMessageId": "c", "dispatchState": "pending"]))
    #expect(ChatCut.latest(in: stopped, submissions: [sending]) == nil)
  }

  @Test func findsTheMessageThatOpenedATurn() throws {
    var transcript = ChatTranscript()
    transcript.apply([
      "type": "batch",
      "batch": [
        "items": [
          ["itemId": "orca:1-a", "sequence": 1, "body": ["kind": "message", "role": "user", "blocks": [["type": "text", "text": "hi"]]]],
          ["itemId": "t", "sequence": 2, "body": ["kind": "turn", "turnId": "t", "state": "completed", "userItemId": "claude:s:u"]],
        ],
        "submissions": [["clientMessageId": "1-a", "dispatchState": "accepted", "providerItemId": "claude:s:u"]],
      ],
    ])
    guard case .turn(let turn)? = transcript.items.last?.body else { throw CancellationError() }
    #expect(turn.userItemId == "orca:1-a")
  }

  @Test func aMessageStoppedBeforeItStartedOpensNoTurn() throws {
    func opened(_ rows: [JSONValue], _ answered: JSONValue? = nil) throws -> Bool {
      var send: [String: JSONValue] = ["clientMessageId": "op", "dispatchState": "rejected", "rejection": ["kind": "cancelled"]]
      send["answeredInTurn"] = answered
      var transcript = ChatTranscript()
      transcript.apply(["type": "snapshot", "page": ["items": .array(rows), "submissions": [.object(send)], "hasOlder": false]])
      let item = try #require(transcript.items.first { $0.id == "orca:op" })
      return transcript.openedTurn(item, try #require(transcript.submissions["op"]))
    }
    let sent: JSONValue = [
      "itemId": "orca:op", "revision": 1, "sequence": 1,
      "body": ["kind": "message", "role": "user", "blocks": [["type": "text", "text": "hi"]]],
    ]
    func turn(_ opener: String) -> JSONValue {
      [
        "itemId": "t", "revision": 1, "sequence": 2,
        "body": ["kind": "turn", "turnId": "1", "state": "interrupted", "startedAt": 1, "userItemId": .string(opener)],
      ]
    }
    #expect(try !opened([sent]))
    #expect(try opened([sent, turn("orca:op")]))
    #expect(try opened([sent, turn("provider-1")]))
    #expect(try !opened([sent, turn("t")]))
    #expect(try opened([sent], ["turnItemId": "t", "via": "send"]))
    #expect(try !opened([sent], ["turnItemId": "t", "via": "steer"]))
  }
}
