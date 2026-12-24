import Foundation

/// What each Orca release brought, as Orca publishes it (whats-new/changelog.json, which the desktop's own update card reads).
public struct OrcaReleaseNote: Sendable, Equatable {
  public var version: String
  public var title: String
  public var text: String
  public var page: URL?

  public static let source = URL(string: "https://orca.dev/whats-new/changelog.json")!

  /// The releases past `installed` up to `target`, newest first. Not every release has a note.
  public static func between(_ installed: String, and target: String, in data: Data) -> [OrcaReleaseNote] {
    guard let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { return [] }
    return (json.arrayValue ?? []).compactMap { entry -> OrcaReleaseNote? in
      guard let version = entry["version"]?.stringValue, let title = entry["title"]?.stringValue,
        AppVersion.isNewer(version, than: installed), !AppVersion.isNewer(version, than: target)
      else { return nil }
      let page = entry["releaseNotesUrl"]?.stringValue.flatMap(URL.init).flatMap { $0.scheme == "https" ? $0 : nil }
      return OrcaReleaseNote(version: version, title: title, text: entry["description"]?.stringValue ?? "", page: page)
    }.sorted { AppVersion.isNewer($0.version, than: $1.version) }
  }

  /// The release's own page, whether or not it has a note.
  public static func page(for version: String) -> URL? {
    URL(string: "https://github.com/stablyai/orca/releases/tag/v" + (version.hasPrefix("v") ? String(version.dropFirst()) : version))
  }
}

/// The hours a desktop may be updated on its own: one to six in the morning.
public enum NightHours {
  static let start = 1
  static let end = 6

  public static func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
    (start..<end).contains(calendar.component(.hour, from: date))
  }

  /// When to try next: later this night while there is night left, else as the next one starts.
  public static func next(after date: Date, calendar: Calendar = .current) -> Date {
    let later = date.addingTimeInterval(30 * 60)
    if contains(date, calendar: calendar), contains(later, calendar: calendar) { return later }
    return calendar.nextDate(after: date, matching: DateComponents(hour: start), matchingPolicy: .nextTime) ?? later
  }
}
