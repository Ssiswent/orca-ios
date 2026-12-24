import Foundation

/// The Tasks search field: words narrow the tab's own query, a `key:value` replaces it
/// (screen/github-task-search-field.ts, shared/work-items/task-github-search.ts).
public enum TaskSearch {
  private static let scopes = [
    "is:issue": false, "type:issue": false, "is:pr": true, "is:pull-request": true, "type:pr": true,
  ]

  /// A typed search split at spaces, with quoted phrases whole. `keepingGroups` keeps `(a OR b)` whole too.
  static func tokens(_ text: String, keepingGroups: Bool = false) -> [String] {
    let characters = Array(text)
    var tokens: [String] = []
    var token = ""
    var index = 0
    while index < characters.count {
      let character = characters[index]
      if character.isWhitespace {
        if !token.isEmpty { tokens.append(token) }
        token = ""
        index += 1
        continue
      }
      // An apostrophe inside a word is text, not a quote.
      let opens = character == "\"" || (character == "'" && !(token.last.map { $0.isLetter || $0.isNumber } ?? false))
      if opens, let end = characters[(index + 1)...].firstIndex(of: character) {
        token += String(characters[index...end])
        index = end + 1
        continue
      }
      if keepingGroups, character == "(", let end = groupEnd(characters, from: index) {
        let group = String(characters[index...end])
        if group.range(of: #"\b(AND|OR)\b"#, options: .regularExpression) != nil {
          token += group
          index = end + 1
          continue
        }
      }
      token.append(character)
      index += 1
    }
    if !token.isEmpty { tokens.append(token) }
    return tokens
  }

  private static func groupEnd(_ characters: [Character], from start: Int) -> Int? {
    var depth = 0
    for index in start..<characters.count {
      if characters[index] == "(" { depth += 1 }
      if characters[index] == ")" {
        depth -= 1
        if depth == 0 { return index }
      }
    }
    return nil
  }

  /// `label:bug` is GitHub's own search language; the other sources would look for those words. `TypeError: x` and
  /// quoted phrases are plain words.
  public static func hasQualifier(_ text: String) -> Bool {
    tokens(text).contains { $0.range(of: #"^-?[a-z][a-z-]*:."#, options: [.regularExpression, .caseInsensitive]) != nil }
  }

  /// The search without the kind and state words, which the tab and its filter say after a switch.
  public static func withoutTabQualifiers(_ text: String) -> String {
    tokens(text, keepingGroups: true).filter {
      $0.range(
        of: #"^(?:is:(?:issue|pr|pull-request|open|closed|merged)|type:(?:issue|pr|pull-request)|state:.+)$"#,
        options: [.regularExpression, .caseInsensitive]) == nil
    }.joined(separator: " ")
  }

  public static func baseQuery(pullRequests: Bool, state: TaskState) -> String {
    "\(pullRequests ? "is:pr" : "is:issue") is:\(state.rawValue)"
  }

  /// What GitHub is asked for a typed search on a tab.
  public static func githubQuery(_ text: String, pullRequests: Bool, state: TaskState) -> String {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let base = baseQuery(pullRequests: pullRequests, state: state)
    if text.isEmpty { return base }
    guard hasQualifier(text) else { return "\(base) \(text)" }
    let tokens = tokens(text, keepingGroups: true)
    let named = Set(tokens.compactMap { scopes[$0.lowercased()] })
    if named.count > 1 {
      // Both kinds read twice as much and show half of it: keep the tab's.
      return ([pullRequests ? "is:pr" : "is:issue"] + tokens.filter { scopes[$0.lowercased()] == nil }).joined(separator: " ")
    }
    if !named.isEmpty { return text }
    let reviewOnly = tokens.contains {
      let token = $0.lowercased()
      return ["is:merged", "state:merged", "is:draft"].contains(token) || token.hasPrefix("review-requested:")
        || token.hasPrefix("reviewed-by:")
    }
    return "\(pullRequests || reviewOnly ? "is:pr" : "is:issue") \(text)"
  }
}
