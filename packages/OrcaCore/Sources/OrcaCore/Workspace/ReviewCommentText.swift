import Foundation

/// How serious a review bot called its finding, from the emphasised word it opens with (pr-comment-severity.ts).
public enum ReviewCommentSeverity: String, Sendable, CaseIterable {
  case critical, major, minor, trivial

  private static let words = "critical|major|minor|trivial|nitpick"
  private static let inner = "(?:[^_*\\n]{0,7}[^a-z_*\\n])?(\(words))(?![a-z])[^_*\\n]{0,8}"
  private static let headLength = 160

  private static func match(_ pattern: String, _ text: String) -> NSTextCheckingResult? {
    try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
      .firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
  }

  public init?(body: String) {
    let head = String(body.prefix(Self.headLength))
    guard let match = Self.match("(?:^|[^a-z0-9])(?:_|\\*\\*)\(Self.inner)(?:_|\\*\\*)(?![a-z0-9])", head),
      let range = Range(match.range(at: 1), in: head)
    else { return nil }
    let word = head[range].lowercased()
    self = word == "nitpick" ? .trivial : Self(rawValue: word) ?? .trivial
  }

  /// The body without its opening line of labels ("_⚠️ Potential issue_ | _🟠 Major_"), which the row shows itself.
  /// A line that goes on to say something keeps its words.
  static func withoutLabels(_ body: String) -> String {
    let text = String(body.drop { $0.isWhitespace })
    let first = String(text.prefix { $0 != "\n" })
    let rest = String(text.dropFirst(first.count))
    guard first.count <= headLength, Self(body: first) != nil else { return body }
    let label = "(?:_[^_*\\n]{1,30}_|\\*\\*[^_*\\n]{1,30}\\*\\*)"
    let separator = "[\\s|·•:—-]*"
    guard let match = match("^(?:\(label)\\s*[|·•]\\s*){0,3}\(label)\(separator)", first), let range = Range(match.range, in: first),
      Self(body: String(first[range])) != nil
    else { return body }
    let words = String(first[range.upperBound...])
    if words.trimmingCharacters(in: .whitespaces).isEmpty {
      return rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? body : rest
    }
    return words + rest
  }
}

/// A comment's words as one run of prose for a clamped row: no markup, code or folded sections (pr-comment-preview.ts).
public enum ReviewCommentPreview: Sendable, Equatable {
  case text(String)
  /// Only a suggested change, or only code and images.
  case suggestion, wordless

  public init(body: String, hidingSeverity: Bool) {
    // A few lines need only the head; a bot's folded logs can run to tens of kilobytes.
    let head = String(body.prefix(2000))
    var text = hidingSeverity ? ReviewCommentSeverity.withoutLabels(head) : head
    let rules: [(String, String)] = [
      ("(?s)<!--.*?(-->|$)", " "), ("(?s)```.*?(```|$)", " "), ("(?s)~~~.*?(~~~|$)", " "), ("(?si)<details.*?(</details>|$)", " "),
      ("(?m)^\\s*\\|.*$", " "), ("<[^>\\n]*>", ""), ("!\\[([^\\]]*)\\]\\([^)]*\\)", "$1"), ("\\[([^\\]]*)\\]\\([^)]*\\)", "$1"),
      ("(?m)^\\s*([-*_]\\s*){3,}$", " "), ("(?m)^\\s{0,3}#{1,6}\\s+", ""), ("(?m)^\\s*>\\s?", ""), ("(?m)^\\s*([-*+]|\\d+[.)])\\s+", ""),
      ("(\\*\\*|__)(.+?)\\1", "$2"), ("(?<![\\w*])[*_](?!\\s)(.+?)(?<!\\s)[*_](?![\\w*])", "$1"), ("~~(.+?)~~", "$1"),
      ("`([^`]*)`", "$1"), ("\\s+", " "),
    ]
    for (pattern, template) in rules {
      text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
    }
    text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if !text.isEmpty || head.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      self = .text(text)
    } else {
      self = head.range(of: "```suggestion", options: .caseInsensitive) == nil ? .wordless : .suggestion
    }
  }
}

/// The lines a thread is about, numbered back from the one it is anchored to (pr-comment-diff-hunk.ts).
public struct ReviewHunkLine: Sendable, Equatable {
  public enum Sign: Sendable { case added, removed, context }
  /// Nil on the side the thread isn't on.
  public var number: Int?
  public var sign: Sign
  public var text: String

  public static func lines(of comment: PullRequestComment) -> [ReviewHunkLine] {
    guard let hunk = comment.diffHunk, let end = comment.line else { return [] }
    let first = max(comment.startLine ?? end, end - 7)
    let other: Sign = comment.side == "LEFT" ? .added : .removed
    var number = end
    var lines: [ReviewHunkLine] = []
    for raw in hunk.components(separatedBy: "\n").reversed() {
      guard number >= first else { break }
      if raw.hasPrefix("\\") || raw.hasPrefix("@@") { continue }
      let sign: Sign = raw.hasPrefix("+") ? .added : raw.hasPrefix("-") ? .removed : .context
      let text = sign == .context && !raw.hasPrefix(" ") ? raw : String(raw.dropFirst())
      if sign == other {
        lines.append(ReviewHunkLine(number: nil, sign: sign, text: text))
      } else {
        lines.append(ReviewHunkLine(number: number, sign: sign, text: text))
        number -= 1
      }
    }
    return lines.reversed()
  }
}
