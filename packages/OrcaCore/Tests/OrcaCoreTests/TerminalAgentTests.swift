import Foundation
import Testing

@testable import OrcaCore

@Suite struct TerminalAgentTests {
  private func agent(_ type: String, _ state: String, prompt: String? = nil, tool: String? = nil, title: String = "work") -> TerminalAgent? {
    var status: [String: JSONValue] = ["agentType": .string(type), "state": .string(state)]
    status["interactivePrompt"] = prompt.map(JSONValue.string)
    status["toolName"] = tool.map(JSONValue.string)
    return TerminalAgent(tab: ["title": .string(title), "agentStatus": .object(status)])
  }

  @Test func readsWhichAgentATabRuns() {
    #expect(TerminalAgent(tab: ["title": "zsh"]) == nil)
    #expect(TerminalAgent(tab: ["title": "zsh", "launchAgent": "codex"])?.id == "codex")
    #expect(TerminalAgent(tab: ["title": "x", "launchAgent": "codex", "agentStatus": ["agentType": "unknown"]])?.id == "codex")
    // It finished and the shell is back; or it finished and still shows its own title.
    #expect(agent("claude", "done", title: "/bin/zsh") == nil)
    #expect(agent("claude", "done", title: "pwsh.exe") == nil)
    #expect(agent("claude", "done", title: "claude agents") == nil)
    #expect(agent("claude", "done", title: "✳ Fix tests")?.id == "claude")
    #expect(agent("claude", "working")?.corrected(by: "cursor").id == "cursor")
    #expect(agent("codex", "working")?.corrected(by: "cursor").id == "codex")
  }

  @Test func offersKeysForTheState() {
    #expect(agent("openclaude", "working")?.smartKeys.map(\.combo) == ["Esc", "⌃X ⌃S", "⌃B", "⇧Tab"])
    #expect(agent("claude", "done")?.smartKeys.map(\.name) == [.mode, .history, .rewind])
    #expect(agent("claude", "done")?.smartKeys.last?.writes == ["\u{1b}", "\u{1b}"])
    #expect(agent("codex", "done")?.smartKeys.isEmpty == true)
    #expect(agent("gemini", "working")?.smartKeys.isEmpty == true)

    let approval = #"{"approval":{"tool":"Bash"}}"#
    #expect(agent("claude", "blocked", prompt: approval)?.smartKeys.map(\.name) == [.yes, .always, .no])
    #expect(agent("claude", "waiting", prompt: #"{"approval":{"tool":"Bash","noAlways":true}}"#)?.smartKeys.map(\.name) == [.yes, .no])
    #expect(agent("codex", "blocked", prompt: approval)?.smartKeys.map(\.combo) == ["y", "n"])
    #expect(agent("opencode", "blocked", prompt: approval)?.smartKeys.first { $0.isPrimary }?.name == .confirm)
    // Needing the person for something unreadable offers nothing rather than a wrong key.
    #expect(agent("claude", "blocked")?.smartKeys.isEmpty == true)
  }

  @Test func offersDigitsForTheLongestQuestion() {
    let ask = #"{"questions":[{"question":"a","options":[{"label":"1"}]},{"question":"b","options":[{"label":"1"},{"label":"2"},{"label":"3"}]}]}"#
    #expect(agent("claude", "waiting", prompt: ask)?.smartKeys.map(\.combo) == ["1", "2", "3", "←", "→", "Esc"])
    let codex = #"{"questions":[{"title":"a","options":["x","y"]}]}"#
    #expect(agent("codex", "waiting", prompt: codex, tool: "request_user_input_async")?.smartKeys.map(\.combo) == ["⇧←", "1", "2", "Enter", "⌃]"])
    #expect(agent("codex", "waiting", prompt: codex)?.smartKeys.isEmpty == true)
  }

  @Test func pastesPicturesTheWayTheProgramReadsThem() {
    func text(_ path: String, _ agent: String?) -> String {
      TerminalAgent.imagePastes([path], agent: agent)[0]
        .replacingOccurrences(of: "\u{1b}[200~", with: "").replacingOccurrences(of: "\u{1b}[201~", with: "|")
    }
    #expect(text("/tmp/a.png", nil) == "/tmp/a.png| ")
    #expect(text("/tmp/my shot.png", nil) == "'/tmp/my shot.png'| ")
    #expect(text("/tmp/it's.png", "codex") == "'/tmp/it'\\''s.png'| ")
    #expect(text("/tmp/my shot.png", "claude") == "/tmp/my shot.png| ")
    #expect(text("/tmp/a.png", "opencode") == "@/tmp/a.png| ")
    #expect(text("/tmp/my shot.png", "opencode") == "@\"/tmp/my shot.png\"| ")
    #expect(text("/tmp/a \"b\".png", "opencode") == "@'/tmp/a \"b\".png'| ")
    #expect(text("/tmp/a \"b\" 'c'.png", "omp") == "@\"file:///tmp/a%20%22b%22%20'c'.png\"| ")
  }
}

@MainActor
@Suite struct TerminalInputHistoryTests {
  @Test func keepsTheNewestAndMovesRepeatsUp() {
    let name = "history-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    let history = TerminalInputHistory(defaults: defaults)
    history.record("one", source: .chat)
    history.record("two\n", source: .dictation)
    history.record("  \n", source: .chat)
    history.record("one", source: .dictation)
    #expect(history.entries.map(\.text) == ["one", "two\n"])
    #expect(history.entries[0].source == .dictation && !history.entries[0].hasLineBreaks)
    #expect(history.entries[1].endsWithLineBreak)
    for index in 0..<60 { history.record("\(index)", source: .chat) }
    #expect(history.entries.count == 50)
    history.remove(history.entries[0].id)
    #expect(TerminalInputHistory(defaults: defaults).entries.first?.text == "58")
    history.clear()
    #expect(TerminalInputHistory(defaults: defaults).entries.isEmpty)
  }
}

@Suite struct QuickCommandTests {
  private let reply: JSONValue = [
    "terminalQuickCommands": [
      ["id": "a", "label": "Start dev server", "action": "terminal-command", "command": "npm run dev", "appendEnter": true, "scope": ["type": "global"]],
      ["id": "b", "label": "Review", "action": "agent-prompt", "agent": "claude", "prompt": "check the server", "scope": ["type": "repo", "repoId": "r1"]],
      ["id": "c", "label": "server logs", "command": "tail -f log", "appendEnter": false, "scope": ["type": "repo", "repoId": "r2"]],
    ]
  ]

  @Test func readsAWholeListOrNothing() throws {
    let list = try #require(QuickCommandList(reply))
    #expect(list.commands.map(\.id) == ["a", "b", "c"])
    #expect(list.commands[2].action == .shell(command: "tail -f log", appendEnter: false))
    #expect(QuickCommand(list.commands[1].json) == list.commands[1])
    #expect(QuickCommandList(["terminalQuickCommands": [["id": "x"]]]) == nil)
    #expect(QuickCommandList([:]) == nil)
  }

  @Test func matchesCheckoutsOfOneProjectAndRanksTheLabelFirst() throws {
    var list = try #require(QuickCommandList(reply))
    #expect(list.search("", repoId: "r1").project.map(\.id) == ["b"])
    list.adoptProjects(["setups": [["repoId": "r1", "projectId": "p"], ["repoId": "r2", "projectId": "p"]]])
    #expect(list.search("", repoId: "r1").project.map(\.id) == ["b", "c"])
    #expect(list.search("SERVER", repoId: "r1").project.map(\.id) == ["c", "b"])
    #expect(list.search("", repoId: nil).project.isEmpty)
    #expect(list.visibleCount(repoId: "r1") == 3)
    // One repo in two projects belongs to neither for certain.
    list.adoptProjects(["setups": [["repoId": "r1", "projectId": "p"], ["repoId": "r1", "projectId": "q"], ["repoId": "r2", "projectId": "p"]]])
    #expect(list.search("", repoId: "r1").project.map(\.id) == ["b"])
  }

  @Test func measuresPromptsForTheHost() {
    #expect(QuickCommand.flattened("cd app\r\n  npm i \n\nnpm test") == "cd app; npm i; npm test")
    let long = String(repeating: "a", count: 6001)
    #expect(QuickCommand.promptSize(long, capabilities: []).isTooLong)
    #expect(!QuickCommand.promptSize(long, capabilities: [HostCapability.quickCommandLongPrompts]).isTooLong)
    #expect(!QuickCommand.promptSize(long, capabilities: nil).isTooLong)
    #expect(QuickCommand.promptSize(String(repeating: "\n", count: 10) + "a", capabilities: nil).used > 20)
    let saved = QuickCommand(label: "  x ", action: .shell(command: "ls \n", appendEnter: true), repoId: nil)
    #expect(saved.label == "x" && saved.body == "ls")
  }

  @Test @MainActor func takesBackAnEditTheHostRefuses() async throws {
    let reply = reply
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "settings.updateTerminalQuickCommands":
        if request["params"]?["mutation"]?["type"] == "delete" {
          socket.reply(["id": request["id"] ?? .null, "ok": false, "error": ["code": "x", "message": "No room"]])
        } else {
          socket.succeed(request, ["terminalQuickCommands": .array((reply["terminalQuickCommands"]?.arrayValue ?? []) + [request["params"]?["mutation"]?["command"] ?? .null])])
        }
      case "projectHostSetup.list": socket.succeed(request, ["setups": []])
      default: socket.succeed(request, reply)
      }
    }
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    let store = QuickCommandStore(api: HostAPI(connection: connection, clientId: "phone"))
    #expect(await store.delete("a") == false)
    await store.load()
    #expect(store.list?.commands.count == 3)
    var counts: [Int] = []
    store.onChange = { counts.append(store.list?.commands.count ?? 0) }
    #expect(await store.delete("a") == false)
    #expect(counts == [2, 3])
    #expect(store.list?.commands.count == 3 && store.failure == .save("No room"))
    #expect(await store.save(QuickCommand(label: "new", action: .shell(command: "pwd", appendEnter: true), repoId: nil)))
    #expect(store.list?.commands.last?.label == "new" && store.failure == nil)
    await connection.close()
  }
}
