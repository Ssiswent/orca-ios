import OrcaCore
import UIKit

/// Where the app was left (navigation/restore/launch-place.ts), so a launch soon after opens there again. A place
/// that two launches in a row never settled on is dropped: it may be what closes the app.
@MainActor
enum LaunchPlace {
  private static let key = "orca.launchPlace.v1"
  private static let within: TimeInterval = 4 * 60 * 60

  private struct Saved: Codable {
    var link: URL?
    var tab: String
    var leftAt: Date
    var attempts: Int
  }

  static func save(_ tabs: HomeTabController) {
    let top = tabs.selectedList?.viewControllers.last { $0 is LaunchPlaceProviding } as? LaunchPlaceProviding
    let saved = Saved(
      link: top?.launchPlace, tab: tabs.selectedTab?.identifier ?? HomeTab.feed.rawValue, leftAt: Date(), attempts: 0)
    UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: key)
  }

  /// Puts the tab back at once and returns the link to what was open on it.
  static func restore(in tabs: HomeTabController) -> URL? {
    guard let data = UserDefaults.standard.data(forKey: key), var saved = try? JSONDecoder().decode(Saved.self, from: data) else { return nil }
    let age = Date().timeIntervalSince(saved.leftAt)
    guard age >= 0, age < within, saved.attempts < 2 else {
      UserDefaults.standard.removeObject(forKey: key)
      return nil
    }
    saved.attempts += 1
    UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: key)
    if let tab = tabs.tabs.first(where: { $0.identifier == saved.tab }) { tabs.selectedTab = tab }
    return saved.link
  }
}

/// A page a launch can open again, as an `orca://open` link.
@MainActor
protocol LaunchPlaceProviding: UIViewController {
  var launchPlace: URL? { get }
}

extension LaunchPlaceProviding {
  func openLink(_ session: HostSession, _ items: [String: String] = [:]) -> URL? {
    var components = URLComponents()
    components.scheme = "orca"
    components.host = "open"
    components.queryItems =
      [URLQueryItem(name: "host", value: (session.computer ?? session).host.id.uuidString)]
      + (session.server.map { [URLQueryItem(name: "server", value: $0.id)] } ?? [])
      + items.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
    return components.url
  }
}
