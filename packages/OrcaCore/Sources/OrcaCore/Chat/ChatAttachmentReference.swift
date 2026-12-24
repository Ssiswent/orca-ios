import Foundation

/// The files a message attaches: `@` references to absolute paths, outside code
/// (native-chat-text-attachment-references.ts).
public struct ChatAttachmentReferences: Sendable, Equatable {
  /// The message without the references that draw as files.
  public var text: String
  /// In the order they appear, each once.
  public var paths: [String]

  public init(_ text: String) {
    self.text = text
    paths = []
    guard text.contains("@") else { return }
    let source = text as NSString
    var spans: [(range: NSRange, path: String)] = []
    for match in Self.token.matches(in: Self.withoutCode(text), range: NSRange(location: 0, length: source.length)) {
      guard match.range.length <= 8192 else { continue }
      let word = source.substring(with: match.range)
      let path =
        if word.hasPrefix("@\"") { String(word.dropFirst(2).dropLast()).replacingOccurrences(of: "\\\"", with: "\"") }
        else if word.hasPrefix("@'") { String(word.dropFirst(2).dropLast()) } else { String(word.dropFirst()) }
      if Self.drawsAsFile(path) { spans.append((match.range, path)) }
    }
    guard !spans.isEmpty else { return }
    for span in spans where !paths.contains(span.path) { paths.append(span.path) }
    // A line that held one is tidied, and goes when it held nothing else.
    var lines: [String] = []
    var start = 0
    while start <= source.length {
      let rest = NSRange(location: start, length: source.length - start)
      let end = source.range(of: "\n", range: rest).location
      let line = NSRange(location: start, length: (end == NSNotFound ? source.length : end) - start)
      let held = spans.filter { NSIntersectionRange($0.range, line).length > 0 }
      if held.isEmpty {
        lines.append(source.substring(with: line))
      } else {
        var kept = "", position = line.location
        for span in held {
          let piece = source.substring(with: NSRange(location: position, length: max(0, span.range.location - position)))
          kept += kept.isEmpty || kept.last == " " ? String(piece.drop { $0 == " " || $0 == "\t" }) : piece
          position = NSMaxRange(span.range)
        }
        let tail = position < NSMaxRange(line) ? source.substring(with: NSRange(location: position, length: NSMaxRange(line) - position)) : ""
        kept += kept.isEmpty || kept.last == " " ? String(tail.drop { $0 == " " || $0 == "\t" }) : tail
        let tidy = kept.trimmingCharacters(in: .whitespaces)
        if !tidy.isEmpty { lines.append(tidy) }
      }
      guard end != NSNotFound else { break }
      start = end + 1
    }
    let blank = { (line: String) in line.allSatisfy(\.isWhitespace) }
    self.text = lines.drop(while: blank).reversed().drop(while: blank).reversed().joined(separator: "\n")
  }

  private static let token = try! NSRegularExpression(pattern: #"@"(?:\\"|[^"])*"|@'[^']*'|@[^\s]+"#)
  private static let stored = try! NSRegularExpression(
    pattern: #"[\\/]agent-session-attachments[\\/][0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}[\\/][^\\/]+$"#, options: .caseInsensitive)
  private static let absolute = try! NSRegularExpression(pattern: #"^(?:/|[a-z]:[\\/]|\\\\)"#, options: .caseInsensitive)
  private static let named = try! NSRegularExpression(pattern: #"\.[a-z0-9]{1,10}$"#, options: .caseInsensitive)

  private static func matches(_ pattern: NSRegularExpression, _ path: String) -> Bool {
    pattern.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
  }

  /// A file Orca keeps for the chat, read by `agentSessionAttachment.*` rather than from the workspace.
  public static func isStored(_ path: String) -> Bool {
    matches(absolute, path) && matches(stored, path) && !path.hasSuffix(".upload.part")
  }

  static func drawsAsFile(_ path: String) -> Bool {
    isStored(path) || (matches(absolute, path) && matches(named, path))
  }

  /// The file's name; nil for text pasted into the composer, which has none of its own.
  public static func name(_ path: String) -> String? {
    let name = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
    return name.hasPrefix("orca-paste-") && name.hasSuffix(".txt") ? nil : name
  }

  private static let fence = try! NSRegularExpression(
    pattern: #"^ {0,3}(`{3,}|~{3,})[^\n]*\n(?:[\s\S]*?\n)??(?: {0,3}\1[`~]*[ \t]*$|\z)|^ {0,3}(?:`{3,}|~{3,})[\s\S]*\z"#, options: .anchorsMatchLines)
  private static let span = try! NSRegularExpression(pattern: #"(?<!`)(`+)(?!`)[\s\S]*?(?<!`)\1(?!`)"#)

  /// The same length, with code blanked: `@/alias` in an import is not a file.
  private static func withoutCode(_ text: String) -> String {
    var masked = text
    for pattern in [fence, span] where masked.contains("`") || masked.contains("~~~") {
      let whole = NSMutableString(string: masked)
      for match in pattern.matches(in: masked, range: NSRange(location: 0, length: whole.length)).reversed() {
        whole.replaceCharacters(in: match.range, with: String(repeating: " ", count: match.range.length))
      }
      masked = whole as String
    }
    return masked
  }
}
