import Foundation

/// The dim text a terminal's programs printed last, read off the output as it goes by. The emulator gives its screen
/// back without styles, and a prompt's placeholder is told from typed text only by being dim.
public struct TerminalDimText: Sendable, Equatable {
  private enum State: Sendable, Equatable { case text, escape, csi, string, stringEscape }

  /// Newest last.
  public private(set) var runs: [String] = []
  private var isDim = false
  private var current: [UInt8] = []
  private var state = State.text
  private var parameters: [UInt8] = []

  private static let keptRuns = 48
  private static let longestRun = 1200

  public init() {}

  public mutating func feed(_ bytes: some Sequence<UInt8>) {
    for byte in bytes { take(byte) }
  }

  private mutating func take(_ byte: UInt8) {
    switch state {
    case .text:
      if byte == 0x1b {
        state = .escape
      } else if byte < 0x20 || byte == 0x7f {
        endRun()
      } else if isDim, current.count < Self.longestRun {
        current.append(byte)
      }
    case .escape:
      switch byte {
      case UInt8(ascii: "["):
        parameters = []
        state = .csi
      // OSC, DCS, APC, PM and SOS carry text that is not shown.
      case UInt8(ascii: "]"), UInt8(ascii: "P"), UInt8(ascii: "_"), UInt8(ascii: "^"), UInt8(ascii: "X"): state = .string
      case UInt8(ascii: "c"):
        endRun()
        isDim = false
        state = .text
      case 0x20...0x2f: break
      default: state = .text
      }
    case .csi:
      guard byte >= 0x40 else {
        if parameters.count < 64 { parameters.append(byte) }
        return
      }
      state = .text
      if byte == UInt8(ascii: "m") { style() } else { endRun() }
    case .string:
      if byte == 0x07 { state = .text } else if byte == 0x1b { state = .stringEscape }
    case .stringEscape: state = byte == UInt8(ascii: "\\") ? .text : .string
    }
  }

  private mutating func style() {
    // `>4;2m` and the like set keyboard modes, not a style.
    if let first = parameters.first, !(0x30...0x3b).contains(first) { return }
    let was = isDim
    var codes = String(decoding: parameters, as: UTF8.self).split(separator: ";", omittingEmptySubsequences: false)[...]
    while let code = codes.popFirst() {
      switch code {
      case "", "0", "00", "22": isDim = false
      case "2", "02": isDim = true
      case "38", "48", "58":
        // A colour's own numbers follow: `5;n` or `2;r;g;b`.
        switch codes.popFirst() {
        case "5": codes = codes.dropFirst(1)
        case "2": codes = codes.dropFirst(3)
        default: break
        }
      default: break
      }
    }
    if was, !isDim { endRun() }
  }

  private mutating func endRun() {
    defer { current = [] }
    let text = String(decoding: current, as: UTF8.self)
    guard text.contains(where: { !$0.isWhitespace }) else { return }
    runs.removeAll { $0 == text }
    runs.append(text)
    if runs.count > Self.keptRuns { runs.removeFirst() }
  }

  /// Everything dim so far, what is still being printed included.
  fileprivate var shown: [String] { current.isEmpty ? runs : runs + [String(decoding: current, as: UTF8.self)] }
}

extension PredictiveEcho.Grid {
  /// Marks what follows the cursor on its row as dim when that is what a program last printed dim.
  public mutating func markDim(_ dim: TerminalDimText) {
    guard lines.indices.contains(cursorY), lines[cursorY].indices.contains(cursorX) else { return }
    let row = lines[cursorY]
    var rest: [(char: Character, col: Int)] = []
    for col in cursorX..<row.count where row[col].width > 0 { rest.append((row[col].char, col)) }
    // A box's right edge is not part of the text in it.
    while let last = rest.last, last.char.isWhitespace || "│┃|║".contains(last.char) { rest.removeLast() }
    guard !rest.isEmpty else { return }
    let text = String(rest.map(\.char))
    guard dim.shown.contains(where: { $0.trimmingCharacters(in: .whitespaces).hasSuffix(text) }) else { return }
    for (_, col) in rest { lines[cursorY][col].dim = true }
  }
}
