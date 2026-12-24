import Foundation
import Testing

@testable import OrcaCore

private func item(_ body: String, id: String = "i1") throws -> TranscriptItem {
  let json = try #require(JSONValue.parse(#"{"itemId":"\#(id)","sequence":1,"observedAt":1000,"body":\#(body)}"#))
  return try #require(TranscriptItem(json))
}

private func note(_ entries: String, by: String = #""bot""#) throws -> BotItemNote {
  let json = try #require(JSONValue.parse(#"{"kind":"bot-item-note","noteId":"n","by":\#(by),"entries":[\#(entries)]}"#))
  return try #require(BotItemNote(json))
}

@Suite struct ChatCardTests {
  @Test func automationRunIsReadFromItsMessage() throws {
    let row = try item(
      #"{"kind":"message","role":"user","origin":"automation-run","blocks":[{"type":"text","text":"Check 👋 it\n\nEvent"}],"automationRun":{"runId":"r1","trigger":"event","instructionsLength":11,"automation":{"id":"a1","name":"Deploys","on":[{"id":"t","source":"github","event":"ci_failed"}]},"event":{"source":"github","event":"ci_failed","occurredAt":5,"place":"o/r#41812","url":"http://x.y"}}}"#)
    guard case .automationRun(let run)? = row.card else { Issue.record("no run"); return }
    #expect(run.automation.name == "Deploys")
    #expect(run.source == "github")
    #expect(run.event?.shortPlace == "#41812")
    #expect(run.event?.url == nil)
    // Cut by UTF-16 units, as the host counted them.
    #expect(run.instructions(in: "Check 👋 it\n\nEvent") == "Check 👋 it")
  }

  @Test func answersToCardsAndItemMailDrawNothing() throws {
    let answer = try item(#"{"kind":"message","role":"user","origin":"card-answer","blocks":[{"type":"text","text":"Dismiss"}]}"#)
    #expect(answer.card == .hidden)
    let mail = #"{"kind":"message","role":"user","blocks":[{"type":"text","text":"x"}],"from":{"kind":"agent","senders":[],"orchestration":{"message":"mail-notice","messages":[{"messageId":"ID"}]}}}"#
    #expect(try item(mail.replacingOccurrences(of: "ID", with: "msg_item_e41")).card == .hidden)
    let other = try item(mail.replacingOccurrences(of: "ID", with: "msg_7"))
    #expect(other.card == nil)
    #expect(other.mailIds == ["msg_7"])
  }

  @Test func waitCardIsCoveredByItsRun() throws {
    let run = try #require(
      AutomationRunMessage(["runId": "r", "trigger": "scheduled", "automation": ["id": "a", "name": "n", "once": [:]], "wait": ["kind": "deadline", "at": 9]]))
    #expect(run.automation.isWait)
    let deadline = try #require(WaitEnding(["kind": "deadline", "at": 9]))
    let event = try #require(WaitEnding(["kind": "event", "at": 9]))
    #expect(run.covers("a", deadline))
    #expect(!run.covers("a", event))
  }

  @Test func connectorOfferReadsWhatTheBotHolds() throws {
    let offer = try #require(BotConnectorOffer(["botId": "b", "source": "slack"]))
    #expect(!offer.isConnected(["slackApps": []]))
    #expect(offer.isConnected(["slackApps": [["teamId": "T"]]]))
    #expect(BotConnectorOffer(["botId": "b", "source": "webhook"]) == nil)
    #expect(BotConnectorOffer(["botId": "b", "source": "slack", "signIn": true]) == nil)
  }

  @Test func importPlanAnswersInWords() throws {
    let plan = try #require(
      BotImportPlan([
        "botId": "b", "app": "OpenClaw", "name": "Molty",
        "items": [["group": "comes", "what": "Soul", "why": "w"], ["group": "stays", "what": "Keys", "why": "w"], ["group": "changed", "what": "Jobs", "why": "w"]],
      ]))
    #expect(plan.offered == [0, 2])
    #expect(plan.answer([0, 2]) == "Import all of it.")
    #expect(plan.answer([0]) == "Import it, but leave out: Jobs.")
  }

  @Test func createOfferSendsItsLaunchOnlyToItsOwnAgent() throws {
    let offer = try #require(
      BotCreateOffer([
        "botId": "b", "offerId": "o", "offeredAt": 1,
        "proposal": ["name": "N", "purpose": "p", "agent": "codex", "launch": ["model": "m"], "worktrees": [["id": "w", "name": "W"]]],
      ]))
    #expect(offer.seed(agent: "codex", templateSkills: nil)["launch"] != nil)
    #expect(offer.seed(agent: "claude", templateSkills: nil)["launch"] == nil)
    #expect(offer.seed(agent: "claude", templateSkills: nil)["handOff"] == [["id": "w", "name": "W"]])
  }

  @Test func memoryHidesWhatLooksLikeASecret() {
    #expect(BotMemoryUpdate.looksSecret("deploy token: abcdef123456"))
    #expect(BotMemoryUpdate.looksSecret("[redacted key]"))
    #expect(!BotMemoryUpdate.looksSecret("Prefers short replies"))
  }
}

@Suite struct BotItemNoteTests {
  @Test func eachItemOnceAsItEnded() throws {
    let made = #"{"uid":"u","number":1,"title":"T","status":"planned","event":"made"}"#
    let working = #"{"uid":"u","number":1,"title":"T","status":"working","event":"status","from":"planned","to":"working"}"#
    let done = #"{"uid":"u","number":1,"title":"T","status":"done","event":"status","from":"working","to":"done"}"#
    #expect(try note(made + "," + working).rows.map(\.act) == [.added])
    #expect(try note(working + "," + done).rows.map(\.act) == [.done])
    let back = #"{"uid":"u","number":1,"title":"T","status":"planned","event":"status","from":"working","to":"planned"}"#
    #expect(try note(working + "," + back).rows.map(\.act) == [.updated])
  }

  @Test func aQuestionKeepsItsOwnRow() throws {
    let ask = #"{"uid":"u","number":1,"title":"T","status":"needs_you","event":"commented","text":"Which?\nmore","question":{"id":"e4","text":"Which one?"}}"#
    let move = #"{"uid":"u","number":1,"title":"T","status":"needs_you","event":"status","from":"working","to":"needs_you"}"#
    let rows = try note(ask + "," + move).rows
    #expect(rows.count == 1)
    #expect(rows[0].waits)
    #expect(rows[0].question == "Which one?")
    #expect(rows[0].questionId == "e4")
  }

  @Test func onlyQuestionsAndTheBotsOwnMovesStay() throws {
    let comment = #"{"uid":"u","number":1,"title":"T","status":"working","event":"commented","text":"fyi"}"#
    #expect(!(try note(comment).isKept))
    let moved = #"{"uid":"u","number":1,"title":"T","status":"done","event":"status","from":"working","to":"done"}"#
    #expect(try note(moved).isKept)
    #expect(!(try note(moved, by: #""owner""#).isKept))
    #expect(!(try note(moved, by: #"{"kind":"chat","chatId":"c","title":"Side"}"#).isKept))
    let link = #"{"uid":"u","number":1,"title":"T","status":"working","event":"linked","refs":["dispatch:d1"]}"#
    #expect(try note(link).linkedDispatches == ["d1"])
    #expect(try note(link + "," + moved).linkedDispatches == nil)
  }
}

@Suite struct GoogleSetupTests {
  private func run(_ fields: String) throws -> GoogleSetupRun {
    let json = try #require(JSONValue.parse(#"{"id":"r","botId":"b","state":"running",\#(fields)}"#))
    return try #require(GoogleSetupRun(json))
  }
  private let first = GoogleSetupCard(["botId": "b", "runId": "r", "card": "path"])!

  @Test func theCardFollowsTheRun() throws {
    #expect(try run(#""mode":"unchosen","steps":{}"#).face(first, blocker: nil) == .path)
    #expect(
      try run(#""mode":"do-it-for-me","steps":{},"accounts":["a@x","b@x"],"answers":{"path":{"values":["do-it-for-me"]}}"#).face(first, blocker: nil)
        == .account)
    #expect(
      try run(#""mode":"do-it-for-me","steps":{"branding":{"status":"needs-user"}},"account":"a@x","answers":{"path":{"values":["x"]}}"#)
        .face(first, blocker: nil) == .step(.branding, nil))
    #expect(
      try run(#""mode":"do-it-for-me","steps":{"client":{"status":"done"}},"account":"a@x","answers":{"path":{"values":["x"]}}"#)
        .face(first, blocker: nil) == .connect(nil))
  }

  @Test func aPausedRunSaysSo() throws {
    let paused = try #require(GoogleSetupBlocker(["kind": "paused", "step": "apis", "actions": [["id": "continue"], ["id": "new-thing"]]]))
    #expect(paused.actions.map(\.id) == ["continue"])
    #expect(try run(#""mode":"do-it-for-me","steps":{}"#).face(first, blocker: paused) == .stuck(paused))
  }

  @Test func answersNameTheCopyTheyWerePressedOn() throws {
    let run = try run(#""mode":"guide-here","steps":{},"cardCopies":{"step:apis":2,"progress":3,"services":1}"#)
    #expect(run.copy(of: "step", ["done", "apis"]) == 2)
    #expect(run.copy(of: "step", ["resume"]) == 3)
    #expect(run.copy(of: "services", ["gmail"]) == 1)
  }
}

@Suite struct BotQuestionTests {
  private func event(_ id: String, _ kind: String, _ actor: String, _ data: JSONValue) -> BotItemEvent {
    BotItemEvent(["id": .string(id), "kind": .string(kind), "actor": ["kind": .string(actor), "botId": "b"], "data": data, "at": 1])!
  }
  private func item(_ status: String) -> BotItem { BotItem(["uid": "u", "number": 1, "title": "T", "status": .string(status)])! }
  private let ask: JSONValue = ["text": "Which?", "ask": ["questions": [["prompt": "Which?", "recommended": 1, "options": [["label": "A"], ["label": "B"]]]]]]

  @Test func openAnsweredAndReplaced() throws {
    let asked = event("e1", "commented", "bot", ask)
    let open = try #require(BotQuestionState.read(item("needs_you"), [asked], questionId: "e1"))
    #expect(open.kind == .open)
    #expect(open.replies.map(\.isRecommended) == [false, true])
    let answered = BotQuestionState.read(item("working"), [asked, event("e2", "commented", "owner", ["text": "Which? → B"])], questionId: "e1")
    #expect(answered?.kind == .answered(["B"]))
    let replaced = BotQuestionState.read(item("needs_you"), [asked, event("e2", "commented", "bot", ask)], questionId: "e1")
    #expect(replaced?.kind == .closed)
    #expect(BotQuestionState.read(item("needs_you"), [], questionId: "e1") == nil)
  }
}
