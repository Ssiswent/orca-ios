import Testing

@testable import OrcaCore

@Suite struct TerminalScreenTextTests {
  @Test func foldsLogicalLinesAtTheGridsWidth() {
    let screen = TerminalScreenText("abcdef\nxy", cols: 4)
    #expect(screen.rows.map { String($0.cells.map(\.char)) } == ["abcd", "ef", "xy"])
    #expect(screen.rows.map(\.wraps) == [true, false, false])
  }

  @Test func wideCharactersTakeTwoCellsAndDoNotStraddleTheEdge() {
    let screen = TerminalScreenText("ab你好", cols: 5)
    #expect(screen.rows.map(\.cells.count) == [4, 2])
    #expect(screen.text(row: 0, from: 2, to: 4) == "你")
  }

  @Test func findsAnAddressAcrossAWrappedRow() {
    let screen = TerminalScreenText("see https://example.com/a/long/path.", cols: 20)
    #expect(screen.link(row: 1, col: 3) == .url("https://example.com/a/long/path"))
    #expect(screen.link(row: 0, col: 1) == nil)
  }

  @Test func joinsAnAddressAProgramBrokeItself() {
    let screen = TerminalScreenText("  https://example.co\n  m/pull/12\n  done", cols: 40)
    #expect(screen.link(row: 1, col: 4) == .url("https://example.com/pull/12"))
    #expect(screen.link(row: 2, col: 3) == nil)
  }

  @Test(arguments: [
    ("edit src/App.swift:12:3 now", 8, "src/App.swift:12:3"),
    ("(./run.sh)", 3, "./run.sh"),
    ("Read package.json", 8, "package.json"),
    ("open \"~/My Files/a b.txt\" ok", 14, "~/My Files/a b.txt"),
    ("+++ b/lib/x.ts", 8, "b/lib/x.ts"),
    ("@docs/plan.md.", 4, "docs/plan.md"),
  ]) func findsPaths(line: String, col: Int, path: String) {
    #expect(TerminalScreenText(line, cols: 80).link(row: 0, col: col) == .path(path))
  }

  @Test(arguments: ["visit example.com", "version 1.2.3", "12/24/2026 ok", "it's fine", "x = y"])
  func leavesProseAlone(line: String) {
    for col in 0..<line.count { #expect(TerminalScreenText(line, cols: 80).link(row: 0, col: col) == nil) }
  }
}
