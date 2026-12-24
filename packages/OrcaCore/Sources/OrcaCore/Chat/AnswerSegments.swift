import Foundation

/// A reply's Markdown cut where something other than prose draws: an inline page, a picture, a diagram, a callout,
/// a folded section. The rest stays Markdown.
public enum AnswerSegment: Sendable, Equatable {
  public struct Image: Sendable, Equatable {
    public var source: String
    public var alt: String
    public var title: String?

    public init(source: String, alt: String, title: String? = nil) {
      self.source = source
      self.alt = alt
      self.title = title
    }
  }

  public enum Callout: String, Sendable {
    case note, tip, important, warning, caution
    /// What Claude Code's output styles frame between two rules, never written as `[!insight]`.
    case insight
  }

  case prose(String)
  /// `::orca-visual{file="chart.html" title="Usage"}`
  case visual(file: String, title: String?)
  /// `::orca-webhook{hook="wh_…"}`
  case webhook(hookId: String)
  case image(Image)
  case carousel([Image])
  case mermaid(String)
  /// Code the reader asked to wrap; the rest is drawn with the prose around it.
  case code(language: String?, String)
  case callout(Callout, body: String)
  case details(summary: String, open: Bool, body: String)

  static let maxVisuals = 8

  /// `streaming` holds back what is still being typed at the end: half a directive never shows as text.
  /// `wrapped` holds the code blocks to cut out, by their text.
  public static func parse(_ raw: String, streaming: Bool, wrapped: Set<String> = []) -> [AnswerSegment] {
    var text = raw.replacingOccurrences(of: "\r\n", with: "\n")
    if streaming { text = withoutPendingTail(text) }
    let quick = ["::orca-", "![", "```", "~~~", "[!", "<details", "[^", insightMark]
    guard quick.contains(where: text.contains) else { return text.isEmpty ? [] : [.prose(text)] }

    let (lines, notes) = footnotes(text.components(separatedBy: "\n"))
    var segments: [AnswerSegment] = []
    var prose: [String] = []
    var visuals = 0
    func flush() {
      let words = prose.joined(separator: "\n")
      if !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { segments.append(.prose(words)) }
      prose = []
    }
    func cut(_ segment: AnswerSegment) {
      flush()
      segments.append(segment)
    }

    var at = 0
    while at < lines.count {
      let line = lines[at]
      // A table draws its own pictures, in their cells.
      if let end = table(lines, at) {
        prose += lines[at..<end]
        at = end
        continue
      }
      if let fence = Fence(line) {
        let end = lines[(at + 1)...].firstIndex(where: fence.closes)
        let body = lines[(at + 1)..<(end ?? lines.count)].joined(separator: "\n")
        let language = fence.info.split(separator: " ").first?.lowercased()
        if end != nil, language == "mermaid", !body.isEmpty {
          cut(.mermaid(body))
        } else if end != nil, language == "carousel", let images = carousel(body) {
          cut(.carousel(images))
        } else if end != nil, !wrapped.isEmpty, wrapped.contains(body.trimmingCharacters(in: .newlines)) {
          cut(.code(language: fence.info.split(separator: " ").first.map(String.init), body.trimmingCharacters(in: .newlines)))
        } else {
          prose += lines[at...(end ?? lines.count - 1)]
        }
        at = (end ?? lines.count - 1) + 1
        continue
      }
      if let attributes = directive(line, "::orca-visual{"), visuals < maxVisuals, let file = attributes["file"], isVisualFile(file) {
        let title = attributes["title"]?.trimmingCharacters(in: .whitespaces) ?? ""
        if title.count <= 120 {
          visuals += 1
          cut(.visual(file: file, title: title.isEmpty ? nil : title))
          at += 1
          continue
        }
      }
      if let hook = directive(line, "::orca-webhook{")?["hook"], hook.wholeMatch(of: /wh_[A-Za-z0-9]{16}/) != nil {
        cut(.webhook(hookId: hook))
        at += 1
        continue
      }
      if let match = line.wholeMatch(of: /\s{0,3}>\s*\[!(\w+)\]\s*/), let kind = Callout(rawValue: match.1.lowercased()), kind != .insight {
        var body: [String] = []
        at += 1
        while at < lines.count, let quoted = lines[at].wholeMatch(of: /\s{0,3}> ?(.*)/) {
          body.append(String(quoted.1))
          at += 1
        }
        cut(.callout(kind, body: body.joined(separator: "\n")))
        continue
      }
      if let found = insight(lines, at, streaming: streaming) {
        cut(.callout(.insight, body: found.body))
        at = found.next
        continue
      }
      if let section = details(lines, at) {
        cut(section.segment)
        at = section.next
        continue
      }
      // A picture inside a sentence splits it; one in an indented block stays its words.
      if line.contains("!["), !line.hasPrefix("    ") {
        var rest = Substring(line)
        var words = ""
        func keep() {
          if !words.trimmingCharacters(in: .whitespaces).isEmpty { prose.append(words) }
          words = ""
        }
        for (range, image) in images(line) {
          words += rest[..<range.lowerBound]
          rest = rest[range.upperBound...]
          if let source = drawable(image.source) {
            keep()
            cut(.image(Image(source: source, alt: image.alt, title: image.title)))
          } else {
            words += "[\(image.alt.isEmpty ? image.source : image.alt)](\(image.source))"
          }
        }
        words += rest
        keep()
        at += 1
        continue
      }
      prose.append(line)
      at += 1
    }
    if !notes.isEmpty { prose += ["", "---", ""] + notes.enumerated().map { "\($0 + 1). \($1)" } }
    flush()
    return segments
  }

  /// The words alone, for a preview, a notification or the clipboard (withoutNativeChatVisualDirectiveLines).
  public static func plain(_ text: String) -> String {
    guard text.contains("::orca-") else { return text }
    var fence: Fence?
    var kept: [String] = []
    for line in text.components(separatedBy: "\n") {
      if let open = fence {
        if open.closes(line) { fence = nil }
      } else if let open = Fence(line) {
        fence = open
      } else if directive(line, "::orca-visual{") != nil || directive(line, "::orca-webhook{") != nil {
        if kept.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { kept.removeLast() }
        continue
      }
      kept.append(line)
    }
    return kept.joined(separator: "\n").trimmingCharacters(in: .newlines)
  }

  /// A line ending in a reply is a line break, as the desktop draws it, not a space. A line separator rather than a
  /// Markdown break: a break would set the lines as far apart as paragraphs.
  public static func breakingLines(_ text: String) -> String {
    guard text.contains("\n") else { return text }
    var out: [String] = []
    var fence: Fence?
    var joins = false
    for line in text.components(separatedBy: "\n") {
      if let open = fence {
        if open.closes(line) { fence = nil }
        joins = false
        out.append(line)
        continue
      }
      fence = Fence(line)
      let bare = line.trimmingCharacters(in: .whitespaces)
      let starts = bare.isEmpty || fence != nil || line.hasPrefix("    ") || bare.prefixMatch(of: /[-*+] |[-*_=]{3,}\s*$|\d+[.)] |[>#|<]|\$\$|\[\^/) != nil
      if joins, !starts {
        // Emphasis ends and starts only next to a space, which the separator isn't: one before it, unseen, and the
        // thinnest one after it where the line opens with a mark.
        let opens = bare.first.map("*_~".contains) == true
        out[out.count - 1] = out[out.count - 1].replacing(/[ \\]+$/, with: "") + " \u{2028}" + (opens ? "\u{200A}" : "") + bare
        continue
      }
      out.append(line)
      joins = !bare.isEmpty && fence == nil && !bare.hasPrefix("|") && !bare.hasPrefix("#") && !bare.hasPrefix("$$") && !bare.hasPrefix("<")
    }
    return out.joined(separator: "\n")
  }

  // MARK: Fences

  struct Fence {
    var mark: Character
    var count: Int
    var info: String

    init?(_ line: String) {
      guard let match = line.wholeMatch(of: /\s{0,3}(`{3,}|~{3,})(.*)/) else { return nil }
      mark = match.1.first!
      count = match.1.count
      info = match.2.trimmingCharacters(in: .whitespaces)
      if mark == "`", info.contains("`") { return nil }
    }

    func closes(_ line: String) -> Bool {
      let bare = line.trimmingCharacters(in: .whitespaces)
      return bare.count >= count && bare.allSatisfy { $0 == mark } && line.prefix(while: { $0 == " " }).count <= 3
    }
  }

  // MARK: Directives

  static func directive(_ line: String, _ marker: String) -> [String: String]? {
    guard line.count <= 512, line.contains(marker) else { return nil }
    let bare = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
    guard bare.hasPrefix(marker), bare.hasSuffix("}"), line.prefix(while: { $0 == " " }).count <= 3, !line.hasPrefix("\t") else { return nil }
    var rest = bare.dropFirst(marker.count).dropLast()
    rest = rest.drop(while: { $0 == " " || $0 == "\t" })
    var attributes: [String: String] = [:]
    while !rest.isEmpty {
      guard let match = rest.prefixMatch(of: /([a-z]+)="([^"\\]*)"/), attributes[String(match.1)] == nil,
        !match.2.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f })
      else { return nil }
      attributes[String(match.1)] = String(match.2)
      rest = rest[match.range.upperBound...]
      let spaced = rest.drop(while: { $0 == " " || $0 == "\t" })
      if !rest.isEmpty, spaced.count == rest.count { return nil }
      rest = spaced
    }
    return attributes
  }

  /// One page in the chat's own folder: no directories, no traversal, no Windows device names.
  static func isVisualFile(_ name: String) -> Bool {
    guard name.count <= 128, !name.contains(".."), name.wholeMatch(of: /[\p{L}\p{N}][\p{L}\p{M}\p{N}._-]*\.html/) != nil else { return false }
    let base = name.prefix { $0 != "." }.lowercased()
    return base.wholeMatch(of: /con|prn|aux|nul|com[0-9¹²³]|lpt[0-9¹²³]/) == nil
  }

  /// Drops a last line that may be growing into a directive, or a picture's address half typed.
  static func withoutPendingTail(_ text: String) -> String {
    let start = text.lastIndex(of: "\n").map(text.index(after:)) ?? text.startIndex
    let line = text[start...]
    let bare = line.drop(while: { $0 == " " })
    guard !bare.isEmpty, line.count <= 512 else { return text }
    for marker in ["::orca-visual{", "::orca-webhook{"] where marker.hasPrefix(bare) || bare.hasPrefix(marker) {
      return String(text[..<start])
    }
    // Claude Code's rule before an insight, still being typed.
    let rule = "`" + insightMark
    if line != rule, rule.hasPrefix(line) { return String(text[..<start]) }
    if let open = line.range(of: "![", options: .backwards), !line[open.lowerBound...].contains(")") {
      return String(text[..<open.lowerBound])
    }
    return text
  }

  // MARK: Pictures

  /// The pictures in the tables of a stretch of prose, in order.
  public static func tablePictures(_ prose: String) -> [Image] {
    guard prose.contains("!["), prose.contains("|") else { return [] }
    let lines = prose.components(separatedBy: "\n")
    var found: [Image] = []
    var fence: Fence?
    var at = 0
    while at < lines.count {
      if let open = fence {
        if open.closes(lines[at]) { fence = nil }
      } else if let open = Fence(lines[at]) {
        fence = open
      } else if let end = table(lines, at) {
        found += lines[at..<end].flatMap(images).compactMap { _, image in
          drawable(image.source).map { Image(source: $0, alt: image.alt, title: image.title) }
        }
        at = end
        continue
      }
      at += 1
    }
    return found
  }

  /// Where the table starting at a line ends: its rows run to a blank line. A lone `|` row may be one still arriving.
  private static func table(_ lines: [String], _ start: Int) -> Int? {
    guard lines[start].contains("|"), !lines[start].hasPrefix("    ") else { return nil }
    let rule = /\s*\|?\s*:?-+:?\s*(?:\|\s*:?-+:?\s*)*\|?\s*/
    if start + 1 < lines.count, lines[start + 1].contains("|"), lines[start + 1].wholeMatch(of: rule) != nil {
      return lines[start...].firstIndex { $0.trimmingCharacters(in: .whitespaces).isEmpty || Fence($0) != nil } ?? lines.count
    }
    return lines[start].drop(while: { $0 == " " }).hasPrefix("|") ? start + 1 : nil
  }

  private static func images(_ line: String) -> [(Range<String.Index>, Image)] {
    line.matches(of: /!\[((?:[^\[\]\\]|\\.)*)\]\(\s*(?:<([^<>]*)>|((?:[^\s()\\]|\\.|\([^\s()]*\))+))(?:\s+(?:"([^"]*)"|'([^']*)'))?\s*\)/)
      .compactMap { match in
        // Inside a code span it is code; inside a link it is the link's label.
        let before = line[..<match.range.lowerBound]
        if before.count(where: { $0 == "`" }) % 2 == 1 || before.hasSuffix("[") { return nil }
        let title = match.4 ?? match.5
        return (
          match.range,
          Image(source: String(match.2 ?? match.3 ?? ""), alt: String(match.1), title: title.map(String.init))
        )
      }
  }

  /// Raster https, data and absolute-path pictures draw; anything else stays a link.
  public static func drawable(_ source: String) -> String? {
    let raster: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "heic", "avif", "tiff", "ico"]
    let lower = source.lowercased()
    if lower.hasPrefix("data:") {
      let type = lower.dropFirst(5).prefix { $0 != ";" && $0 != "," }
      return type.hasPrefix("image/") && !type.contains("svg") ? source : nil
    }
    if lower.hasPrefix("https://") {
      guard let url = URL(string: source), url.host() != nil, url.pathExtension.lowercased() != "svg" else { return nil }
      return source
    }
    var path = source
    if lower.hasPrefix("file://") { path = String(source.dropFirst(7)) }
    path = path.removingPercentEncoding ?? path
    let absolute = path.hasPrefix("/") && !path.hasPrefix("//") || path.wholeMatch(of: /[A-Za-z]:[\\\/].*/) != nil
    return absolute && raster.contains((path as NSString).pathExtension.lowercased()) ? path : nil
  }

  private static func carousel(_ body: String) -> [Image]? {
    var slides: [Image] = []
    for line in body.components(separatedBy: "\n") {
      let bare = line.trimmingCharacters(in: .whitespaces)
      if bare.isEmpty || bare.lowercased().wholeMatch(of: /<!--\s*slide\s*-->/) != nil { continue }
      let found = images(bare)
      guard found.count == 1, found[0].0 == bare.startIndex..<bare.endIndex, let source = drawable(found[0].1.source) else { return nil }
      slides.append(Image(source: source, alt: found[0].1.alt, title: found[0].1.title))
    }
    return slides.isEmpty ? nil : slides
  }

  // MARK: Insights

  private static let insightMark = "★ Insight"
  /// Past this, one still missing its closing rule stays as it was written.
  private static let maxOpenInsight = 100

  /// What Claude Code's output styles frame between two inline-code rules drawn for a terminal
  /// (shared/markdown/claude-insight-quotes.ts). One still being written counts, its half-typed closing rule held back.
  private static func insight(_ lines: [String], _ start: Int, streaming: Bool) -> (body: String, next: Int)? {
    // A rule without its closing backtick is still arriving.
    let opening = /`★ Insight(?: ─{3,}`\s*| ?─*)/
    guard lines[start].hasPrefix("`" + insightMark), lines[start].wholeMatch(of: opening) != nil else { return nil }
    var fence: Fence?
    for index in lines.indices.dropFirst(start + 1) {
      let line = lines[index]
      if let open = fence {
        if open.closes(line) { fence = nil }
      } else if let open = Fence(line) {
        fence = open
      } else if line.wholeMatch(of: /`─{3,}`\s*/) != nil {
        return (lines[(start + 1)..<index].joined(separator: "\n"), index + 1)
      } else if line.wholeMatch(of: opening) != nil || directive(line, "::orca-visual{") != nil
        || directive(line, "::orca-webhook{") != nil || line.prefixMatch(of: /(?i) {0,3}> {0,4}\[![a-z]+\]/) != nil
      {
        // Charts, cards and alerts only draw outside one.
        return nil
      }
    }
    guard streaming, lines.count - start <= maxOpenInsight else { return nil }
    var body = lines[(start + 1)...]
    if fence == nil, let last = body.last, last.wholeMatch(of: /(?:`─*)?/) != nil { body.removeLast() }
    return (body.joined(separator: "\n"), lines.count)
  }

  // MARK: Folded sections

  private static func details(_ lines: [String], _ start: Int) -> (segment: AnswerSegment, next: Int)? {
    let first = lines[start].trimmingCharacters(in: .whitespaces)
    guard let tag = first.prefixMatch(of: /(?i)<details(\s[^>]*)?>/) else { return nil }
    var depth = 0
    var end: Int?
    for index in start..<lines.count {
      depth += lines[index].matches(of: /(?i)<details(\s[^>]*)?>/).count - lines[index].matches(of: /(?i)<\/details>/).count
      if depth <= 0 {
        end = index
        break
      }
    }
    guard let end else { return nil }
    var body = lines[start...end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    body = String(body.dropFirst(first[tag.range].count))
    if let close = body.range(of: "</details>", options: [.backwards, .caseInsensitive]) { body = String(body[..<close.lowerBound]) }
    var summary = ""
    if let match = body.firstMatch(of: /(?is)<summary[^>]*>(.*?)<\/summary>/) {
      summary = String(match.1).replacing(/<[^>]+>/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
      body.removeSubrange(match.range)
    }
    let open = tag.1?.contains(/(?i)\bopen\b/) ?? false
    return (.details(summary: summary, open: open, body: body.trimmingCharacters(in: .newlines)), end + 1)
  }

  // MARK: Footnotes

  /// `[^1]` becomes a raised number, and its note joins a list at the end.
  private static func footnotes(_ lines: [String]) -> ([String], [String]) {
    guard lines.contains(where: { $0.contains("[^") }) else { return (lines, []) }
    var notes: [String: String] = [:]
    var kept: [String] = []
    var fence: Fence?
    var code = Set<Int>()
    for line in lines {
      if let open = fence {
        if open.closes(line) { fence = nil }
        code.insert(kept.count)
      } else if let open = Fence(line) {
        fence = open
        code.insert(kept.count)
      } else if let note = line.wholeMatch(of: /\s{0,3}\[\^([^\]\s]+)\]:\s*(.*)/) {
        notes[String(note.1)] = String(note.2)
        continue
      }
      kept.append(line)
    }
    guard !notes.isEmpty else { return (lines, []) }
    var order: [String] = []
    for index in kept.indices where !code.contains(index) {
      kept[index] = kept[index].replacing(/\[\^([^\]\s]+)\]/) { match in
        let name = String(match.1)
        guard notes[name] != nil else { return String(match.0) }
        if !order.contains(name) { order.append(name) }
        return raised(order.firstIndex(of: name)! + 1)
      }
    }
    return (kept, order.compactMap { notes[$0] })
  }

  private static func raised(_ number: Int) -> String {
    let digits = Array("⁰¹²³⁴⁵⁶⁷⁸⁹")
    return String(String(number).compactMap { $0.wholeNumberValue.map { digits[$0] } })
  }
}
