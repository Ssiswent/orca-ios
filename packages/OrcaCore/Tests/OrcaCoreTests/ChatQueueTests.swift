import Foundation
import Testing

@testable import OrcaCore

@Suite struct ChatQueueTests {
  static func card(_ id: String, _ position: Int, _ extra: [String: JSONValue] = [:], body: [String: JSONValue] = [:]) -> JSONValue {
    var message: [String: JSONValue] = [
      "kind": "message", "role": "user", "blocks": [["type": "text", "text": .string(id)]],
    ]
    message.merge(body) { $1 }
    var row: [String: JSONValue] = [
      "messageId": .string(id), "position": .number(Double(position)), "state": "waiting", "body": .object(message),
    ]
    row.merge(extra) { $1 }
    return .object(row)
  }

  static func transcript(_ cards: [JSONValue], working: Bool = true, pause: JSONValue = .null, next: JSONValue = .null, submissions: [JSONValue] = [])
    -> ChatTranscript
  {
    var transcript = ChatTranscript()
    transcript.apply([
      "type": "snapshot", "fence": 1, "working": .bool(working), "queuedMessages": .array(cards), "queuePause": pause,
      "nextQueuedMessageId": next,
      "page": ["epoch": "e", "direction": "tail", "items": [], "submissions": .array(submissions), "window": [:]],
    ])
    return transcript
  }

  @Test func steersAndOrcaMailStayOutOfTheQueueUntilHeld() {
    let cards = [
      Self.card("steer", 0, ["steers": true]), Self.card("mine", 1),
      Self.card("run", 2, body: ["origin": "automation-run"]),
    ]
    #expect(Self.transcript(cards).queueCards(agent: "codex").map(\.id) == ["mine"])
    let held = Self.transcript(cards, pause: ["reason": "stopped"])
    #expect(held.queueCards(agent: "codex").map(\.id) == ["steer", "mine", "run"])
    #expect(held.queueCards(agent: "codex").map(\.isQueuePaused) == [true, true, true])
    #expect(held.canResumeQueue)
  }

  @Test func mailWaitsInTheChat() {
    let from: JSONValue = ["kind": "agent", "senders": [["party": ["address": "a"], "name": "Ava"]]]
    var chat = ChatTranscript()
    chat.apply(["type": "snapshot", "fence": 1, "queuedMessages": [
      Self.card("mine", 0), Self.card("mail", 1, body: ["blocks": [["type": "text", "text": "Done"]], "from": from]),
    ]])
    #expect(chat.waitingMail.map(\.id) == ["orca:mail"])
    #expect(chat.waitingMail.first?.mail?.senders.first?.name == "Ava")
  }

  @Test func aCardAlreadySentHidesUnlessItWasRejected() {
    func shown(_ state: String) -> [String] {
      Self.transcript(
        [Self.card("a", 0)],
        submissions: [["clientMessageId": "s", "dispatchState": .string(state), "queuedMessageId": "a"]]
      ).queueCards(agent: "codex").map(\.id)
    }
    #expect(shown("pending").isEmpty)
    #expect(shown("rejected") == ["a"])
  }

  @Test func captionsSayWhatHoldsACard() {
    let cards = Self.transcript([
      Self.card("back", 0, ["state": "returned", "returnedRejection": ["kind": "cancelled"]]),
      Self.card("why", 1, ["state": "returned", "returnedReason": "No room"]),
      Self.card("failed", 2, ["paused": true, "pausedReason": "send_failed"]),
      Self.card("compact", 3, ["paused": true, "pausedReason": "send_failed"], body: ["command": ["name": "compact"]]),
      Self.card("switch", 4, ["targetAgent": "claude"]), Self.card("after", 5, ["targetAgent": "claude"]),
    ]).queueCards(agent: "codex")
    #expect(
      cards.map(\.caption) == [
        .stopped, .returned("No room"), .failed, .failedUntilIdle, .switches(agent: "claude", waitsForBackgroundTasks: false), .queued,
      ])
    // The next in line may end a Codex turn to go; the one behind it waits.
    #expect(cards.map(\.waitsForAgent) == [false, false, false, true, false, true])
  }

  @Test func onlyWordsAndImagesCanBeEdited() {
    let image: JSONValue = ["type": "image-ref", "path": "/i.png"]
    let cards = Self.transcript([
      Self.card("words", 0, body: ["blocks": [["type": "text", "text": "a"], image]]),
      Self.card("other", 1, body: ["blocks": [["type": "resource"]]]), Self.card("command", 2, body: ["command": ["name": "compact"]]),
    ]).queuedMessages
    #expect(cards.map(\.isEditable) == [true, false, false])
    #expect(cards[0].imagePaths == ["/i.png"])
  }

  @Test func anEditNamesTheMessageAsItWasSent() {
    let sent = AgentSessionMutation(
      method: "agentSession.send", sessionId: "s",
      fields: ["body": ChatMessageBody.send(text: "a", filePaths: [], imagePaths: [])!], expectedRuntimeFence: 1)
    let held = QueuedMessage(Self.card("a", 0, body: ["typedBy": ["kind": "phone"], "origin": "x"]))
    #expect(held?.bodyFingerprint(sessionId: "s") == sent.payloadFingerprint)
  }

  @Test func theWholeQueueGoesOnlyWhenEveryCardCan() {
    func block(_ cards: [JSONValue], working: Bool = false, joins: Bool = false) -> QueueBatchBlock? {
      let transcript = Self.transcript(cards, working: working)
      let batch = transcript.queueBatch(
        transcript.queueCards(agent: "codex"), agent: "codex", joinsTurn: joins, isStopping: false, isEditing: false, isReady: true)
      if case .failure(let refusal) = batch { return refusal.block }
      return nil
    }
    let head: [String: JSONValue] = ["batchRevision": "r1"]
    #expect(block([Self.card("a", 0, head), Self.card("b", 1)]) == nil)
    #expect(block([Self.card("a", 0), Self.card("b", 1)]) == .changed)
    #expect(block([Self.card("a", 0, head), Self.card("b", 1)], working: true) == .working)
    #expect(block([Self.card("a", 0, ["batchRevision": "r1", "batchBlock": "limits"]), Self.card("b", 1)]) == .limits)
    #expect(block([Self.card("a", 0, head), Self.card("b", 1, ["paused": true])]) == .held)
    #expect(block([Self.card("a", 0, head), Self.card("b", 1, body: ["command": ["name": "compact"]])]) == .command)
  }

  @Test func theHoldMenuDoesTheOtherThingWhileTheAgentWorks() {
    func queues(_ setting: Bool, alternate: Bool, working: Bool = true, command: Bool = false, stuck: Bool = false) -> Bool {
      FollowUp.queues(
        setting: setting, commandWaiting: command, promptsUnanswerableHere: stuck, alternate: alternate, isWorking: working,
        isStopping: false)
    }
    #expect(queues(true, alternate: false) && !queues(true, alternate: true))
    #expect(!queues(false, alternate: false) && queues(false, alternate: true))
    #expect(queues(true, alternate: true, working: false))
    #expect(queues(false, alternate: false, command: true))
    #expect(!queues(true, alternate: false, stuck: true))
  }

  @Test func draftsAndWaitingSendsOutliveTheApp() {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ComposerStore(sessionId: "s/1", root: root)
    let image = OutgoingAttachment(kind: .image, name: "a.png", data: Data([1, 2]), uploadedPath: "/up/a.png")
    let draft = ComposerStore.Draft(text: "half", attachments: [image], skills: [.init(name: "fix", path: "/s")])
    store.save(draft: draft)
    store.save(sends: [OfflineSend(id: "1", text: "later", attachments: [image], alternate: true)])
    store.flush()
    let again = ComposerStore(sessionId: "s/1", root: root)
    #expect(again.draft() == draft)
    #expect(again.sends() == [OfflineSend(id: "1", text: "later", attachments: [image], alternate: true, hold: .closed)])
    again.save(draft: .init())
    again.save(sends: [])
    again.flush()
    let left = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
    #expect(left.isEmpty)
  }

  @Test func skillsGoOnlyWhileTheWordsNameThem() {
    let skills = [PickedSkill(name: "fix", path: "/fix"), PickedSkill(name: "gone", path: "/gone")]
    let body = ChatMessageBody.send(text: "use $fix now, not $gone2", filePaths: [], imagePaths: [], skills: skills)
    #expect(body?["skills"] == [["name": "fix", "path": "/fix"]])
  }
}

@Suite struct ChatPromptTests {
  static func item(_ body: JSONValue, id: String = "i") -> TranscriptItem {
    TranscriptItem(["itemId": .string(id), "revision": 1, "sequence": 1, "body": body])!
  }
  static func option(_ id: String, _ label: String, _ intent: String? = nil) -> JSONValue {
    var json: [String: JSONValue] = ["id": .string(id), "label": .string(label)]
    if let intent { json["intent"] = .string(intent) }
    return .object(json)
  }

  @Test func theUsualThreeOptionsPairUp() {
    let options: JSONValue = [
      Self.option("accept", "Allow", "allow_once"), Self.option("acceptForSession", "Allow for this session", "allow_always"),
      Self.option("decline", "Deny", "reject_once"), Self.option("cancel", "Stop"),
    ]
    let prompt = Self.item(["kind": "approval", "title": "Run a command?", "options": options, "resolution": ["state": "pending"]]).prompt!
    guard case .paired(let allow, let session, let deny, let stop) = prompt.layout else {
      Issue.record("stacked")
      return
    }
    #expect([allow.id, session.id, deny.id, stop?.id] == ["accept", "acceptForSession", "decline", "cancel"])
    let plan = Self.item([
      "kind": "approval", "title": "Review", "options": options, "subject": ["kind": "plan", "text": "1"], "resolution": ["state": "pending"],
    ]).prompt!
    #expect(plan.layout == .stacked(plan.options, primary: "accept"))
    #expect(plan.declineOption?.id == "decline")
    #expect(Self.item(["kind": "approval", "title": "?", "subject": ["kind": "face"]]).isUnanswerableHere)
  }

  @Test func aCommandsSandboxOptOutIsNeverHidden() {
    let detail = #"{"command":"\nls -l","description":"List","dangerouslyDisableSandbox":true,"timeout":5}"#
    let command = ApprovalCommand(detail: detail, toolName: "Bash", description: "List files: List")
    #expect(command?.command == "ls -l")
    #expect(command?.leavesSandbox == true)
    #expect(command?.otherArguments == #"{"dangerouslyDisableSandbox":true,"timeout":5}"#)
    #expect(ApprovalCommand(detail: detail, toolName: "Edit", description: nil) == nil)
  }

  @Test func everyQuestionGetsAnAnswerEvenASkippedOne() {
    let prompt = Self.item([
      "kind": "question", "question": "",
      "questions": [
        ["id": "a", "question": "A", "multiSelect": true, "options": [Self.option("1", "One"), Self.option("2", "Two (Recommended)")]],
        ["id": "b", "question": "B", "multiSelect": false, "options": [], "skippable": true],
        ["id": "c", "question": "C", "multiSelect": false, "options": [Self.option("1", "One")], "freeTextQuestionId": "c"],
      ],
      "resolution": ["state": "pending"],
    ]).prompt!
    var answers = PromptAnswers(prompt.questions)
    answers.toggle("2", in: prompt.questions[0])
    answers.toggle("1", in: prompt.questions[0])
    answers.toggle("1", in: prompt.questions[2])
    answers.type("50% more", in: prompt.questions[2])
    let all = answers.complete(prompt.questions)
    #expect(all == [.init(questionId: "a", optionIds: ["1", "2"]), .init(questionId: "b", optionIds: []), .init(questionId: "c", optionIds: [], other: "50% more")])
    #expect(!answers.isAnswered(prompt.questions[1]))
    #expect(prompt.questions[0].options[1].bareLabel == "Two" && prompt.questions[0].options[1].isRecommended)
    #expect(LegacyAnswer.optionId(all, grouped: true)?.contains("50%25 more") == true)
    #expect(LegacyAnswer.optionId([all[2]], grouped: false) == "c:50%25%20more")
  }

  @Test func aQuestionAskedInPassingWaitsForTheNextMessage() {
    let call: JSONValue = [
      "itemId": "q", "revision": 1, "sequence": 1,
      "body": ["kind": "tool-call", "name": "request_user_input_async", "input": ["questions": [["title": "Which?", "options": ["A", "B"]]]]],
    ]
    let reply: JSONValue = [
      "itemId": "m", "revision": 1, "sequence": 2,
      "body": ["kind": "message", "role": "user", "blocks": [["type": "text", "text": "A"]]],
    ]
    func asked(_ items: [JSONValue], skipped: String? = nil) -> AsyncQuestion? {
      var transcript = ChatTranscript()
      transcript.apply(ChatSessionModelTests.snapshot(items: items))
      return transcript.asyncQuestion(skippedThrough: skipped)
    }
    let question = asked([call])
    #expect(question?.message([.init(questionId: "0", optionIds: ["A"])]) == "> Which?\n\nA")
    #expect(asked([call], skipped: "q") == nil)
    #expect(asked([call, reply]) == nil)
  }
}
