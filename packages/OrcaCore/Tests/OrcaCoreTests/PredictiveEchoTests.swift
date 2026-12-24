import Testing

@testable import OrcaCore

/// The cases of `engine.test.ts` in stablyai/orca.
@Suite struct PredictiveEchoTests {
  private typealias Engine = PredictiveEcho.Engine
  private typealias Grid = PredictiveEcho.Grid

  private static func grid(_ text: String = "", cols: Int = 40, rows: Int = 10, row: Int = 0) -> Grid {
    var grid = Grid(cols: cols, rows: rows, lines: Array(repeating: Array(repeating: .init(" "), count: cols), count: rows))
    grid.cursorY = row
    grid.reset(row, text)
    return grid
  }

  private static func confirm(_ engine: inout Engine, _ grid: inout Grid, _ char: Character, at now: Double, sequence: Int? = nil) {
    engine.type(String(char), now: now, sequence: sequence, grid: grid)
    grid.echo(String(char))
    engine.reconcile(grid, now: now + 80)
  }

  @Test func aSilentPromptNeverShowsWhatWasTyped() {
    var grid = Self.grid("Password: ", row: 2)
    var engine = Engine(mode: .always)
    engine.type("s", now: 0, grid: grid)
    engine.type("\u{7f}", now: 40, grid: grid)
    grid.set(0, "spinner")
    engine.reconcile(grid, now: 160)
    engine.type("e", now: 170, grid: grid)
    #expect(!engine.overlay.isVisible)
  }

  @Test func aMaskedPromptProvesNothing() {
    var grid = Self.grid("Password:  (Enter)")
    grid.cursorX = 10
    var engine = Engine(mode: .always)
    engine.type("s", now: 0, grid: grid)
    engine.type("\u{7f}", now: 20, grid: grid)
    engine.type("*", now: 40, grid: grid)
    grid.reset(0, "Password: * (Enter)", cursor: 11)
    engine.reconcile(grid, now: 100)
    engine.type("e", now: 120, grid: grid)
    #expect(!engine.overlay.isVisible)
  }

  @Test func aRewrittenPromptStartsOver() {
    var grid = Self.grid("$ ")
    var engine = Engine(mode: .always)
    Self.confirm(&engine, &grid, "a", at: 0)
    grid.reset(0, "PW ")
    engine.type("s", now: 110, grid: grid)
    #expect(!engine.overlay.isVisible)

    grid.reset(0, "$ ")
    engine.reset()
    Self.confirm(&engine, &grid, "a", at: 200)
    engine.type("b", now: 290, grid: grid)
    #expect(engine.overlay.isVisible)
    grid.reset(0, "PW ")
    engine.type("s", now: 300, grid: grid)
    #expect(!engine.overlay.isVisible)
  }

  @Test func aFieldWhoseLabelChangedIsAnotherField() {
    var grid = Self.grid("> ", row: 2)
    grid.set(1, "Username")
    var engine = Engine(mode: .always)
    engine.type("a", now: 0, grid: grid)
    engine.type("s", now: 10, grid: grid)
    grid.echo("a")
    grid.set(1, "Password")
    engine.reconcile(grid, now: 80)
    #expect(!engine.overlay.isVisible)

    grid.set(1, "Username")
    grid.reset(2, "> ")
    engine.reset()
    Self.confirm(&engine, &grid, "a", at: 100)
    engine.type("\u{7f}", now: 200, grid: grid)
    grid.set(1, "Password")
    engine.reconcile(grid, now: 230)
    #expect(!engine.overlay.isVisible)
    engine.type("s", now: 240, grid: grid)
    #expect(!engine.overlay.isVisible)
  }

  @Test func aBurstShowsOnceItsFirstKeyEchoesAndHidesOnAFastLink() {
    var grid = Self.grid("$ ")
    var engine = Engine(mode: .auto)
    for (index, key) in ["g", "i", "t"].enumerated() {
      engine.type(key, now: Double(index) * 20, grid: grid)
      #expect(!engine.overlay.isVisible)
    }
    grid.echo("g")
    engine.reconcile(grid, now: 180)
    #expect(engine.isSlowLink)
    #expect(engine.overlay.isVisible && engine.overlay.cursorCol == 5)
    #expect(engine.overlay.cells == [.init(row: 0, col: 3, char: "i"), .init(row: 0, col: 4, char: "t")])

    for _ in 0..<12 { engine.record(roundTrip: 5) }
    #expect(!engine.isSlowLink && !engine.overlay.isVisible)
    grid.echo("it")
    engine.reconcile(grid, now: 220)
    #expect(!engine.overlay.isVisible && engine.deadline == nil)
  }

  @Test func followsAnAgentsInputBox() {
    var grid = Self.grid(cols: 20, row: 3)
    grid.set(3, "│ > ")
    grid.set(3, "Try \"fix\"", from: 4, dim: true)
    grid.set(3, "│", from: 14, dim: true)
    grid.cursorX = 4
    var engine = Engine(mode: .always)
    engine.type("h", now: 0, grid: grid)
    grid.set(3, String(repeating: " ", count: 10), from: 4)
    grid.echo("h")
    engine.reconcile(grid, now: 150)
    engine.type("i", now: 200, grid: grid)
    #expect(engine.overlay.cells == [.init(row: 3, col: 5, char: "i")])
    grid.set(0, "⠋ Thinking...")
    engine.reconcile(grid, now: 230)
    #expect(engine.overlay.isVisible)

    // The box moved down a row with the echo in it.
    grid.reset(3, "")
    grid.set(4, "│ > hi")
    grid.set(4, "│", from: 14, dim: true)
    grid.cursorY = 4
    grid.cursorX = 6
    engine.reconcile(grid, now: 350)
    #expect(!engine.overlay.isVisible)
    engine.type("!", now: 360, grid: grid)
    #expect(engine.overlay.isVisible)
    grid.set(4, "│", from: 8)
    engine.type("?", now: 370, grid: grid)
    #expect(!engine.overlay.isVisible)
  }

  @Test func hidesWhileScrolledBack() {
    var grid = Self.grid("$ ")
    grid.base = 20
    grid.viewport = 20
    var engine = Engine(mode: .always)
    Self.confirm(&engine, &grid, "a", at: 0)
    engine.type("b", now: 110, grid: grid)
    #expect(engine.overlay.isVisible)
    grid.viewport = 10
    engine.expire(now: 120, grid: grid)
    #expect(!engine.overlay.isVisible)
    engine.set(mode: .always, style: .dim)
    #expect(!engine.overlay.isVisible)
    grid.viewport = 20
    engine.expire(now: 130, grid: grid)
    #expect(engine.overlay.isVisible && engine.overlay.style == .dim)
    grid.viewport = 10
    engine.expire(now: 135, grid: grid)
    grid.base = 21
    grid.viewport = 21
    engine.expire(now: 140, grid: grid)
    #expect(!engine.overlay.isVisible)
  }

  @Test func givesUpOnAnEchoThatDoesNotCome() throws {
    var grid = Self.grid("$ ", cols: 80, rows: 5)
    var engine = Engine(mode: .always)
    engine.type("a", now: 0, grid: grid)
    engine.type("b", now: 20, sequence: 2, grid: grid)
    engine.acknowledge(2, now: 50)
    #expect(engine.deadline == 210)
    grid.echo("a")
    engine.reconcile(grid, now: 220)
    #expect(!engine.hasPending)

    Self.confirm(&engine, &grid, "a", at: 300, sequence: 1)
    engine.type("b", now: 400, sequence: 2, grid: grid)
    let before = try #require(engine.deadline)
    engine.acknowledge(2, now: 480)
    let after = try #require(engine.deadline)
    #expect(after < before)
    engine.type("z", now: after, grid: grid)
    #expect(!engine.overlay.isVisible)

    engine.reset()
    Self.confirm(&engine, &grid, "c", at: 800)
    for index in 0..<65 { engine.type("x", now: 900 + Double(index), grid: grid) }
    #expect(!engine.hasPending && !engine.overlay.isVisible)
  }

  @Test func editsInTheMiddleOfALine() {
    var grid = Self.grid("$ ac")
    grid.cursorX = 3
    var engine = Engine(mode: .always)
    engine.type("b", now: 0, grid: grid)
    grid.reset(0, "$ abc", cursor: 4)
    engine.reconcile(grid, now: 80)
    engine.type("\u{1b}[D", now: 100, grid: grid)
    #expect(engine.overlay.isVisible && engine.overlay.cursorCol == 3 && engine.overlay.cells.isEmpty)
    engine.type("\u{7f}", now: 110, grid: grid)
    #expect(engine.overlay.cells.map(\.char) == ["b", "c", " "])
    engine.type("\u{1b}[A", now: 120, grid: grid)
    #expect(!engine.hasPending)
  }
}

extension PredictiveEcho.Grid {
  fileprivate mutating func set(_ row: Int, _ text: String, from col: Int = 0, dim: Bool = false) {
    for (offset, char) in text.enumerated() where col + offset < cols { lines[row][col + offset] = .init(char, dim: dim) }
  }

  fileprivate mutating func reset(_ row: Int, _ text: String, cursor: Int? = nil) {
    lines[row] = Array(repeating: .init(" "), count: cols)
    set(row, text)
    cursorX = cursor ?? text.count
  }

  fileprivate mutating func echo(_ text: String) {
    for char in text {
      lines[cursorY][cursorX] = .init(char)
      cursorX += 1
    }
  }
}
