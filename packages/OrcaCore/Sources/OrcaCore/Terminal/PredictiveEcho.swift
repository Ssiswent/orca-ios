import Foundation

/// Draws typing before the host has echoed it, and takes it back when the echo says otherwise.
/// A port of `src/shared/terminal/predictive-echo` in stablyai/orca: nothing is drawn until the prompt has been
/// seen to echo one typed character, so a password prompt never shows what was typed into it.
public enum PredictiveEcho {
  public enum Mode: String, Sendable, CaseIterable {
    case off
    /// Only on a link slow enough to notice.
    case auto
    case always
  }

  public enum Style: String, Sendable, CaseIterable {
    case underline
    case dim
    case none
  }

  /// One screen as the emulator shows it. Rows count from the top of the screen.
  public struct Grid: Sendable, Equatable {
    public struct Cell: Sendable, Equatable {
      public var char: Character
      public var width: Int
      /// Placeholder text a program draws after the cursor, which typing replaces.
      public var dim: Bool

      public init(_ char: Character, width: Int = 1, dim: Bool = false) {
        self.char = char
        self.width = width
        self.dim = dim
      }
    }

    public var cols: Int
    public var rows: Int
    public var alternate = false
    /// Rows scrolled out above the screen, and where the view is; equal while it shows the bottom.
    public var base = 0
    public var viewport = 0
    public var cursorX = 0
    public var cursorY = 0
    public var showsCursor = true
    /// The screen's rows; a short one is blank to its end.
    public var lines: [[Cell]]

    public init(cols: Int, rows: Int, lines: [[Cell]] = []) {
      self.cols = cols
      self.rows = rows
      self.lines = lines
    }

    /// Dim text is not known here, so a placeholder is taken for text and a prediction over it is given up.
    public init(_ screen: TerminalScreenText, cols: Int, rows: Int) {
      self.init(cols: cols, rows: rows, lines: screen.rows.map { $0.cells.map { Cell($0.char, width: $0.width) } })
    }

    fileprivate var isValid: Bool {
      showsCursor && cols > 0 && rows > 0 && base >= 0 && (0...cols).contains(cursorX) && (0..<rows).contains(cursorY)
    }

    fileprivate func cell(_ row: Int, _ col: Int) -> Cell {
      guard lines.indices.contains(row), lines[row].indices.contains(col) else { return Cell(" ") }
      return lines[row][col]
    }

    /// Dim text at or after the cursor counts as blank, borders aside.
    fileprivate func char(_ row: Int, _ col: Int, cursor: Int) -> Character {
      let cell = cell(row, col)
      return col >= cursor && cell.dim && !isBorder(cell.char) ? " " : cell.char
    }

    fileprivate func width(_ row: Int, _ col: Int, cursor: Int) -> Int {
      let cell = cell(row, col)
      return col >= cursor && cell.dim && !isBorder(cell.char) ? 1 : cell.width
    }

    fileprivate func signature(_ row: Int) -> String {
      var text = String((0..<cols).map { char(row, $0, cursor: cols) })
      while text.last == " " { text.removeLast() }
      return text
    }
  }

  public struct Cell: Sendable, Equatable {
    public let row: Int
    public let col: Int
    /// A space erases what the emulator still shows there.
    public let char: Character
  }

  public struct Overlay: Sendable, Equatable {
    public internal(set) var isVisible = false
    public internal(set) var style = Style.underline
    public internal(set) var cells: [Cell] = []
    public internal(set) var cursorRow = 0
    public internal(set) var cursorCol = 0

    public init() {}

    init(style: Style) { self.style = style }
  }

  /// Box drawing and block elements frame a program's input field; a prediction must not write over them.
  fileprivate static func isBorder(_ char: Character) -> Bool {
    guard let value = char.unicodeScalars.first?.value, char.unicodeScalars.count == 1 else { return false }
    return (0x2500...0x259f).contains(value)
  }

  // MARK: Input

  enum Input: Equatable {
    case printable(Character)
    case backspace
    case left
    case right
    /// Anything whose effect on the row cannot be known.
    case boundary

    init(_ data: String) {
      switch data {
      case "\u{7f}", "\u{08}": self = .backspace
      case "\u{1b}[D", "\u{1b}OD": self = .left
      case "\u{1b}[C", "\u{1b}OC": self = .right
      default:
        if data.unicodeScalars.count == 1, let scalar = data.unicodeScalars.first, (0x20...0x7e).contains(scalar.value) {
          self = .printable(Character(scalar))
        } else {
          self = .boundary
        }
      }
    }
  }

  fileprivate struct Op {
    let epoch: Int
    let sequence: Int?
    let createdAt: Double
    let input: Input
    var ackedAt: Double?
  }

  // MARK: Timing

  static let maxPending = 64
  static let maxVerticalShift = 4
  static let maxMidlineShift = 128
  private static let contextRows = 2

  static func expiry(_ rtt: Double?) -> Double {
    max(500, min(3000, ((rtt ?? 120) * 2.5 + 150).rounded()))
  }

  static func ackGrace(_ rtt: Double?) -> Double {
    max(120, min(350, ((rtt ?? 80) * 0.5 + 120).rounded()))
  }

  /// Whether the link is slow enough to predict on, settling before it changes its mind.
  struct Gate {
    private(set) var smoothed: Double?
    private(set) var isActive = false
    private var lowSamples = 0

    mutating func record(_ sample: Double) {
      guard sample.isFinite, sample >= 0, sample <= 3000 else { return }
      let next = smoothed.map { $0 * 0.75 + sample * 0.25 } ?? sample
      smoothed = next
      if !isActive {
        if next >= 30 || sample >= 50 {
          isActive = true
          lowSamples = 0
        }
      } else if sample < 20 {
        lowSamples += 1
        if lowSamples >= 4, next < 20 {
          isActive = false
          lowSamples = 0
        }
      } else {
        lowSamples = 0
      }
    }
  }

  // MARK: One row

  /// The cursor's row before anything was predicted, bounded by the frame it sits in.
  fileprivate struct Baseline {
    let cols: Int
    let rows: Int
    let alternate: Bool
    let row: Int
    let cursorX: Int
    let chars: [Character]
    let widths: [Int]
    let start: Int
    let limit: Int
    let lastText: Int
    let rightmostWide: Int

    init?(_ grid: Grid) {
      guard grid.cols > 1, grid.rows > 0, (0..<grid.cols).contains(grid.cursorX), (0..<grid.rows).contains(grid.cursorY) else { return nil }
      cols = grid.cols
      rows = grid.rows
      alternate = grid.alternate
      row = grid.cursorY
      cursorX = grid.cursorX
      let chars = (0..<grid.cols).map { grid.char(grid.cursorY, $0, cursor: grid.cursorX) }
      let widths = (0..<grid.cols).map { grid.width(grid.cursorY, $0, cursor: grid.cursorX) }
      self.chars = chars
      self.widths = widths
      let start = (0..<grid.cursorX).last { isBorder(chars[$0]) }.map { $0 + 1 } ?? 0
      let limit = (grid.cursorX..<grid.cols).first { isBorder(chars[$0]) } ?? grid.cols
      self.start = start
      self.limit = limit
      lastText = (start..<max(start, limit)).last { chars[$0] != " " } ?? start - 1
      rightmostWide = (start..<max(start, limit)).last { widths[$0] != 1 } ?? -1
    }

    func sameShape(_ grid: Grid) -> Bool {
      alternate == grid.alternate && cols == grid.cols && rows == grid.rows
    }
  }

  /// That row with the predictions applied.
  fileprivate struct Simulation {
    let base: Baseline
    var edits: [Int: Character] = [:]
    var lastText: Int
    var cursor: Int
    var dirtyMin: Int
    var dirtyMax = -1
    var visitedMin: Int
    var visitedMax: Int

    init(_ base: Baseline) {
      self.base = base
      lastText = base.lastText
      cursor = base.cursorX
      dirtyMin = base.cols
      visitedMin = base.cursorX
      visitedMax = base.cursorX
    }

    init?(_ base: Baseline, _ ops: some Sequence<Op>) {
      self.init(base)
      for op in ops where !apply(op.input) { return nil }
    }

    func char(_ col: Int) -> Character { edits[col] ?? base.chars[col] }

    private mutating func visit(_ col: Int) {
      let col = max(0, min(base.cols - 1, col))
      visitedMin = min(visitedMin, col)
      visitedMax = max(visitedMax, col)
    }

    private mutating func dirty(_ col: Int) {
      dirtyMin = min(dirtyMin, col)
      dirtyMax = max(dirtyMax, col)
    }

    private mutating func trimBlanks(to col: Int) -> Bool {
      var steps = 0
      while lastText >= col, char(lastText) == " " {
        lastText -= 1
        steps += 1
        if steps > maxMidlineShift { return false }
      }
      return true
    }

    /// False when where the text would go cannot be told: past the edge, over a wide character, into a border.
    mutating func apply(_ input: Input) -> Bool {
      let col = cursor
      switch input {
      case .printable(let char):
        guard col >= base.start, col < base.cols - 1, base.widths[col] == 1, base.limit > col + 1, trimBlanks(to: col) else { return false }
        if lastText >= col {
          let furthest = base.limit == base.cols ? base.cols - 2 : base.limit - 1
          guard base.rightmostWide < col, lastText < furthest, lastText - col <= maxMidlineShift else { return false }
          let last = lastText + 1
          for index in stride(from: last, to: col, by: -1) { edits[index] = self.char(index - 1) }
          lastText = last
          dirtyMax = max(dirtyMax, last)
        } else if char != " " {
          lastText = col
        }
        edits[col] = char
        cursor = col + 1
        dirty(col)
      case .backspace:
        let target = col - 1
        guard target >= base.start, col < base.limit, base.widths[target] == 1, trimBlanks(to: col) else { return false }
        if lastText >= col {
          guard base.rightmostWide < col, lastText - col <= maxMidlineShift else { return false }
          for index in target..<lastText { edits[index] = char(index + 1) }
          edits[lastText] = " "
          dirtyMax = max(dirtyMax, lastText)
          lastText -= 1
        } else {
          edits[target] = " "
          if lastText == target { lastText = target - 1 }
        }
        cursor = target
        dirty(target)
      case .left:
        guard col > base.start, col < base.limit, base.widths[col - 1] == 1, base.widths[col] == 1 else { return false }
        cursor = col - 1
      case .right:
        guard col < base.cols - 1, col + 1 < base.limit, base.widths[col] == 1, base.widths[col + 1] == 1 else { return false }
        cursor = col + 1
      case .boundary:
        return false
      }
      visit(cursor)
      return true
    }

    /// Nothing changed, which no echo at all would look like too.
    var isNetZero: Bool {
      cursor == base.cursorX && edits.allSatisfy { base.chars[$0.key] == $0.value }
    }

    func matches(_ grid: Grid) -> Bool {
      (0...max(dirtyMax, visitedMax)).allSatisfy { grid.char(grid.cursorY, $0, cursor: grid.cursorX) == char($0) }
    }

    func isUnchanged(_ grid: Grid) -> Bool {
      grid.cursorX == base.cursorX
        && (0...max(dirtyMax, visitedMax)).allSatisfy { grid.char(grid.cursorY, $0, cursor: grid.cursorX) == base.chars[$0] }
    }

    var cells: [Cell] {
      guard dirtyMax >= dirtyMin else { return [] }
      return (dirtyMin...dirtyMax).compactMap { col in
        guard let char = edits[col], char != base.chars[col] else { return nil }
        return Cell(row: base.row, col: col, char: char)
      }
    }
  }

  /// The rows just above the cursor. A changed one means the field is no longer the one that echoed.
  fileprivate static func context(_ grid: Grid) -> [String] {
    (1...contextRows).prefix(min(contextRows, grid.cursorY)).map { grid.signature(grid.cursorY - $0) }
  }

  fileprivate struct Anchor: Equatable {
    let cols, rows, base, cursorX, cursorY: Int
    let alternate: Bool
    let prefix: [Character]
    let context: [String]

    init(_ grid: Grid, context: [String]) {
      cols = grid.cols
      rows = grid.rows
      base = grid.base
      cursorX = grid.cursorX
      cursorY = grid.cursorY
      alternate = grid.alternate
      prefix = (0..<min(grid.cursorX, grid.cols)).map { grid.char(grid.cursorY, $0, cursor: grid.cursorX) }
      self.context = context
    }
  }

  // MARK: Engine

  /// Times are milliseconds on any one clock. It keeps no timer: whoever owns it calls `expire` at `deadline`.
  public struct Engine {
    private struct Active {
      let baseline: Baseline
      let base: Int
      var simulation: Simulation
      let context: [String]
    }

    public private(set) var overlay = Overlay()
    private var mode: Mode
    private var style: Style
    private var gate = Gate()
    private var epoch = 1
    private var confirmedEpoch = 0
    private var confirmedContext: [String]?
    private var anchor: Anchor?
    private var active: Active?
    private var ops: [Op] = []
    private var pinned = true

    public init(mode: Mode = .auto, style: Style = .underline) {
      self.mode = mode
      self.style = style
      overlay.style = style
    }

    public var hasPending: Bool { !ops.isEmpty }
    public var isSlowLink: Bool { gate.isActive }

    /// When the oldest prediction has waited long enough to be wrong.
    public var deadline: Double? {
      let expiry = expiry(gate.smoothed)
      let grace = ackGrace(gate.smoothed)
      return ops.map { op in min(op.createdAt + expiry, op.ackedAt.map { $0 + grace } ?? .infinity) }.min()
    }

    public mutating func record(roundTrip: Double) {
      gate.record(roundTrip)
      refresh()
    }

    public mutating func set(mode: Mode, style: Style) {
      self.style = style
      if self.mode != mode {
        self.mode = mode
        if mode == .off {
          invalidate()
          return
        }
      }
      refresh()
    }

    public mutating func reset() {
      pinned = true
      invalidate()
    }

    /// The host took everything up to this send; an echo should follow shortly.
    public mutating func acknowledge(_ sequence: Int, now: Double) {
      for index in ops.indices where ops[index].ackedAt == nil && (ops[index].sequence.map { $0 <= sequence } ?? false) {
        ops[index].ackedAt = now
      }
    }

    public mutating func type(_ data: String, now: Double, sequence: Int? = nil, grid: Grid) {
      guard mode != .off else { return }
      if let deadline, now >= deadline { invalidate() }
      pinned = grid.viewport == grid.base
      let input = Input(data)
      guard input != .boundary, grid.isValid, pinned, ops.count < maxPending else {
        invalidate()
        return
      }
      if active == nil {
        if isConfirmed, anchor == nil || anchor != Anchor(grid, context: PredictiveEcho.context(grid)) { invalidate() }
        // An arrow proves nothing about echo, so it cannot be the first thing predicted.
        if !isConfirmed, input == .left || input == .right {
          invalidate()
          return
        }
        guard let baseline = Baseline(grid) else {
          invalidate()
          return
        }
        active = Active(baseline: baseline, base: grid.base, simulation: Simulation(baseline), context: PredictiveEcho.context(grid))
      } else if !matchesBaseline(grid) {
        invalidate()
        return
      }
      guard active?.simulation.apply(input) == true else {
        invalidate()
        return
      }
      ops.append(Op(epoch: epoch, sequence: sequence, createdAt: now, input: input))
      refresh()
    }

    /// Compares with the screen after output was drawn on it.
    public mutating func reconcile(_ grid: Grid, now: Double) {
      guard !ops.isEmpty, mode != .off else { return }
      guard let current = active, deadline.map({ now < $0 }) ?? true, grid.isValid, current.baseline.sameShape(grid) else {
        invalidate()
        return
      }
      let rowShift = abs(grid.cursorY - current.baseline.row)
      guard rowShift <= maxVerticalShift, abs(grid.base + grid.cursorY - current.base - current.baseline.row) <= maxVerticalShift else {
        invalidate()
        return
      }
      if grid.base == current.base, rowShift == 0, isUnchanged(grid) {
        expire(now: now, grid: grid)
        return
      }
      pinned = grid.viewport == grid.base
      let matched = matchedPrefix(grid, current.baseline)
      if matched > 0 {
        confirm(matched, grid: grid, now: now)
      } else {
        invalidate()
      }
    }

    public mutating func expire(now: Double, grid: Grid? = nil) {
      let wasPinned = pinned
      if let grid { pinned = grid.viewport == grid.base }
      if let deadline, now >= deadline {
        invalidate()
        return
      }
      let repinned = pinned && !wasPinned
      if repinned, let grid, active != nil, !matchesBaseline(grid) {
        invalidate()
        return
      }
      if !pinned || repinned { refresh() }
    }

    private var isConfirmed: Bool { confirmedEpoch == epoch }

    private func isUnchanged(_ grid: Grid) -> Bool {
      guard let active, active.simulation.isUnchanged(grid) else { return false }
      return !isConfirmed || confirmedContext == nil || confirmedContext == PredictiveEcho.context(grid)
    }

    /// Whether the screen is still as it was when the first pending key was typed.
    private func matchesBaseline(_ grid: Grid) -> Bool {
      guard let active, grid.isValid, active.baseline.sameShape(grid), grid.base == active.base, grid.cursorY == active.baseline.row,
        isUnchanged(grid)
      else { return false }
      let simulation = active.simulation
      let spanEnd = max(simulation.dirtyMax, simulation.visitedMax)
      // The cells just past the span too, so a border drawn there meanwhile is not written over.
      let boundary = min(grid.cols - 1, max(spanEnd + 1, simulation.cursor + 1))
      guard boundary > spanEnd else { return true }
      return (spanEnd + 1...boundary).allSatisfy { grid.char(grid.cursorY, $0, cursor: grid.cursorX) == active.baseline.chars[$0] }
    }

    /// How many of the oldest predictions the screen now shows.
    private func matchedPrefix(_ grid: Grid, _ baseline: Baseline) -> Int {
      var simulation = Simulation(baseline)
      for (index, op) in ops.enumerated() {
        guard simulation.apply(op.input) else { return 0 }
        if simulation.cursor == grid.cursorX, !simulation.isNetZero, simulation.matches(grid) { return index + 1 }
      }
      return 0
    }

    private mutating func confirm(_ count: Int, grid: Grid, now: Double) {
      guard let current = active else { return }
      let last = ops[count - 1]
      gate.record(now - last.createdAt)
      let context = PredictiveEcho.context(grid)
      if last.epoch > confirmedEpoch, provesEcho(current.baseline, ops.prefix(count)) {
        guard context == current.context else {
          invalidate()
          return
        }
        confirmedEpoch = last.epoch
        confirmedContext = current.context
      } else if isConfirmed, confirmedContext != context {
        invalidate()
        return
      }
      ops.removeFirst(count)
      if ops.isEmpty {
        active = nil
        anchor = isConfirmed ? confirmedContext.map { Anchor(grid, context: $0) } : nil
        refresh()
        return
      }
      anchor = nil
      guard let baseline = Baseline(grid), let simulation = Simulation(baseline, ops) else {
        invalidate()
        return
      }
      active = Active(baseline: baseline, base: grid.base, simulation: simulation, context: current.context)
      refresh()
    }

    /// A typed character that a mask could not have drawn is still on the row.
    private func provesEcho(_ baseline: Baseline, _ ops: some Sequence<Op>) -> Bool {
      var simulation = Simulation(baseline)
      var proven: Set<Int> = []
      for op in ops {
        let before = simulation.cursor
        guard simulation.apply(op.input) else { return false }
        switch op.input {
        case .printable(let char):
          proven = Set(proven.map { $0 >= before ? $0 + 1 : $0 }.filter { $0 < baseline.limit })
          if char != "*", char != "#", char != " " { proven.insert(before) }
        case .backspace:
          proven = Set(proven.filter { $0 != before - 1 }.map { $0 > before - 1 ? $0 - 1 : $0 })
        default:
          break
        }
      }
      return !proven.isEmpty
    }

    private mutating func invalidate() {
      ops = []
      active = nil
      confirmedContext = nil
      anchor = nil
      epoch += 1
      refresh()
    }

    private mutating func refresh() {
      overlay = Overlay(style: style)
      guard let active, pinned, mode == .always || (mode == .auto && gate.isActive), isConfirmed, !ops.isEmpty else { return }
      let cells = active.simulation.cells
      guard !cells.isEmpty || active.simulation.cursor != active.baseline.cursorX else { return }
      overlay.isVisible = true
      overlay.cells = cells
      overlay.cursorRow = active.baseline.row
      overlay.cursorCol = active.simulation.cursor
    }
  }
}
