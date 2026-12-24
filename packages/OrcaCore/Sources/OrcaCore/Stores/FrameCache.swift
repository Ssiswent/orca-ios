import Foundation

/// The frames a stream sent since its last snapshot, kept on disk so the next open can show them at once,
/// before the host answers. The live snapshot that follows replaces what they built. Writes are coalesced
/// and capped; a cache that fails to read is just empty.
public final class FrameCache: @unchecked Sendable {
  private let url: URL
  private let lock = NSLock()
  private var frames: [JSONValue] = []
  private var bytes = 0
  private var dirty = false
  private var scheduled = false
  /// Past this, the oldest frames after the snapshot go first.
  private let maxBytes: Int

  private static var folder: URL {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("orca-streams", isDirectory: true)
  }

  /// Drops every record whose name holds `text`, such as all of one host's.
  public static func removeAll(containing text: String) {
    let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    for file in files where file.lastPathComponent.localizedCaseInsensitiveContains(text) {
      try? FileManager.default.removeItem(at: file)
    }
  }

  /// Stored answers of any younger age still paint; this bounds what a forgotten one leaves.
  static let keptFor: TimeInterval = 14 * 24 * 60 * 60

  /// Drops what hasn't been written for two weeks.
  public static func removeStale(now: Date = Date()) {
    let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    for file in files {
      guard let written = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
        now.timeIntervalSince(written) > keptFor
      else { continue }
      try? FileManager.default.removeItem(at: file)
    }
  }

  public init(name: String, maxBytes: Int = 3 * 1024 * 1024) {
    let folder = Self.folder
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let safe = name.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
    url = folder.appendingPathComponent(String(safe) + ".json")
    self.maxBytes = maxBytes
  }

  /// What the last session left, oldest first.
  public func load() -> [JSONValue] {
    guard let data = try? Data(contentsOf: url),
      let frames = try? JSONDecoder().decode([JSONValue].self, from: data)
    else { return [] }
    return frames
  }

  /// When what `load` returns was written.
  public var savedAt: Date? {
    try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
  }

  /// Records a frame: a snapshot starts the record over, anything else adds to it.
  public func record(_ frame: JSONValue, isSnapshot: Bool) {
    lock.lock()
    let size = frame.serialized().utf8.count
    if isSnapshot {
      frames = [frame]
      bytes = size
    } else {
      frames.append(frame)
      bytes += size
      // Keep the snapshot; drop the oldest updates after it when over budget.
      while bytes > maxBytes, frames.count > 2 {
        bytes -= frames.remove(at: 1).serialized().utf8.count
      }
    }
    dirty = true
    let schedule = !scheduled
    scheduled = true
    lock.unlock()
    if schedule {
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { [weak self] in self?.flush() }
    }
  }

  /// Forgets what is kept, here and on disk.
  public func remove() {
    lock.withLock {
      frames = []
      bytes = 0
      dirty = false
    }
    try? FileManager.default.removeItem(at: url)
  }

  private func flush() {
    lock.lock()
    let snapshot = dirty ? frames : nil
    dirty = false
    scheduled = false
    lock.unlock()
    guard let snapshot, let data = try? JSONEncoder().encode(snapshot) else { return }
    try? data.write(to: url, options: .atomic)
  }
}
