import Foundation

/// A terminal's visible text laid back onto its cells. The emulator hands its screen over as logical lines, so a
/// line the terminal wrapped is folded again at the grid's width, which is where its rows really end.
public struct TerminalScreenText: Sendable, Equatable {
  public struct Cell: Sendable, Equatable {
    public let char: Character
    /// 1, 2 for a wide character, 0 for the cell a wide one runs into.
    public let width: Int
  }

  public struct Row: Sendable, Equatable {
    public var cells: [Cell]
    /// The line goes on in the next row.
    public var wraps: Bool
  }

  public enum Link: Sendable, Equatable {
    case url(String)
    case path(String)
  }

  public private(set) var rows: [Row] = []

  public init(_ text: String, cols: Int, rows limit: Int = .max) {
    guard cols > 1 else { return }
    lines: for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      var row = Row(cells: [], wraps: false)
      for char in line where char != "\r" {
        let width = Self.width(of: char)
        guard width > 0 else { continue }
        if row.cells.count + width > cols {
          row.wraps = true
          rows.append(row)
          if rows.count >= limit { break lines }
          row = Row(cells: [], wraps: false)
        }
        row.cells.append(Cell(char: char, width: width))
        if width == 2 { row.cells.append(Cell(char: " ", width: 0)) }
      }
      rows.append(row)
      if rows.count >= limit { break }
    }
  }

  /// Cells a character takes, as terminals count them: East Asian wide ones and emoji take two.
  public static func width(of char: Character) -> Int {
    guard let scalar = char.unicodeScalars.first else { return 0 }
    if scalar.value < 0x20 || scalar.value == 0x7f { return 0 }
    if scalar.value < 0x300 { return 1 }
    if char.unicodeScalars.contains(where: { $0.value == 0xfe0f }) { return 2 }
    if scalar.properties.isEmojiPresentation { return 2 }
    switch scalar.value {
    case 0x1100...0x115f, 0x2e80...0x303e, 0x3041...0x33ff, 0x3400...0x4dbf, 0x4e00...0x9fff, 0xa000...0xa4cf,
      0xa960...0xa97f, 0xac00...0xd7a3, 0xf900...0xfaff, 0xfe30...0xfe6f, 0xff00...0xff60, 0xffe0...0xffe6,
      0x20000...0x3fffd:
      return 2
    default:
      return scalar.properties.generalCategory == .nonspacingMark || scalar.properties.generalCategory == .format ? 0 : 1
    }
  }

  /// The text of a span of one row.
  public func text(row: Int, from start: Int, to end: Int) -> String {
    guard rows.indices.contains(row) else { return "" }
    return String(rows[row].cells.dropFirst(start).prefix(max(0, end - start)).filter { $0.width > 0 }.map(\.char))
  }

  // MARK: Links

  /// The address or file path printed at a cell.
  public func link(row: Int, col: Int) -> Link? {
    guard rows.indices.contains(row), rows[row].cells.indices.contains(col) else { return nil }
    var first = row
    while first > 0, rows[first - 1].wraps { first -= 1 }
    let soft = Line(rows: rows, from: first) { rows[$0].wraps }
    guard let index = soft.index(row: row, col: col) else { return nil }
    if let url = Self.url(in: soft.text, at: index) ?? brokenURL(row: row, col: col) { return .url(url) }
    return Self.path(in: soft.text, at: index).map(Link.path)
  }

  /// A program that breaks its own lines, as agents do, ends a long address at the edge and goes on below.
  private func brokenURL(row: Int, col: Int) -> String? {
    guard let width = rows.map(\.cells.count).max() else { return nil }
    let breaks: (Int) -> Bool = { index in
      let next = index + 1
      guard rows[index].cells.count >= width - 1, let last = rows[index].cells.last, !last.char.isWhitespace,
        rows.indices.contains(next), let start = rows[next].cells.first(where: { !$0.char.isWhitespace })
      else { return false }
      return start.char.isASCII && !"•-*│┃|".contains(start.char)
    }
    var top = row
    while top > 0, breaks(top - 1) { top -= 1 }
    let hard = Line(rows: rows, from: top, trims: true, joins: breaks)
    return hard.index(row: row, col: col).flatMap { Self.url(in: hard.text, at: $0) }
  }

  /// Rows joined into one line, remembering which cell each character came from.
  private struct Line {
    var text: [Character] = []
    private var cells: [(row: Int, col: Int, width: Int)] = []

    init(rows: [Row], from first: Int, trims: Bool = false, joins: (Int) -> Bool) {
      var row = first
      while true {
        var leading = trims && row > first
        for (col, cell) in rows[row].cells.enumerated() where cell.width > 0 {
          if leading, cell.char.isWhitespace { continue }
          leading = false
          text.append(cell.char)
          cells.append((row, col, cell.width))
        }
        guard joins(row), row + 1 < rows.count else { return }
        row += 1
      }
    }

    func index(row: Int, col: Int) -> Int? {
      cells.firstIndex { $0.row == row && col >= $0.col && col < $0.col + $0.width }
    }
  }

  private static let urlStops: Set<Character> = ["\"", "'", "`", "<", ">", "|", "\\", "^", "{", "}", "，", "。", "、", "）", "（", "】", "」"]

  private static func url(in text: [Character], at index: Int) -> String? {
    for scheme in ["https://", "http://"].map(Array.init) {
      var start = min(index, text.count - scheme.count)
      while start >= 0 {
        defer { start -= 1 }
        guard text[start..<start + scheme.count].elementsEqual(scheme, by: { $0.lowercased() == $1.lowercased() }) else { continue }
        var end = start + scheme.count
        while end < text.count, !text[end].isWhitespace, !urlStops.contains(text[end]) { end += 1 }
        end = trimmed(text, from: start, to: end)
        guard index < end, end > start + scheme.count else { break }
        return String(text[start..<end])
      }
    }
    return nil
  }

  /// Punctuation after an address or a path belongs to the sentence, and so does a bracket it never opened.
  private static func trimmed(_ text: [Character], from start: Int, to end: Int) -> Int {
    var end = end
    while end > start, let last = text[start..<end].last {
      if ".,;:!?…".contains(last) {
        end -= 1
      } else if let open = [")": "(", "]": "[", "}": "{"][String(last)] {
        let inside = text[start..<end]
        guard inside.filter({ $0 == last }).count > inside.filter({ String($0) == open }).count else { return end }
        end -= 1
      } else {
        return end
      }
    }
    return end
  }

  private static let quotes: Set<Character> = ["\"", "'", "`"]
  private static let pathStops: Set<Character> = [
    "\"", "'", "`", "<", ">", "|", "*", "?", "\\", "(", ")", "{", "}", "[", "]", ",", ";", "=", "，", "。", "、", "：", "（", "）", "“", "”", "│",
  ]

  private static func path(in text: [Character], at index: Int) -> String? {
    guard !text[index].isWhitespace else { return quoted(in: text, at: index) }
    if let quoted = quoted(in: text, at: index) { return quoted }
    let stops: (Character) -> Bool = { $0.isWhitespace || pathStops.contains($0) }
    guard !stops(text[index]) else { return nil }
    var start = index
    while start > 0, !stops(text[start - 1]) { start -= 1 }
    var end = index + 1
    while end < text.count, !stops(text[end]) { end += 1 }
    // Diff headers and mentions put a mark before the path.
    if text[start] == "@", end - start > 1 { start += 1 }
    end = trimmed(text, from: start, to: end)
    guard index < end else { return nil }
    let word = String(text[start..<end])
    return isPath(word) ? word : nil
  }

  /// A path in quotes keeps its spaces.
  private static func quoted(in text: [Character], at index: Int) -> String? {
    for quote in quotes {
      guard text[index] != quote, let start = text[..<index].lastIndex(of: quote), let end = text[index...].firstIndex(of: quote) else { continue }
      // An apostrophe is a quote only at the edge of a word.
      guard start == 0 || !text[start - 1].isLetter else { continue }
      let inside = String(text[start + 1..<end])
      if inside.contains("/"), !inside.contains("://"), isPath(inside) { return inside }
    }
    return nil
  }

  static func isPath(_ word: String) -> Bool {
    // `file.swift:12:3` and `file.swift(12)` are the file.
    let bare = word.replacing(/(:\d+){1,2}$/, with: "")
    guard bare.count > 1, !bare.contains("://"), bare.contains(where: \.isLetter) || bare.hasPrefix("/") else { return false }
    if bare.hasPrefix("/") || bare.hasPrefix("~/") || bare.hasPrefix("./") || bare.hasPrefix("../") {
      // Slash commands are not paths, though `/tmp` may be one: the host has the last word.
      return bare.dropFirst().contains(where: { $0 != "/" })
    }
    if bare.contains("/") {
      return !bare.hasPrefix("-") && !bare.hasSuffix("/") && !bare.contains("//") && bare.wholeMatch(of: /[\d\/.]+/) == nil
    }
    guard let match = bare.wholeMatch(of: /[\w@$+\-.]*[\w$)]\.([A-Za-z][A-Za-z0-9]{0,9})/) else {
      return ["Makefile", "Dockerfile", "LICENSE", "Gemfile", "Podfile", "Rakefile", "Procfile", "Justfile"].contains(bare)
    }
    // `example.com`, `Foundation.NSURL`: a short, lowercase ending is a file's.
    let ending = String(match.1)
    return ending == ending.lowercased() && !["com", "org", "net", "io", "dev", "app", "ai", "cn"].contains(ending)
  }
}
