import Foundation

/// An app Composio offers.
public struct ComposioApp: Sendable, Equatable, Identifiable {
  public var slug: String
  public var name: String
  public var id: String { slug }

  public init(slug: String, name: String) {
    self.slug = slug
    self.name = name
  }

  /// The popular ones, listed before a key (shared/composio/composio-curated-apps.ts).
  public static let curated: [ComposioApp] = [
    ("outlook", "Outlook"), ("microsoft_teams", "Teams"), ("notion", "Notion"), ("jira", "Jira"), ("hubspot", "HubSpot"),
    ("salesforce", "Salesforce"), ("asana", "Asana"), ("airtable", "Airtable"), ("zendesk", "Zendesk"), ("figma", "Figma"),
    ("stripe", "Stripe"), ("dropbox", "Dropbox"), ("one_drive", "OneDrive"), ("confluence", "Confluence"), ("clickup", "ClickUp"),
    ("monday", "Monday"), ("intercom", "Intercom"), ("zoom", "Zoom"), ("calendly", "Calendly"), ("trello", "Trello"),
    ("sentry", "Sentry"), ("box", "Box"), ("miro", "Miro"), ("reddit", "Reddit"),
  ].map { ComposioApp(slug: $0.0, name: $0.1) }

  static func name(_ slug: String, _ given: String?) -> String { curated.first { $0.slug == slug }?.name ?? given ?? slug }

  public static let keysPage = "https://dashboard.composio.dev/~/project/settings/api-keys"
  public static let authConfigsPage = "https://dashboard.composio.dev/~/project/auth-configs"
}

public struct ComposioCatalogPage: Sendable, Equatable {
  public var apps: [ComposioApp]
  public var next: String?
}

/// Composio's calls, keyed on the host; bots never see the key.
extension HostAPI {
  /// The key's state and the bot's sign-ins; a failed read keeps what `before` knew.
  public func composio(botId: String, before: ComposioFacts = ComposioFacts()) async throws -> ComposioFacts {
    var facts = before
    let status = try await connection.request("bots.composio.status", ["botId": .string(botId)])
    guard let key = status["key"]?.stringValue else { throw Self.invalidBotReply }
    facts.key = key
    facts.added = status["added"]?.boolValue ?? false
    facts.unread = false
    guard key == "ok" else { return facts }
    do {
      let reply = try await connection.request("bots.composio.connections", ["botId": .string(botId)], timeout: .seconds(60))
      facts.connections = (reply["connections"]?.arrayValue ?? []).compactMap(ComposioConnection.init)
      facts.pending = Dictionary(
        (reply["pending"]?.arrayValue ?? []).compactMap { entry in
          entry["app"]?.stringValue.flatMap { app in entry["url"]?.stringValue.map { (app, $0) } }
        }, uniquingKeysWith: { $1 })
    } catch { facts.unread = true }
    return facts
  }

  /// `own` when the owner adds a developer app at Composio first, `none` when there is nothing to sign in to.
  public func composioSignIn(botId: String, app: String) async throws -> String {
    try await connection.request("bots.composio.app", ["botId": .string(botId), "app": .string(app)], timeout: .seconds(60))["signIn"]?.stringValue
      ?? "composio"
  }

  /// Starts an app's sign-in; the host waits for it and the phone opens the page.
  public func connectComposio(botId: String, app: String) async throws -> String {
    let reply = try await connection.request("bots.composio.connect", ["botId": .string(botId), "app": .string(app)], timeout: .seconds(60))
    guard let url = reply["url"]?.stringValue else { throw Self.invalidBotReply }
    return url
  }

  /// Gives the bot its Composio tool, for an app with nothing to sign in to.
  public func addComposio(botId: String) async throws {
    _ = try await connection.request("bots.composio.add", ["botId": .string(botId)], timeout: .seconds(60))
  }

  /// Checks the key with Composio, then saves it.
  public func setComposioKey(_ key: String) async throws {
    _ = try await connection.request("bots.composio.setKey", ["key": .string(key)], timeout: .seconds(60))
  }

  public func disconnectComposio(botId: String, accountId: String) async throws {
    _ = try await connection.request(
      "bots.composio.disconnect", ["botId": .string(botId), "accountId": .string(accountId)], timeout: .seconds(60))
  }

  public func composioApps(botId: String, search: String, cursor: String?) async throws -> ComposioCatalogPage {
    var params: [String: JSONValue] = ["botId": .string(botId)]
    if !search.isEmpty { params["search"] = .string(search) }
    if let cursor { params["cursor"] = .string(cursor) }
    let reply = try await connection.request("bots.composio.apps", .object(params), timeout: .seconds(60))
    return ComposioCatalogPage(
      apps: (reply["apps"]?.arrayValue ?? []).compactMap { entry in
        entry["slug"]?.stringValue.flatMap { slug in entry["name"]?.stringValue.map { ComposioApp(slug: slug, name: $0) } }
      }, next: reply["nextCursor"]?.stringValue)
  }
}
