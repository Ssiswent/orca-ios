import Foundation
import Testing

@testable import OrcaCore

private let day = 86_400_000.0

private func item(_ status: String, _ extra: [String: JSONValue] = [:]) throws -> BotItem {
  var json: [String: JSONValue] = [
    "uid": "u1", "number": 1, "title": "Ship it", "status": .string(status), "owner": ["botId": "b1", "name": "Tom"],
    "chat": ["id": "c1", "kind": "home"], "lastEventId": "e9", "othersLastEventId": "e9", "lastActivityAt": 0,
  ]
  json.merge(extra) { $1 }
  return try #require(BotItem(.object(json)))
}

private func event(_ id: String, _ kind: String, owner: Bool = false, _ data: JSONValue, at: Double = 1) -> BotItemEvent {
  BotItemEvent(id: id, kind: kind, actor: owner ? .owner(person: nil) : .bot(id: "b1"), data: data, at: at)
}

private func ask(_ id: String, _ questions: [String], at: Double = 1) -> BotItemEvent {
  event(
    id, "commented",
    ["text": "Two things.", "ask": ["questions": .array(questions.map { ["prompt": .string($0), "options": [["label": "Yes"], ["label": "No"]]] })]],
    at: at)
}

@Test func answerLinePairsWithTheLineItNames() throws {
  let asked = ask("e1", ["Merge **now**?", "Delete the branch?"])
  let shape = BotItemQuestionShape(asked.data)
  let text = BotItemAnswerText.answers(shape, [nil, "No"])
  let asks = BotItemAsks(status: .needsYou, events: [asked, event("e2", "commented", owner: true, ["text": .string(text)])])
  let first = try #require(asks["e1"])
  #expect(first.open == [0])
  #expect(first.waiting)
  #expect(!first.byOrder[1])
  #expect(BotItemAnswerText.answer(shape, 1, ["text": .string(text)]) == "No")
}

@Test func aPlainCommentAnswersNothingAndANewAskReplacesTheOld() throws {
  let asks = BotItemAsks(
    status: .needsYou,
    events: [
      ask("e1", ["Merge now?"]), event("e2", "commented", owner: true, ["text": "One more thing", "plain": true]),
      ask("e3", ["Which day?"]),
    ])
  #expect(asks["e1"]?.open == [0])
  #expect(asks["e1"]?.ended == .replaced)
  #expect(asks["e3"]?.waiting == true)
}

@Test func openAskNamesTheLinesItLeavesOut() throws {
  let waiting = try item("needs_you", ["question": ["eventId": "e1", "text": "Two things."]])
  let events = [ask("e1", ["Merge now?", "Delete the branch?"])]
  let open = try #require(BotItemOpenAsk(waiting, events: events, asks: BotItemAsks(status: .needsYou, events: events)))
  let comment = open.comment(["Yes", " "])
  #expect(comment.skipped == [1])
  #expect(comment.text.contains("Merge now?"))
}

@Test func activityFoldsWhatCameBeforeTheWaitingQuestion() throws {
  let worker: JSONValue = ["kind": "dispatch", "ref": "d1", "state": "completed", "title": "Fix", "startedAt": 2, "settledAt": 3]
  let waiting = try item("needs_you", ["links": [worker]])
  let activity = BotItemActivity(
    item: waiting,
    events: [
      event("e1", "made", [:], at: 1),
      event("e2", "commented", ["text": "", "ask": ["questions": [["prompt": "Merge now?", "options": []]]]], at: 5),
      event("e3", "status", ["to": "needs_you"], at: 5),
    ])
  #expect(activity.earlier.map(\.id) == ["e1", "d1:started", "d1:finished"])
  #expect(activity.recent.map(\.id) == ["e2"])
  #expect(activity.liveAskId == "e2")
}

@Test func onlyQuietUnfinishedItemsGoStale() throws {
  let now = 10 * day
  #expect(try item("planned").isStale(days: 7, now: now))
  #expect(try item("waiting").isStale(days: 7, now: now))
  #expect(try !item("needs_you").isStale(days: 7, now: now))
  #expect(try !item("working").isStale(days: nil, now: now))
  let pr: JSONValue = ["shown": true, "ref": "o/r#1", "number": 1, "url": "https://github.com/o/r/pull/1", "state": "draft"]
  #expect(try !item("working", ["links": [["kind": "pr", "ref": "o/r#1", "pr": pr]]]).isStale(days: 7, now: now))
  #expect(try !item("waiting", ["links": [["kind": "automation", "ref": "a", "active": true]]]).isStale(days: 7, now: now))
  #expect(try !item("working", ["snoozedUntil": .number(9 * day)]).isStale(days: 7, now: now))
}

@Test func linksRunByImportanceWithOneRowPerPullRequest() throws {
  let pr: JSONValue = ["shown": true, "ref": "O/r#7", "number": 7, "url": "https://github.com/O/r/pull/7", "state": "open", "title": "Fix"]
  let links: JSONValue = [
    ["kind": "dispatch", "ref": "d1", "state": "completed", "title": "Done one"],
    ["kind": "url", "ref": "https://github.com/o/r/pull/7/files"],
    ["kind": "url", "ref": "https://linear.app/acme/issue/eng-12/title"],
    ["kind": "url", "ref": "https://github.com/other/lib/issues/3", "issue": ["title": "Broken", "state": "closed"]],
    ["kind": "automation", "ref": "a1", "active": false, "name": "Gone"],
    ["kind": "dispatch", "ref": "d2", "latest": "d3", "state": "working", "title": "Live", "pr": pr],
    ["kind": "dispatch", "ref": "d3", "latest": "d3", "state": "working", "title": "Live"],
    ["kind": "url", "ref": "https://github.com/o/r/issues/9"],
  ]
  let rows = BotItemLinkRow.rows(try item("working", ["links": links]).links)
  #expect(rows.map(\.id) == [
    "dispatch:d2", "pr:o/r#7", "issue:o/r#9", "issue:other/lib#3", "url:https://linear.app/acme/issue/eng-12/title", "dispatch:d1",
  ])
  guard case .github(let pull) = rows[1], case .github(let elsewhere) = rows[3], case .web(_, let linear, _) = rows[4] else {
    Issue.record("wrong rows")
    return
  }
  #expect(pull.state == "open" && pull.reference == "#7")
  #expect(elsewhere.reference == "other/lib#3")
  #expect(linear == "ENG-12")
}

@Test func linkNamesReadShort() throws {
  let links = try item("working", ["links": [
    ["kind": "url", "ref": "https://github.com/o/r/pull/7"], ["kind": "dispatch", "ref": "d1", "state": "working", "title": "Fix login"],
  ]]).links
  let names = BotItemLinkName.names(
    ["pr:o/r#7", "url:https://github.com/x/y/pull/2", "file:notes/plan.md", "dispatch:d1", "dispatch:gone", "url:https://www.example.com/a"],
    links: links)
  #expect(names == ["#7", "x/y#2", "plan.md", "Fix login", nil, "example.com"])
}

@Test func snoozePresetsDropAMondayThatIsTomorrow() throws {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
  let at = { (day: Int, hour: Int, minute: Int) in
    calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
  }
  // The 27th is a Sunday.
  let sunday = BotItemSnooze.presets(now: at(27, 10, 0), calendar: calendar)
  #expect(sunday.map(\.at) == [at(27, 18, 0), at(28, 9, 0)])
  let monday = BotItemSnooze.presets(now: at(28, 17, 20), calendar: calendar)
  #expect(monday.map(\.preset) == [.later(inHours: 3), .tomorrow, .monday])
  #expect(monday[0].at == at(28, 21, 0))
  #expect(monday[2].at == calendar.date(byAdding: .day, value: 7, to: at(28, 9, 0)))
  #expect(BotItemSnooze.days(now: at(27, 23, 30), calendar: calendar).first == at(28, 0, 0))
}

@Test func waitEndedReadsHowItEnded() throws {
  let ended = try #require(
    BotItemWaitEnded([
      "id": "a1", "name": "PR o/r#7", "on": [["source": "github", "event": "pr_merged", "subject": "o/r#7"]],
      "ending": ["kind": "event", "event": ["source": "github", "event": "pr_merged"]], "chatId": "c1",
    ]))
  #expect(ended.ending == .event(source: "github", event: "pr_merged"))
  #expect(BotItemWait.watchedPullRequest(name: ended.wait.name, on: ended.wait.on) == "7")
}

struct BotItemPageTests {
  @Test func aCommentsWordsStandApartFromItsFilesAndPictures() {
    let stored = "/Users/a/orca/agent-session-attachments/0f0f0f0f-1111-2222-3333-444455556666/plan v2.pdf"
    let (words, files) = BotItemCommentWords.split("[Image #1] see @\"\(stored)\" and @src/app.ts", images: 1)
    #expect(files == [stored])
    #expect(words == "see  and @src/app.ts")
  }

  @Test func theCommentWaitFollowsTheChatsReply() throws {
    var item = try #require(
      BotItem([
        "uid": "u", "number": 1, "title": "t", "status": "working",
        "commentMail": ["eventId": "e9", "sessionId": "s", "read": false],
      ]))
    let comment = BotItemEvent(id: "e9", kind: "commented", actor: .owner(person: nil), data: ["text": "hi"], at: 100)
    func chat(_ more: [String: JSONValue]) -> [String: ChatStatus] {
      let base: [String: JSONValue] = [
        "sessionId": "s", "agent": "claude", "hostExecutionOwned": true, "status": "working",
      ]
      return ["s": ChatStatus(.object(base.merging(more) { $1 }))!]
    }
    #expect(BotItemCommentWait(item, comment: comment, chats: [:]) == nil)
    #expect(BotItemCommentWait(item, comment: comment, chats: chat(["replyItemEvents": ["e9"]])) == .working)
    #expect(BotItemCommentWait(item, comment: comment, chats: chat(["statusStartedAt": 50])) == .busy)
    #expect(BotItemCommentWait(item, comment: comment, chats: chat(["statusStartedAt": 150])) == nil)
    #expect(BotItemCommentWait(item, comment: comment, chats: chat(["status": "attention"])) == .attention)
    item.commentMail?.read = true
    #expect(BotItemCommentWait(item, comment: comment, chats: chat([:])) == nil)
  }
}

@Test func closedItemsWaitForEveryBotsPages() throws {
  func done(_ uid: String, _ at: Double) throws -> BotItem {
    try item("done", ["uid": .string(uid), "lastActivityAt": .number(at)])
  }
  let a = [try done("a9", 9), try done("a5", 5)]
  let b = [try done("b8", 8), try done("b2", 2)]
  // The first bot may still have one from between 5 and 2.
  #expect(BotItem.closedInTimeOrder([(a, true), (b, false)]).map(\.uid) == ["a9", "b8", "a5"])
  #expect(BotItem.closedInTimeOrder([(a, false), (b, false)]).map(\.uid) == ["a9", "b8", "a5", "b2"])
}

@Test func handedOverItemsStayWithTheirRoom() throws {
  let handed = try item(
    "working", ["chat": ["id": "home", "kind": "home"], "madeBy": ["botId": "b", "name": "B", "chatId": "room"]])
  #expect(handed.isIn(chats: ["room"]))
  let own = try item("working", ["chat": ["id": "side", "kind": "chat"], "madeBy": ["botId": "b", "chatId": "room"]])
  #expect(!own.isIn(chats: ["room"]))
}
