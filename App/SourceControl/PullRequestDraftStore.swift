import OrcaCore
import UIKit

/// What someone wrote for a pull request and hasn't sent (src/drafts/durable-draft-*): it outlives Cancel and the
/// app, on this device only.
@MainActor
enum PullRequestDraftStore {
  struct Create: Codable, Equatable {
    var title: String
    var body: String
    var base: String
    var draft: Bool
  }

  private struct Text: Codable {
    var text: String
    /// The text it was typed over; a draft of an older version isn't put back over a newer one.
    var against: String
  }

  private static func key(_ parts: String...) -> String { "orca.prDraft." + parts.joined(separator: "|") }

  private static func read<T: Decodable>(_ key: String) -> T? {
    UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
  }

  private static func write<T: Encodable>(_ value: T?, to key: String) {
    guard let data = value.flatMap({ try? JSONEncoder().encode($0) }) else {
      UserDefaults.standard.removeObject(forKey: key)
      return
    }
    UserDefaults.standard.set(data, forKey: key)
  }

  static func create(host: String, worktreeId: String, branch: String) -> Create? {
    read(key("create", host, worktreeId, branch))
  }

  static func saveCreate(_ draft: Create?, host: String, worktreeId: String, branch: String) {
    write(draft, to: key("create", host, worktreeId, branch))
  }

  /// Gives `sheet` the text kept for `field` of `pr`, and keeps what is typed in it until it is sent.
  static func attach(to sheet: PullRequestTextSheet, pr: PullRequestInfo?, field: String) {
    guard let url = pr?.url, !url.isEmpty else { return }
    let key = key("text", url, field)
    let against = sheet.initial
    if let kept: Text = read(key), kept.against == against, !kept.text.isEmpty { sheet.draft = kept.text }
    sheet.keepDraft = { text in
      write(text.flatMap { $0.isEmpty || $0 == against ? nil : Text(text: $0, against: against) }, to: key)
    }
  }
}
