import Foundation

/// An HTML or Markdown file the user published from Orca (`artifacts.mobileList` row).
public struct PublishedArtifact: Sendable, Equatable, Identifiable {
  public var id: String
  public var shareURL: URL
  public var title: String
  public var originalFileName: String?
  public var isMarkdown: Bool
  /// HTML pages open at a desktop width first.
  public var isHTML: Bool
  public var updatedAt: Date?
  public var expiresAt: Date?

  init?(_ json: JSONValue) {
    // Only Orca's own share pages are opened in the app.
    let address = #"^https://(share\.onorca\.dev|share\.orca\.dev|share-staging\.onorca\.dev|staging\.share\.onorca\.dev)/a/[A-Za-z0-9_-]{1,128}$"#
    guard let share = json["shareUrl"]?.stringValue, share.range(of: address, options: .regularExpression) != nil,
      let shareURL = URL(string: share), let artifact = json["artifact"], let slug = artifact["slug"]?.stringValue, !slug.isEmpty
    else { return nil }
    id = slug
    self.shareURL = shareURL
    originalFileName = artifact["originalFileName"]?.stringValue
    let title = artifact["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    self.title = [title, originalFileName ?? ""].first { !$0.isEmpty } ?? slug
    isMarkdown = artifact["sourceContentType"]?.stringValue == "text/markdown"
    isHTML = artifact["sourceContentType"]?.stringValue == "text/html"
    updatedAt = artifact["updatedAt"]?.stringValue.flatMap(Self.date)
    expiresAt = artifact["expiresAt"]?.stringValue.flatMap(Self.date)
  }

  public func isExpired(now: Date) -> Bool { expiresAt.map { $0 <= now } ?? false }

  func matches(_ query: String) -> Bool {
    title.localizedCaseInsensitiveContains(query) || originalFileName?.localizedCaseInsensitiveContains(query) == true
  }

  private static func date(_ text: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: text) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: text)
  }
}

/// The loaded pages of one computer's artifacts (mobile/src/artifacts/use-artifact-library.ts).
public struct ArtifactLibrary: Sendable, Equatable {
  public enum Refusal: Error, Sendable, Equatable { case signIn, disabled, unconfigured, checkFailed }
  public enum Age: Sendable, CaseIterable { case today, week, older }

  public private(set) var items: [PublishedArtifact] = []
  public private(set) var nextCursor: String?
  private var cursors: Set<String> = []

  public init() {}

  public mutating func append(_ page: ArtifactPage) {
    var known = Set(items.map(\.id))
    items += page.items.filter { known.insert($0.id).inserted }
    items.sort { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
    // A cursor seen before would page in circles.
    nextCursor = page.nextCursor.flatMap { cursors.insert($0).inserted ? $0 : nil }
  }

  public func matching(_ query: String) -> [PublishedArtifact] { items.filter { $0.matches(query) } }

  /// Today, the seven days before it, and the rest, by local midnight.
  public func byAge(now: Date, calendar: Calendar = .current) -> [(age: Age, items: [PublishedArtifact])] {
    let today = calendar.startOfDay(for: now)
    let week = calendar.date(byAdding: .day, value: -7, to: today) ?? today
    let groups = Dictionary(grouping: items) { item -> Age in
      let updated = item.updatedAt ?? .distantPast
      return updated >= today ? .today : updated >= week ? .week : .older
    }
    return Age.allCases.compactMap { age in groups[age].map { (age, $0) } }
  }
}

public struct ArtifactPage: Sendable, Equatable {
  public var items: [PublishedArtifact]
  public var nextCursor: String?
}

extension HostAPI {
  /// Whether this computer can list artifacts; a refusal or an older host is no.
  public func artifactsAvailable() async throws -> Bool {
    do {
      return try await connection.request("artifacts.mobileAvailability", [:], timeout: .seconds(5)).boolValue == true
    } catch is RPCError {
      return false
    }
  }

  public func artifacts(cursor: String? = nil) async throws -> ArtifactPage {
    let reply = try await connection.request(
      "artifacts.mobileList", cursor.map { ["cursor": .string($0)] } ?? [:], timeout: .seconds(65))
    switch reply["status"]?.stringValue {
    case "ok":
      let page = reply["value"]
      return ArtifactPage(
        items: (page?["artifacts"]?.arrayValue ?? []).compactMap(PublishedArtifact.init),
        nextCursor: page?["nextCursor"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 })
    case "reconnect-required": throw ArtifactLibrary.Refusal.signIn
    case "disabled": throw ArtifactLibrary.Refusal.disabled
    case "unconfigured": throw ArtifactLibrary.Refusal.unconfigured
    default: throw RPCError(code: "unreadable_reply", message: "", data: nil)
    }
  }
}
