import Foundation

/// A change to a file as the transcript carries it: an edit tool's own arguments, a patch the agent applied, or
/// the host's diff (native-chat-edit-normalize.ts and the files beside it).
public enum ChatEdit {
  public struct Line: Sendable, Equatable {
    /// `gap` stands for lines the diff leaves out.
    public enum Kind: Sendable, Equatable { case context, added, removed, gap }
    public var kind: Kind
    public var text: String
    public var old: Int?
    public var new: Int?

    /// One column of numbers: a removed line is found on the old side, everything else on the new.
    public var number: Int? { kind == .removed ? old : new ?? old }
  }

  public struct File: Sendable, Equatable {
    public enum Change: Sendable, Equatable { case added, deleted, edited, renamed }
    public var path: String
    /// Where a renamed file was.
    public var oldPath: String?
    public var change: Change
    public var lines: [Line]
    public var added: Int
    public var removed: Int
    /// The lines count from the snippet, not the file, so they show no numbers.
    public var numbered: Bool
    public var truncated: Bool

    init(path: String, oldPath: String? = nil, change: Change, lines: [Line], numbered: Bool, truncated: Bool) {
      self.path = path
      self.oldPath = oldPath
      self.change = change
      self.truncated = truncated || lines.count > ChatEdit.lineLimit
      var kept = Array(lines.prefix(ChatEdit.lineLimit))
      while kept.last?.kind == .gap { kept.removeLast() }
      if !numbered {
        for index in kept.indices { (kept[index].old, kept[index].new) = (nil, nil) }
      }
      self.lines = kept
      self.numbered = numbered
      added = kept.count { $0.kind == .added }
      removed = kept.count { $0.kind == .removed }
    }

    /// The change as patch text, for copying.
    public var patchText: String {
      lines.filter { $0.kind != .gap }
        .map { ($0.kind == .added ? "+" : $0.kind == .removed ? "-" : " ") + $0.text }.joined(separator: "\n")
    }
  }

  static let lineLimit = 2000
  static let textLimit = 96_000
  /// The table is quadratic; past this only the shared start and end are matched.
  static let cellLimit = 200_000

  /// The files a landed edit changed; nil for a call that isn't one, or that hasn't landed.
  public static func files(of call: TranscriptItem.ToolCall) -> [File]? {
    guard call.outcome == .done else { return nil }
    let input = call.input.normalizedToolInput
    let quotesPatches: Set<String> = ["exec", "shell", "local_shell", "exec_command", "shell_command"]
    // A command can print a patch without applying it: these must name the tool that applies it, and Codex's
    // must also say it landed.
    if call.name == "apply_patch" || quotesPatches.contains(call.name),
      let envelope = envelope(call.input, mustApply: quotesPatches.contains(call.name)),
      !["exec_command", "shell_command"].contains(call.name) || landed(call.output ?? "")
    {
      let files = envelopeFiles(envelope)
      if !files.isEmpty { return files }
    }
    if let changes = input["changes"]?.arrayValue {
      let files = changes.compactMap(changedFile)
      if !files.isEmpty { return files }
    }
    switch call.name {
    case "Edit", "MultiEdit", "Write", "str_replace": return snippetFiles(call, input)
    case "apply_patch", "Diff":
      guard let patch = input["patch"]?.stringValue ?? input["diff"]?.stringValue ?? (call.name == "Diff" ? call.output : nil), !patch.isEmpty
      else { return nil }
      return files(
        patch: patch, path: input["path"]?.stringValue ?? input["file_path"]?.stringValue,
        paths: input["paths"]?.arrayValue?.compactMap(\.stringValue), truncated: call.name == "Diff" && call.outputTruncated)
    default: return nil
    }
  }

  static func isFileCount(_ path: String) -> Bool { path.wholeMatch(of: /\d+ files?/) != nil }

  // MARK: Edit tools

  private static func snippetFiles(_ call: TranscriptItem.ToolCall, _ input: JSONValue) -> [File]? {
    let path = input["file_path"]?.stringValue ?? input["path"]?.stringValue ?? "file"
    func text(_ value: JSONValue, _ keys: String...) -> String? { keys.lazy.compactMap { value[$0]?.stringValue }.first }
    if call.name == "MultiEdit" {
      var lines: [Line] = []
      var truncated = false
      for edit in input["edits"]?.arrayValue ?? [] {
        let old = text(edit, "old_string", "oldString")
        let new = text(edit, "new_string", "newString")
        if old == nil, new == nil { continue }
        // Each entry is its own part of the file.
        appendGap(&lines)
        let change = compare(old ?? "", new ?? "")
        lines += change.lines
        truncated = truncated || change.truncated
      }
      return lines.isEmpty ? nil : [File(path: path, change: .edited, lines: lines, numbered: false, truncated: truncated)]
    }
    let old = text(input, "old_string", "oldString")
    let new = text(input, "new_string", "newString")
    let content = text(input, "content", "file_text")
    if old == nil, let content {
      // Writing a whole file doesn't prove it was new; calling an overwrite new would mark every old line as added.
      let created = input["command"]?.stringValue == "create"
        || (call.output ?? "").trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("File created successfully")
      let whole = whole(content, .added)
      return [File(path: path, change: created ? .added : .edited, lines: whole.lines, numbered: true, truncated: whole.truncated)]
    }
    guard old != nil || new != nil else { return nil }
    let change = compare(old ?? "", new ?? content ?? "")
    return [File(path: path, change: .edited, lines: change.lines, numbered: false, truncated: change.truncated)]
  }

  /// One of Codex's `changes`: a whole file added or deleted, or a unified patch.
  private static func changedFile(_ change: JSONValue) -> File? {
    guard let path = change["path"]?.stringValue, let diff = change["diff"]?.stringValue else { return nil }
    let kind = change["kind"]?["type"]?.stringValue ?? change["kind"]?.stringValue ?? "update"
    let moved = change["kind"]?["move_path"]?.stringValue ?? change["movePath"]?.stringValue
    if kind == "add" || kind == "delete" {
      let whole = whole(diff, kind == "add" ? .added : .removed)
      return File(path: path, change: kind == "add" ? .added : .deleted, lines: whole.lines, numbered: true, truncated: whole.truncated)
    }
    guard let patch = patchLines(moveMarker(diff).body) else { return nil }
    return File(
      path: moved ?? path, oldPath: moved == nil ? nil : path, change: moved == nil ? .edited : .renamed, lines: patch.lines,
      numbered: patch.numbered, truncated: patch.truncated)
  }

  // MARK: Comparing two texts

  private static func split(_ text: String) -> (lines: [String], truncated: Bool) {
    guard !text.isEmpty else { return ([], false) }
    let truncated = text.utf16.count > textLimit
    let body = truncated ? String(text.prefix(textLimit)) : text
    var lines = body.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    if body.hasSuffix("\n") { lines.removeLast() }
    return (lines, truncated)
  }

  private static func whole(_ text: String, _ kind: Line.Kind) -> (lines: [Line], truncated: Bool) {
    let source = split(text)
    let lines = source.lines.enumerated().map { index, text in
      Line(kind: kind, text: text, old: kind == .removed ? index + 1 : nil, new: kind == .added ? index + 1 : nil)
    }
    return (lines, source.truncated)
  }

  static func compare(_ original: String, _ modified: String) -> (lines: [Line], truncated: Bool) {
    let old = split(original)
    let new = split(modified)
    let a = old.lines
    let b = new.lines
    var lines: [Line] = []
    func same(_ i: Int, _ j: Int) { lines.append(Line(kind: .context, text: a[i], old: i + 1, new: j + 1)) }
    func removed(_ i: Int) { lines.append(Line(kind: .removed, text: a[i], old: i + 1)) }
    func added(_ j: Int) { lines.append(Line(kind: .added, text: b[j], new: j + 1)) }

    var start = 0
    while start < a.count, start < b.count, a[start] == b[start] { start += 1 }
    var end = 0
    while end + start < a.count, end + start < b.count, a[a.count - 1 - end] == b[b.count - 1 - end] { end += 1 }
    for i in 0..<start { same(i, i) }
    let n = a.count - end - start
    let m = b.count - end - start
    if n * m <= cellLimit, n > 0, m > 0 {
      let width = m + 1
      var best = [Int32](repeating: 0, count: (n + 1) * width)
      for i in stride(from: n - 1, through: 0, by: -1) {
        for j in stride(from: m - 1, through: 0, by: -1) {
          best[i * width + j] = a[start + i] == b[start + j]
            ? best[(i + 1) * width + j + 1] + 1 : max(best[(i + 1) * width + j], best[i * width + j + 1])
        }
      }
      var i = 0
      var j = 0
      while i < n, j < m {
        if a[start + i] == b[start + j] {
          same(start + i, start + j)
          i += 1
          j += 1
        } else if best[(i + 1) * width + j] >= best[i * width + j + 1] {
          removed(start + i)
          i += 1
        } else {
          added(start + j)
          j += 1
        }
      }
      while i < n { removed(start + i); i += 1 }
      while j < m { added(start + j); j += 1 }
    } else {
      for i in 0..<n { removed(start + i) }
      for j in 0..<m { added(start + j) }
    }
    for k in stride(from: end, to: 0, by: -1) { same(a.count - k, b.count - k) }
    return (lines, old.truncated || new.truncated)
  }

  private static func appendGap(_ lines: inout [Line]) {
    if let last = lines.last, last.kind != .gap { lines.append(Line(kind: .gap, text: "")) }
  }

  // MARK: Unified patches

  private static let sectionStarts = [
    "diff ", "index ", "old mode ", "new mode ", "new file mode ", "deleted file mode ", "similarity index ", "dissimilarity index ",
    "rename ", "copy ", "Binary files ",
  ]

  private static func startsSection(_ line: String) -> Bool { sectionStarts.contains(where: line.hasPrefix) }

  private static func isHeaderPair(_ rows: [String], _ index: Int) -> Bool {
    rows[index].hasPrefix("--- ") && index + 1 < rows.count && rows[index + 1].hasPrefix("+++ ")
  }

  /// Rows numbered from real `@@` ranges only: a bare anchor leaves them without.
  static func patchLines(_ text: String, headless: Bool = false) -> (lines: [Line], numbered: Bool, truncated: Bool)? {
    let source = split(text)
    let rows = source.lines
    var lines: [Line] = []
    var old: Int?
    var new: Int?
    var inHunk = headless
    var sawHunk = headless
    var numbered = true
    var index = 0
    while index < rows.count {
      let raw = rows[index]
      defer { index += 1 }
      if raw.hasPrefix("@@") {
        let ranges = raw.prefixMatch(of: /@@+ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/)
        old = ranges.flatMap { Int($0.1) }
        new = ranges.flatMap { Int($0.2) }
        appendGap(&lines)
        inHunk = true
        sawHunk = true
        continue
      }
      // "\ No newline at end of file" is a note on the line before.
      if raw.hasPrefix("\\") { continue }
      if !inHunk, isHeaderPair(rows, index) {
        index += 1
        continue
      }
      if startsSection(raw) {
        inHunk = false
        continue
      }
      guard inHunk else { continue }
      if old == nil, new == nil { numbered = false }
      if raw.hasPrefix("+") {
        lines.append(Line(kind: .added, text: String(raw.dropFirst()), new: new))
        new = new.map { $0 + 1 }
      } else if raw.hasPrefix("-") {
        lines.append(Line(kind: .removed, text: String(raw.dropFirst()), old: old))
        old = old.map { $0 + 1 }
      } else {
        lines.append(Line(kind: .context, text: raw.hasPrefix(" ") ? String(raw.dropFirst()) : raw, old: old, new: new))
        old = old.map { $0 + 1 }
        new = new.map { $0 + 1 }
      }
    }
    return sawHunk && !lines.isEmpty ? (lines, numbered, source.truncated) : nil
  }

  private struct Section {
    var rows: [String] = []
    var oldPath: String?
    var newPath: String?
    var named = false
    var hasHeaders = false
    var fromGit = false

    var change: File.Change {
      if !named { return .edited }
      if newPath == nil { return .deleted }
      if oldPath == nil { return .added }
      // Two different names without a git header may only be two folders compared.
      return oldPath != newPath && fromGit ? .renamed : .edited
    }
  }

  /// The files of a patch, or nil when it names none that can be told apart.
  static func files(patch text: String, path: String?, paths: [String]? = nil, truncated cut: Bool = false) -> [File]? {
    let count = path.flatMap { isFileCount($0) ? Int($0.prefix { $0.isNumber }) : nil }
    let given = count == nil ? path : nil
    let moved = moveMarker(text)
    let (sections, truncated) = sections(moved.body)
    // "3 files" names none of them: only a whole patch whose headers match the list says which is which.
    if let count {
      guard !cut, !truncated, paths?.count == count, sections.count == count,
        zip(sections, paths ?? []).allSatisfy({ $0.fromGit && ($0.change == .renamed ? $0.oldPath : $0.newPath ?? $0.oldPath) == $1 })
      else { return nil }
    }
    let named = sections.count { $0.newPath ?? $0.oldPath != nil }
    var files = sections.compactMap { section -> File? in
      let lines = patchLines(section.rows.joined(separator: "\n"))
      let own = section.newPath ?? section.oldPath
      if lines == nil, own == nil { return nil }
      let renamedFrom = section.change == .renamed ? section.oldPath : nil
      return File(
        path: (named <= 1 && renamedFrom == nil ? given ?? own : own ?? given) ?? "file", oldPath: renamedFrom, change: section.change,
        lines: lines?.lines ?? [], numbered: lines?.numbered ?? false, truncated: cut || truncated || lines?.truncated == true)
    }
    if let to = moved.to, files.count == 1 {
      files[0].oldPath = files[0].path
      files[0].path = to
      files[0].change = .renamed
    }
    return files.isEmpty ? nil : files
  }

  private static func sections(_ text: String) -> ([Section], truncated: Bool) {
    let source = split(text)
    let rows = source.lines
    var sections: [Section] = []
    var inHunk = false
    var index = 0
    while index < rows.count {
      let raw = rows[index]
      defer { index += 1 }
      if raw.hasPrefix("diff --git ") {
        var section = Section(named: true, fromGit: true)
        (section.oldPath, section.newPath) = gitPaths(rows, index)
        sections.append(section)
        inHunk = false
        continue
      }
      // Inside a hunk a header pair ends the file only when a hunk follows it; otherwise it is content.
      if isHeaderPair(rows, index), !inHunk || (index + 2 < rows.count && rows[index + 2].hasPrefix("@@")) {
        if sections.last?.hasHeaders ?? true { sections.append(Section()) }
        let last = sections.count - 1
        sections[last].oldPath = headerPath(rows[index])
        sections[last].newPath = headerPath(rows[index + 1])
        sections[last].named = true
        sections[last].hasHeaders = true
        inHunk = false
        index += 1
        continue
      }
      if raw.hasPrefix("@@") { inHunk = true } else if startsSection(raw) { inHunk = false }
      if sections.isEmpty { sections.append(Section()) }
      sections[sections.count - 1].rows.append(raw)
    }
    return (sections, source.truncated)
  }

  private static func headerPath(_ line: String) -> String? {
    let value = line.dropFirst(4)
    return cleaned(value.firstIndex(of: "\t").map { String(value[..<$0]) } ?? value.trimmingCharacters(in: .whitespaces))
  }

  private static func cleaned(_ value: String) -> String? {
    var path = value
    if path.count >= 2, path.hasPrefix("\""), path.hasSuffix("\"") { path = unquoted(String(path.dropFirst().dropLast())) }
    if path.isEmpty || path == "/dev/null" { return nil }
    return path.hasPrefix("a/") || path.hasPrefix("b/") ? String(path.dropFirst(2)) : path
  }

  /// Git writes a name with anything but plain ASCII in C escapes, bytes in octal.
  private static func unquoted(_ text: String) -> String {
    var bytes: [UInt8] = []
    let source = Array(text.utf8)
    var index = 0
    while index < source.count {
      guard source[index] == UInt8(ascii: "\\"), index + 1 < source.count else {
        bytes.append(source[index])
        index += 1
        continue
      }
      if index + 3 < source.count, let byte = UInt8(String(decoding: source[(index + 1)...(index + 3)], as: UTF8.self), radix: 8) {
        bytes.append(byte)
        index += 4
        continue
      }
      let escapes: [UInt8: UInt8] = [UInt8(ascii: "n"): 10, UInt8(ascii: "t"): 9, UInt8(ascii: "r"): 13]
      bytes.append(escapes[source[index + 1]] ?? source[index + 1])
      index += 2
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  private static func gitPaths(_ rows: [String], _ index: Int) -> (String?, String?) {
    let rest = String(rows[index].dropFirst("diff --git ".count))
    let following = rows[(index + 1)...].prefix(4)
    var paths: (String?, String?)
    if let from = following.first(where: { $0.hasPrefix("rename from ") }), let to = following.first(where: { $0.hasPrefix("rename to ") }) {
      paths = (String(from.dropFirst(12)), String(to.dropFirst(10)))
    } else if rest.count % 2 == 1, case let half = rest.index(rest.startIndex, offsetBy: rest.count / 2), rest[half] == " ",
      cleaned(String(rest[..<half])) == cleaned(String(rest[rest.index(after: half)...]))
    {
      // The usual case, one name twice, which stays right when the name itself holds " b/".
      let path = cleaned(String(rest[..<half]))
      paths = (path, path)
    } else if let split = rest.range(of: " \"b/") ?? rest.range(of: " b/", options: .backwards) {
      paths = (cleaned(String(rest[..<split.lowerBound])), cleaned(String(rest[rest.index(after: split.lowerBound)...])))
    } else {
      return (nil, nil)
    }
    if following.first?.hasPrefix("new file mode") == true { paths.0 = nil }
    if following.first?.hasPrefix("deleted file mode") == true { paths.1 = nil }
    return paths
  }

  private static func moveMarker(_ text: String) -> (body: String, to: String?) {
    guard let match = text.firstMatch(of: /(?:^|\n)Moved to: ([^\n]+)$/) else { return (text, nil) }
    return (String(text[..<match.range.lowerBound]), match.1.trimmingCharacters(in: .whitespaces))
  }

  // MARK: *** Begin Patch

  private static let begin = "*** Begin Patch"
  private static let endLine = "\n*** End Patch"

  private static func landed(_ output: String) -> Bool {
    let line = "Success. Updated the following files:"
    return output.hasPrefix(line) || output.contains("\nOutput:\n" + line)
  }

  private static func envelope(_ input: JSONValue, mustApply: Bool) -> String? {
    let parsed = input.normalizedToolInput
    if let text = parsed.stringValue { return applied([text], mustApply) }
    for key in ["input", "command", "cmd", "patch", "arguments", "script"] {
      let words = parsed[key]?.stringValue.map { [$0] } ?? (parsed[key]?.arrayValue ?? []).compactMap(\.stringValue)
      if let envelope = applied(words, mustApply) { return envelope }
    }
    return nil
  }

  private static func applied(_ words: [String], _ mustApply: Bool) -> String? {
    for (index, word) in words.enumerated() {
      guard let start = word.range(of: begin) else { continue }
      // Without its end, shell text after it would read as file content.
      guard let end = word.range(of: endLine, range: start.lowerBound..<word.endIndex) else { return nil }
      func applies(_ text: some StringProtocol) -> Bool { text.contains("apply_patch") || text.contains("applypatch") }
      let names = !mustApply || applies(word[..<start.lowerBound]) || applies(word[end.upperBound...])
        || words.enumerated().contains { $0.offset != index && applies($0.element) }
      return names ? String(word[start.lowerBound..<end.upperBound]) : nil
    }
    return nil
  }

  /// The first file named by a text that is itself a whole patch, as Copilot sends apply_patch.
  static func firstPatchPath(_ text: String) -> String? {
    let envelope = text.drop(while: \.isWhitespace)
    guard envelope.hasPrefix(begin), let end = envelope.range(of: endLine),
      let header = envelope[..<end.lowerBound].firstMatch(of: /\n\*\*\* (?:Add|Update|Delete) File: ([^\n]+)/)
    else { return nil }
    return header.1.trimmingCharacters(in: .whitespaces)
  }

  private static func envelopeFiles(_ envelope: String) -> [File] {
    var sections: [(kind: Substring, path: String, moved: String?, body: [String])] = []
    for raw in envelope.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
      if let header = raw.wholeMatch(of: /\*\*\* (Add|Update|Delete) File: (.+)/) {
        sections.append((header.1, header.2.trimmingCharacters(in: .whitespaces), nil, []))
      } else if let move = raw.wholeMatch(of: /\*\*\* Move to: (.+)/), !sections.isEmpty {
        sections[sections.count - 1].moved = move.1.trimmingCharacters(in: .whitespaces)
      } else if !sections.isEmpty, raw != "*** End Patch", !raw.hasPrefix("*** End of File"), !raw.hasPrefix("*** Environment ID:") {
        sections[sections.count - 1].body.append(raw)
      }
    }
    return sections.map { section in
      if section.kind != "Update" {
        let adds = section.kind == "Add"
        let body = section.body.map { $0.hasPrefix(adds ? "+" : "-") ? String($0.dropFirst()) : $0 }.joined(separator: "\n")
        let whole = whole(body, adds ? .added : .removed)
        return File(path: section.path, change: adds ? .added : .deleted, lines: whole.lines, numbered: true, truncated: whole.truncated)
      }
      let patch = patchLines(section.body.joined(separator: "\n"), headless: true)
      return File(
        path: section.moved ?? section.path, oldPath: section.moved == nil ? nil : section.path,
        change: section.moved == nil ? .edited : .renamed, lines: patch?.lines ?? [], numbered: patch?.numbered ?? false,
        truncated: patch?.truncated ?? false)
    }
  }

  // MARK: Changed words

  /// The words that differ between a removed line and the added one that replaced it, by line index and as
  /// character ranges (mobile-native-chat-diff-words.ts).
  public static func changedWords(_ lines: [Line]) -> [Int: [Range<Int>]] {
    var ranges: [Int: [Range<Int>]] = [:]
    var pairs = 0
    var index = 0
    while index < lines.count, pairs < 200 {
      guard lines[index].kind == .removed else {
        index += 1
        continue
      }
      let removed = index
      while index < lines.count, lines[index].kind == .removed { index += 1 }
      let added = index
      while index < lines.count, lines[index].kind == .added { index += 1 }
      for offset in 0..<min(added - removed, index - added) where pairs < 200 {
        pairs += 1
        let old = lines[removed + offset].text
        let new = lines[added + offset].text
        guard old.count <= 300, new.count <= 300, let changed = wordRanges(old, new) else { continue }
        ranges[removed + offset] = changed.0
        ranges[added + offset] = changed.1
      }
    }
    return ranges
  }

  private static func wordRanges(_ old: String, _ new: String) -> ([Range<Int>], [Range<Int>])? {
    func words(_ text: String) -> [Substring] {
      var out: [Substring] = []
      var start = text.startIndex
      func kind(_ c: Character) -> Int { c.isLetter || c.isNumber || c == "_" ? 0 : c.isWhitespace ? 1 : 2 }
      while start < text.endIndex {
        let first = kind(text[start])
        var end = text.index(after: start)
        if first != 2 { while end < text.endIndex, kind(text[end]) == first { end = text.index(after: end) } }
        out.append(text[start..<end])
        start = end
      }
      return out
    }
    let a = words(old)
    let b = words(new)
    let difference = b.difference(from: a)
    guard difference.count <= 48 else { return nil }
    var removed = Set<Int>()
    var inserted = Set<Int>()
    for change in difference {
      switch change {
      case .remove(let offset, _, _): removed.insert(offset)
      case .insert(let offset, _, _): inserted.insert(offset)
      }
    }
    func ranges(_ words: [Substring], _ changed: Set<Int>) -> ([Range<Int>], kept: Int) {
      var out: [Range<Int>] = []
      var at = 0
      var kept = 0
      for (index, word) in words.enumerated() {
        let end = at + word.count
        if changed.contains(index) {
          if let last = out.last, last.upperBound == at { out[out.count - 1] = last.lowerBound..<end } else { out.append(at..<end) }
        } else {
          kept += word.count
        }
        at = end
      }
      return (out, kept)
    }
    let left = ranges(a, removed)
    let right = ranges(b, inserted)
    // A line rewritten whole has nothing worth pointing at.
    guard Double(left.kept) >= 0.4 * Double(max(old.count, new.count)) else { return nil }
    return (left.0, right.0)
  }

  // MARK: A turn's changes

  /// One file a turn changed, however many edits it took (native-chat-turn-diffs.ts).
  public struct TurnFile: Sendable, Equatable {
    public var path: String
    public var added = 0
    public var removed = 0
    public var truncated = false
    /// The last edit deleted it, so there is nothing to open.
    public var deleted = false
    public var edits: [File] = []
  }

  /// Sums a turn's edits by file, in the order they were first touched. `root` makes a path the same file whether
  /// an edit spells it whole or from the workspace.
  public static func turnFiles(_ edits: [(id: String, callId: String?, files: [File])], root: String? = nil) -> [TurnFile] {
    func key(_ path: String) -> String {
      guard let root, !root.isEmpty, path.hasPrefix(root + "/") else { return path.hasPrefix("./") ? String(path.dropFirst(2)) : path }
      return String(path.dropFirst(root.count + 1))
    }
    var order: [String] = []
    var files: [String: TurnFile] = [:]
    var counted: [String: Set<String>] = [:]
    for edit in edits {
      // An ACP agent's call can be followed by the host's diff of the same file.
      let owner = companionCallId(edit.id)
      if owner == nil, let callId = edit.callId {
        counted[callId] = Set(edit.files.filter { $0.added + $0.removed > 0 }.map { key($0.path) })
      }
      for file in edit.files {
        let name = key(file.path)
        if let owner, counted[owner]?.contains(name) == true { continue }
        var entry = files[name] ?? TurnFile(path: name)
        if let old = file.oldPath.map(key), old != name, let before = files.removeValue(forKey: old) {
          entry.added += before.added
          entry.removed += before.removed
          entry.truncated = entry.truncated || before.truncated
          entry.edits = before.edits + entry.edits
          if let at = order.firstIndex(of: old) {
            if order.contains(name) { order.remove(at: at) } else { order[at] = name }
          }
        }
        if !order.contains(name) { order.append(name) }
        entry.path = name
        entry.added += file.added
        entry.removed += file.removed
        entry.truncated = entry.truncated || file.truncated
        entry.deleted = file.change == .deleted
        entry.edits.append(file)
        files[name] = entry
      }
    }
    return order.compactMap { files[$0] }
  }

  /// The call a host's diff row repeats, read from the row's id.
  public static func companionCallId(_ itemId: String) -> String? {
    // The id's last part is the item key, percent-encoded once for the key and once more for the id.
    guard itemId.hasPrefix("legacy:"), let last = itemId.split(separator: ":").last,
      let once = String(last).removingPercentEncoding, once.hasPrefix("item:p:"),
      let key = once.split(whereSeparator: { $0 == ":" || $0 == "/" }).last.flatMap({ String($0).removingPercentEncoding }),
      key.hasPrefix("diff:"), case .array(let parts)? = JSONValue.parse(String(key.dropFirst(5)))
    else { return nil }
    return parts.first?.stringValue
  }
}
