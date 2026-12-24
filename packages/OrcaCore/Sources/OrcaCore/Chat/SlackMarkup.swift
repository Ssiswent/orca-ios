import Foundation

/// Slack's own markup as plain words (slack-message-markup.ts).
public enum SlackMarkup {
  private static let token = try! NSRegularExpression(pattern: "<([^<>]+)>")

  public static func plain(_ text: String) -> String {
    let whole = text as NSString
    var said = ""
    var at = 0
    for match in token.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
      said += decoded(whole.substring(with: NSRange(location: at, length: match.range.location - at)))
      said += words(whole.substring(with: match.range(at: 1)))
      at = NSMaxRange(match.range)
    }
    return said + decoded(whole.substring(from: at))
  }

  private static func words(_ body: String) -> String {
    let parts = body.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map { decoded(String($0)) }
    let target = parts[0]
    let label = parts.count > 1 ? parts[1].split(whereSeparator: \.isWhitespace).joined(separator: " ") : ""
    func prefixed(_ mark: String, or plain: String) -> String { label.isEmpty ? plain : label.hasPrefix(mark) ? label : mark + label }
    switch target.first {
    case "@": return prefixed("@", or: "@user")
    case "#": return prefixed("#", or: "#channel")
    case "!":
      let command = target.dropFirst().prefix { $0 != "^" }
      if ["here", "channel", "everyone"].contains(command) { return "@" + command }
      return command == "subteam" ? prefixed("@", or: "@group") : label.isEmpty ? "<\(body)>" : label
    default: return label.isEmpty ? target : label
    }
  }

  private static func decoded(_ text: String) -> String {
    text.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
  }
}
