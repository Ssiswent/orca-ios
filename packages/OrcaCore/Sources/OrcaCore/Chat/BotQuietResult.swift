import Foundation

/// bot-quiet-result.ts: a bot's answer that ends with NO_REPLY had nothing worth reporting. The marker never
/// shows; an answer that was only the marker reads "Nothing to report".
public enum BotQuietResult {
  public static let marker = "NO_REPLY"
  private static let ending = try! NSRegularExpression(pattern: "(?:^|\\s)[`*_]*NO_REPLY[`*_.!]*\\s*$")

  /// The words without their trailing marker(s), and whether there was one.
  public static func strip(_ text: String) -> (words: String, quiet: Bool) {
    var words = text
    var quiet = false
    while let match = ending.firstMatch(in: words, range: NSRange(words.startIndex..., in: words)),
      let range = Range(match.range, in: words)
    {
      quiet = true
      words = String(words[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return (words, quiet)
  }
}
