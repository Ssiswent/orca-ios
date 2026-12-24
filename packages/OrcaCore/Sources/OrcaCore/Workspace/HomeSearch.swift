import Foundation

/// Ranks what Feed's search lists: every word must be somewhere in an entry, and one found in its name, at a word's
/// start, comes first. Ties go to the latest active.
public struct HomeSearch: Sendable {
  /// Each section shows at most this many; more typing narrows it.
  public static let sectionLimit = 8

  private let words: [String]

  public init(_ query: String) {
    words = query.split(whereSeparator: \.isWhitespace).map { Self.fold($0) }
  }

  public var isEmpty: Bool { words.isEmpty }

  public func best<Item>(
    _ items: [Item], title: (Item) -> String, fields: (Item) -> [String], activity: (Item) -> Double
  ) -> [Item] {
    guard !words.isEmpty else { return [] }
    let ranked = items.compactMap { item -> (item: Item, score: Int, at: Double)? in
      score(title: title(item), fields: fields(item)).map { (item, $0, activity(item)) }
    }
    return ranked.sorted { $0.score != $1.score ? $0.score < $1.score : $0.at > $1.at }.prefix(Self.sectionLimit).map(\.item)
  }

  /// Lower is better; nil when a word is nowhere.
  func score(title: String, fields: [String]) -> Int? {
    let name = Self.fold(title)
    if name == words.joined(separator: " ") { return 0 }
    let others = fields.map { Self.fold($0) }
    var score = 0
    for word in words {
      if name.hasPrefix(word) {
        score += 1
      } else if Self.startsWord(word, in: name) {
        score += 2
      } else if name.contains(word) {
        score += 3
      } else if others.contains(where: { Self.startsWord(word, in: $0) }) {
        score += 5
      } else if others.contains(where: { $0.contains(word) }) {
        score += 6
      } else {
        return nil
      }
    }
    return score
  }

  private static func startsWord(_ word: String, in text: String) -> Bool {
    var from = text.startIndex
    while let found = text.range(of: word, range: from..<text.endIndex) {
      if found.lowerBound == text.startIndex || !text[text.index(before: found.lowerBound)].isLetter { return true }
      from = text.index(after: found.lowerBound)
    }
    return false
  }

  private static func fold(_ text: some StringProtocol) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
  }
}
