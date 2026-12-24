import Foundation

/// The links a host sends a phone to open: it is paired, but its URLs are not trusted (connectors/connector-link.ts).
public enum ConnectorLink {
  public static let gitHub = ["github.com"]
  public static let google = ["google.com"]

  /// The https URL when it is on one of `hosts` or under one; any https URL without `hosts`.
  public static func target(_ text: String, on hosts: [String]? = nil) -> URL? {
    guard let parts = URLComponents(string: text), parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
      let host = parts.host?.lowercased(), !host.isEmpty
    else { return nil }
    if let hosts, !hosts.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) { return nil }
    return parts.url
  }

  /// Google's console, signed in as `account`.
  public static func googleConsole(_ text: String, account: String) -> URL? {
    guard let url = target(text, on: google), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
    parts.queryItems = (parts.queryItems ?? []).filter { $0.name != "authuser" } + [URLQueryItem(name: "authuser", value: account)]
    return parts.url
  }
}

/// "Open Orca"'s link back from a sign-in this phone's browser ran: `orca://linear/link?t=…`.
public struct ConnectorReturnLink: Sendable, Equatable {
  /// `linear`, `github`, `slack` or `discord`.
  public var source: String
  public var token: String

  public init?(_ url: URL) {
    guard url.scheme?.lowercased() == "orca", let host = url.host?.lowercased(), ["linear", "github", "slack", "discord"].contains(host),
      url.path == "/link",
      let token = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "t" })?.value,
      token.wholeMatch(of: /[A-Za-z0-9_\-]{1,512}/) != nil
    else { return nil }
    source = host
    self.token = token
  }

  /// Anything else is a stray that mustn't disturb a live sign-in.
  public var redeemable: Bool { token.utf8.count == 43 }
}

/// What a finished Linear or GitHub sign-in linked.
public struct ConnectedAccount: Sendable, Equatable {
  /// Linear's workspace it was for.
  public var workspaceId: String?
  /// GitHub's: `requested` when an owner still has to approve the install.
  public var install: String?
}

public enum ConnectTripState: Sendable, Equatable {
  case waiting
  /// Nil: the host had no way to take the return, so it ends in Orca there.
  case linked(ConnectedAccount?)
  case refused(ConnectorFailure)

  init(_ json: JSONValue) {
    guard json["state"] == "done", let result = json["result"] else {
      self = .waiting
      return
    }
    guard result["ok"]?.boolValue == true else {
      self = .refused(ConnectorFailure(code: result["error"]?.stringValue ?? "failed", detail: result["detail"]?.stringValue))
      return
    }
    self = .linked(ConnectedAccount(result["value"]))
  }
}

extension ConnectedAccount {
  init?(_ json: JSONValue?) {
    guard let json, json.objectValue != nil else { return nil }
    self.init(workspaceId: json["workspace"]?["id"]?.stringValue, install: json["install"]?.stringValue)
  }
}

extension HostAPI {
  /// `onPhone`: "Open Orca" brings the result back to this phone instead of the host's own port.
  public func startConnect(source: String, switchAccount: Bool, onPhone: Bool = false) async throws -> (tripId: String, url: String) {
    var params: [String: JSONValue] = ["source": .string(source), "switchAccount": .bool(switchAccount)]
    if onPhone { params["returnTo"] = "client" }
    let value = try await connector("bots.connect.start", .object(params))
    guard let tripId = value["tripId"]?.stringValue, let url = value["authorizeUrl"]?.stringValue else { throw Self.invalidBotReply }
    return (tripId, url)
  }

  public func waitConnect(tripId: String) async throws -> ConnectTripState {
    ConnectTripState(try await connection.request("bots.connect.wait", ["tripId": .string(tripId)], timeout: .seconds(60)))
  }

  public func cancelConnect(source: String) async {
    _ = try? await connection.request("bots.connect.cancel", ["source": .string(source)])
  }

  /// The host redeems it as its own account.
  public func redeemConnect(source: String, token: String) async throws -> ConnectedAccount? {
    ConnectedAccount(try await connector("bots.connect.redeem", ["source": .string(source), "result": .string(token)]))
  }

  /// Opens a page in Orca's browser in a workspace; the host's name for the page.
  public func openHostPage(worktreeId: String, url: String) async throws -> String? {
    let reply = try await connection.request(
      "browser.tabCreate", ["worktree": .string("id:\(worktreeId)"), "url": .string(url), "activate": true], timeout: .seconds(30))
    return reply["browserPageId"]?.stringValue
  }

  public func setLinearDefaultBot(workspaceId: String, botId: String?) async throws {
    try await connector("bots.linear.setDefaultBot", ["workspaceId": .string(workspaceId), "botId": botId.map(JSONValue.string) ?? .null])
  }

  public func unlinkLinear(workspaceId: String) async throws {
    try await connector("bots.linear.unlink", ["workspaceId": .string(workspaceId)])
  }

  public func setGitHubDefaultBot(userId: String, botId: String?) async throws {
    try await connector("bots.github.setDefaultBot", ["botId": botId.map(JSONValue.string) ?? .null, "userId": .string(userId)])
  }

  public func unlinkGitHub(userId: String) async throws { try await connector("bots.github.unlink", ["userId": .string(userId)]) }

  /// iMessage's status when it answers for this bot; the phone only ever asks.
  public func iMessageStatus(botId: String) async throws -> String? {
    let card = try await connector("bots.imessage.setup", ["action": "state"])
    return card["botId"]?.stringValue == botId ? card["status"]?.stringValue : nil
  }
}
