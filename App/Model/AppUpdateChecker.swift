import OrcaCore
import UIKit

/// Whether a newer build of this app is out (app-update/app-update-checker.ts): once a day in front, an hour after a
/// failure, and whenever asked. This app is given out through its own GitHub releases, so that is what it reads.
@MainActor @Observable
final class AppUpdateChecker {
  static let shared = AppUpdateChecker()

  struct Release: Codable, Equatable {
    let version: String
    let url: URL
  }

  enum Outcome { case available, upToDate, failed }

  static let releasesPage = URL(string: "https://github.com/huami1314/orca-ios/releases")!
  private static let latestRelease = URL(string: "https://api.github.com/repos/huami1314/orca-ios/releases/latest")!
  private static let interval: TimeInterval = 24 * 60 * 60
  private static let retry: TimeInterval = 60 * 60

  static let installedVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

  private(set) var lastCheckedAt: Date?
  private(set) var checking = false
  private var latest: Release?
  private var dismissedVersion: String?
  @ObservationIgnored private var nextDue = Date.distantPast
  @ObservationIgnored private var inFlight: Task<Outcome, Never>?
  @ObservationIgnored private let defaults = UserDefaults.standard

  /// Newer than what is installed; installing it clears this.
  var available: Release? {
    latest.flatMap { AppVersion.isNewer($0.version, than: Self.installedVersion) ? $0 : nil }
  }

  /// What Home offers: dismissing hides only that version.
  var undismissed: Release? { available.flatMap { $0.version == dismissedVersion ? nil : $0 } }

  private init() {
    lastCheckedAt = defaults.object(forKey: "orca.appUpdate.lastCheckedAt") as? Date
    latest = defaults.data(forKey: "orca.appUpdate.latest").flatMap { try? JSONDecoder().decode(Release.self, from: $0) }
    dismissedVersion = defaults.string(forKey: "orca.appUpdate.dismissedVersion")
    // A check time ahead of a clock since corrected would put the next one off.
    if let lastCheckedAt, lastCheckedAt <= Date() { nextDue = lastCheckedAt + Self.interval }
  }

  func checkIfDue() {
    guard Date() >= nextDue else { return }
    Task { await check() }
  }

  func dismiss(_ release: Release) {
    dismissedVersion = release.version
    defaults.set(release.version, forKey: "orca.appUpdate.dismissedVersion")
  }

  /// Checks now, joining one already under way.
  @discardableResult
  func check() async -> Outcome {
    if let inFlight { return await inFlight.value }
    checking = true
    let task = Task { await self.read() }
    inFlight = task
    let outcome = await task.value
    inFlight = nil
    checking = false
    return outcome
  }

  private func read() async -> Outcome {
    var request = URLRequest(url: Self.latestRelease, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    struct Reply: Decodable {
      let tag_name: String
      let html_url: URL
    }
    guard let (data, response) = try? await URLSession.shared.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
      let reply = try? JSONDecoder().decode(Reply.self, from: data), reply.html_url.host() == "github.com"
    else {
      nextDue = Date() + Self.retry
      return .failed
    }
    let version = reply.tag_name.hasPrefix("v") ? String(reply.tag_name.dropFirst()) : reply.tag_name
    latest = Release(version: version, url: reply.html_url)
    let now = Date()
    lastCheckedAt = now
    nextDue = now + Self.interval
    defaults.set(now, forKey: "orca.appUpdate.lastCheckedAt")
    defaults.set(try? JSONEncoder().encode(latest), forKey: "orca.appUpdate.latest")
    return available == nil ? .upToDate : .available
  }
}
