import Foundation
import Observation

/// A document open for editing: what was read, what is typed, and saving one over the other
/// (use-mobile-file-preview-save.ts).
@MainActor @Observable
public final class DocumentEdit {
  public enum Source: Sendable, Equatable {
    case file(worktreeId: String, path: String)
    /// A granted file outside the workspace.
    case artifact(worktreeId: String, ResolvedPath.Grant)
    /// A Markdown tab: the desktop editor's text, not the file's.
    case tab(worktreeId: String, tabId: String)

    /// What a kept draft is filed under.
    var key: String {
      switch self {
      case .file(let worktree, let path): "file|\(worktree)|\(path)"
      case .artifact(let worktree, let grant): "artifact|\(worktree)|\(grant.absolutePath)"
      case .tab(let worktree, let tab): "tab|\(worktree)|\(tab)"
      }
    }
  }

  public enum Conflict: Sendable, Equatable { case changed, missing }
  public enum Failure: Error, Sendable, Equatable {
    case notUTF8, cannotOverwrite, changedReload
    case host(String)
  }

  /// Text typed earlier and never saved, found when the document opened.
  public struct Offer: Sendable, Equatable {
    public var text: String
    public var savedAt: Date
    /// The document is still what the text was typed over.
    public var fits: Bool
  }

  public let source: Source
  public private(set) var savedText = ""
  public private(set) var conflict: Conflict?
  public private(set) var failure: Failure?
  public private(set) var isSaving = false
  public private(set) var offer: Offer?
  public var draft = "" {
    didSet { if draft != oldValue, !isTaking { keepDraftSoon() } }
  }
  public var isDirty: Bool { draft != savedText }

  /// Reading a document isn't typing: it leaves the kept draft alone.
  @ObservationIgnored private var isTaking = false
  @ObservationIgnored private var baseline = ""
  @ObservationIgnored private var version = ""
  @ObservationIgnored private var keepTask: Task<Void, Never>?
  @ObservationIgnored private let api: HostAPI
  @ObservationIgnored private let drafts: DocumentDraftStore?
  @ObservationIgnored private var key: String

  public init(source: Source, api: HostAPI, hostId: String, drafts: DocumentDraftStore? = nil) {
    self.source = source
    self.api = api
    self.drafts = drafts
    key = "\(hostId)|\(source.key)"
  }

  /// Takes a fresh read. Unsaved text stays over it, and is then a conflict.
  public func accept(_ text: String, version: String = "") {
    let editor = LineEndings.editorText(text)
    if isDirty, !baseline.isEmpty || !savedText.isEmpty {
      guard text != baseline else { return }
      conflict = .changed
      // Overwriting a tab answers the version it has now.
      self.version = version
      return
    }
    take(text, editor, version: version)
    guard let kept = drafts?.load(key) else { return }
    guard kept.text != editor else {
      drafts?.remove(key)
      return
    }
    offer = Offer(text: kept.text, savedAt: kept.savedAt, fits: kept.base == DiskSignature.of(text))
  }

  private func take(_ text: String, _ editor: String, version: String) {
    baseline = text
    self.version = version
    savedText = editor
    isTaking = true
    draft = editor
    isTaking = false
    conflict = nil
    failure = nil
  }

  public func restoreOffer() {
    guard let offer else { return }
    self.offer = nil
    draft = offer.text
  }

  public func discardOffer() {
    offer = nil
    drafts?.remove(key)
  }

  /// Back to what was read or last saved.
  public func discard() {
    draft = savedText
    conflict = nil
    failure = nil
    keepDraftNow()
  }

  /// Not on every key: a long file is written out whole.
  private func keepDraftSoon() {
    offer = nil
    keepTask?.cancel()
    keepTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(400))
      if !Task.isCancelled { self?.keepDraftNow() }
    }
  }

  /// Writes the unsaved text out, or drops the kept copy once there is none.
  public func keepDraftNow() {
    keepTask?.cancel()
    guard isDirty else {
      if offer == nil { drafts?.remove(key) }
      return
    }
    drafts?.save(key, DocumentDraftStore.Draft(text: draft, base: DiskSignature.of(baseline), savedAt: Date()))
  }

  /// True when the draft reached the document. `overwrite` answers a conflict; a change made after this read is
  /// still refused.
  @discardableResult
  public func save(overwrite: Bool = false) async -> Bool {
    guard !isSaving, overwrite || isDirty else { return false }
    isSaving = true
    failure = nil
    defer { isSaving = false }
    let sent = draft
    var file = LineEndings.fileText(sent, like: baseline)
    do {
      switch source {
      case .tab(let worktree, let tab):
        let document = try await api.saveMarkdownTab(worktreeId: worktree, tabId: tab, version: version, content: file)
        version = document.version
        file = document.content
      case .artifact(let worktree, let grant):
        guard try await api.writeArtifact(worktreeId: worktree, grant: grant, content: file, baseline: baseline) else {
          failure = .changedReload
          return false
        }
      case .file(let worktree, let path):
        var base = baseline
        var allowMissing = overwrite
        if overwrite, conflict == .changed {
          allowMissing = false
          do {
            guard case .text(let now, truncated: false, _) = try await api.readFilePreview(
              worktreeId: worktree, path: path, asImage: false), !now.contains("\u{FFFD}")
            else {
              failure = .cannotOverwrite
              return false
            }
            base = now
          } catch let error as RPCError where error.saysMissing {
            allowMissing = true
          }
        }
        switch try await api.writeFileIfUnchanged(
          worktreeId: worktree, path: path, content: file, baseline: base, allowMissing: allowMissing)
        {
        case .saved: break
        case .notUTF8:
          failure = .notUTF8
          return false
        case .changed:
          conflict = .changed
          return false
        case .missing:
          conflict = .missing
          return false
        }
      }
    } catch let error as RPCError {
      failure = .host(error.message.isEmpty ? error.code : error.message)
      return false
    } catch {
      failure = .host(error.localizedDescription)
      return false
    }
    baseline = file
    conflict = nil
    savedText = sent
    // What was typed during the save is a draft over the new text.
    keepDraftNow()
    return true
  }
}

extension RPCError {
  var saysMissing: Bool {
    let text = "\(code) \(message)".lowercased()
    return ["enoent", "no such file", "not found", "does not exist"].contains(where: text.contains)
  }
}

/// Unsaved document text on this phone, one file each, so it outlives the app.
public struct DocumentDraftStore: Sendable {
  public struct Draft: Codable, Sendable, Equatable {
    public var text: String
    /// Signature of the document it was typed over.
    public var base: String
    public var savedAt: Date
  }

  private let folder: URL

  public init(folder: URL) { self.folder = folder }

  private func file(_ key: String) -> URL {
    // Keys hold whole paths, too long for a file name; the signature is one.
    folder.appendingPathComponent(DiskSignature.of(key) + ".json")
  }

  func load(_ key: String) -> Draft? {
    (try? Data(contentsOf: file(key))).flatMap { try? JSONDecoder().decode(Draft.self, from: $0) }
  }

  func save(_ key: String, _ draft: Draft) {
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try? JSONEncoder().encode(draft).write(to: file(key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  func remove(_ key: String) { try? FileManager.default.removeItem(at: file(key)) }
}
