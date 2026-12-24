import CryptoKit
import Foundation

/// Files copied off a computer to show or share, kept a while: sharing one again, after a share that failed or was
/// put off, starts from the copy here unless the file has changed on the computer since.
public struct FileDownloads: Sendable {
  public static let shared = FileDownloads(
    root: URL.cachesDirectory.appending(path: "orca-downloads", directoryHint: .isDirectory))

  let root: URL
  var keepsFor: TimeInterval = 24 * 60 * 60
  var keepsBytes = 1024 * 1024 * 1024

  /// The copy on this phone, downloaded first when there is none or the file is another one by now.
  public func file(
    _ api: HostAPI, host: UUID, worktreeId: String, path: String, artifact: ResolvedPath.Grant? = nil, maxBytes: Int = 256 * 1024 * 1024,
    progress: @Sendable (Int, Int) -> Void = { _, _ in }
  ) async throws -> URL {
    let stat = try await api.statFile(worktreeId: worktreeId, path: path, artifact: artifact)
    guard !stat.isDirectory else { throw FileDownloadError.notAFile }
    guard stat.size <= maxBytes else { throw FileDownloadError.tooLarge }
    let place = artifact?.absolutePath ?? path
    let name = (place as NSString).lastPathComponent
    let key = [host.uuidString, worktreeId, place, "\(stat.size)", "\(stat.mtime)"].joined(separator: "\n")
    let folder = root.appending(
      path: SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined(), directoryHint: .isDirectory)
    let file = folder.appending(path: name.isEmpty ? "file" : name)
    let files = FileManager.default
    // A host that doesn't say when the file changed can't vouch for the copy.
    if stat.mtime > 0, let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size == stat.size {
      try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.path)
      return file
    }
    prune()
    // Whole or not there at all: it takes its place only once every byte is in.
    let part = root.appending(path: "part-" + UUID().uuidString, directoryHint: .isDirectory)
    defer { try? files.removeItem(at: part) }
    try files.createDirectory(at: part, withIntermediateDirectories: true)
    try await api.downloadFile(
      worktreeId: worktreeId, path: path, to: part.appending(path: file.lastPathComponent), maxBytes: maxBytes, artifact: artifact,
      progress: progress)
    try Task.checkCancellation()
    try? files.removeItem(at: folder)
    try files.moveItem(at: part, to: folder)
    return file
  }

  /// Copies not used for a day go, then the oldest until the rest fit.
  func prune() {
    let files = FileManager.default
    let folders = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    let dated = folders.map { folder in
      (folder, (try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
    }.sorted { $0.1 > $1.1 }
    var held = 0
    for (folder, used) in dated {
      let sizes = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
      held += sizes.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
      if used.timeIntervalSinceNow < -keepsFor || held > keepsBytes { try? files.removeItem(at: folder) }
    }
  }
}
