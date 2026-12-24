import Foundation

/// What was dictated or sent to a chat, to put into a terminal again. Newest first, on this device only.
/// Mirrors `terminal-input-history.ts` in stablyai/orca.
@MainActor
public final class TerminalInputHistory {
  public enum Source: String, Sendable, Codable {
    case dictation
    case chat
  }

  public struct Entry: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let text: String
    public let source: Source
    public let at: Date

    /// Line breaks press Enter in a program that did not ask for bracketed pastes.
    public var hasLineBreaks: Bool { text.contains(where: \.isNewline) }
    public var endsWithLineBreak: Bool { text.last?.isNewline == true }
  }

  public static let shared = TerminalInputHistory()
  public static let didChange = Notification.Name("OrcaTerminalInputHistoryDidChange")

  static let limit = 50
  static let entryLimit = 64 * 1024
  private static let key = "orca.terminalInputHistory"

  public private(set) var entries: [Entry]
  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    entries = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
  }

  /// The same text again moves to the top.
  public func record(_ text: String, source: Source, at date: Date = .now) {
    // One very long message may not push the rest out.
    guard text.contains(where: { !$0.isWhitespace }), text.utf8.count <= Self.entryLimit else { return }
    save([Entry(id: UUID().uuidString, text: text, source: source, at: date)] + entries.filter { $0.text != text })
  }

  public func remove(_ id: Entry.ID) {
    save(entries.filter { $0.id != id })
  }

  public func clear() {
    save([])
  }

  private func save(_ next: [Entry]) {
    entries = Array(next.prefix(Self.limit))
    defaults.set(try? JSONEncoder().encode(entries), forKey: Self.key)
    NotificationCenter.default.post(name: Self.didChange, object: self)
  }
}
