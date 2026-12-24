import Foundation
import Testing

@testable import OrcaCore

@Suite struct TerminalDimTextTests {
  private func runs(_ output: String...) -> [String] {
    var dim = TerminalDimText()
    for piece in output { dim.feed(Array(piece.utf8)) }
    return dim.runs
  }

  @Test func readsDimTextAcrossWrites() {
    #expect(runs("a \u{1b}[2mTry \u{1b}[", "3mthis\u{1b}[22m b") == ["Try this"])
    #expect(runs("\u{1b}[1;2;36mhint\u{1b}[m") == ["hint"])
  }

  @Test func aColoursNumbersAreNotStyles() {
    #expect(runs("\u{1b}[38;2;2;2;2mred\u{1b}[0m\u{1b}[48;5;2mx\u{1b}[0m\u{1b}[>4;2my\u{1b}[0m") == [])
  }

  @Test func titlesAndMovesAreNotText() {
    #expect(runs("\u{1b}[2mone\u{1b}[5Gtwo\u{1b}]0;title\u{07}\r\n\u{1b}[0m") == ["one", "two"])
  }

  private func grid(_ row: String, cursor: Int, dim: String) -> PredictiveEcho.Grid {
    var grid = PredictiveEcho.Grid(TerminalScreenText(row, cols: 40), cols: 40, rows: 1)
    grid.cursorX = cursor
    var text = TerminalDimText()
    text.feed(Array(dim.utf8))
    grid.markDim(text)
    return grid
  }

  @Test func aPlaceholderAfterTheCursorIsDim() {
    let shown = grid("│ > Ask anything      │", cursor: 4, dim: "\u{1b}[2mAsk anything\u{1b}[0m")
    #expect(shown.lines[0][4].dim && shown.lines[0][15].dim)
    #expect(!shown.lines[0][2].dim && !shown.lines[0][22].dim)
  }

  @Test func typedTextStaysText() {
    #expect(!grid("> Ask anything", cursor: 2, dim: "\u{1b}[2mother\u{1b}[0m").lines[0][2].dim)
  }

  @Test func predictsOverAPlaceholder() {
    func shows(_ dim: String) -> Bool {
      var engine = PredictiveEcho.Engine(mode: .always, style: .underline)
      engine.type("h", now: 0, sequence: 1, grid: grid("> Ask", cursor: 2, dim: dim))
      let after = grid("> h", cursor: 3, dim: "")
      engine.reconcile(after, now: 10)
      engine.type("i", now: 20, sequence: 2, grid: after)
      return engine.overlay.isVisible
    }
    #expect(shows("\u{1b}[2mAsk\u{1b}[0m"))
    #expect(!shows(""))
  }
}
