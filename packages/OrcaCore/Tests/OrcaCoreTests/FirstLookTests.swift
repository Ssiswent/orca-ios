import Foundation
import Testing

@testable import OrcaCore

@Suite struct FirstLookTests {
  private func row(_ command: String, _ output: String?, state: String = "completed") -> FirstLook.Row? {
    let notice = TranscriptItem([
      "itemId": "n", "revision": 1,
      "body": ["kind": "message", "role": "user", "blocks": [], "origin": "bot-created"],
    ])
    var call = TranscriptItem([
      "itemId": "c", "revision": 1,
      "body": ["kind": "tool-call", "name": "Bash", "callId": "c", "input": ["command": .string(command)], "state": .string(state)],
    ])!
    if case .toolCall(var tool) = call.body {
      tool.output = output
      call.body = .toolCall(tool)
    }
    return FirstLook([notice, call].compactMap { $0 }, ended: false).rows.first
  }

  @Test func countsWhatEachAreaPrinted() {
    #expect(row("cd /x && FOO=1 orca repo list --json", #"{"result":{"repos":[{"displayName":"a"},{"displayName":"b"}]}}"#)?.names == ["a", "b"])
    #expect(row("orca repo list", "id1  one  /a\nid2  two words  /b")?.names == ["one", "two words"])
    #expect(row("gh pr list", "1\ta\n2\tb")?.count == 2)
    #expect(row("gh pr list --json n", "[]")?.count == 0)
    let issues = row("orca linear list-issues", "A-1 x\nA-2 y\ntruncated: showing 2")
    #expect(issues?.count == 2 && issues?.more == true)
    #expect(row("orca worktree ps", "--worktree id:a\nagent x (--terminal t)\n\n--worktree id:b\nnone")?.count == 1)
    #expect(row("claude mcp list", "Checking…\nslack: npx x - ok")?.names == ["slack"])
    #expect(row("ls", "x") == nil)
  }

  @Test func readsStateFromTheCall() {
    #expect(row("gh pr list", nil, state: "running")?.state == .running)
    #expect(row("gh pr list", nil, state: "failed") == nil)
    #expect(row("gh pr list", "1\n… (900 bytes)").map { $0.count == nil } == true)
  }
}
