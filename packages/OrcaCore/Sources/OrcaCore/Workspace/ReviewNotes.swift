import Foundation
import Observation

/// What a note or a viewed mark is about: one side of the working tree, or the branch against its base.
public enum ReviewScope: String, Sendable { case unstaged, staged, branch }

/// One file under review and the identity of the diff on show; the same strings as the official app's, because
/// both write to the same workspace record (mobile-diff-review-queue.ts).
public struct ReviewFile: Sendable, Equatable {
  public var key: String
  public var path: String
  public var oldPath: String?
  public var scope: ReviewScope
  public var identity: String

  public init(_ entry: GitStatusEntry) {
    scope = entry.area == .staged ? .staged : .unstaged
    path = entry.path
    oldPath = entry.oldPath
    key = Self.key(scope, area: entry.area.rawValue, oldPath: entry.oldPath, path: entry.path)
    var parts = [
      scope.rawValue, entry.area.rawValue, entry.status, entry.oldPath ?? "", entry.path, entry.added.map(String.init) ?? "",
      entry.removed.map(String.init) ?? "", entry.conflictStatus ?? "",
    ]
    if let oid = entry.indexOid { parts.append(oid) }
    identity = Self.identity(parts)
  }

  /// Nil until the comparison knows both of its ends.
  public init?(_ file: GitChangedFile, compare: GitBranchCompareSummary) {
    guard let mergeBase = compare.mergeBase, let head = compare.headOid else { return nil }
    scope = .branch
    path = file.path
    oldPath = file.oldPath
    key = Self.key(.branch, area: "branch", oldPath: file.oldPath, path: file.path)
    identity = Self.identity([
      "branch", mergeBase, head, file.status, file.oldPath ?? "", file.path, file.added.map(String.init) ?? "",
      file.removed.map(String.init) ?? "",
    ])
  }

  /// Working-tree edits come and go before a commit fixes them, so only staged and committed files can be viewed.
  public var canMarkViewed: Bool { scope != .unstaged }

  private static func key(_ scope: ReviewScope, area: String, oldPath: String?, path: String) -> String {
    [scope.rawValue, area, oldPath ?? "", path].joined(separator: "\0")
  }

  /// FNV-1a over UTF-16 units, each part led by its length (buildMobileDiffIdentity).
  public static func identity(_ parts: [String]) -> String {
    var hash: UInt32 = 2_166_136_261
    for part in parts {
      hash = (hash ^ UInt32(truncatingIfNeeded: part.utf16.count)) &* 16_777_619
      for unit in part.utf16 { hash = (hash ^ UInt32(unit)) &* 16_777_619 }
    }
    return "d" + String(hash, radix: 36)
  }
}

/// One review note, kept as the host sent it so fields this build doesn't read go back unchanged.
public struct ReviewNote: Sendable, Equatable, Identifiable {
  public private(set) var json: [String: JSONValue]

  init?(_ value: JSONValue) {
    guard let json = value.objectValue, json["id"]?.stringValue != nil, json["filePath"]?.stringValue != nil,
      json["body"]?.stringValue != nil
    else { return nil }
    self.json = json
  }

  /// `lines` nil is a note on the whole file. `contentId`: the unstaged text it was written on.
  public init(worktreeId: String, file: ReviewFile, lines: ClosedRange<Int>?, body: String, contentId: String?, now: Date = Date()) {
    let stamp = Self.milliseconds(now)
    json = [
      "id": .string("mobile-\(Int(stamp))-\(String(UInt32.random(in: 0...UInt32.max), radix: 36))"),
      "worktreeId": .string(worktreeId), "filePath": .string(file.path), "source": "diff",
      "lineNumber": .number(Double(lines?.upperBound ?? 0)), "body": .string(body), "createdAt": .number(stamp),
      "scope": .string(file.scope.rawValue), "diffIdentity": .string(file.identity), "side": "modified",
    ]
    if let oldPath = file.oldPath { json["oldPath"] = .string(oldPath) }
    if let lines, lines.lowerBound < lines.upperBound { json["startLine"] = .number(Double(lines.lowerBound)) }
    if file.scope == .unstaged, let contentId { json["unstagedDiffContentId"] = .string(contentId) }
  }

  public var id: String { json["id"]?.stringValue ?? "" }
  public var path: String { json["filePath"]?.stringValue ?? "" }
  public var body: String { json["body"]?.stringValue ?? "" }
  /// The line the note hangs under; nil for one on the whole file.
  public var line: Int? { json["lineNumber"]?.intValue.flatMap { $0 > 0 ? $0 : nil } }
  public var startLine: Int? { json["startLine"]?.intValue }
  public var isSent: Bool { json["sentAt"]?.doubleValue != nil }
  public var isMarkdown: Bool { json["source"]?.stringValue == "markdown" }

  public func belongs(to file: ReviewFile) -> Bool {
    guard !isMarkdown, path == file.path else { return false }
    if let scope = json["scope"]?.stringValue, scope != file.scope.rawValue { return false }
    if let oldPath = json["oldPath"]?.stringValue, oldPath != file.oldPath { return false }
    return true
  }

  /// The diff has moved since the note was written, so its line may not be the one it meant.
  public func isStale(for file: ReviewFile, contentId: String?) -> Bool {
    if let identity = json["diffIdentity"]?.stringValue, identity != file.identity { return true }
    if let written = json["unstagedDiffContentId"]?.stringValue { return written != contentId }
    return false
  }

  /// An edited note is unsent again.
  public mutating func edit(_ body: String, now: Date = Date()) {
    json["body"] = .string(body)
    json["updatedAt"] = .number(Self.milliseconds(now))
    json["sentAt"] = nil
  }

  public mutating func markSent(now: Date = Date()) { json["sentAt"] = .number(Self.milliseconds(now)) }

  static func milliseconds(_ date: Date) -> Double { (date.timeIntervalSince1970 * 1000).rounded() }

  /// What an agent reads, one block a note (src/shared/file-review format).
  public static func prompt(_ notes: [ReviewNote]) -> String {
    notes.map { note in
      var lines = ["File: \(note.path)"]
      if note.isMarkdown { lines.append("Source: markdown") }
      if let line = note.line {
        lines.append(note.startLine.map { "Lines: \($0)-\(line)" } ?? "Line: \(line)")
      } else {
        lines.append("Scope: file")
      }
      if note.isMarkdown,
        let excerpt = note.json["selectedText"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !excerpt.isEmpty
      {
        lines.append("Excerpt:\n> " + excerpt.replacing(/\r\n|\r|\n/, with: "\n> "))
      }
      let escaped = note.body.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        .replacingOccurrences(of: "\r", with: "\\r").replacingOccurrences(of: "\n", with: "\\n")
      lines.append("User comment: \"\(escaped)\"")
      return lines.joined(separator: "\n")
    }.joined(separator: "\n\n")
  }
}

/// `mobileDiffReview` on the workspace: which files were viewed, each against the diff it was viewed on.
public struct ReviewProgress: Sendable, Equatable {
  private(set) var json: [String: JSONValue]

  init(_ value: JSONValue?) {
    let read = value?.objectValue ?? [:]
    json = read["files"]?.objectValue == nil ? ["version": 1, "files": [:]] : read
  }

  private func record(_ file: ReviewFile) -> [String: JSONValue]? { json["files"]?[file.key]?.objectValue }

  /// Viewed, and not changed since.
  public func isViewed(_ file: ReviewFile) -> Bool {
    guard let record = record(file), record["reviewedAt"]?.doubleValue != nil else { return false }
    return record["reviewDiffIdentity"]?.stringValue == file.identity
  }

  mutating func set(_ file: ReviewFile, viewed: Bool, now: Date) {
    let stamp = JSONValue.number(ReviewNote.milliseconds(now))
    var record = record(file) ?? [:]
    record["key"] = .string(file.key)
    record["filePath"] = .string(file.path)
    record["oldPath"] = file.oldPath.map(JSONValue.string)
    record["scope"] = .string(file.scope.rawValue)
    if viewed {
      record["lastSeenDiffIdentity"] = .string(file.identity)
      record["reviewedAt"] = stamp
      record["reviewDiffIdentity"] = .string(file.identity)
    } else {
      record["reviewedAt"] = nil
      record["reviewDiffIdentity"] = nil
      json["completedAt"] = nil
    }
    var files = json["files"]?.objectValue ?? [:]
    files[file.key] = .object(record)
    json["files"] = .object(files)
    json["version"] = 1
    json["updatedAt"] = stamp
  }

  mutating func complete(now: Date) { json["completedAt"] = .number(ReviewNote.milliseconds(now)) }
}

/// A workspace's notes and viewed marks, shared with the desktop. Changes show at once and are saved one at a
/// time; one the host refuses is taken back.
@MainActor @Observable
public final class WorkspaceReview {
  public private(set) var notes: [ReviewNote] = []
  public private(set) var progress = ReviewProgress(nil)
  public private(set) var isLoaded = false

  private struct Saved {
    var notes: [ReviewNote]
    var progress: ReviewProgress
  }

  public enum SaveError: Error { case notLoaded, noteDropped }

  @ObservationIgnored private let api: HostAPI
  @ObservationIgnored private let worktreeId: String
  @ObservationIgnored private var saved = Saved(notes: [], progress: ReviewProgress(nil))
  @ObservationIgnored private var last: Task<Void, Error>?
  @ObservationIgnored private var pending = 0

  public init(api: HostAPI, worktreeId: String) {
    self.api = api
    self.worktreeId = worktreeId
  }

  public var unsent: [ReviewNote] { notes.filter { !$0.isSent } }

  public func load() async throws {
    let record = try await api.connection.request("worktree.show", ["worktree": .string("id:\(worktreeId)")])["worktree"]
    guard pending == 0 else { return }
    accept(record)
    isLoaded = true
  }

  private func accept(_ record: JSONValue?) {
    saved = Saved(
      notes: (record?["diffComments"]?.arrayValue ?? []).compactMap(ReviewNote.init),
      progress: ReviewProgress(record?["mobileDiffReview"]))
    guard pending == 0 else { return }
    notes = saved.notes
    progress = saved.progress
  }

  public func add(_ note: ReviewNote) async throws { try await changeNotes(adding: note.id) { $0.append(note) } }

  public func edit(_ id: String, body: String) async throws {
    try await changeNotes { notes in
      if let index = notes.firstIndex(where: { $0.id == id }) { notes[index].edit(body) }
    }
  }

  public func remove(_ id: String) async throws { try await changeNotes { $0.removeAll { $0.id == id } } }
  public func clearSent() async throws { try await changeNotes { $0.removeAll(where: \.isSent) } }

  /// Only the notes as they were delivered: one edited meanwhile is unsent again.
  public func markSent(_ delivered: [ReviewNote]) async throws {
    try await changeNotes { notes in
      for index in notes.indices where delivered.contains(where: { $0.id == notes[index].id && $0.body == notes[index].body }) {
        notes[index].markSent()
      }
    }
  }

  /// `all`: the section's files, so viewing the last of them finishes the review.
  public func setViewed(_ file: ReviewFile, _ viewed: Bool, among all: [ReviewFile]) async throws {
    try await change(fileKey: file.key) { state in
      state.progress.set(file, viewed: viewed, now: Date())
      if viewed, all.allSatisfy({ state.progress.isViewed($0) }) { state.progress.complete(now: Date()) }
    }
  }

  private func changeNotes(adding: String? = nil, _ body: @escaping (inout [ReviewNote]) -> Void) async throws {
    try await change(adding: adding) { body(&$0.notes) }
  }

  private func change(adding: String? = nil, fileKey: String? = nil, _ body: @escaping (inout Saved) -> Void) async throws {
    guard isLoaded else { throw SaveError.notLoaded }
    var shown = Saved(notes: notes, progress: progress)
    body(&shown)
    notes = shown.notes
    progress = shown.progress
    pending += 1
    let previous = last
    let task = Task { [weak self] in
      _ = await previous?.result
      guard let self else { return }
      // Applied to what the host last accepted, so an earlier refused change isn't sent along with this one.
      let base = saved
      var next = base
      body(&next)
      do {
        let record = try await save(next, base: base, fileKey: fileKey)
        pending -= 1
        accept(record)
        if let adding, !saved.notes.contains(where: { $0.id == adding }) { throw SaveError.noteDropped }
      } catch SaveError.noteDropped {
        throw SaveError.noteDropped
      } catch {
        pending -= 1
        if pending == 0 {
          notes = saved.notes
          progress = saved.progress
        }
        throw error
      }
    }
    last = task
    try await task.value
  }

  private func save(_ next: Saved, base: Saved, fileKey: String?) async throws -> JSONValue? {
    var params: [String: JSONValue] = [
      "worktree": .string("id:\(worktreeId)"), "diffComments": .array(next.notes.map { .object($0.json) }),
      "diffCommentsBase": .array(base.notes.map { .object($0.json) }),
    ]
    if let fileKey {
      params["mobileDiffReview"] = .object(next.progress.json)
      params["mobileDiffReviewFileKey"] = .string(fileKey)
    }
    return try await api.connection.request("worktree.set", .object(params))["worktree"]
  }
}

/// The terminal took no input: someone else holds it.
public struct TerminalInputLocked: Error {}

extension HostAPI {
  /// The workspace's tabs once, without following them.
  public func sessionTabs(worktree selector: String) async throws -> SessionTabs {
    SessionTabs(try await connection.request("session.tabs.list", ["worktree": .string(selector)]))
  }

  /// Types a prompt into a terminal and submits it.
  public func sendTerminalPrompt(_ text: String, handle: String) async throws {
    let reply = try await connection.request("terminal.send", ["terminal": .string(handle), "text": .string(text), "enter": true])
    if reply["send"]?["accepted"]?.boolValue == false { throw TerminalInputLocked() }
  }

  /// The agent in this terminal is waiting on a permission question, which a prompt would answer by accident.
  /// Anything but the host's plain word lets the prompt go.
  public func terminalAwaitsAnswer(_ handle: String) async -> Bool {
    let reply = try? await connection.request(
      "terminal.agentStatus", ["terminal": .string(handle), "retryForegroundWrappers": false], timeout: .seconds(5))
    return (reply?["agentStatus"] ?? reply)?["status"]?.stringValue == "permission"
  }

  /// Opens a changed file's diff as a tab on the desktop.
  public func openDiffTab(worktreeId: String, entry: GitStatusEntry) async throws {
    var params: [String: JSONValue] = [
      "worktree": .string("id:\(worktreeId)"), "relativePath": .string(entry.path), "staged": .bool(entry.area == .staged),
    ]
    if let oldPath = entry.oldPath { params["oldPath"] = .string(oldPath) }
    _ = try await connection.request("files.openDiff", .object(params))
  }
}
