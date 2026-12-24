import Testing

@testable import OrcaCore

@Suite struct BotMemoryTests {
  @Test func readsOneFactPerLineAndSkipsWhatIsNotOne() {
    let file = BotMemoryFile(
      """
      # Memory
      One line per fact, newest first. Longer notes go in memory/<topic>.md.

      - 2026-10-02 Ships on Fridays · from: Slack, Dana <https://example.com/a>
      * uses pnpm
      #123 is the tracker
      ```sh
      - not a fact
      ```
      ---
      | a | b |
      2026-09-01: no bullet

      """)
    #expect(file.facts.map(\.text) == ["Ships on Fridays", "uses pnpm", "#123 is the tracker", "no bullet"])
    #expect(file.facts[0].date == "2026-10-02")
    #expect(file.facts[0].sourceText == "Slack, Dana")
    #expect(file.facts[3].date == "2026-09-01")
    #expect(file.lineCount == 12)
    #expect(file.line(of: file.facts[1]) == "* uses pnpm")
  }

  @Test func windowsLinesAndSpansReadAsLines() {
    let file = BotMemoryFile("- one\r\n```x``` inline\r\n- two\r\n")
    #expect(file.facts.map(\.text) == ["one", "```x``` inline", "two"])
    #expect(file.lineCount == 3)
  }

  @Test func findsAMovedFactByItsWords() {
    let was = BotMemoryFile("- a\n- b\n").facts[1]
    #expect(BotMemoryFile("- new\n- a\n- b\n").find(was)?.line == 2)
    #expect(BotMemoryFile("- a\n").find(was) == nil)
  }

  @Test func aBulletOrSeparatorAloneHasNoWords() {
    for text in ["", "  ", "-", ":", " – "] { #expect(!BotMemoryFile.hasWords(text)) }
    #expect(BotMemoryFile.hasWords("likes tea"))
  }

  @Test func aChangeSaysWhatKindItWas() throws {
    let row = try #require(
      BotMemoryChange([
        "id": "r", "at": 5, "by": ["kind": "chat", "sessionId": "s", "source": "Dana"], "chat": "Plans", "undoable": true,
        "change": ["added": [["line": "- 2026-10-02 b", "after": .null]], "removed": [["line": "- a", "after": .null]]],
      ]))
    #expect(row.kind == .edit)
    #expect(row.by == .chat(source: "Dana"))
    #expect(BotMemoryChange.words(row.added[0]) == "b")
    #expect(BotMemoryChange.plain(row.removed[0]) == "a")
  }

  @Test func skillsCountTheBotsOwnAsOneSource() {
    let scan = BotSkillScan([
      "projects": [
        ["repoId": "a", "name": "A", "status": "local", "skillsDir": "/a", "skills": [["name": "x", "description": .null]]],
        ["repoId": "b", "name": "B", "status": "missing", "skillsDir": .null, "skills": []],
      ],
      "own": ["skillsDir": "/s", "skills": [["name": "y", "folder": "/s/y"]], "agentOnly": []],
    ])
    #expect(scan.sourceCount == 2)
    #expect(scan.project("a")?.skills.map(\.name) == ["x"])
  }
}
