import Testing

@testable import OrcaCore

@Suite struct BotHandOverTests {
  private func row(_ id: String, _ extra: [String: JSONValue] = [:]) throws -> Worktree {
    try #require(Worktree(.object(["worktreeId": .string(id), "repoId": "r", "repo": "app"].merging(extra) { $1 })))
  }

  @Test func namesABotForItsWorkspace() throws {
    let plain = try row("w", ["displayName": "fix-relay-reconnect", "branch": "refs/heads/fix/relay-reconnect"])
    #expect(plain.suggestedBotName == "Relay Reconnect")
    #expect(plain.suggestedBotPurpose == "Relay reconnect")
    let noted = try row("w", ["displayName": "fix", "branch": "x", "comment": "\n  Watch CI\nmore"])
    #expect(noted.suggestedBotName == "Fix" && noted.suggestedBotPurpose == "Watch CI")
  }

  @Test func findsTheBotThroughParents() throws {
    let bot = try #require(Bot(["id": "b", "name": "B", "folderWorkspaceId": "f"]))
    let top = try row("a", ["workspaceLineage": ["parentWorkspaceKey": "folder:f"]])
    let child = try row("c", ["parentWorktreeId": "a"])
    let stray = try row("d", ["parentWorktreeId": "e"])
    let loop = try row("e", ["parentWorktreeId": "d"])
    let all = [top, child, stray, loop]
    #expect(child.holder(among: all, bots: [bot])?.id == "b")
    #expect(stray.holder(among: all, bots: [bot]) == nil)
  }

  @Test func putsAWorkspaceBackWhereItWas() throws {
    #expect(try row("a", ["workspaceLineage": ["parentWorkspaceKey": "folder:f"]]).placement == ["parentWorktree": "id:folder:f"])
    #expect(try row("a", ["parentWorktreeId": "p"]).placement == ["parentWorktree": "id:p"])
    #expect(try row("a").placement == ["noParent": true])
  }

  @Test func neverShowsTheHandOverPrompt() throws {
    func message(_ notice: JSONValue) throws -> TranscriptItem.Message {
      let item = try #require(TranscriptItem([
        "itemId": "m",
        "body": [
          "kind": "message", "role": "user", "origin": "took-over", "tookOver": notice,
          "blocks": [["type": "text", "text": "[Orca: your owner just handed you the workspace demo (id: 1)"]],
        ],
      ]))
      guard case .message(let message) = item.body else { throw CancellationError() }
      return message
    }
    let asked = try message(["workspace": "demo", "goal": "Ship it"])
    #expect(asked.tookOver?.workspace == "demo" && asked.text == "Ship it")
    let silent = try message(["workspace": "demo"])
    #expect(silent.tookOver?.workspace == "demo" && silent.text.isEmpty)
    let unreadable = try message(["goal": "Ship it"])
    #expect(unreadable.tookOver == nil && unreadable.text.isEmpty)
  }
}
