import Foundation
import Testing

@testable import OrcaCore

@Suite struct TerminalChatPromptTests {
  private func ask(_ json: String, agent: String = "claude") throws -> TerminalChatPrompt.Ask {
    guard case .questions(let ask)? = TerminalChatPrompt(json: json, tool: "AskUserQuestion", agent: agent) else {
      Issue.record("Expected questions")
      throw CancellationError()
    }
    return ask
  }

  private func approval(_ json: String, agent: String = "claude") -> TerminalChatPrompt.Approval? {
    guard case .approval(let approval)? = TerminalChatPrompt(json: json, tool: nil, agent: agent) else { return nil }
    return approval
  }

  @Test func readsApprovals() throws {
    let tool = try #require(approval(#"{"approval":{"tool":"Bash","summary":"ls"}}"#))
    #expect(tool.kind == .tool && tool.prompt.title == "Allow Bash?" && tool.prompt.detail == "ls")
    #expect(tool.keys == ["allow": "1", "deny": "\u{1b}"])
    #expect(approval(#"{"approval":{"tool":"Bash"}}"#, agent: "opencode")?.keys["allow"] == "\r")

    let json = #"{"folderTrust":{"trustSend":"\u001b[B\r","escBack":true}}"#
    let trust = try #require(approval(json))
    #expect(trust.kind == .folderTrust && trust.startupDialog == json)
    #expect(trust.prompt.options.map(\.label) == ["Trust folder", "Deny"])
    #expect(trust.keys == ["0": "\u{1b}[B\r", "1": "\u{1b}"])
    // Keys that aren't a menu's are never sent.
    #expect(approval(#"{"folderTrust":{"trustSend":"rm -rf /\r"}}"#) == nil)
    #expect(approval(#"{"startupMenu":{"choices":[{"label":"Yes","send":"y"}]}}"#) == nil)
    #expect(approval(#"{"startupMenu":{"choices":[{"label":"Yes","send":"\r"}],"description":"Update?"}}"#)?.prompt.explanation == "Update?")

    let plan = try #require(
      approval(#"{"planReview":{"reviewId":"r-1","plan":"Do it","options":[{"id":"execute","label":"Go"},{"id":"refine","label":"Refine"},{"id":"odd","label":"?"}]}}"#, agent: "omp"))
    #expect(plan.prompt.subject == .plan(text: "Do it", filePath: nil))
    #expect(plan.keys == ["0": "\u{1b}]7503;orca-plan-review;r-1;execute\u{7}", "1": "\u{1b}]7503;orca-plan-review;r-1;dismiss\u{7}"])
  }

  @Test func readsAnApprovalTheAgentReports() throws {
    func reported(_ agent: String, state: String = "waiting", kind: String = "permission") -> String? {
      Worktree.Agent([
        "paneKey": "p", "state": .string(state), "agentType": .string(agent),
        "programStatus": ["state": "blocked", "kind": .string(kind), "message": "Allow it?"],
      ])?.reportedApproval
    }
    #expect(reported("claude") == "Allow it?")
    #expect(reported("opencode") == nil && reported("claude", state: "working") == nil && reported("claude", kind: "input") == nil)
    guard case .approval(let card) = TerminalChatPrompt(reportedApproval: "Allow it?") else { return }
    #expect(card.prompt.explanation == "Allow it?" && card.prompt.options.isEmpty && card.holdsComposer)
    #expect(approval(#"{"approval":{"tool":"Bash"}}"#)?.holdsComposer == false)
  }

  @Test func worksClaudesList() throws {
    let two = try ask(#"{"questions":[{"question":"Color?","options":["Red","Blue"]},{"question":"Sizes?","multiSelect":true,"options":["S","M"]}]}"#)
    #expect(two.steps([], agent: .claude).isEmpty)
    #expect(
      two.steps([.init(questionId: "0", optionIds: ["1"]), .init(questionId: "1", optionIds: ["0", "1"])], agent: .claude)
        == [.keys("2"), .keys("1"), .keys("2"), .keys("\u{1b}[C"), .keys("\r")])
    #expect(
      two.steps([.init(questionId: "1", optionIds: [], other: "XL")], agent: .claude)
        == [.keys("\u{1b}[C"), .keys("3"), .words("XL"), .keys("\r"), .keys("\u{1b}[C"), .keys("\r")])

    let one = try ask(#"{"questions":[{"question":"Color?","options":["Red","Blue"]}]}"#)
    #expect(one.steps([.init(questionId: "0", optionIds: ["0"])], agent: .claude) == [.keys("1")])

    let shown = try ask(#"{"questions":[{"question":"Layout?","options":[{"label":"A","preview":"[ ]"},{"label":"B"}]}]}"#)
    #expect(
      shown.steps([.init(questionId: "0", optionIds: ["0"], other: "wide")], agent: .claude)
        == [.keys("2"), .keys("1"), .keys("n"), .words("wide"), .keys("\r")])
  }

  @Test func worksCodexsList() throws {
    let two = try ask(#"{"questions":[{"question":"A?","options":["1","2","3"]},{"question":"B?","options":["x"]}]}"#, agent: "codex")
    // Four rows with the note's own: the third is as near from either end.
    #expect(
      two.steps([.init(questionId: "0", optionIds: ["2"], other: "why")], agent: .codex)
        == [.keys("\u{1b}[B"), .keys("\u{1b}[B"), .keys("\t"), .words("why"), .keys("\r"), .keys("\u{7f}"), .keys("\r"), .keys("\r")])
    #expect(
      two.steps([.init(questionId: "0", optionIds: [], other: "why"), .init(questionId: "1", optionIds: ["0"])], agent: .codex)
        == [.keys("\u{1b}[A"), .keys("\t"), .words("why"), .keys("\r"), .keys("1")])
    #expect(two.text([.init(questionId: "0", optionIds: ["0"], other: "note")]) == "1, note\n")
  }

  @Test func worksMusesList() throws {
    let one = try ask(#"{"questions":[{"question":"Color?","options":["Red","Blue"]}]}"#, agent: "muse")
    #expect(one.steps([.init(questionId: "0", optionIds: ["1"])], agent: .muse) == [.keys("2"), .keys("\r")])
    #expect(
      one.steps([.init(questionId: "0", optionIds: [], other: "Green")], agent: .muse)
        == [.keys("3"), .keys("\t"), .words("Green"), .keys("\r"), .keys("\r")])

    let two = try ask(
      #"{"questions":[{"question":"Color?","options":["Red","Blue"]},{"question":"Size?","options":["S","M"],"selection":{"mode":"multiple"}}]}"#,
      agent: "muse")
    #expect(two.questions.map(\.multiSelect) == [false, true])
    // A question left out takes "None of the above", and Submit is the row after it.
    #expect(
      two.steps([.init(questionId: "1", optionIds: ["0", "1"])], agent: .muse)
        == ["3", "\r", "1", "\r", "2", "\r", "4", "\r", "\r"].map { .keys($0) })
    #expect(
      two.steps([.init(questionId: "0", optionIds: ["0"]), .init(questionId: "1", optionIds: ["1"], other: "wide")], agent: .muse)
        == [
          .keys("1"), .keys("\r"), .keys("2"), .keys("\r"), .keys("2"), .keys("\t"), .words("wide"), .keys("\r"), .keys("\r"),
        ])
  }

  @Test func findsAnOpenQuestionInTheTranscript() {
    func transcript(_ blocks: [JSONValue]) -> ChatTranscript {
      var terminal = TerminalChatTranscript()
      var transcript = ChatTranscript()
      terminal.apply([
        "type": "snapshot",
        "messages": .array(
          blocks.enumerated().map {
            ["id": .string("m\($0.offset)"), "role": $0.element["type"] == "text" ? "user" : "assistant", "source": "transcript", "blocks": [$0.element]]
          }),
      ])
      terminal.update(&transcript)
      return transcript
    }
    let call: JSONValue = [
      "type": "tool-call", "name": "AskUserQuestion", "callId": "c", "input": ["questions": [["question": "Go?", "options": ["Yes", "No"]]]],
    ]
    #expect(transcript([call]).openTerminalAsk(agent: "claude")?.questions.first?.text == "Go?")
    #expect(transcript([call, ["type": "tool-result", "callId": "c", "output": "Yes"]]).openTerminalAsk(agent: "claude") == nil)
    #expect(transcript([call, ["type": "text", "text": "never mind"]]).openTerminalAsk(agent: "claude") == nil)
  }

  @Test func readsOMPFormsAsWords() throws {
    let form = try ask(#"{"html":"<form><label>Which port?</label><select><option>80</option></select></form>"}"#, agent: "omp")
    #expect(form.questions[0].text == "Which port?\n• 80")
  }

  @Test func readsWhatTheHostSaysOfAWrite() {
    #expect(HostAPI.failure(["accepted": true]) == nil)
    #expect(HostAPI.failure(["accepted": false]) == .refused)
    #expect(HostAPI.failure(nil) == .unconfirmed)
    #expect(HostAPI.failure(["accepted": true, "writeSettlement": ["outcome": "accepted"]]) == nil)
    #expect(HostAPI.failure(["accepted": true, "writeSettlement": ["outcome": "refused"]]) == .refused)
    #expect(HostAPI.failure(["accepted": true, "writeSettlement": ["outcome": "unknown"]]) == .unconfirmed)
  }

  @MainActor @Test func framesPastes() {
    #expect(ChatSessionModel.paste("hi") == "hi")
    #expect(ChatSessionModel.paste("a\nb") == "\u{1b}[200~a\rb\u{1b}[201~")
    #expect(ChatSessionModel.paste("x\u{1b}[201~y") == "x\u{241b}[201~y")
  }
}
