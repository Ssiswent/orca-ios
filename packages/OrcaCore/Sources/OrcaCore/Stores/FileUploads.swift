import Foundation
import Observation

/// Files on their way from the phone into workspace folders (mobile-file-explorer-upload-queue.ts): one at a
/// time per host, starting a file over when the connection cuts, and asking when a name is taken.
@MainActor @Observable
public final class FileUploads {
  public enum Status: Sendable, Equatable {
    case waiting
    /// Starts again once the host is back.
    case offline
    case uploading
    case clash(copyName: String?)
    case failed(FileUploadFailure)
    /// The last step got no answer: the file may be there, so nothing sends it again unasked.
    case unconfirmed
  }

  public struct Row: Sendable, Equatable, Identifiable {
    public let id: Int
    public let worktreeId: String
    public let folder: String
    public let name: String
    public let size: Int
    public let batch: Int
    public internal(set) var status: Status = .waiting
    public internal(set) var sent = 0
    let file: URL
    var keepsBoth = false
    var restarts = 0
  }

  public struct Finished: Sendable, Equatable {
    public var count: Int
    public var worktreeId: String
    public var folder: String
  }

  public enum ClashChoice: Sendable { case keepBoth, skip }

  /// The host's cap for one upload.
  public static let maxBytes = 50 * 1024 * 1024

  public private(set) var rows: [Row] = []
  /// Bumped when a folder may have gained a file.
  public private(set) var landed = 0
  @ObservationIgnored public var onFinished: ((Finished) -> Void)?

  @ObservationIgnored private let api: HostAPI
  @ObservationIgnored private var uploaded: [Int: Int] = [:]
  @ObservationIgnored private var choices: [Int: ClashChoice] = [:]
  @ObservationIgnored private var nextId = 0
  @ObservationIgnored private var pump: Task<Void, Never>?
  @ObservationIgnored private var isOnline: Bool

  public init(api: HostAPI, isOnline: Bool = true) {
    self.api = api
    self.isOnline = isOnline
  }

  public func rows(in folder: String, worktreeId: String) -> [Row] {
    rows.filter { $0.worktreeId == worktreeId && $0.folder == folder }
  }

  /// The files are this queue's now; each is deleted once it is done with.
  public func add(_ files: [URL], worktreeId: String, folder: String) {
    nextId += 1
    let batch = nextId
    for file in files {
      nextId += 1
      let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
      rows.append(
        Row(id: nextId, worktreeId: worktreeId, folder: folder, name: file.lastPathComponent, size: size, batch: batch, file: file))
    }
    run()
  }

  public func setOnline(_ online: Bool) {
    guard online != isOnline else { return }
    isOnline = online
    guard online else { return }
    for index in rows.indices where rows[index].status == .offline {
      rows[index].status = .waiting
      rows[index].restarts = 0
    }
    run()
  }

  /// Answers one clash, or every clash of its pick, those still to come included.
  public func resolve(_ id: Int, _ choice: ClashChoice, all: Bool) {
    guard let batch = rows.first(where: { $0.id == id })?.batch else { return }
    if all { choices[batch] = choice }
    let clashes = rows.filter {
      guard case .clash = $0.status else { return false }
      return $0.id == id || all && $0.batch == batch
    }
    for row in clashes {
      if choice == .skip {
        remove(row.id, uploaded: false)
      } else {
        update(row.id) {
          $0.keepsBoth = true
          $0.status = .waiting
        }
      }
    }
    run()
  }

  /// Starts from the plain name, so a copy that did land shows as a clash.
  public func retry(_ id: Int) {
    update(id) {
      $0.status = .waiting
      $0.restarts = 0
      $0.keepsBoth = false
    }
    run()
  }

  public func dismiss(_ id: Int) {
    guard rows.first(where: { $0.id == id })?.status != .uploading else { return }
    remove(id, uploaded: false)
  }

  private func update(_ id: Int, _ change: (inout Row) -> Void) {
    guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
    change(&rows[index])
  }

  private func remove(_ id: Int, uploaded landed: Bool) {
    guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
    let row = rows.remove(at: index)
    try? FileManager.default.removeItem(at: row.file)
    if landed { uploaded[row.batch, default: 0] += 1 }
    guard !rows.contains(where: { $0.batch == row.batch }) else { return }
    choices[row.batch] = nil
    if let count = uploaded.removeValue(forKey: row.batch) {
      onFinished?(Finished(count: count, worktreeId: row.worktreeId, folder: row.folder))
    }
  }

  private func run() {
    guard pump == nil else { return }
    pump = Task { [weak self] in
      while let self, let row = self.rows.first(where: { $0.status == .waiting }) {
        guard self.isOnline else {
          self.update(row.id) { $0.status = .offline }
          continue
        }
        await self.send(row)
      }
      self?.pump = nil
    }
  }

  private func send(_ row: Row) async {
    update(row.id) {
      $0.status = .uploading
      $0.sent = 0
    }
    let progress: @Sendable (Int) -> Void = { [weak self] sent in
      Task { @MainActor in self?.update(row.id) { $0.sent = max($0.sent, sent) } }
    }
    do {
      let path = FilePaths.child(row.folder, row.name)
      if row.keepsBoth {
        try await api.withFreeCopyName(worktreeId: row.worktreeId, folder: row.folder, name: row.name) {
          try await api.uploadFile(row.file, worktreeId: row.worktreeId, to: $0, progress: progress)
        }
      } else {
        try await api.uploadFile(row.file, worktreeId: row.worktreeId, to: path, progress: progress)
      }
      landed += 1
      remove(row.id, uploaded: true)
    } catch FileUploadFailure.unconfirmed {
      landed += 1
      update(row.id) { $0.status = .unconfirmed }
    } catch let error as RPCError where error.saysExists {
      let copy = try? await api.firstFreeCopyName(worktreeId: row.worktreeId, folder: row.folder, name: row.name)
      update(row.id) { $0.status = .clash(copyName: copy) }
      if let choice = choices[row.batch] { resolve(row.id, choice, all: false) }
    } catch let error as ConnectionError {
      if !isOnline {
        update(row.id) { $0.status = .offline }
      } else if row.restarts < 3 {
        update(row.id) {
          $0.status = .waiting
          $0.restarts += 1
        }
      } else {
        update(row.id) { $0.status = .failed(.host(error.localizedDescription)) }
      }
    } catch let error as FileUploadFailure {
      update(row.id) { $0.status = .failed(error) }
    } catch FileEditError.ownerChanged {
      update(row.id) { $0.status = .failed(.ownerChanged) }
    } catch {
      update(row.id) { $0.status = .failed(.host((error as? RPCError)?.message ?? error.localizedDescription)) }
    }
  }
}

public enum FileUploadFailure: Error, Sendable, Equatable {
  case unconfirmed
  /// The picked file can't be read any more, or changed size.
  case unreadable
  case ownerChanged
  case host(String)
}

extension HostAPI {
  func firstFreeCopyName(worktreeId: String, folder: String, name: String) async throws -> String {
    try await withFreeCopyName(worktreeId: worktreeId, folder: folder, name: name) { FilePaths.name($0) }
  }

  /// Streams a file on the phone to `path` (mobile-file-explorer-upload.ts). The host keeps the pieces aside
  /// until the commit, which refuses a taken name with "already exists".
  func uploadFile(_ file: URL, worktreeId: String, to path: String, progress: @Sendable (Int) -> Void) async throws {
    guard let handle = try? FileHandle(forReadingFrom: file), let end = try? handle.seekToEnd() else {
      throw FileUploadFailure.unreadable
    }
    defer { try? handle.close() }
    let total = Int(end)
    var begin = try await fileOwnership(worktreeId: worktreeId)
    begin["worktree"] = .string("id:\(worktreeId)")
    begin["relativePath"] = .string(path)
    begin["totalBytes"] = .number(Double(total))
    let reply = try await connection.request("files.uploadBegin", .object(begin), timeout: .seconds(15))
    guard let saveId = reply["saveId"]?.stringValue else {
      throw RPCError(code: "invalid_response", message: "Invalid upload reply", data: nil)
    }
    do {
      var offset = 0
      try handle.seek(toOffset: 0)
      while offset < total {
        guard let piece = try handle.read(upToCount: 384 * 1024), !piece.isEmpty else { throw FileUploadFailure.unreadable }
        _ = try await connection.request(
          "files.saveChunk",
          ["saveId": .string(saveId), "offset": .number(Double(offset)), "contentBase64": .string(piece.base64EncodedString())],
          timeout: .seconds(30))
        offset += piece.count
        progress(offset)
      }
      do {
        _ = try await connection.request("files.uploadCommit", ["saveId": .string(saveId)], timeout: .seconds(60))
      } catch let error as ConnectionError where error.leavesOutcomeUnknown {
        throw FileUploadFailure.unconfirmed
      }
    } catch {
      // Best effort: the host drops an idle upload by itself.
      Task { _ = try? await connection.request("files.saveAbort", ["saveId": .string(saveId)]) }
      throw error
    }
  }
}
