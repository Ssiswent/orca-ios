import Foundation

/// A file as someone writes it in a chat: a path, with the line it means after `:12:5` or `#L12C5`.
public struct ChatPathReference: Sendable, Equatable {
  public var path: String
  public var line: Int?
  public var column: Int?

  public init(path: String, line: Int? = nil, column: Int? = nil) {
    self.path = path
    self.line = line
    self.column = column
  }

  public init(_ text: String) {
    let ns = text as NSString
    let whole = NSRange(location: 0, length: ns.length)
    if let match = Self.location.firstMatch(in: text, range: whole) {
      let number = { (group: Int) -> Int? in
        match.range(at: group).location == NSNotFound ? nil : Int(ns.substring(with: match.range(at: group)))
      }
      self.init(path: ns.substring(with: match.range(at: 1)), line: number(2) ?? number(4), column: number(3) ?? number(5))
    } else {
      self.init(path: text)
    }
  }

  /// `src/a.ts:12:5`, `src/a.ts:12-20`, `src/a.ts#L12C5`, `src/a.ts#L12-L20`.
  private static let location = try! NSRegularExpression(
    pattern: #"^(.+?)(?::([1-9]\d*)(?::([1-9]\d*))?(?:-\d+)?|#L([1-9]\d*)(?:C([1-9]\d*))?(?:-L?\d+(?:C\d+)?)?)$"#)

  /// Written so `init(_:)` reads it back.
  public var text: String {
    path + (line.map { ":\($0)" } ?? "") + (line != nil ? column.map { ":\($0)" } ?? "" : "")
  }

  /// A destination someone wrote for a Markdown link that is a file, not an address.
  public static func destination(_ target: String) -> ChatPathReference? {
    var text = target
    if text.lowercased().hasPrefix("file://") {
      text = String(text.dropFirst("file://".count))
      if text.hasPrefix("localhost/") { text = String(text.dropFirst("localhost".count)) }
      // file:///C:/x names C:/x.
      if text.range(of: #"^/[A-Za-z]:[\\/]"#, options: .regularExpression) != nil { text = String(text.dropFirst()) }
    } else if text.range(of: #"^[A-Za-z][A-Za-z0-9+-]*:|^[A-Za-z][A-Za-z0-9+.-]*://"#, options: .regularExpression) != nil,
      text.range(of: #"^[A-Za-z]:[\\/]"#, options: .regularExpression) == nil
    {
      return nil
    }
    guard !text.isEmpty, !text.hasPrefix("#"), !text.hasPrefix("//") else { return nil }
    return ChatPathReference(text.removingPercentEncoding ?? text)
  }

  /// Whether it is written as a file is, for a path nobody can check.
  public var looksLikeFile: Bool {
    guard !path.contains("("), path.contains("/") || path.hasPrefix("~") else { return false }
    return path.range(of: #"\.[A-Za-z][A-Za-z0-9]{0,9}$"#, options: .regularExpression) != nil && !path.contains(" ")
  }
}

/// What a written path needs before it is a link.
public enum ChatPathLookup: Sendable, Equatable {
  case linked, plain
  /// Only when the host has this file, a path inside the workspace.
  case ask(String)

  /// `base` is the folder relative paths start from, `root` the workspace the host checks in.
  public init(_ reference: ChatPathReference, root: String?, base: String? = nil, hostChecks: Bool = true) {
    let path = reference.path
    let guess: ChatPathLookup = reference.looksLikeFile ? .linked : .plain
    guard let root, !path.hasPrefix("~") else {
      self = guess
      return
    }
    let windows = root.range(of: #"^[A-Za-z]:|^\\\\"#, options: .regularExpression) != nil
    let slashed = { (text: String) in windows ? text.replacingOccurrences(of: "\\", with: "/") : text }
    let absolute = path.hasPrefix("/") || windows && slashed(path).range(of: #"^[A-Za-z]:/|^//"#, options: .regularExpression) != nil
    let full = Self.parts(absolute ? slashed(path) : slashed(base ?? root) + "/" + slashed(path))
    let home = Self.parts(slashed(root))
    let same = { (a: String, b: String) in windows ? a.lowercased() == b.lowercased() : a == b }
    guard let full, let home, full.count >= home.count, zip(full, home).allSatisfy(same) else {
      self = guess
      return
    }
    if full.count == home.count {
      self = .linked
    } else if path.hasSuffix("/") || windows && path.hasSuffix("\\") {
      self = .plain
    } else {
      self = hostChecks ? .ask(full.dropFirst(home.count).joined(separator: "/")) : guess
    }
  }

  /// The folders of a path with `.` and `..` worked out; nil when it climbs past the top.
  private static func parts(_ path: String) -> [String]? {
    var parts: [String] = []
    for part in path.split(separator: "/") where part != "." {
      if part != ".." {
        parts.append(String(part))
      } else if parts.popLast() == nil {
        return nil
      }
    }
    return parts
  }
}

/// Finds what an answer's Markdown names, files and GitHub issues, and writes them as links.
public enum ChatLinkText {
  /// The link target of a file: this scheme, then the path percent-encoded.
  public static let pathScheme = "orca-path:"

  /// `exists` says whether a path is a file; asked about every candidate. `rootName` is the workspace folder's
  /// name: agents write `<folder>/<file>` too. `repo` is what a bare `#123` belongs to.
  public static func linking(
    _ markdown: String, repo: GitHubOwnerRepo? = nil, rootName: String? = nil, exists: (ChatPathReference) -> Bool
  ) -> String {
    guard markdown.contains("`") || markdown.contains("/") || markdown.contains("#") else { return markdown }
    func find(_ reference: ChatPathReference) -> ChatPathReference? {
      if exists(reference) { return reference }
      guard let rootName, reference.path.hasPrefix(rootName + "/") else { return nil }
      let inner = ChatPathReference(
        path: String(reference.path.dropFirst(rootName.count + 1)), line: reference.line, column: reference.column)
      return !inner.path.isEmpty && !inner.path.hasPrefix("/") && exists(inner) ? inner : nil
    }
    var fence: String?
    return markdown.split(separator: "\n", omittingEmptySubsequences: false).map { line in
      let bare = line.drop { $0 == " " || $0 == "\t" || $0 == ">" }
      if let mark = ["```", "~~~"].first(where: bare.hasPrefix) {
        if fence == nil {
          fence = mark
        } else if fence == mark {
          fence = nil
        }
        return String(line)
      }
      // A reference's definition holds an address, not words.
      guard fence == nil, bare.range(of: #"^\[[^\]]+\]:"#, options: .regularExpression) == nil else { return String(line) }
      return linkingLine(String(line), repo: repo, find: find)
    }.joined(separator: "\n")
  }

  /// What a line holds that isn't plain words: code, links and pictures, addresses, HTML.
  private static let marked = try! NSRegularExpression(
    pattern: #"(`+)(?!`)(.+?)(?<!`)\1(?!`)|!?\[(?:[^\[\]]|\[[^\[\]]*\])*\](?:\((?:[^()\s]|\([^()]*\)|\s)*\)|\[[^\]]*\])|<[^>\s][^>]*>|\b[A-Za-z][A-Za-z0-9+.-]*://\S+|\$[^$\n]+\$"#)

  private static func linkingLine(_ line: String, repo: GitHubOwnerRepo?, find: (ChatPathReference) -> ChatPathReference?) -> String {
    let ns = line as NSString
    var out = ""
    var end = 0
    for match in marked.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
      out += linkingWords(ns.substring(with: NSRange(location: end, length: match.range.location - end)), repo: repo, find: find)
      let whole = ns.substring(with: match.range)
      if match.range(at: 2).location != NSNotFound, let target = codeTarget(ns.substring(with: match.range(at: 2)), find: find) {
        out += link(whole, target)
      } else {
        out += whole
      }
      end = NSMaxRange(match.range)
    }
    return out + linkingWords(ns.substring(from: end), repo: repo, find: find)
  }

  private static func link(_ label: String, _ target: ChatPathReference) -> String {
    // Parentheses would end the destination.
    let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "()"))
    return "[\(label)](\(pathScheme)\(target.text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""))"
  }

  /// Code that is a file and nothing else.
  private static func codeTarget(_ code: String, find: (ChatPathReference) -> ChatPathReference?) -> ChatPathReference? {
    let text = code.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty, text.count <= 1000, !text.contains("://"),
      text.rangeOfCharacter(from: CharacterSet(charactersIn: "*?<>|\"`$={};")) == nil
    else { return nil }
    let reference = ChatPathReference(text)
    let path = reference.path
    let hasExtension = path.range(of: #"\.\p{L}[\p{L}\p{N}_+-]*$"#, options: .regularExpression) != nil
    if path.contains("/") || path.contains("\\") {
      let rooted = path.range(of: #"^(?:~?[\\/]|\.\.?[\\/]|[A-Za-z]:[\\/])"#, options: .regularExpression) != nil
      guard rooted || hasExtension || reference.line != nil else { return nil }
      // A command that takes a file is not that file.
      if path.contains(" "), !rooted, path.range(of: #"^[a-z]+ [-./~]|^[a-z]+ \w+ "#, options: .regularExpression) != nil { return nil }
      return find(reference)
    }
    // One bare word: a file at the top (Makefile, README.md); a version or a method name is not one.
    guard !path.contains(" "), !path.contains("("), !path.hasPrefix("-"), !path.hasPrefix("@"), !path.hasPrefix("#"),
      !path.contains(".") || hasExtension || path.hasPrefix(".")
    else { return nil }
    return find(reference)
  }

  private static let wordPath = try! NSRegularExpression(
    pattern: #"(?<![^\s(\[{'",;=：，。、（「“])(?:~/|\.{1,2}/|/|[A-Za-z]:[\\/])?(?:[\p{L}\p{N}_.@+-]+[\\/])+[\p{L}\p{N}_.@+-]*\.[A-Za-z0-9][A-Za-z0-9_+-]*(?::[1-9]\d*(?::[1-9]\d*)?|#L[1-9]\d*(?:C\d+)?(?:-L?\d+)?)?(?=$|[\s)\]}>'",;:.!?。！？，、；：）」”—])"#)
  private static let issue = try! NSRegularExpression(
    pattern: #"(?<![A-Za-z0-9_./#&-])(?:([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+))?#([1-9][0-9]*)\b(?!#|\.+[A-Za-z0-9_#]|/[0-9])"#)

  private static func linkingWords(_ text: String, repo: GitHubOwnerRepo?, find: (ChatPathReference) -> ChatPathReference?) -> String {
    guard text.contains("/") || text.contains("#") else { return text }
    let ns = text as NSString
    let whole = NSRange(location: 0, length: ns.length)
    var links: [(range: NSRange, text: String)] = []
    if text.contains("/") {
      for match in wordPath.matches(in: text, range: whole) {
        let written = ns.substring(with: match.range)
        if let target = find(ChatPathReference(written)) { links.append((match.range, link(written, target))) }
      }
    }
    if text.contains("#") {
      for match in issue.matches(in: text, range: whole) where !links.contains(where: { NSIntersectionRange($0.range, match.range).length > 0 }) {
        let named = match.range(at: 1).location != NSNotFound
        guard let owner = named ? ns.substring(with: match.range(at: 1)) : repo?.owner,
          let name = named ? ns.substring(with: match.range(at: 2)) : repo?.repo
        else { continue }
        let number = ns.substring(with: match.range(at: 3))
        links.append((match.range, "[\(ns.substring(with: match.range))](https://github.com/\(owner)/\(name)/issues/\(number))"))
      }
    }
    guard !links.isEmpty else { return text }
    var out = text
    for link in links.sorted(by: { $0.range.location > $1.range.location }) {
      if let range = Range(link.range, in: out) { out.replaceSubrange(range, with: link.text) }
    }
    return out
  }
}
