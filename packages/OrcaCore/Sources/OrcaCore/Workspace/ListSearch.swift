import Foundation

/// The Bots and Automations lists' matching (shared/bots/bot-sidebar-search.ts): case- and accent-insensitive, the
/// phrase anywhere or every word at a word's start, with no typo tolerance. Ranges count `Character`s.
public struct ListSearch: Sendable {
  /// A huge paste would cost every row on every keystroke.
  static let queryMax = 256
  private static let snippetLead = 24

  private let phrase: [Unicode.Scalar]
  private let words: [(scalars: [Unicode.Scalar], unspaced: Bool)]

  /// Nil for a query with nothing to match.
  public init?(_ query: String) {
    let folded = Folded(String(query.prefix(Self.queryMax)).trimmingCharacters(in: .whitespacesAndNewlines)).scalars
    guard !folded.isEmpty else { return nil }
    phrase = folded
    words = folded.split { $0.properties.isWhitespace }.map { (Array($0), Folded.isUnspaced($0.first!)) }
  }

  /// Where the query matches `text`; nil when it doesn't.
  public func ranges(in text: String) -> [Range<Int>]? {
    let folded = Folded(text)
    if let at = folded.first(phrase) { return [folded.source(at, phrase.count)] }
    guard words.count > 1 else { return nil }
    var found: [Range<Int>] = []
    for word in words {
      guard let at = word.unspaced ? folded.first(word.scalars) : folded.firstWord(word.scalars) else { return nil }
      found.append(folded.source(at, word.scalars.count))
    }
    return Self.merged(found)
  }

  static func merged(_ ranges: [Range<Int>]) -> [Range<Int>] {
    var merged: [Range<Int>] = []
    for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
      if let last = merged.last, range.lowerBound <= last.upperBound {
        merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
      } else {
        merged.append(range)
      }
    }
    return merged
  }

  /// The text cut to start shortly before its first match, at a word, with "…" when cut.
  public static func snippet(_ text: String, _ ranges: [Range<Int>]) -> (text: String, ranges: [Range<Int>]) {
    guard let first = ranges.first, first.lowerBound > snippetLead else { return (text, ranges) }
    let characters = Array(text)
    let from = first.lowerBound - snippetLead
    let space = characters[from..<first.lowerBound].firstIndex(of: " ")
    let cut = space.map { $0 + 1 } ?? from
    return ("…" + String(characters[cut...]), ranges.map { $0.lowerBound - cut + 1..<$0.upperBound - cut + 1 })
  }

  /// Text folded for matching, each folded scalar knowing the character it came from.
  private struct Folded {
    var scalars: [Unicode.Scalar] = []
    var characters: [Int] = []

    init(_ text: String) {
      for (index, character) in text.enumerated() {
        for scalar in String(character).decomposedStringWithCanonicalMapping.unicodeScalars {
          switch scalar.properties.generalCategory {
          case .nonspacingMark, .spacingMark, .enclosingMark: continue
          default: break
          }
          // Per scalar, so no letter's case depends on its neighbours; final sigma folds as sigma.
          for lower in scalar.properties.lowercaseMapping.unicodeScalars {
            scalars.append(lower == "ς" ? "σ" : lower)
            characters.append(index)
          }
        }
      }
    }

    func matches(_ needle: [Unicode.Scalar], at start: Int) -> Bool {
      guard start + needle.count <= scalars.count else { return false }
      return needle.indices.allSatisfy { scalars[start + $0] == needle[$0] }
    }

    func first(_ needle: [Unicode.Scalar]) -> Int? {
      scalars.indices.first { scalars[$0] == needle[0] && matches(needle, at: $0) }
    }

    func firstWord(_ needle: [Unicode.Scalar]) -> Int? {
      scalars.indices.first { index in
        Self.isWord(scalars[index]) && (index == 0 || !Self.isWord(scalars[index - 1])) && matches(needle, at: index)
      }
    }

    func source(_ start: Int, _ count: Int) -> Range<Int> { characters[start]..<characters[start + count - 1] + 1 }

    static func isWord(_ scalar: Unicode.Scalar) -> Bool {
      guard !isUnspaced(scalar) else { return false }
      if scalar.properties.isAlphabetic { return true }
      switch scalar.properties.generalCategory {
      case .decimalNumber, .letterNumber, .otherNumber: return true
      default: return false
      }
    }

    /// Unspaced scripts can start a match anywhere and break adjacent words, as in 代码Review.
    static func isUnspaced(_ scalar: Unicode.Scalar) -> Bool {
      switch scalar.value {
      case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x2E80...0x2FDF, 0x3005...0x3007, 0x3021...0x3029, 0x3038...0x303B,
        0x3041...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF66...0xFF9F, 0x20000...0x323AF:
        true
      default: false
      }
    }
  }
}

/// A row of the Automations list as the search finds it (automation-list-search.ts).
public struct AutomationSearchMatch: Sendable, Equatable {
  /// As much of a prompt as desktop's list searches.
  static let promptSearched = 2048

  public var name: [Range<Int>] = []
  public var line: [Range<Int>] = []
  /// The prompt from shortly before its first match, set when nothing the row shows matched.
  public var snippet: String?
  public var snippetRanges: [Range<Int>] = []

  /// The row matches by its name, the line under it, its agent and its prompt as one text, so words may span them.
  public init?(_ search: ListSearch, name: String, line: String, agent: String, prompt: String) {
    let prompt = String(prompt.prefix(Self.promptSearched))
    guard let ranges = search.ranges(in: [name, line, agent, prompt].joined(separator: "\n")) else { return nil }
    func within(_ at: Int, _ length: Int) -> [Range<Int>] {
      ranges.map { $0.clamped(to: at..<at + length) }.filter { !$0.isEmpty }
        .map { $0.lowerBound - at..<$0.upperBound - at }
    }
    let lineAt = name.count + 1
    self.name = within(0, name.count)
    self.line = within(lineAt, line.count)
    guard self.name.isEmpty, self.line.isEmpty else { return }
    let found = within(lineAt + line.count + agent.count + 2, prompt.count)
    guard !found.isEmpty else { return }
    // One line: the prompt's line breaks become spaces, keeping every offset.
    (snippet, snippetRanges) = {
      let cut = ListSearch.snippet(String(prompt.map { $0.isWhitespace ? " " : $0 }), found)
      return (Optional(cut.text), cut.ranges)
    }()
  }
}
