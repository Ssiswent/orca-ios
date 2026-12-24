import CryptoKit
import Foundation

/// What one chat's composer keeps on disk: the unsent draft and the messages waiting for the computer.
/// Attachments are kept as files beside them, so both survive the app being killed.
public final class ComposerStore: @unchecked Sendable {
  public struct Draft: Sendable, Equatable {
    public var text: String
    public var attachments: [OutgoingAttachment]
    public var skills: [PickedSkill]

    public init(text: String = "", attachments: [OutgoingAttachment] = [], skills: [PickedSkill] = []) {
      self.text = text
      self.attachments = attachments
      self.skills = skills
    }

    public var isEmpty: Bool { text.isEmpty && attachments.isEmpty }
  }

  private struct StoredAttachment: Codable {
    var id: UUID
    var isImage: Bool
    var name: String
    var uploadedPath: String?
  }

  private struct StoredDraft: Codable {
    var text: String
    var attachments: [StoredAttachment]
    var skills: [PickedSkill]
  }

  private struct StoredSend: Codable {
    var id: String
    var draft: StoredDraft
    var alternate: Bool
  }

  private struct Contents: Codable {
    var draft: StoredDraft?
    var sends: [StoredSend] = []
  }

  private static let queue = DispatchQueue(label: "orca.composer-store", qos: .utility)
  private let folder: URL
  private var index: URL { folder.appendingPathComponent("composer.json") }
  private func file(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString) }

  public init(sessionId: String, root: URL? = nil) {
    let root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("composer", isDirectory: true)
    let name = SHA256.hash(data: Data(sessionId.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    folder = root.appendingPathComponent(name, isDirectory: true)
  }

  public func draft() -> Draft {
    Self.queue.sync { contents().draft.map(restore) ?? Draft() }
  }

  public func sends() -> [OfflineSend] {
    Self.queue.sync {
      contents().sends.map { stored in
        let draft = restore(stored.draft)
        return OfflineSend(
          id: stored.id, text: draft.text, attachments: draft.attachments, skills: draft.skills, alternate: stored.alternate,
          hold: .closed)
      }
    }
  }

  public func save(draft: Draft) {
    Self.queue.async { [self] in
      var all = contents()
      all.draft = draft.isEmpty ? nil : store(draft)
      write(all)
    }
  }

  public func save(sends: [OfflineSend]) {
    Self.queue.async { [self] in
      var all = contents()
      all.sends = sends.map {
        StoredSend(id: $0.id, draft: store(.init(text: $0.text, attachments: $0.attachments, skills: $0.skills)), alternate: $0.alternate)
      }
      write(all)
    }
  }

  /// Waits for the writes asked for so far.
  public func flush() { Self.queue.sync {} }

  private func contents() -> Contents {
    guard let data = try? Data(contentsOf: index) else { return Contents() }
    return (try? JSONDecoder().decode(Contents.self, from: data)) ?? Contents()
  }

  private func store(_ draft: Draft) -> StoredDraft {
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for attachment in draft.attachments where !FileManager.default.fileExists(atPath: file(attachment.id).path) {
      try? attachment.data.write(to: file(attachment.id), options: .atomic)
    }
    return StoredDraft(
      text: draft.text,
      attachments: draft.attachments.map {
        StoredAttachment(id: $0.id, isImage: $0.kind == .image, name: $0.name, uploadedPath: $0.uploadedPath)
      }, skills: draft.skills)
  }

  private func restore(_ stored: StoredDraft) -> Draft {
    Draft(
      text: stored.text,
      attachments: stored.attachments.compactMap { each in
        guard let data = try? Data(contentsOf: file(each.id)) else { return nil }
        return OutgoingAttachment(
          id: each.id, kind: each.isImage ? .image : .file, name: each.name, data: data, uploadedPath: each.uploadedPath)
      }, skills: stored.skills)
  }

  private func write(_ all: Contents) {
    guard all.draft != nil || !all.sends.isEmpty else {
      try? FileManager.default.removeItem(at: folder)
      return
    }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    if let data = try? JSONEncoder().encode(all) { try? data.write(to: index, options: .atomic) }
    let kept = Set(([all.draft].compactMap { $0 } + all.sends.map(\.draft)).flatMap { $0.attachments.map(\.id.uuidString) })
    for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    where name != index.lastPathComponent && !kept.contains(name) {
      try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
    }
  }
}

/// A message written while the computer can't be reached. It goes out in order once it can.
public struct OfflineSend: Sendable, Equatable, Identifiable {
  public enum Hold: Sendable, Equatable {
    /// Sending it failed; the person's Send tries again.
    case failed
    /// The app closed before it went, so it asks before going.
    case closed
  }

  /// The operation id its send carries, so a try whose answer was lost isn't taken twice.
  public let id: String
  public var text: String
  public var attachments: [OutgoingAttachment]
  public var skills: [PickedSkill]
  /// Sent from the hold menu: the other of queue and steer.
  public var alternate: Bool
  public var hold: Hold?
  public var isSending = false

  public init(
    id: String = AgentSessionMutation.newOperationId(), text: String, attachments: [OutgoingAttachment], skills: [PickedSkill] = [],
    alternate: Bool = false, hold: Hold? = nil
  ) {
    self.id = id
    self.text = text
    self.attachments = attachments
    self.skills = skills
    self.alternate = alternate
    self.hold = hold
  }
}
