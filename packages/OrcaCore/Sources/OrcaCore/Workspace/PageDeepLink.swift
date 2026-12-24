import Foundation

/// An `orca://h/<host>/<page>/<workspace>` link, the paths the official app's pages have (mobile/app/h/[hostId]).
public struct PageDeepLink: Sendable, Equatable {
  public enum Page: String, Sendable {
    case session, changes, pr, files
  }

  public var hostId: String
  /// Nil for the computer's own page.
  public var worktreeId: String?
  public var page: Page
  /// The server behind the computer the workspace is on.
  public var server: String?

  public init?(_ url: URL) {
    guard url.scheme?.lowercased() == "orca", let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
    // `orca://h/…` reads the first part as a host, `orca:///h/…` as a path.
    let path = ([url.host()].compactMap { $0 }.filter { !$0.isEmpty } + parts.percentEncodedPath.split(separator: "/").map(String.init))
      .map { $0.removingPercentEncoding ?? $0 }
    guard path.count == 2 || path.count == 4, path[0] == "h" else { return nil }
    let query = { (name: String) in parts.queryItems?.first { $0.name == name }?.value }
    hostId = path[1]
    server = query("executionHost").flatMap { $0.isEmpty || $0 == "local" ? nil : $0 }
    page = .session
    guard path.count == 4 else { return }
    worktreeId = path[3]
    switch path[2] {
    case "session": page = .session
    // Kept from before pull requests moved into Source Control.
    case "pr": page = .pr
    case "source-control": page = query("tab") == "pr" ? .pr : .changes
    case "files": page = .files
    default: return nil
    }
  }

  /// The link this app opens workspaces by.
  public var workspaceURL: URL? {
    var parts = URLComponents()
    parts.scheme = "orca"
    parts.host = "open"
    parts.queryItems = [("host", hostId), ("server", server), ("worktree", worktreeId), ("page", page == .session ? nil : page.rawValue)]
      .compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
    // A plus in a query reads back as itself here; left bare, others read it as a space.
    parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    return parts.url
  }
}
