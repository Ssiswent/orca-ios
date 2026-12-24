import Foundation
import OrcaCore

/// The host writes its sentences into the journal in English. One made only of sentences the official app has
/// translated reads in the phone's language; anything else shows as it was written.
enum HostText {
  private struct Template {
    var key: String
    var pattern: NSRegularExpression
    var length: Int
  }

  private static let groups = [
    "session.failure.", "hostCopy.", "chat.restartNote.", "chat.hostStatus.", "chat.notice.notSignedIn", "session.writeNotice.",
    "components.native-chat.slashCommandDescriptions.", "components.native-chat.composer.mcpSkill",
  ]

  private static let templates: [Template] = {
    guard let path = Bundle.main.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: "en"),
      let table = NSDictionary(contentsOfFile: path) as? [String: Any]
    else { return [] }
    let placeholder = try! NSRegularExpression(pattern: "%[0-9]+\\\\\\$(?:@|lld)")
    return table.compactMap { key, value -> Template? in
      guard groups.contains(where: key.hasPrefix), let english = value as? String else { return nil }
      let escaped = NSRegularExpression.escapedPattern(for: english)
      let range = NSRange(escaped.startIndex..., in: escaped)
      let length = escaped.count - placeholder.matches(in: escaped, range: range).reduce(0) { $0 + $1.range.length }
      // A template of little but placeholders would match any sentence.
      guard length >= 12 else { return nil }
      let body = placeholder.stringByReplacingMatches(in: escaped, range: range, withTemplate: "(.+?)")
      guard let pattern = try? NSRegularExpression(pattern: "^" + body + "(?=\\s|$)") else { return nil }
      return Template(key: key, pattern: pattern, length: length)
    }.sorted { $0.length > $1.length }
  }()

  static func words(_ sentences: [HostSentence]) -> String {
    let said = sentences.map { sentence in
      let format = Bundle.main.localizedString(forKey: sentence.key, value: nil, table: nil)
      return String(format: format, arguments: sentence.values.map { $0 as NSString })
    }
    return join(said)
  }

  /// Sentences in a row. Chinese and Japanese ones follow without a space, and some come without their full stop.
  static func join(_ sentences: [String]) -> String {
    let language = Bundle.main.preferredLocalizations.first ?? "en"
    let said = sentences.filter { !$0.isEmpty }
    guard language.hasPrefix("zh") || language.hasPrefix("ja") else { return said.joined(separator: " ") }
    return said.dropLast().map { sentence in
      sentence.last.map { "。！？.!?…：:".contains($0) } == true ? sentence : sentence + "。"
    }.joined() + (said.last ?? "")
  }

  /// Why a chat didn't start; nil when the host gave only its own words.
  static func start(_ refusal: ChatWriteRefusal?, agent: String?) -> String? {
    refusal.map { words($0.startSentences(agent: agent, name: ChatViewController.agentName)) }
  }

  static func localized(_ text: String) -> String {
    let language = Bundle.main.preferredLocalizations.first ?? "en"
    guard language != "en", !text.isEmpty else { return text }
    // The host adds a note of its own to a chat it continued; the rest of the group names the other outcomes.
    if text == "Orca asked this agent to continue after a restart. Your own prompt was not re-sent." {
      return String(localized: "chat.restartNote.continued", defaultValue: "Orca asked the agent to continue after the restart.")
    }
    var rest = Substring(text)
    var said: [String] = []
    while !rest.isEmpty {
      let string = String(rest)
      let range = NSRange(string.startIndex..., in: string)
      guard
        let (template, match) = templates.lazy.compactMap({ template in
          template.pattern.firstMatch(in: string, range: range).map { (template, $0) }
        }).first, let end = Range(match.range, in: string)?.upperBound
      else { return text }
      let values: [CVarArg] = (1..<max(1, match.numberOfRanges)).compactMap { index in
        Range(match.range(at: index), in: string).map { String(string[$0]) as NSString }
      }
      let translation = Bundle.main.localizedString(forKey: template.key, value: nil, table: nil)
      // Not every language has every sentence; one it lacks stays as the host wrote it.
      said.append(translation == template.key ? String(string[..<end]) : String(format: translation, arguments: values))
      rest = string[end...].drop(while: \.isWhitespace)
    }
    return join(said)
  }
}
