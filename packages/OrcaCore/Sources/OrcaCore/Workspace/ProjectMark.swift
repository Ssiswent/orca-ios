import Foundation

/// A project's mark as its desktop draws it: a chosen emoji or picture, else letters on its colour
/// (shared/repository/appearance/repo-mark-appearance.ts, repo-monogram.ts).
public struct ProjectMark: Sendable, Equatable {
  public enum Icon: Sendable, Equatable {
    case letters(String)
    case emoji(String)
    /// A `data:` or https address.
    case image(String)
    /// One of Lucide's glyphs, by name.
    case glyph(String)
  }

  public var icon: Icon
  /// `#rrggbb`.
  public var color: String

  init(icon: Icon, color: String) {
    self.icon = icon
    self.color = color
  }

  /// The mark of a project the host doesn't list.
  public init(name: String) { self.init(icon: .letters(Self.letters(for: name)), color: Self.neutral) }

  static let neutral = "#737373"
  static let autoColors = ["#8b5cf6", "#ec4899", "#ef4444", "#f97316", "#eab308", "#22c55e", "#14b8a6"]

  public static func resolve(_ repos: [Repo]) -> [String: ProjectMark] {
    // Oldest first, so adding a project never relabels or recolours the ones the user knows.
    let ordered = repos.sorted { ($0.addedAt ?? 0, $0.id) < ($1.addedAt ?? 0, $1.id) }
    var taken: Set<String> = []
    for repo in ordered { if case .letters(let text)? = chosenIcon(repo) { taken.insert(text.uppercased()) } }
    var groups: [String: [(repo: Repo, icon: Icon)]] = [:]
    var marks: [String: ProjectMark] = [:]
    for repo in ordered {
      let icon: Icon
      if let chosen = chosenIcon(repo) {
        icon = chosen
      } else if repo.displayName.trimmingCharacters(in: .whitespaces) == "~" {
        icon = .glyph("House")
      } else {
        let text = letters(for: repo.displayName, taken: taken)
        taken.insert(text)
        icon = .letters(text)
      }
      switch icon {
      case .emoji, .image: marks[repo.id] = ProjectMark(icon: icon, color: chosenColor(repo) ?? neutral)
      case .letters: groups["letters", default: []].append((repo, icon))
      case .glyph(let name): groups["glyph:\(name)", default: []].append((repo, icon))
      }
    }
    // Projects that share a glyph take colours their group isn't using yet.
    for (key, members) in groups {
      let used = Set(members.compactMap { chosenColor($0.repo) })
      let free = (key == "glyph:House" ? [neutral] : []) + autoColors.filter { !used.contains($0) }
      var next = 0
      for (repo, icon) in members {
        var color = chosenColor(repo) ?? neutral
        if chosenColor(repo) == nil, !free.isEmpty {
          color = free[next % free.count]
          next += 1
        }
        marks[repo.id] = ProjectMark(icon: icon, color: color)
      }
    }
    return marks
  }

  /// Neutral is the stored default, so it means "pick for me".
  private static func chosenColor(_ repo: Repo) -> String? {
    guard var hex = repo.badgeColor?.lowercased() else { return nil }
    if hex.hasPrefix("#") { hex.removeFirst() }
    if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
    guard hex.count == 6, hex.allSatisfy(\.isHexDigit), "#\(hex)" != neutral else { return nil }
    return "#\(hex)"
  }

  private static func chosenIcon(_ repo: Repo) -> Icon? {
    guard let icon = repo.icon else { return nil }
    switch icon["type"]?.stringValue {
    case "letters": return icon["text"]?.stringValue.flatMap(clean).map(Icon.letters)
    case "emoji": return icon["emoji"]?.stringValue.flatMap { $0.isEmpty ? nil : .emoji($0) }
    case "image": return icon["src"]?.stringValue.flatMap { $0.isEmpty ? nil : .image($0) }
    case "lucide": return icon["name"]?.stringValue.flatMap { $0.isEmpty ? nil : .glyph($0) }
    default: return nil
    }
  }

  private static func clean(_ text: String) -> String? {
    let kept = text.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
      .filter { $0.isLetter || $0.isNumber }
    return kept.isEmpty ? nil : String(kept.prefix(2))
  }

  private static let fillers: Set<String> = [
    "the", "a", "an", "of", "and", "js", "ts", "jsx", "tsx", "py", "rb", "rs", "io", "com", "org", "net", "dev", "git",
  ]

  /// Initials, or the first two letters, stepping to other letters of the name when a pair is taken. A name in another
  /// script takes its first character.
  static func letters(for name: String, taken: Set<String> = []) -> String {
    let words = Self.words(in: name).map { Array($0.uppercased()) }.filter { !$0.isEmpty }
    guard let first = words.first, let lead = first.first else { return "?" }
    if isWide(lead) { return String(lead) }
    let rest = words.dropFirst()
    let later = first.dropFirst()
    var candidates = rest.map { [lead, $0[0]] }
    candidates.append([lead] + later.prefix(1))
    candidates += later.filter { $0.isLetter && !"AEIOUY".contains($0) }.map { [lead, $0] }
    candidates += later.map { [lead, $0] }
    candidates += rest.map { Array($0.prefix(2)) }
    candidates.append([lead])
    let pairs = candidates.filter { $0.count == 1 || !$0.contains(where: isWide) }.map { String($0) }
    return pairs.first { !taken.contains($0) } ?? pairs.first ?? "?"
  }

  private static func isWide(_ character: Character) -> Bool {
    character.isLetter && !character.unicodeScalars.allSatisfy { $0.value < 0x250 || (0x300..<0x370).contains($0.value) }
  }

  private static func words(in name: String) -> [String] {
    var words = [""]
    var previous: Character?
    for character in name.precomposedStringWithCanonicalMapping {
      defer { previous = character }
      guard character.isLetter || character.isNumber else {
        words.append("")
        continue
      }
      if let previous, previous.isLetter || previous.isNumber {
        let camel = character.isUppercase && !previous.isUppercase
        if camel || previous.isNumber != character.isNumber { words.append("") }
      }
      words[words.count - 1].append(character)
    }
    words = words.filter { !$0.isEmpty }
    let meaningful = words.filter { !fillers.contains($0.lowercased()) }
    return meaningful.isEmpty ? words : meaningful
  }
}
