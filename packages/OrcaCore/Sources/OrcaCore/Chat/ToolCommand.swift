import Foundation

/// How a shell command reads in one row: what it runs, without the setup in front of it
/// (native-chat-command-row.ts, native-chat-tool-preview-prefix.ts).
enum ToolCommand {
  static let previewLimit = 80
  private static let rowLimit = 400
  private static let tidiedLimit = 4000

  static func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
    // The patterns are literals of this file.
    try! NSRegularExpression(pattern: pattern, options: options)
  }

  static func firstMatch(_ regex: NSRegularExpression, in text: String) -> NSTextCheckingResult? {
    regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
  }

  static func collapse(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  static func ellipsize(_ text: String, _ limit: Int) -> String {
    text.count <= limit ? text : text.prefix(limit - 1) + "…"
  }

  static func preview(_ text: String) -> String { ellipsize(collapse(String(text.prefix(2000))), previewLimit) }

  /// Cut at a word, when one ends past half the room.
  static func clipAtWord(_ text: String, _ limit: Int = previewLimit) -> String {
    let line = collapse(String(text.prefix(limit * 8)))
    guard line.count > limit else { return line }
    var room = String(line.prefix(limit - 1))
    let next = line[line.index(line.startIndex, offsetBy: limit - 1)]
    if next != " ", let space = room.lastIndex(of: " "), room.distance(from: room.startIndex, to: space) > room.count / 2 {
      room = String(room[..<space])
    }
    while let last = room.last, last.isWhitespace || ",;:–—-".contains(last) { room.removeLast() }
    return room + "…"
  }

  // MARK: Wrappers

  private static let loginShell = regex(#"^\s*(?:[^'"]*[\\/])?(?:ba|z|k|da|fi)?sh(?:\.exe)?\s+-[a-zA-Z]*c\s+(?=['"])"#)
  private static let powerShell = regex(
    #"^[ \t]*(?:"([^"\r\n]+)"|'([^'\r\n]+)'|([^\s"'|;&<>]+))[ \t]+(?:-(?:NoLogo|NoProfile|NonInteractive)[ \t]+)*-(?:Command|c)[ \t]+"#,
    .caseInsensitive)

  /// `bash -lc '…'` as what it runs, when the rest is one quoted word.
  static func unwrapLoginShell(_ command: String) -> String {
    guard let match = firstMatch(loginShell, in: command), let end = Range(match.range, in: command)?.upperBound,
      let words = shellWords(command[end...].trimmingSuffix(while: \.isWhitespace)), words.count == 1
    else { return command }
    return words[0]
  }

  private static func unwrapPowerShell(_ command: String) -> String {
    guard let match = firstMatch(powerShell, in: command), let end = Range(match.range, in: command)?.upperBound else { return command }
    let program = (1...3).lazy.compactMap { Range(match.range(at: $0), in: command) }.first.map { command[$0].lowercased() } ?? ""
    let name = program.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
    guard ["pwsh", "powershell", "pwsh.exe", "powershell.exe"].contains(name) else { return command }
    let script = command[end...].trimmingSuffix(while: \.isWhitespace)
    // A bare Windows path uses backslashes as separators, not escapes.
    if let first = script.first, first != "'", first != "\"", script.contains("\\") { return command }
    guard let words = shellWords(script), words.count == 1, !words[0].allSatisfy(\.isWhitespace), !words[0].hasPrefix("-") else {
      return command
    }
    return words[0]
  }

  /// The words of a POSIX-quoted argv; nil for text that is more than one, such as a pipeline.
  static func shellWords(_ text: Substring) -> [String]? {
    var words: [String] = []
    var word: String?
    var index = text.startIndex
    func after(_ i: Substring.Index) -> Substring.Index { text.index(after: i) }
    while index < text.endIndex {
      let char = text[index]
      if char == " " || char == "\t" {
        if let done = word { words.append(done) }
        word = nil
        index = after(index)
        continue
      }
      var current = word ?? ""
      if char == "'" {
        guard let end = text[after(index)...].firstIndex(of: "'") else { return nil }
        current += text[after(index)..<end]
        index = after(end)
      } else if char == "\"" {
        index = after(index)
        while true {
          guard index < text.endIndex else { return nil }
          let inner = text[index]
          if inner == "\"" {
            index = after(index)
            break
          }
          if inner == "\\", after(index) < text.endIndex, "$`\"\\\n".contains(text[after(index)]) {
            let escaped = text[after(index)]
            if escaped != "\n" { current.append(escaped) }
            index = text.index(index, offsetBy: 2)
          } else {
            current.append(inner)
            index = after(index)
          }
        }
      } else if char == "\\", after(index) < text.endIndex {
        let escaped = text[after(index)]
        if escaped != "\n" { current.append(escaped) }
        index = text.index(index, offsetBy: 2)
      } else if char.isASCII && (char.isLetter || char.isNumber) || "_@%+=:,./]-".contains(char) {
        current.append(char)
        index = after(index)
      } else {
        return nil
      }
      word = current
    }
    if let word { words.append(word) }
    return words
  }

  // MARK: Row text

  private static let leadingCD: NSRegularExpression = {
    let quoted = #""(?:[^"\\]|\\\\|\\"(?!\s*(?:&&|;))|\\(?!["\\]))*\\?""#
    let path = #"(?:[^\s;&|\\"']|"[^"]*"|'[^']*'|\\\S|\\ (?![\s;&|]))+(?:\\(?=\s|(?:;|&&)\s))?"#
    return regex(#"^\s*cd[ \t]+(?:"# + quoted + "|" + path + #")\s*(?:&&|;|\n)\s*"#)
  }()
  private static let setupLine = regex(
    #"^(?:#.*(?:\r?\n|$)|set(?:[ \t]+[-+]\w+(?:[ \t]+[a-z]+)?)+[ \t\r]*(?:&&|;|\n)|\\\r?\n)\s*"#)
  private static let runsCode = regex(##"[`<>]|\$\(|^(?:[^"']|"[^"]*"|'[^']*')*\("##)
  private static let continuation = regex(#"[ \t]\\\r?\n[ \t]*"#)

  /// A script cut to its first real line: plain `cd`s, comments and `set` lines go, and "…" stands for later lines.
  static func firstRealLine(_ script: String) -> String {
    let whole = script.trimmingCharacters(in: .whitespacesAndNewlines)
    var text = whole
    while !text.isEmpty {
      var skip: Range<String.Index>?
      if let cd = firstMatch(leadingCD, in: text).flatMap({ Range($0.range, in: text) }), firstMatch(runsCode, in: String(text[cd])) == nil {
        skip = cd
      } else {
        skip = firstMatch(setupLine, in: text).flatMap { Range($0.range, in: text) }
      }
      guard let skip, !skip.isEmpty else { break }
      text = String(text[skip.upperBound...])
    }
    let source = text.isEmpty ? whole : text
    let joined = continuation.stringByReplacingMatches(in: source, range: NSRange(source.startIndex..., in: source), withTemplate: " ")
    let lines = joined.split(separator: "\n", omittingEmptySubsequences: false)
    guard lines.count > 1 else { return joined }
    return lines[0].trimmingCharacters(in: .whitespaces) + " …"
  }

  struct Row {
    var text: String
    /// `text` is the agent's description, not the command.
    var described: Bool
    var command: String
    /// The command as written, for the row to open to; nil when the row says all of a short one.
    var detail: String?
  }

  static func row(tool: String, input: JSONValue) -> Row? {
    guard let command = fullCommand(input) else { return nil }
    let written = plainCommand(input)
    let detail = written?.trimmingCharacters(in: .whitespacesAndNewlines) == command ? written! : command
    if let description = description(input) {
      return Row(text: ellipsize(collapse(description), rowLimit), described: true, command: command, detail: detail)
    }
    let script = tool == "shell" ? unwrapPowerShell(command) : command
    let text = ellipsize(collapse(firstRealLine(String(script.prefix(tidiedLimit)))), rowLimit)
    return Row(text: text, described: false, command: command, detail: text == command && text.count <= previewLimit ? nil : detail)
  }

  // MARK: Input fields

  static func field(_ input: JSONValue, _ key: String) -> String? {
    if let raw = input.stringValue, input.normalizedToolInput.stringValue != nil { return key == "command" ? raw : nil }
    let value = input.normalizedToolInput[key]
    if let text = value?.stringValue { return text }
    guard key == "command" || key == "cmd", let parts = value?.arrayValue else { return nil }
    let words = parts.compactMap(\.stringValue)
    return words.count == parts.count ? words.joined(separator: " ") : nil
  }

  private static func written(_ input: JSONValue) -> String? {
    field(input, "command").flatMap { $0.isEmpty ? nil : $0 } ?? field(input, "cmd")
  }

  static func fullCommand(_ input: JSONValue) -> String? {
    guard let command = written(input), !command.allSatisfy(\.isWhitespace) else { return nil }
    return unwrapLoginShell(command).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// The command as written when it is a string, not argv.
  static func plainCommand(_ input: JSONValue) -> String? {
    let input = input.normalizedToolInput
    if let text = input.stringValue { return text }
    let command = input["command"].flatMap { $0.isNull ? nil : $0 } ?? input["cmd"]
    return command?.stringValue
  }

  /// The agent's own words for a command; nil when there are none or they only repeat it.
  private static func description(_ input: JSONValue) -> String? {
    let description = collapse(field(input, "description") ?? "")
    let words = description.trimmingCharacters(in: CharacterSet(charactersIn: "`")).trimmingCharacters(in: .whitespaces)
    guard !words.isEmpty, words != collapse(written(input) ?? ""), words != collapse(fullCommand(input) ?? "") else { return nil }
    return description
  }

  /// The highlighter's name for the shell a command ran in; nil when the call doesn't say.
  static func language(tool: String, input: JSONValue) -> String? {
    switch tool.trimmingCharacters(in: .whitespaces).lowercased() {
    case "bash": return "bash"
    case "powershell": return "powershell"
    default: break
    }
    guard let first = written(input)?.split(whereSeparator: \.isWhitespace).first else { return nil }
    let program = first.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")).split { $0 == "/" || $0 == "\\" }.last?.lowercased()
    switch program?.replacingOccurrences(of: ".exe", with: "") {
    case "bash", "sh", "zsh", "dash", "ksh", "wsl", "fish": return "bash"
    case "pwsh", "powershell": return "powershell"
    default: return nil
    }
  }

  private static let orcaBrowser = regex(
    #"(?:^|[\s;&|(])orca(?:-dev)?\s+(?:browser|extension (?:list|reload)|snapshot|screenshot|goto|back|reload|forward|eval|scroll|pdf|full-screenshot|click|dblclick|fill|type|select|check|uncheck|focus|clear|select-all|keypress|hover|drag|upload|scrollintoview|get|is|inserttext|mouse|find|download|highlight|open-url|tab|cookie|intercept|capture|console|network|viewport|geolocation|exec)(?=\s|$)"#)

  /// The command drives Orca's own browser through its CLI.
  static func usesOrcaBrowser(_ input: JSONValue) -> Bool {
    guard let command = fullCommand(input), command.contains("orca") else { return false }
    return firstMatch(orcaBrowser, in: command) != nil
  }
}

extension JSONValue {
  /// Codex sends some arguments as JSON text; prose stays text.
  var normalizedToolInput: JSONValue {
    guard let text = stringValue, let first = text.first(where: { !$0.isWhitespace }), first == "{" || first == "[",
      let parsed = JSONValue.parse(text), parsed.objectValue != nil || parsed.arrayValue != nil
    else { return self }
    return parsed
  }
}

private extension Substring {
  func trimmingSuffix(while predicate: (Character) -> Bool) -> Substring {
    var end = endIndex
    while end > startIndex, predicate(self[index(before: end)]) { end = index(before: end) }
    return self[..<end]
  }
}
