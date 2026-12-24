import OrcaCore
import UIKit

/// How a tool or MCP server's sign-in and problems read (tools/bot-tool-words.ts, shared/bot-tools.ts).
@MainActor
enum ToolText {
  static func line(_ face: ToolSignInFace?, host: String) -> String? {
    switch face {
    case .signedIn: String(localized: "bots.tools.face.signedIn", defaultValue: "Signed in")
    case .needsSignIn: String(localized: "bots.tools.face.needsSignIn", defaultValue: "Needs sign-in")
    case .signInAgain: String(localized: "bots.tools.face.signInAgain", defaultValue: "Sign in again")
    case .waiting: String(localized: "bots.tools.face.finishInBrowser", defaultValue: "Finish in browser")
    case .finishing: String(localized: "bots.tools.face.finishing", defaultValue: "Finishing sign-in…")
    case .updateNeeded: String(localized: "bots.tools.face.updateHost", defaultValue: "Update Orca on \(host)")
    case .unreachable: String(localized: "bots.tools.face.cantReach", defaultValue: "Can’t reach")
    case .unsupported: String(localized: "bots.tools.face.unsupported", defaultValue: "This app isn’t supported yet")
    case nil: nil
    }
  }

  /// The button that starts a sign-in, when the face calls for one.
  static func action(_ face: ToolSignInFace?) -> String? {
    switch face {
    case .needsSignIn, .signInAgain: String(localized: "bots.tools.signIn.action", defaultValue: "Sign in")
    case .unreachable: String(localized: "bots.tools.tryAgain", defaultValue: "Try again")
    default: nil
    }
  }

  static func failure(_ failure: ToolSignInFailure, host: String) -> String {
    switch failure {
    case .unsupported: String(localized: "bots.tools.signInFailure.unsupported", defaultValue: "This app isn’t supported yet.")
    case .unavailable:
      String(
        localized: "bots.tools.signInFailure.unavailable", defaultValue: "Can’t reach this app. Check the address, then try again.")
    case .noTool: String(localized: "bots.tools.signInFailure.noTool", defaultValue: "This bot no longer has that tool.")
    case .desktopOnly: String(localized: "bots.tools.signInFailure.desktopOnly", defaultValue: "Sign in from Orca on \(host).")
    case .denied: String(localized: "bots.tools.signInFailure.denied", defaultValue: "Access wasn’t allowed.")
    case .expired: String(localized: "bots.tools.signInFailure.expired", defaultValue: "The sign-in expired. Try again.")
    case .cancelled, .issuerMismatch, .refused, .superseded:
      String(localized: "bots.tools.signInFailure.couldNotSignIn", defaultValue: "Couldn’t sign in. Try again.")
    }
  }

  /// Orca's own words for a cause it knows, else the host's.
  static func detail(_ problem: ToolProblem?) -> String? {
    guard let problem else { return nil }
    if problem.lostLogin { return String(localized: "bots.tools.lostLogin", defaultValue: "Saved sign-in or key is missing") }
    return problem.detail.flatMap { $0.isEmpty ? nil : $0 }
  }

  static let keyMissing = String(localized: "bots.tools.keyMissing", defaultValue: "Saved key is missing")

  static func trouble(_ problem: ToolProblem) -> String {
    problem.kind == .failed
      ? String(localized: "bots.tools.wontStart", defaultValue: "Won’t start")
      : String(localized: "bots.tools.unconfirmed", defaultValue: "Not confirmed")
  }

  static func problem(_ problem: ToolDraft.Problem) -> String {
    switch problem {
    case .invalid: String(localized: "bots.tools.input.invalid", defaultValue: "Enter a valid server name and URL or executable.")
    case .namesRepeat:
      String(localized: "bots.tools.input.namesRepeat", defaultValue: "Each header or environment name must be unique.")
    case .rowInvalid:
      String(
        localized: "bots.tools.input.rowInvalid", defaultValue: "Enter a valid name and value for every row, or remove the row.")
    case .destinationChanged:
      String(
        localized: "bots.failures.toolDestinationChanged",
        defaultValue: "The credential destination changed. Re-enter saved values or remove their rows.")
    }
  }

  /// A tool call's refusal, in the host's words when it gave any.
  static func error(_ error: Error, session: HostSession) -> String {
    if session.connectionState != .connected {
      return String(localized: "bots.items.write.offline", defaultValue: "\(session.name) is offline.")
    }
    if (error as? RPCError)?.data?["botFailure"] != nil { return BotFailureText.text(error) }
    let message = (error as? RPCError)?.message ?? ""
    return message.isEmpty ? String(localized: "bots.errors.generic", defaultValue: "Something went wrong. Try again.") : message
  }

  static func signedIn(_ app: String) -> String { String(localized: "bots.tools.signedInTo", defaultValue: "Signed in to \(app)") }

  /// What an app does, before it is added (shared/bots/bot-app-lines.ts).
  static func line(ofApp id: String) -> String? {
    switch id {
    case "slack": String(localized: "bots.apps.line.slack", defaultValue: "Messages and mentions")
    case "github": String(localized: "bots.apps.line.github", defaultValue: "Mentions and events on issues and PRs")
    case "linear": String(localized: "bots.apps.line.linear", defaultValue: "Assigned issues and mentions")
    case "google": String(localized: "bots.apps.line.google", defaultValue: "Gmail, Calendar and Drive, as you")
    case "vercel": String(localized: "bots.apps.line.vercel", defaultValue: "Check deployments and read their logs")
    case "sentry": String(localized: "bots.apps.line.sentry", defaultValue: "Look into errors and the events behind them")
    case "datadog": String(localized: "bots.apps.line.datadog", defaultValue: "Search logs, metrics and monitors")
    case "posthog": String(localized: "bots.apps.line.posthog", defaultValue: "Query product analytics and feature flags")
    case "cloudflare": String(localized: "bots.apps.line.cloudflare", defaultValue: "Manage Workers, DNS and the rest of an account")
    case "supabase": String(localized: "bots.apps.line.supabase", defaultValue: "Query databases and manage projects")
    case "neon": String(localized: "bots.apps.line.neon", defaultValue: "Run SQL and manage Postgres branches")
    case "netlify": String(localized: "bots.apps.line.netlify", defaultValue: "Deploy sites and check their builds")
    case "gitlab": String(localized: "bots.apps.line.gitlab", defaultValue: "Read and update issues and merge requests")
    case "context7": String(localized: "bots.apps.line.context7", defaultValue: "Current docs and examples for code libraries")
    case "atlassian": String(localized: "bots.apps.line.atlassian", defaultValue: "Jira issues and Confluence pages")
    case "notion": String(localized: "bots.apps.line.notion", defaultValue: "Search, read and edit pages")
    case "stripe": String(localized: "bots.apps.line.stripe", defaultValue: "Look up payments, customers and subscriptions")
    case "clickup": String(localized: "bots.apps.line.clickup", defaultValue: "Manage tasks, lists and docs")
    case "airtable": String(localized: "bots.apps.line.airtable", defaultValue: "Query and edit bases, tables and records")
    case "todoist": String(localized: "bots.apps.line.todoist", defaultValue: "Add, sort and complete tasks")
    case "zapier": String(localized: "bots.apps.line.zapier", defaultValue: "Run actions in the apps you set up in Zapier")
    case "granola": String(localized: "bots.apps.line.granola", defaultValue: "Search meeting notes and transcripts")
    case "intercom": String(localized: "bots.apps.line.intercom", defaultValue: "Search conversations, contacts and articles")
    default: nil
    }
  }

  /// What one of Composio's popular apps holds.
  static func line(ofComposio slug: String) -> String? {
    switch slug {
    case "outlook": String(localized: "bots.apps.composioLine.outlook", defaultValue: "Mail, calendar and contacts")
    case "microsoft_teams": String(localized: "bots.apps.composioLine.microsoft_teams", defaultValue: "Chats, channels and meetings")
    case "notion": String(localized: "bots.apps.composioLine.notion", defaultValue: "Pages, databases and comments")
    case "jira": String(localized: "bots.apps.composioLine.jira", defaultValue: "Issues, projects and sprints")
    case "hubspot": String(localized: "bots.apps.composioLine.hubspot", defaultValue: "Contacts, companies, deals and tickets")
    case "salesforce": String(localized: "bots.apps.composioLine.salesforce", defaultValue: "Accounts, leads and opportunities")
    case "asana": String(localized: "bots.apps.composioLine.asana", defaultValue: "Tasks, projects and comments")
    case "airtable": String(localized: "bots.apps.composioLine.airtable", defaultValue: "Bases, tables and records")
    case "zendesk": String(localized: "bots.apps.composioLine.zendesk", defaultValue: "Tickets, users and help center articles")
    case "figma": String(localized: "bots.apps.composioLine.figma", defaultValue: "Files, comments and components")
    case "stripe": String(localized: "bots.apps.composioLine.stripe", defaultValue: "Payments, customers and invoices")
    case "dropbox": String(localized: "bots.apps.composioLine.dropbox", defaultValue: "Files and folders")
    case "one_drive": String(localized: "bots.apps.composioLine.one_drive", defaultValue: "Files and folders")
    case "confluence": String(localized: "bots.apps.composioLine.confluence", defaultValue: "Pages, spaces and comments")
    case "clickup": String(localized: "bots.apps.composioLine.clickup", defaultValue: "Tasks, lists and docs")
    case "monday": String(localized: "bots.apps.composioLine.monday", defaultValue: "Boards, items and updates")
    case "intercom": String(localized: "bots.apps.composioLine.intercom", defaultValue: "Conversations, contacts and articles")
    case "zoom": String(localized: "bots.apps.composioLine.zoom", defaultValue: "Meetings, recordings and transcripts")
    case "calendly": String(localized: "bots.apps.composioLine.calendly", defaultValue: "Events, invitees and booking links")
    case "trello": String(localized: "bots.apps.composioLine.trello", defaultValue: "Boards, lists and cards")
    case "sentry": String(localized: "bots.apps.composioLine.sentry", defaultValue: "Issues, events and releases")
    case "box": String(localized: "bots.apps.composioLine.box", defaultValue: "Files and folders")
    case "miro": String(localized: "bots.apps.composioLine.miro", defaultValue: "Boards, sticky notes and frames")
    case "reddit": String(localized: "bots.apps.composioLine.reddit", defaultValue: "Posts, comments and subreddits")
    default: nil
    }
  }
}
