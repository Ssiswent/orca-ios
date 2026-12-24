import Foundation

/// A line inside a file that matched a search.
public struct FileContentMatch: Sendable, Equatable, Hashable {
  public var line: Int
  public var column: Int
  public var text: String
  /// Where the match sits in `text`, in UTF-16 units; `text` may be a cut of a long line.
  public var range: NSRange

  init?(_ json: JSONValue) {
    guard let line = json["line"]?.intValue, let column = json["column"]?.intValue, let text = json["lineContent"]?.stringValue,
      let length = json["matchLength"]?.intValue
    else { return nil }
    self.line = line
    self.column = column
    self.text = text
    let start = max(0, (json["displayColumn"]?.intValue ?? column) - 1)
    let count = text.utf16.count
    range = NSRange(
      location: min(start, count), length: min(max(0, json["displayMatchLength"]?.intValue ?? length), count - min(start, count)))
  }
}

public struct FileContentHits: Sendable, Equatable {
  public struct File: Sendable, Equatable {
    public var path: String
    public var matches: [FileContentMatch]
  }

  public var files: [File] = []
  public var truncated = false
  public init() {}
}

/// Links written in a workspace's Markdown: `docs/a.md#L12`, `src/b.ts:4:2`.
public struct FileLink: Sendable, Equatable {
  public var path: String
  public var line: Int?
  public var column: Int?

  /// Nil for anything that isn't a file: an anchor, a web address, mail.
  public init?(_ href: String) {
    var text = href
    if text.lowercased().hasPrefix("file://") { text = String(text.dropFirst(7)) }
    guard !text.hasPrefix("#"), !text.hasPrefix("//"), !text.isEmpty else { return nil }
    if let match = text.firstMatch(of: /^([A-Za-z][A-Za-z0-9+.\-]+):/), text.wholeMatch(of: /[^:]+(:\d+){1,2}/) == nil,
      !match.output.1.isEmpty
    {
      return nil
    }
    if let hash = text.firstIndex(of: "#") {
      let fragment = text[text.index(after: hash)...]
      if let match = fragment.wholeMatch(of: /L(\d+)(?:C(\d+))?(?:-.*)?/) {
        line = Int(match.output.1)
        column = match.output.2.flatMap { Int($0) }
      }
      text = String(text[..<hash])
    }
    if let query = text.firstIndex(of: "?") { text = String(text[..<query]) }
    if line == nil, let match = text.wholeMatch(of: /(.+?):(\d+)(?::(\d+))?/) {
      line = Int(match.output.2)
      column = match.output.3.flatMap { Int($0) }
      text = String(match.output.1)
    }
    text = text.removingPercentEncoding ?? text
    guard !text.isEmpty, !text.contains("\0") else { return nil }
    path = text
  }

  /// The workspace path this names from inside `document`; nil when it leaves the workspace, for the host to resolve.
  public func path(from document: String) -> String? {
    guard !path.hasPrefix("/"), !path.hasPrefix("~"), !path.hasPrefix("\\"), path.firstMatch(of: /^[A-Za-z]:/) == nil else { return nil }
    var parts = FilePaths.parent(document).split(separator: "/").map(String.init)
    for part in path.replacingOccurrences(of: "\\", with: "/").split(separator: "/") {
      switch part {
      case ".": continue
      case "..":
        guard !parts.isEmpty else { return nil }
        parts.removeLast()
      default: parts.append(String(part))
      }
    }
    return parts.isEmpty ? nil : parts.joined(separator: "/")
  }
}

/// A Markdown file cut where its pictures stand on lines of their own, so each can be loaded and drawn.
public enum MarkdownPiece: Sendable, Equatable {
  public struct Picture: Sendable, Equatable, Hashable {
    public var source: String
    public var alt: String
    /// An HTML image's `width`, in points.
    public var width: Double?
    /// The link the picture stands in.
    public var link: String?
  }

  case text(String)
  case pictures([Picture])

  public static func split(_ document: String) -> [MarkdownPiece] {
    var pieces: [MarkdownPiece] = []
    var lines: [Substring] = []
    var fence: Substring?
    func flush() {
      if lines.contains(where: { !$0.allSatisfy(\.isWhitespace) }) { pieces.append(.text(lines.joined(separator: "\n"))) }
      lines = []
    }
    for line in frontMatterAsCode(document).split(separator: "\n", omittingEmptySubsequences: false) {
      let trimmed = line.drop { $0 == " " }
      if let open = fence {
        if trimmed.hasPrefix(open), trimmed.allSatisfy({ $0 == open.first || $0.isWhitespace }) { fence = nil }
        lines.append(line)
        continue
      }
      if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
        fence = trimmed.prefix { $0 == trimmed.first }
        lines.append(line)
        continue
      }
      let pictures = line.hasPrefix("    ") ? [] : self.pictures(in: String(trimmed))
      if pictures.isEmpty {
        lines.append(line)
      } else {
        flush()
        if case .pictures(let above)? = pieces.last {
          pieces[pieces.count - 1] = .pictures(above + pictures)
        } else {
          pieces.append(.pictures(pictures))
        }
      }
    }
    flush()
    return pieces
  }

  /// The pictures of a line that holds nothing else.
  private static func pictures(in line: String) -> [Picture] {
    guard line.contains("![") || line.range(of: "<img", options: .caseInsensitive) != nil else { return [] }
    var pictures: [(String.Index, Picture)] = []
    let markdown = /(?:\[)?!\[([^\]]*)\]\(\s*<?([^)\s>]+)>?(?:\s+(?:"[^"]*"|'[^']*'))?\s*\)(?:\]\(\s*<?([^)\s>]+)>?(?:\s+"[^"]*")?\s*\))?/
    for match in line.matches(of: markdown) {
      pictures.append(
        (match.range.lowerBound, Picture(source: String(match.output.2), alt: String(match.output.1), link: match.output.3.map(String.init))))
    }
    for match in line.matches(of: /<img\b[^>]*>/.ignoresCase()) {
      let tag = String(match.output)
      func attribute(_ name: String) -> String? {
        guard let found = try? Regex("\\b\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))").ignoresCase().firstMatch(in: tag) else { return nil }
        return (1...3).lazy.compactMap { found.output[$0].substring.map(String.init) }.first
      }
      guard let source = attribute("src"), !source.isEmpty else { continue }
      let width = attribute("width").flatMap { $0.hasSuffix("%") ? nil : Double($0.replacingOccurrences(of: "px", with: "")) }
      pictures.append((match.range.lowerBound, Picture(source: source, alt: attribute("alt") ?? "", width: width)))
    }
    let rest = line.replacing(markdown, with: "").replacing(/<[^>]+>/, with: "")
    guard rest.allSatisfy({ $0.isWhitespace }) else { return [] }
    return pictures.sorted { $0.0 < $1.0 }.map(\.1)
  }

  /// Read as Markdown, front matter's closing `---` would turn its fields into a heading.
  static func frontMatterAsCode(_ document: String) -> String {
    let text = document.hasPrefix("\u{FEFF}") ? String(document.dropFirst()) : document
    let body = LineEndings.editorText(text)
    for (mark, language) in [("---", "yaml"), ("+++", "toml")] where body.hasPrefix(mark + "\n") {
      let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
      guard let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == mark }) else { return body }
      let rest = lines[(end + 1)...].joined(separator: "\n")
      let fields = lines[1..<end].joined(separator: "\n")
      if fields.allSatisfy(\.isWhitespace) { return rest }
      let longest = fields.matches(of: /~+/).map { $0.output.count }.max() ?? 0
      let fence = String(repeating: "~", count: max(3, longest) + 1)
      return "\(fence)\(language)\n\(fields)\n\(fence)\n\n\(rest)"
    }
    return body
  }
}

extension HostAPI {
  /// Files whose text holds `query` (`files.search`), at most 200 lines.
  public func searchFileContents(worktreeId: String, query: String) async throws -> FileContentHits {
    let reply = try await connection.request(
      "files.search", ["worktree": .string("id:\(worktreeId)"), "query": .string(query), "maxResults": 200], timeout: .seconds(20))
    var hits = FileContentHits()
    hits.truncated = reply["truncated"]?.boolValue ?? false
    hits.files = (reply["files"]?.arrayValue ?? []).compactMap { file in
      guard let path = file["relativePath"]?.stringValue else { return nil }
      let matches = (file["matches"]?.arrayValue ?? []).compactMap(FileContentMatch.init)
      return matches.isEmpty ? nil : FileContentHits.File(path: path, matches: matches)
    }
    return hits
  }
}
