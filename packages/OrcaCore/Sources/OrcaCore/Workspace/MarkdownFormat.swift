import Foundation

/// The format row's changes to a note's Markdown text: styles wrap what is selected, blocks mark its lines.
/// Doing one again takes it back.
public enum MarkdownFormat: String, CaseIterable, Sendable {
  case bold, italic, strike, heading, bulletList, taskList, inlineCode, link, orderedList, quote, codeBlock, image

  /// Text to put over a range, and what is selected after it.
  public struct Edit: Sendable, Equatable {
    public var range: NSRange
    public var text: String
    public var selection: NSRange
  }

  private var marker: String? {
    switch self {
    case .bold: "**"
    case .italic: "*"
    case .strike: "~~"
    case .inlineCode: "`"
    default: nil
    }
  }

  /// `address` is what a link or a picture points at.
  public func edit(_ text: String, _ selection: NSRange, address: String = "") -> Edit {
    let text = text as NSString
    switch self {
    case .bold, .italic, .strike, .inlineCode: return wrap(text, selection, marker ?? "")
    case .link, .image:
      let words = text.substring(with: selection)
      let label = words.isEmpty && self == .link ? address : words
      let written = "\(self == .image ? "!" : "")[\(label)](\(address))"
      return Edit(range: selection, text: written, selection: NSRange(location: selection.location + written.utf16.count, length: 0))
    case .codeBlock: return fence(text, selection)
    case .heading, .bulletList, .taskList, .orderedList, .quote: return mark(text, selection)
    }
  }

  /// The heading level of the line at the caret, 0 outside one.
  public static func headingLevel(_ text: String, _ selection: NSRange) -> Int {
    let text = text as NSString
    let line = text.substring(with: text.lineRange(for: NSRange(location: min(selection.location, text.length), length: 0)))
    return line.prefixMatch(of: /(#{1,6})\s/)?.1.count ?? 0
  }

  public func isActive(_ text: String, _ selection: NSRange) -> Bool {
    let string = text as NSString
    guard NSMaxRange(selection) <= string.length else { return false }
    let line = string.substring(with: string.lineRange(for: selection))
    switch self {
    case .heading: return Self.headingLevel(text, selection) > 0
    case .bulletList, .taskList, .orderedList, .quote: return Self.kind(of: line) == self
    case .codeBlock: return isFenced(string, selection)
    case .bold, .italic, .strike, .inlineCode: return Self.wrapped(string, selection, marker ?? "") != nil
    case .link, .image: return false
    }
  }

  // MARK: Styles

  /// The text inside the markers around the selection, on its own line; nil outside any.
  private static func wrapped(_ text: NSString, _ selection: NSRange, _ marker: String) -> NSRange? {
    let line = text.lineRange(for: selection)
    let sign = Character(String(marker.prefix(1)))
    // Runs of the marker's own character, so `*` isn't found inside `**`.
    var runs: [(location: Int, length: Int)] = []
    var index = line.location
    let code = String(sign).utf16.first
    while index < NSMaxRange(line) {
      guard text.character(at: index) == code else {
        index += 1
        continue
      }
      let start = index
      while index < NSMaxRange(line), text.character(at: index) == code { index += 1 }
      let length = index - start
      // `***` is both bold and italic.
      if length == marker.utf16.count || length == 3 { runs.append((start, length)) }
    }
    let size = marker.utf16.count
    for pair in stride(from: 0, to: runs.count - 1, by: 2) {
      let inner = NSRange(
        location: runs[pair].location + runs[pair].length, length: runs[pair + 1].location - runs[pair].location - runs[pair].length)
      let outer = NSRange(location: inner.location - size, length: inner.length + size * 2)
      if selection.location >= outer.location, NSMaxRange(selection) <= NSMaxRange(outer) { return inner }
    }
    return nil
  }

  private func wrap(_ text: NSString, _ selection: NSRange, _ marker: String) -> Edit {
    let size = marker.utf16.count
    if let inner = Self.wrapped(text, selection, marker) {
      let outer = NSRange(location: inner.location - size, length: inner.length + size * 2)
      let start = min(max(selection.location - size, outer.location), outer.location + inner.length)
      let end = min(max(NSMaxRange(selection) - size, start), outer.location + inner.length)
      return Edit(range: outer, text: text.substring(with: inner), selection: NSRange(location: start, length: end - start))
    }
    // A marker beside a space isn't one, so the spaces stay outside.
    var range = selection
    let blank = CharacterSet.whitespacesAndNewlines
    func isBlank(_ index: Int) -> Bool { Unicode.Scalar(text.character(at: index)).map(blank.contains) ?? false }
    while range.length > 0, isBlank(range.location) { range = NSRange(location: range.location + 1, length: range.length - 1) }
    while range.length > 0, isBlank(NSMaxRange(range) - 1) { range.length -= 1 }
    return Edit(
      range: range, text: marker + text.substring(with: range) + marker,
      selection: NSRange(location: range.location + size, length: range.length))
  }

  // MARK: Blocks

  private static func kind(of line: String) -> MarkdownFormat? {
    let line = line.drop { $0 == " " || $0 == "\t" }
    if line.prefixMatch(of: #/[-*+] \[[ xX]\] /#) != nil { return .taskList }
    if line.prefixMatch(of: #/[-*+] /#) != nil { return .bulletList }
    if line.prefixMatch(of: #/\d+[.)] /#) != nil { return .orderedList }
    if line.hasPrefix(">") { return .quote }
    return nil
  }

  /// A line without the mark it starts with, keeping its indent.
  private static func bare(_ line: String) -> (indent: String, words: String) {
    let indent = String(line.prefix { $0 == " " || $0 == "\t" })
    let rest = line.dropFirst(indent.count)
    let words = rest.replacing(/^([-*+] \[[ xX]\] |[-*+] |\d+[.)] |> ?|#{1,6} )/, with: "", maxReplacements: 1)
    return (indent, String(words))
  }

  private func mark(_ text: NSString, _ selection: NSRange) -> Edit {
    let range = text.lineRange(for: selection)
    let block = text.substring(with: range)
    let ends = block.hasSuffix("\n")
    var lines = (ends ? String(block.dropLast()) : block).components(separatedBy: "\n")
    let level = Self.headingLevel(text as String, selection)
    // Blank lines among others are left alone.
    let only = lines.count == 1
    let taken = lines.filter { only || !$0.isEmpty }.allSatisfy { Self.kind(of: $0) == self }
    var number = 0
    let before = lines
    for index in lines.indices where only || !lines[index].isEmpty {
      let (indent, words) = Self.bare(lines[index])
      number += 1
      switch self {
      case .heading: lines[index] = level < 3 ? String(repeating: "#", count: level + 1) + " " + words : words
      case _ where taken: lines[index] = indent + words
      case .bulletList: lines[index] = "\(indent)- \(words)"
      case .taskList: lines[index] = "\(indent)- [ ] \(words)"
      case .orderedList: lines[index] = "\(indent)\(number). \(words)"
      default: lines[index] = "\(indent)> \(words)"
      }
    }
    let written = lines.joined(separator: "\n")
    let first = lines[0].utf16.count - before[0].utf16.count
    let whole = written.utf16.count - (range.length - (ends ? 1 : 0))
    let start = max(range.location, selection.location + first)
    let end = max(start, NSMaxRange(selection) + whole)
    return Edit(
      range: range, text: written + (ends ? "\n" : ""),
      selection: selection.length == 0
        ? NSRange(location: start, length: 0)
        : NSRange(location: range.location, length: max(0, min(end, range.location + written.utf16.count) - range.location)))
  }

  private func isFenced(_ text: NSString, _ selection: NSRange) -> Bool {
    text.substring(to: text.lineRange(for: selection).location).components(separatedBy: "\n").count { $0.hasPrefix("```") } % 2 == 1
  }

  private func fence(_ text: NSString, _ selection: NSRange) -> Edit {
    if isFenced(text, selection) {
      let head = text.range(of: "```", options: .backwards, range: NSRange(location: 0, length: text.lineRange(for: selection).location))
      let tail = text.range(of: "```", range: NSRange(location: selection.location, length: text.length - selection.location))
      let opening = text.lineRange(for: head)
      let closing = tail.location == NSNotFound ? NSRange(location: text.length, length: 0) : text.lineRange(for: tail)
      let inner = NSRange(location: NSMaxRange(opening), length: max(0, closing.location - NSMaxRange(opening)))
      return Edit(
        range: NSRange(location: opening.location, length: NSMaxRange(closing) - opening.location), text: text.substring(with: inner),
        selection: NSRange(location: max(opening.location, selection.location - opening.length), length: 0))
    }
    let range = text.lineRange(for: selection)
    var inside = text.substring(with: range)
    let ends = inside.hasSuffix("\n")
    if ends { inside.removeLast() }
    return Edit(
      range: range, text: "```\n\(inside)\n```" + (ends ? "\n" : ""),
      selection: NSRange(location: selection.location + 4, length: min(selection.length, inside.utf16.count)))
  }
}
