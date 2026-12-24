import Foundation

extension HostCapability {
  /// The phone may save a file while disk still holds what it read.
  public static let writeIfUnchanged = "files.mobile-write-if-unchanged.v1"
  public static let explorerMutations = "files.mobile-explorer-mutations.v1"
  public static let mutationOwnership = "files.mutation-ownership.v1"
  public static let stagedUpload = "files.upload.staged.v1"
  public static let contentSearch = "files.mobile-content-search.v1"
  public static let artifactChunks = "files.readTerminalArtifactChunk.v1"
}

/// What disk holds, as the host compares it (file-write/disk-baseline-signature.ts): two hashes over the
/// UTF-16 units, and their count.
public enum DiskSignature {
  public static func of(_ text: String) -> String {
    var a: UInt32 = 2_166_136_261
    var b: UInt32 = 84_696_351
    // 1099511627 without its high bits, as Math.imul multiplies.
    let prime = UInt32(truncatingIfNeeded: 1_099_511_627 as UInt64)
    var length = 0
    for unit in text.utf16 {
      a = (a ^ UInt32(unit)) &* 16_777_619
      b = (b ^ UInt32(unit)) &* prime
      length += 1
    }
    return "\(String(a, radix: 16))-\(String(b, radix: 16))-\(String(length, radix: 16))"
  }
}

/// The editor works in LF; a save puts the file's own ending back (mobile-file-preview-line-endings.ts).
public enum LineEndings {
  public static func editorText(_ file: String) -> String {
    file.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
  }

  public static func fileText(_ draft: String, like file: String) -> String {
    var crlf = 0
    var cr = 0
    var lf = 0
    var previous: UInt16 = 0
    for unit in file.utf16 {
      if unit == 13 {
        cr += 1
      } else if unit == 10 {
        if previous == 13 {
          crlf += 1
          cr -= 1
        } else {
          lf += 1
        }
      }
      previous = unit
    }
    if crlf > lf, crlf >= cr { return draft.replacingOccurrences(of: "\n", with: "\r\n") }
    return cr > lf && cr > crlf ? draft.replacingOccurrences(of: "\n", with: "\r") : draft
  }
}

public enum FileEditError: Error, Sendable, Equatable {
  /// The workspace's SSH connection isn't the one the write would go to.
  case ownerChanged
  /// The copy exists but its size isn't the source's.
  case copyIncomplete
  case stillThere
  case noFreeName
}

public enum FileWriteOutcome: Sendable, Equatable {
  case saved
  case changed, missing, notUTF8
}

/// A Markdown tab as the desktop's editor holds it (`markdown.readTab`), unsaved edits included.
public struct MarkdownTabDocument: Sendable, Equatable {
  public var content: String
  public var version: String
  public var isDirty: Bool
  public var isEditable: Bool
  public var truncated: Bool
  public var byteLength: Int?

  init?(_ json: JSONValue) {
    guard let content = json["content"]?.stringValue, let version = json["version"]?.stringValue else { return nil }
    self.content = content
    self.version = version
    isDirty = json["isDirty"]?.boolValue ?? false
    truncated = json["truncated"]?.boolValue ?? false
    isEditable = (json["editable"]?.boolValue ?? true) && json["readOnlyReason"]?.stringValue == nil && !truncated
    byteLength = json["byteLength"]?.intValue
  }
}

public enum FilePaths {
  /// Never listed, as on the desktop (explorer/file-tree.ts).
  public static let hiddenNames: Set = [".git", "node_modules"]

  /// The one folder a listing holds, so the two can share a row. A link is left alone: it may lead back here.
  public static func onlyFolder(in entries: [FileDirEntry], hasMore: Bool) -> String? {
    let shown = entries.filter { !hiddenNames.contains($0.name) }
    guard !hasMore, shown.count == 1, let only = shown.first, only.isDirectory, !only.isSymlink else { return nil }
    return only.name
  }

  public static func parent(_ path: String) -> String {
    path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
  }

  public static func name(_ path: String) -> String {
    path.lastIndex(of: "/").map { String(path[path.index(after: $0)...]) } ?? path
  }

  public static func child(_ parent: String, _ name: String) -> String { parent.isEmpty ? name : "\(parent)/\(name)" }

  /// The nth copy's name: `a copy.txt`, then `a copy 2.txt`; a dotfile's whole name is its stem.
  public static func copyName(_ name: String, _ copy: Int) -> String {
    let suffix = copy <= 1 ? " copy" : " copy \(copy)"
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name + suffix }
    return name[..<dot] + suffix + name[dot...]
  }
}

extension RPCError {
  public var saysExists: Bool {
    let text = message.lowercased()
    return text.contains("eexist") || text.contains("already exists")
  }

  /// The desktop's permission to read a file outside the workspace ran out.
  var isGrantFailure: Bool {
    let text = "\(code) \(message)".lowercased()
    return ["terminal_file_grant_expired", "terminal_file_grant_mismatch", "terminal_file_grant_stale"]
      .contains(where: text.contains)
  }
}

extension HostAPI {
  private static var writeTimeout: Duration { .seconds(15) }

  private func params(_ worktreeId: String, _ extra: [String: JSONValue]) -> JSONValue {
    .object(extra.merging(["worktree": .string("id:\(worktreeId)")]) { $1 })
  }

  /// Names the host a write expects, so a workspace that moved refuses it rather than writing elsewhere
  /// (mobile-file-mutation-ownership.ts).
  func fileOwnership(worktreeId: String) async throws -> [String: JSONValue] {
    let reply = try await connection.request("worktree.show", params(worktreeId, [:]), timeout: Self.writeTimeout)
    guard case .object(let worktree)? = reply["worktree"] else { throw FileEditError.ownerChanged }
    guard let owner = worktree["hostId"] else { return ["expectedExecutionHostId": "local"] }
    guard let host = owner.stringValue else { throw FileEditError.ownerChanged }
    if host == "local" || host.hasPrefix("runtime:") { return ["expectedExecutionHostId": "local"] }
    guard host.hasPrefix("ssh:"), host.count > 4 else { throw FileEditError.ownerChanged }
    let encoded = String(host.dropFirst(4))
    let target = encoded.removingPercentEncoding ?? encoded
    let state = try await connection.request(
      "ssh.getState", ["targetId": .string(target)], timeout: Self.writeTimeout)["state"]
    guard state?["targetId"]?.stringValue == target, let generation = state?["connectionGeneration"], generation.doubleValue != nil
    else { throw FileEditError.ownerChanged }
    return [
      "expectedExecutionHostId": .string(host), "expectedSshTargetId": .string(target),
      "expectedSshConnectionGeneration": generation,
    ]
  }

  /// Writes `content` only while disk still holds `baseline`; `allowMissing` also recreates a deleted file.
  public func writeFileIfUnchanged(
    worktreeId: String, path: String, content: String, baseline: String, allowMissing: Bool = false
  ) async throws -> FileWriteOutcome {
    var condition: [String: JSONValue] = [
      "expectedSignature": .string(DiskSignature.of(baseline)), "requireLosslessUtf8": true,
    ]
    if allowMissing { condition["allowMissing"] = true }
    let reply = try await connection.request(
      "files.writeIfUnchanged",
      params(
        worktreeId,
        [
          "expectedExecutionHostId": "local", "relativePath": .string(path), "content": .string(content),
          "diskPrecondition": .object(condition),
        ]))
    guard reply["ok"]?.boolValue == false else { return .saved }
    switch reply["diskConflict"]?.stringValue {
    case "missing": return .missing
    case "not-utf8": return .notUTF8
    default: return .changed
    }
  }

  /// Saves a granted file outside the workspace. Its call takes no precondition, so the file is read again first;
  /// false when it changed since `baseline`.
  public func writeArtifact(worktreeId: String, grant: ResolvedPath.Grant, content: String, baseline: String) async throws -> Bool {
    let now = try await readFilePreview(worktreeId: worktreeId, path: grant.absolutePath, asImage: false, artifact: grant)
    guard case .text(baseline, truncated: false, _) = now else { return false }
    _ = try await withGrant(worktreeId: worktreeId, grant) { grant in
      try await connection.request(
        "files.writeTerminalArtifact",
        params(
          worktreeId,
          ["absolutePath": .string(grant.absolutePath), "grantId": .string(grant.grantId), "content": .string(content)]))
    }
    return true
  }

  /// Runs a granted read, asking for the grant again once when the host has let it lapse.
  func withGrant<T: Sendable>(
    worktreeId: String, _ grant: ResolvedPath.Grant, _ body: (ResolvedPath.Grant) async throws -> T
  ) async throws -> T {
    do {
      return try await body(grant)
    } catch let error as RPCError where error.isGrantFailure {
      guard
        case .absolute(let fresh)? = try? await resolvePath(
          worktreeId: worktreeId, pathText: grant.pathText, chat: grant.chat.map { ($0.tabId, $0.sessionId) }),
        fresh.absolutePath == grant.absolutePath
      else { throw error }
      return try await body(fresh)
    }
  }

  // MARK: Explorer writes (mobile-file-explorer-mutations.ts)

  func pathsExist(worktreeId: String, _ paths: [String]) async throws -> [Bool] {
    let reply = try await connection.request(
      "files.pathsExist", params(worktreeId, ["relativePaths": .array(paths.map { .string($0) })]), timeout: Self.writeTimeout)
    let answers = (reply.arrayValue ?? []).map { $0["exists"]?.boolValue }
    guard answers.count == paths.count, !answers.contains(nil) else {
      throw RPCError(code: "invalid_response", message: "Invalid path existence response", data: nil)
    }
    return answers.compactMap { $0 }
  }

  private func write(_ method: String, worktreeId: String, _ extra: [String: JSONValue], timeout: Duration = writeTimeout) async throws {
    let owner = try await fileOwnership(worktreeId: worktreeId)
    _ = try await connection.request(method, params(worktreeId, extra.merging(owner) { $1 }), timeout: timeout)
  }

  /// Sends a write; when its answer is lost, `settle` finds out what happened.
  private func settling(_ send: () async throws -> Void, _ settle: () async throws -> Void) async throws {
    do {
      try await send()
    } catch let error as ConnectionError where error.leavesOutcomeUnknown {
      try await settle()
    }
  }

  public func createEntry(worktreeId: String, path: String, isDirectory: Bool) async throws {
    let send = {
      try await write(
        isDirectory ? "files.createDir" : "files.createFile", worktreeId: worktreeId, ["relativePath": .string(path)])
    }
    // A create never overwrites, so one that didn't land can go out again.
    try await settling(send) { if try await !pathsExist(worktreeId: worktreeId, [path])[0] { try await send() } }
  }

  public func renameEntry(worktreeId: String, from: String, to: String) async throws {
    let send = {
      try await write("files.rename", worktreeId: worktreeId, ["oldRelativePath": .string(from), "newRelativePath": .string(to)])
    }
    try await settling(send) {
      let exist = try await pathsExist(worktreeId: worktreeId, [from, to])
      if exist[0] || !exist[1] { try await send() }
    }
  }

  private func copyFile(worktreeId: String, from: String, to: String) async throws {
    let send = {
      try await write(
        "files.copy", worktreeId: worktreeId, ["sourceRelativePath": .string(from), "destinationRelativePath": .string(to)])
    }
    try await settling(send) {
      guard try await pathsExist(worktreeId: worktreeId, [to])[0] else { return try await send() }
      // The host copies in place, so a copy cut off is there but short.
      let source = try await statFile(worktreeId: worktreeId, path: from)
      let copy = try await statFile(worktreeId: worktreeId, path: to)
      if source.size != copy.size { throw FileEditError.copyIncomplete }
    }
  }

  /// Never sent again: something new at the path since would go without the user's say.
  public func deleteEntry(worktreeId: String, path: String, isDirectory: Bool) async throws {
    try await settling {
      try await write(
        "files.delete", worktreeId: worktreeId, ["relativePath": .string(path), "recursive": .bool(isDirectory)],
        timeout: .seconds(300))
    } _: {
      if try await pathsExist(worktreeId: worktreeId, [path])[0] { throw FileEditError.stillThere }
    }
  }

  /// Hands `use` the free copy names for `name` in turn, ten checked at a time, until one isn't taken meanwhile.
  func withFreeCopyName<T: Sendable>(
    worktreeId: String, folder: String, name: String, _ use: @Sendable (String) async throws -> T
  ) async throws -> T {
    for first in stride(from: 1, through: 91, by: 10) {
      let names = (first..<first + 10).map { FilePaths.child(folder, FilePaths.copyName(name, $0)) }
      let taken = try await pathsExist(worktreeId: worktreeId, names)
      for (path, isTaken) in zip(names, taken) where !isTaken {
        do {
          return try await use(path)
        } catch let error as RPCError where error.saysExists {
          continue
        }
      }
    }
    throw FileEditError.noFreeName
  }

  /// Copies a file beside itself; answers the copy's path.
  @discardableResult
  public func duplicateFile(worktreeId: String, path: String) async throws -> String {
    try await withFreeCopyName(worktreeId: worktreeId, folder: FilePaths.parent(path), name: FilePaths.name(path)) { copy in
      try await copyFile(worktreeId: worktreeId, from: path, to: copy)
      return copy
    }
  }

  // MARK: Session tabs

  /// Nil when the desktop has no window to read the tab from: the file on disk is all there is then.
  public func readMarkdownTab(worktreeId: String, tabId: String) async throws -> MarkdownTabDocument? {
    do {
      return MarkdownTabDocument(
        try await connection.request("markdown.readTab", params(worktreeId, ["tabId": .string(tabId)])))
    } catch let error as RPCError
      where error.isUnsupportedMethod || "\(error.code) \(error.message)".contains("renderer_unavailable")
    {
      return nil
    }
  }

  public func saveMarkdownTab(worktreeId: String, tabId: String, version: String, content: String) async throws
    -> MarkdownTabDocument
  {
    let reply = try await connection.request(
      "markdown.saveTab",
      params(worktreeId, ["tabId": .string(tabId), "baseVersion": .string(version), "content": .string(content)]))
    guard let document = MarkdownTabDocument(reply) else {
      throw RPCError(code: "invalid_response", message: "Invalid Markdown tab reply", data: nil)
    }
    return document
  }

  /// Opens a workspace file as a tab of the session.
  public func openFileTab(worktreeId: String, path: String) async throws {
    _ = try await connection.request("files.open", params(worktreeId, ["relativePath": .string(path)]))
  }

  /// An image a Markdown file links on the web, fetched by the desktop.
  public func remoteImage(_ url: String) async throws -> Data? {
    let reply = try await connection.request("linkPreview.image", ["url": .string(url)])
    guard let uri = reply["dataUri"]?.stringValue, uri.hasPrefix("data:image/"), let comma = uri.firstIndex(of: ",")
    else { return nil }
    return Data(base64Encoded: String(uri[uri.index(after: comma)...]))
  }

  /// Which of `paths` git ignores; empty on hosts that don't answer.
  public func checkIgnored(worktreeId: String, paths: [String]) async throws -> Set<String> {
    var ignored = Set<String>()
    for start in stride(from: 0, to: paths.count, by: 2000) {
      let slice = paths[start..<min(start + 2000, paths.count)]
      let reply = try await connection.request(
        "git.checkIgnored", params(worktreeId, ["paths": .array(slice.map { .string($0) })]))
      for path in reply.arrayValue ?? [] {
        if let path = path.stringValue { ignored.insert(path.hasSuffix("/") ? String(path.dropLast()) : path) }
      }
    }
    return ignored
  }
}

/// Git's status for the explorer's rows: a folder shows its children's strongest (git-path-decoration.ts).
public struct FileDecorations: Sendable, Equatable {
  private var files: [String: String] = [:]
  private var folders: [String: String] = [:]
  private static let priority = ["deleted": 5, "modified": 4, "added": 3, "untracked": 3, "renamed": 2, "copied": 1]

  public init(_ entries: [GitStatusEntry] = []) {
    func raise(_ map: inout [String: String], _ path: String, _ status: String) {
      if let current = map[path], (Self.priority[current] ?? 0) >= (Self.priority[status] ?? 0) { return }
      map[path] = status
    }
    for entry in entries {
      raise(&files, entry.path, entry.status)
      guard entry.status != "deleted" else { continue }
      var folder = FilePaths.parent(entry.path)
      while !folder.isEmpty {
        raise(&folders, folder, entry.status)
        folder = FilePaths.parent(folder)
      }
    }
  }

  /// Git composes names; macOS lists them as stored.
  public func status(_ path: String, isDirectory: Bool) -> String? {
    let map = isDirectory ? folders : files
    return map[path] ?? map[path.precomposedStringWithCanonicalMapping]
  }
}
