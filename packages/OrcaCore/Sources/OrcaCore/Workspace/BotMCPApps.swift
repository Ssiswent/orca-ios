import Foundation

/// A vendor's own MCP server that Add a connector lists (shared/bots/bot-mcp-apps.ts).
public struct BotMCPApp: Sendable, Equatable, Identifiable {
  public enum Category: String, Sendable, CaseIterable { case coding, chat, monitoring, docs, mail, sales, design }

  /// `name` is the vendor's own name for the site; `value` fills the blank.
  public struct Site: Sendable, Equatable {
    public var name: String
    public var place: String
    public var value: String
  }

  /// A blank in the app's URL: a site picked from a list, or an optional host typed in.
  public struct Blank: Sendable, Equatable {
    public var key: String
    public var label: String
    public var fallback: String
    public var sites: [Site] = []
    public var placeholder = ""
    public var hint = ""
  }

  /// The tool's name on the bot.
  public var id: String
  public var name: String
  var url: String
  public var category: Category
  /// False when the server takes no sign-in.
  public var signsIn = true
  /// The same app's slugs in Composio's catalog, so it is listed once.
  public var composio: [String] = []
  public var blank: Blank?

  /// The server's address with its blank filled by `value`, or by the default.
  public func address(_ value: String? = nil) -> String {
    guard let blank else { return url }
    return url.replacingOccurrences(of: "{\(blank.key)}", with: value.flatMap { $0.isEmpty ? nil : $0 } ?? blank.fallback)
  }

  /// Which site or host an added URL is at; nil at the default, or for a URL this app doesn't make.
  public func tag(of added: String) -> String? {
    guard let blank, let host = ToolNaming.host(added) else { return nil }
    func makes(_ value: String?) -> Bool { Self.same(address(value), added) }
    guard !makes(nil) else { return nil }
    return blank.sites.isEmpty ? (makes(host) ? host : nil) : blank.sites.first { makes($0.value) }?.name
  }

  private static func same(_ a: String, _ b: String) -> Bool {
    func path(_ url: String) -> String { URLComponents(string: url).map { $0.path.isEmpty ? "/" : $0.path } ?? "" }
    return ToolNaming.origin(a) == ToolNaming.origin(b) && path(a) == path(b) && URLComponents(string: b)?.query == nil
  }

  /// A typed address as a host and optional port: a bare authority, or a pasted URL whose path is dropped.
  /// Empty for nothing typed; nil for what isn't a host.
  public static func host(typed: String) -> String? {
    let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return "" }
    let hasScheme = text.prefixMatch(of: /[a-z][a-z0-9+.\-]*:/.ignoresCase()) != nil
      && text.prefixMatch(of: /[^:\/?#]+:\d+(?:[\/?#]|$)/) == nil
    if hasScheme, !ToolNaming.isURL(text) { return nil }
    let url = hasScheme ? "https://" + text.replacing(/^https?:\/\//.ignoresCase(), with: "") : "https://\(text)"
    guard let parts = URLComponents(string: url), let host = parts.host, !host.isEmpty, !host.contains(" "), parts.user == nil,
      parts.password == nil, parts.port != 0
    else { return nil }
    return ToolNaming.host(url)
  }

  public static let all: [BotMCPApp] = [
    BotMCPApp(
      id: "vercel", name: "Vercel", url: "https://mcp.vercel.com", category: .coding),
    BotMCPApp(
      id: "sentry", name: "Sentry", url: "https://mcp.sentry.dev/mcp", category: .monitoring, composio: ["sentry"]),
    BotMCPApp(
      id: "datadog", name: "Datadog", url: "https://mcp.{site}/v1/mcp", category: .monitoring,
      blank: Blank(
        key: "site", label: "Datadog site", fallback: "datadoghq.com",
        sites: [
          Site(name: "US1", place: "US East", value: "datadoghq.com"),
          Site(name: "US3", place: "US West", value: "us3.datadoghq.com"),
          Site(name: "US5", place: "US Central", value: "us5.datadoghq.com"),
          Site(name: "EU", place: "Europe", value: "datadoghq.eu"),
          Site(name: "AP1", place: "Japan", value: "ap1.datadoghq.com"),
          Site(name: "AP2", place: "Australia", value: "ap2.datadoghq.com"),
          Site(name: "UK1", place: "United Kingdom", value: "uk1.datadoghq.com"),
        ])),
    BotMCPApp(
      id: "posthog", name: "PostHog", url: "https://mcp.posthog.com/mcp", category: .monitoring),
    BotMCPApp(
      id: "cloudflare", name: "Cloudflare", url: "https://mcp.cloudflare.com/mcp", category: .coding),
    BotMCPApp(
      id: "supabase", name: "Supabase", url: "https://mcp.supabase.com/mcp", category: .coding),
    BotMCPApp(
      id: "neon", name: "Neon", url: "https://mcp.neon.tech/mcp", category: .coding),
    BotMCPApp(
      id: "netlify", name: "Netlify", url: "https://mcp.netlify.com/mcp", category: .coding),
    BotMCPApp(
      id: "gitlab", name: "GitLab", url: "https://{host}/api/v4/mcp", category: .coding,
      blank: Blank(
        key: "host", label: "GitLab address (optional)", fallback: "gitlab.com", placeholder: "gitlab.example.com", hint: "For self-managed or Dedicated. Leave empty for GitLab.com.")),
    BotMCPApp(
      id: "context7", name: "Context7", url: "https://mcp.context7.com/mcp", category: .coding, signsIn: false),
    BotMCPApp(
      id: "atlassian", name: "Atlassian", url: "https://mcp.atlassian.com/v2/mcp", category: .docs, composio: ["jira", "confluence"]),
    BotMCPApp(
      id: "notion", name: "Notion", url: "https://mcp.notion.com/mcp", category: .docs, composio: ["notion"]),
    BotMCPApp(
      id: "stripe", name: "Stripe", url: "https://mcp.stripe.com", category: .sales, composio: ["stripe"]),
    BotMCPApp(
      id: "clickup", name: "ClickUp", url: "https://mcp.clickup.com/mcp", category: .docs, composio: ["clickup"]),
    BotMCPApp(
      id: "airtable", name: "Airtable", url: "https://mcp.airtable.com/mcp", category: .docs, composio: ["airtable"]),
    BotMCPApp(
      id: "todoist", name: "Todoist", url: "https://ai.todoist.net/mcp", category: .docs, composio: ["todoist"]),
    BotMCPApp(
      id: "zapier", name: "Zapier", url: "https://mcp.zapier.com/api/v1/connect", category: .docs),
    BotMCPApp(
      id: "granola", name: "Granola", url: "https://mcp.granola.ai/mcp", category: .mail),
    BotMCPApp(
      id: "intercom", name: "Intercom", url: "https://mcp.{site}/mcp", category: .sales, composio: ["intercom"],
      blank: Blank(
        key: "site", label: "Intercom region", fallback: "intercom.com",
        sites: [
          Site(name: "US", place: "United States", value: "intercom.com"),
          Site(name: "EU", place: "Europe", value: "eu.intercom.com"),
        ])),
  ]
}
