import Foundation

/// One row of a workspace folder (`files.readDir`).
public struct FileDirEntry: Sendable, Equatable, Hashable {
  public var name: String
  public var isDirectory: Bool
  public var isSymlink: Bool

  public init(name: String, isDirectory: Bool, isSymlink: Bool = false) {
    self.name = name
    self.isDirectory = isDirectory
    self.isSymlink = isSymlink
  }

  init?(_ json: JSONValue) {
    guard let name = json["name"]?.stringValue, let isDirectory = json["isDirectory"]?.boolValue else { return nil }
    self.init(name: name, isDirectory: isDirectory, isSymlink: json["isSymlink"]?.boolValue ?? false)
  }

  /// Folders first, then names in natural order, as desktop sorts them (shared/file-listing/file-name-sort.ts).
  public static func precedes(_ a: FileDirEntry, _ b: FileDirEntry) -> Bool {
    if a.isDirectory != b.isDirectory { return a.isDirectory }
    return a.name.localizedStandardCompare(b.name) == .orderedAscending
  }
}

/// One page of a folder. `hasMore` pages on with the last row as the cursor.
public struct FileDirPage: Sendable, Equatable {
  public var entries: [FileDirEntry]
  public var total: Int
  public var hasMore: Bool
}

/// A whole-tree listing from hosts older than `files.readDir` (`files.list`, capped by the host).
public struct FileListing: Sendable, Equatable {
  public var paths: [String]
  public var truncated: Bool

  /// The rows directly inside `folder` ("" is the root), derived from the flat path list.
  public func entries(in folder: String) -> [FileDirEntry] {
    let prefix = folder.isEmpty ? "" : folder + "/"
    var folders = Set<String>()
    var files: [FileDirEntry] = []
    for path in paths where path.hasPrefix(prefix) {
      let rest = path.dropFirst(prefix.count)
      guard !rest.isEmpty else { continue }
      if let slash = rest.firstIndex(of: "/") {
        folders.insert(String(rest[..<slash]))
      } else {
        files.append(FileDirEntry(name: String(rest), isDirectory: false))
      }
    }
    return (folders.map { FileDirEntry(name: $0, isDirectory: true) } + files).sorted(by: FileDirEntry.precedes)
  }
}

/// `files.read` / `files.readPreview`: what a file preview shows.
public enum FilePreviewContent: Sendable, Equatable {
  case text(String, truncated: Bool, byteLength: Int?)
  case image(Data, mimeType: String)
  /// The host read it as binary, so the phone can only share it.
  case binary
}

/// What `resolvePath` found.
public enum ResolvedPath: Sendable, Equatable {
  /// Outside every workspace: readable through the terminal-artifact calls with this grant.
  public struct Grant: Sendable, Equatable {
    /// The chat it was named in, which the desktop resolves it by.
    public struct Chat: Sendable, Equatable {
      var tabId: String
      var sessionId: String
    }

    public var absolutePath: String
    public var grantId: String
    public var readOnly = false
    /// As it was asked for, to ask again when the grant lapses.
    var pathText = ""
    var chat: Chat?
  }

  case worktree(worktreeId: String, relativePath: String, isDirectory: Bool)
  case absolute(Grant)
}

/// `files.stat`.
public struct FileStat: Sendable, Equatable {
  public var size: Int
  public var isDirectory: Bool
  public var mtime: Double
}

extension HostAPI {
  private func fileParams(_ worktreeId: String, _ relativePath: String, _ extra: [String: JSONValue] = [:]) -> JSONValue {
    .object(extra.merging(["worktree": .string("id:\(worktreeId)"), "relativePath": .string(relativePath)]) { $1 })
  }

  /// `files.readDir`: one page of a folder ("" is the workspace root), after `after` when paging on.
  /// Hosts older than paging send the whole folder; the rows up to the cursor are dropped then.
  public func readDirectory(worktreeId: String, path: String, after: FileDirEntry? = nil, limit: Int = 500)
    async throws -> FileDirPage
  {
    var extra: [String: JSONValue] = ["limit": .number(Double(limit))]
    if let after { extra["after"] = ["name": .string(after.name), "isDirectory": .bool(after.isDirectory)] }
    let result = try await connection.request("files.readDir", fileParams(worktreeId, path, extra))
    if let rows = result.arrayValue {
      var entries = rows.compactMap(FileDirEntry.init).sorted(by: FileDirEntry.precedes)
      if let after { entries = entries.filter { FileDirEntry.precedes(after, $0) } }
      return FileDirPage(entries: entries, total: entries.count, hasMore: false)
    }
    let entries = (result["entries"]?.arrayValue ?? []).compactMap(FileDirEntry.init)
    return FileDirPage(
      entries: entries, total: result["total"]?.intValue ?? entries.count,
      hasMore: result["hasMore"]?.boolValue ?? false)
  }

  /// `files.list`, for hosts whose mobile allowlist predates `files.readDir`.
  public func listFiles(worktreeId: String) async throws -> FileListing {
    let result = try await connection.request("files.list", ["worktree": .string("id:\(worktreeId)")])
    return FileListing(
      paths: (result["files"]?.arrayValue ?? []).compactMap { $0["relativePath"]?.stringValue },
      truncated: result["truncated"]?.boolValue ?? false)
  }

  /// Reads a file for preview: images through `files.readPreview` (base64), everything else through `files.read`.
  /// A file outside the workspace that `resolvePath` granted is read through the terminal-artifact calls
  /// instead. A binary file comes back as `.binary`; the host's `binary_file` refusal is folded into that too.
  public func readFilePreview(
    worktreeId: String, path: String, asImage: Bool, artifact: ResolvedPath.Grant? = nil
  ) async throws -> FilePreviewContent {
    guard let artifact else { return try await readPreview(worktreeId: worktreeId, path: path, asImage: asImage, artifact: nil) }
    return try await withGrant(worktreeId: worktreeId, artifact) {
      try await readPreview(worktreeId: worktreeId, path: path, asImage: asImage, artifact: $0)
    }
  }

  private func readPreview(
    worktreeId: String, path: String, asImage: Bool, artifact: ResolvedPath.Grant?
  ) async throws -> FilePreviewContent {
    let params: JSONValue =
      artifact.map {
        ["worktree": .string("id:\(worktreeId)"), "absolutePath": .string($0.absolutePath), "grantId": .string($0.grantId)]
      } ?? fileParams(worktreeId, path)
    if asImage {
      let result = try await connection.request(
        artifact == nil ? "files.readPreview" : "files.readTerminalArtifactPreview", params)
      guard result["isImage"]?.boolValue == true, let base64 = result["content"]?.stringValue,
        let data = Data(base64Encoded: base64), !data.isEmpty
      else { return .binary }
      return .image(data, mimeType: result["mimeType"]?.stringValue ?? "image/png")
    }
    do {
      let result = try await connection.request(artifact == nil ? "files.read" : "files.readTerminalArtifact", params)
      if result["isBinary"]?.boolValue == true { return .binary }
      return .text(
        result["content"]?.stringValue ?? "", truncated: result["truncated"]?.boolValue ?? false,
        byteLength: result["byteLength"]?.intValue)
    } catch let error as RPCError where (error.message + error.code).lowercased().contains("binary_file") {
      return .binary
    }
  }

  /// Where a path someone wrote points (`files.resolveTerminalPath`, as the official file tap): a file in this
  /// or a sibling workspace, or a file elsewhere on the desktop with a grant to read it. `~`, absolute and
  /// relative paths all resolve. Nil when nothing is there.
  /// `chat` names the chat the path was written in (its tab and session), so the desktop can find what that
  /// agent wrote where it wrote it.
  /// `terminal` names the terminal it was printed in, with the directory its shell is in.
  public func resolvePath(
    worktreeId: String, pathText: String, chat: (tabId: String, sessionId: String)? = nil,
    terminal: (handle: String, cwd: String?)? = nil
  ) async throws -> ResolvedPath? {
    var params: [String: JSONValue] = [
      "worktree": .string("id:\(worktreeId)"), "pathText": .string(pathText), "crossWorkspace": .bool(true),
    ]
    if let chat { params["nativeChatContext"] = ["tabId": .string(chat.tabId), "sessionId": .string(chat.sessionId)] }
    if let terminal {
      params["terminal"] = .string(terminal.handle)
      if let cwd = terminal.cwd { params["cwd"] = .string(cwd) }
    }
    let result = try await connection.request("files.resolveTerminalPath", .object(params))
    guard result["exists"]?.boolValue == true else { return nil }
    let target = result["openTarget"]
    if target?["kind"]?.stringValue == "absolute-file", let path = target?["absolutePath"]?.stringValue,
      let grant = target?["grantId"]?.stringValue
    {
      return .absolute(
        ResolvedPath.Grant(
          absolutePath: path, grantId: grant, readOnly: target?["readOnly"]?.boolValue ?? false, pathText: pathText,
          chat: chat.map { ResolvedPath.Grant.Chat(tabId: $0.tabId, sessionId: $0.sessionId) }))
    }
    let relative =
      target?["kind"]?.stringValue == "worktree-file"
      ? target?["relativePath"]?.stringValue : result["relativePath"]?.stringValue
    guard let relative else { return nil }
    let worktree = result["worktree"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? worktreeId
    return .worktree(
      worktreeId: worktree, relativePath: relative, isDirectory: result["isDirectory"]?.boolValue ?? false)
  }

  /// An image a chat message points at, read the way the official chat reads it: files the agent session
  /// stored as attachments through `agentSessionAttachment.read`, anything else in the workspace through
  /// `files.readChatImage`. Nil when the host won't send it (too large, or a host older than either call).
  public func readChatImage(worktreeId: String, path: String) async throws -> Data? {
    let stored = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains("agent-session-attachments")
    let result: JSONValue
    if stored {
      do {
        result = try await connection.request("agentSessionAttachment.read", ["path": .string(path)])
      } catch let error as RPCError where error.message == "file_too_large" {
        // Bigger than one reply (a full-size screenshot): read it in ranges, as the official phone does.
        return try await readStoredAttachmentInRanges(path)
      }
    } else {
      result = try await connection.request(
        "files.readChatImage", ["worktree": .string("id:\(worktreeId)"), "path": .string(path)])
    }
    guard result["isImage"]?.boolValue == true, let base64 = result["content"]?.stringValue,
      let data = Data(base64Encoded: base64), !data.isEmpty
    else { return nil }
    return data
  }

  /// A stored attachment in `agentSessionAttachment.readTextChunk` ranges (any stored file, despite the
  /// name), every range pinned to the first one's snapshot; nil past 10 MiB
  /// (agent-session-attachment-paged-read.ts).
  public func readStoredAttachmentInRanges(_ path: String, maxBytes: Int = 10 * 1024 * 1024) async throws -> Data? {
    // A multiple of 3 under the 256 KiB range cap, so the base64 pieces join without padding.
    let chunk = (256 * 1024) / 3 * 3
    let probe = try await connection.request(
      "agentSessionAttachment.readTextChunk", ["path": .string(path), "offset": 0, "length": 1])
    guard let size = probe["size"]?.intValue, let snapshot = probe["snapshot"]?.stringValue, size <= maxBytes else { return nil }
    var data = Data(capacity: size)
    while data.count < size {
      let piece = try await connection.request(
        "agentSessionAttachment.readTextChunk",
        [
          "path": .string(path), "offset": .number(Double(data.count)), "length": .number(Double(chunk)),
          "expectedSnapshot": .string(snapshot),
        ])
      guard piece["snapshot"]?.stringValue == snapshot, let base64 = piece["contentBase64"]?.stringValue,
        let bytes = Data(base64Encoded: base64), !bytes.isEmpty
      else { return nil }
      data.append(bytes)
    }
    return data
  }

  /// Workspace files whose path matches `query`, for an @ mention (`files.searchPaths`).
  /// A folder's path ends in `/`.
  public func searchPaths(worktreeId: String, query: String, limit: Int = 30) async throws -> [String] {
    let result = try await connection.request(
      "files.searchPaths",
      ["worktree": .string("id:\(worktreeId)"), "query": .string(query), "limit": .number(Double(limit))])
    return (result["files"]?.arrayValue ?? []).compactMap { $0["relativePath"]?.stringValue }
  }

  public func statFile(worktreeId: String, path: String, artifact: ResolvedPath.Grant? = nil) async throws -> FileStat {
    let result: JSONValue
    if let artifact {
      result = try await withGrant(worktreeId: worktreeId, artifact) {
        try await connection.request("files.statTerminalArtifact", grantParams(worktreeId, $0))
      }
    } else {
      result = try await connection.request("files.stat", fileParams(worktreeId, path))
    }
    return FileStat(
      size: result["size"]?.intValue ?? 0, isDirectory: result["isDirectory"]?.boolValue ?? false,
      mtime: result["mtime"]?.doubleValue ?? 0)
  }

  private func grantParams(_ worktreeId: String, _ grant: ResolvedPath.Grant, _ extra: [String: JSONValue] = [:]) -> JSONValue {
    .object(
      extra.merging(
        ["worktree": .string("id:\(worktreeId)"), "absolutePath": .string(grant.absolutePath), "grantId": .string(grant.grantId)]
      ) { $1 })
  }

  /// Copies a workspace file, or a granted one, to `destination` in `files.readChunk` pieces (as the official media download does),
  /// several pieces in flight at once, each written where it belongs; reports bytes read so far and the total.
  public func downloadFile(
    worktreeId: String, path: String, to destination: URL, maxBytes: Int = 256 * 1024 * 1024,
    parallel: Int = 4, artifact: ResolvedPath.Grant? = nil, progress: @Sendable (Int, Int) -> Void = { _, _ in }
  ) async throws {
    let stat = try await statFile(worktreeId: worktreeId, path: path, artifact: artifact)
    guard !stat.isDirectory else { throw FileDownloadError.notAFile }
    guard stat.size <= maxBytes else { throw FileDownloadError.tooLarge }
    FileManager.default.createFile(atPath: destination.path, contents: nil)
    let handle = try FileHandle(forWritingTo: destination)
    defer { try? handle.close() }
    let chunk = 384 * 1024
    let offsets = Array(stride(from: 0, to: stat.size, by: chunk))
    var next = 0
    var done = 0
    try await withThrowingTaskGroup(of: (Int, Data).self) { group in
      func start() {
        guard next < offsets.count else { return }
        let offset = offsets[next]
        let length = min(chunk, stat.size - offset)
        next += 1
        group.addTask { 
          (
            offset,
            try await self.readRange(worktreeId: worktreeId, path: path, offset: offset, length: length, artifact: artifact)
          )
        }
      }
      for _ in 0..<max(1, parallel) { start() }
      // Writes stay on this task, one at a time; the reads overlap.
      while let (offset, data) = try await group.next() {
        try Task.checkCancellation()
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: data)
        done += data.count
        progress(done, stat.size)
        start()
      }
    }
    guard done == stat.size else { throw FileDownloadError.changed }
  }

  /// Exactly `length` bytes from `offset`, asking again for any part a short reply left out.
  private func readRange(
    worktreeId: String, path: String, offset: Int, length: Int, artifact: ResolvedPath.Grant?
  ) async throws -> Data {
    var data = Data()
    while data.count < length {
      try Task.checkCancellation()
      let at = offset + data.count
      let range: [String: JSONValue] = ["offset": .number(Double(at)), "length": .number(Double(length - data.count))]
      let result: JSONValue
      if let artifact {
        result = try await withGrant(worktreeId: worktreeId, artifact) {
          try await connection.request(
            "files.readTerminalArtifactChunk", grantParams(worktreeId, $0, range), timeout: .seconds(30))
        }
      } else {
        result = try await connection.request("files.readChunk", fileParams(worktreeId, path, range), timeout: .seconds(30))
      }
      guard let base64 = result["contentBase64"]?.stringValue, let piece = Data(base64Encoded: base64), !piece.isEmpty,
        piece.count <= length - data.count
      else { throw FileDownloadError.changed }
      data.append(piece)
      if result["eof"]?.boolValue == true, data.count < length { throw FileDownloadError.changed }
    }
    return data
  }
}

public enum FileDownloadError: Error, Sendable {
  case notAFile
  case tooLarge
  /// The file changed while it was being read.
  case changed
}
