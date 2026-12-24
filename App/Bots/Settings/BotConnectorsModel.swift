import Observation
import OrcaCore
import UIKit

/// A connector's answer from Orca Cloud: read again without losing what is shown.
struct ConnectorRead<Value: Equatable>: Equatable {
  var value: Value?
  var failure: ConnectorFailure?
  /// Nothing to show yet and the read is still out.
  var checking = false
}

/// What Orca Cloud says of a bot's connectors, through its desktop (connectors/phone-connector-reads.ts).
/// They are cloud calls on the desktop, so a refresh reads them again at most once a minute.
@MainActor
@Observable
final class BotConnectorsModel {
  @ObservationIgnored private unowned let route: BotRoute
  private(set) var slack = ConnectorRead<BotSlackStates>()
  private(set) var linear = ConnectorRead<BotLinearState>()
  private(set) var github = ConnectorRead<BotGitHubState>()
  private(set) var google = ConnectorRead<GoogleStatus>()
  private(set) var composio = ComposioFacts()
  /// Nil until read, or on a host without webhooks.
  private(set) var hooks: [Webhook]?
  private(set) var hooksProblem: WebhookProblem?
  private(set) var iMessage: String?
  private(set) var discordOwners: [String] = []
  @ObservationIgnored private var readingComposio = false
  @ObservationIgnored private var readAt: [String: Date] = [:]
  @ObservationIgnored private var used = false

  @ObservationIgnored let trip: ConnectorTrip

  init(route: BotRoute) {
    self.route = route
    trip = ConnectorTrip(route: route)
  }

  private var api: HostAPI { route.session.api }

  /// A page that shows connectors opened.
  func open() {
    used = true
    read(force: true)
  }

  /// The panel's Needs you shows; its reads are the ones the minute allows.
  func watch() {
    used = true
    read(force: false)
  }

  func refresh() {
    if used { read(force: false) }
  }

  private func due(_ name: String, force: Bool) -> Bool {
    if !force, let at = readAt[name], at.timeIntervalSinceNow > -60 { return false }
    readAt[name] = Date()
    return true
  }

  func read(force: Bool) {
    guard let bot = route.bot, route.online else { return }
    if !bot.slackApps.isEmpty || bot.slackPending != nil { readSlack(force: force) }
    if !bot.linearWorkspaces.isEmpty { readLinear(force: force) }
    if bot.onGitHub { readGitHub(force: force) }
    if bot.chatApps.contains(where: { $0.source == "discord" }), due("discord", force: force) {
      Task { discordOwners = await api.botDiscordOwners() }
    }
    if bot.google { readGoogle(force: force) }
    readComposio()
    readHooks()
    if route.session.status?.supports(HostCapability.botChatAppPeople) == true, due("imessage", force: force) {
      Task { if let status = try? await api.iMessageStatus(botId: route.botId) { iMessage = status } }
    }
  }

  func readSlack(force: Bool = true) {
    guard due("slack", force: force) else { return }
    read(\.slack) { [api, id = route.botId] in try await api.botSlack(botId: id) }
  }

  func readLinear(force: Bool = true) {
    guard due("linear", force: force) else { return }
    read(\.linear) { [api] in try await api.botLinear() }
  }

  func readGitHub(force: Bool = true) {
    guard due("github", force: force) else { return }
    read(\.github) { [api] in try await api.botGitHub() }
  }

  func readGoogle(force: Bool = true) {
    guard due("google", force: force) else { return }
    read(\.google) { [api] in try await api.googleStatus() }
  }

  func set(google: GoogleStatus) { self.google = ConnectorRead(value: google) }

  func readComposio() { Task { await rereadComposio() } }

  /// The host's own word on its key and the bot's sign-ins; it is asked at every change, one call at a time.
  func rereadComposio() async {
    guard !readingComposio, route.online else { return }
    readingComposio = true
    defer { readingComposio = false }
    if let next = try? await api.composio(botId: route.botId, before: composio) { composio = next }
  }

  func readHooks() { Task { await rereadHooks() } }

  func rereadHooks() async {
    guard route.online else { return }
    do {
      hooks = try await api.webhooks(botId: route.botId)
      hooksProblem = nil
    } catch {
      hooksProblem = WebhookProblem(error)
    }
  }

  func rereadSlack() async { await reread(\.slack) { [api, id = route.botId] in try await api.botSlack(botId: id) } }
  func rereadLinear() async { await reread(\.linear) { [api] in try await api.botLinear() } }
  func rereadGitHub() async { await reread(\.github) { [api] in try await api.botGitHub() } }
  func rereadGoogle(check: Bool = false) async { await reread(\.google) { [api] in try await api.googleStatus(check: check) } }

  var googleEmails: [String] { google.value?.accounts.map(\.email) ?? [] }

  /// The bot's Connectors rows, from what was read so far.
  func entries(_ bot: Bot) -> [BotConnectorEntry] {
    var facts = BotConnectorEntry.Facts(
      words: BotConnectorEntry.Words(
        webhooks: ConnectorText.webhooks, viaComposio: ConnectorText.viaComposio, composioApps: ConnectorText.composioApps,
        separator: ConnectorText.separator))
    facts.slack = slack.value
    facts.slackFailure = slack.failure
    facts.linear = linear.value
    facts.github = github.value
    facts.googleEmails = googleEmails
    facts.webhooks = hooks?.isEmpty == false
    facts.iMessage = iMessage
    facts.composio = composio
    facts.tools = route.tools.tools?.own ?? []
    facts.problems = route.tools.problems
    return BotConnectorEntry.all(of: bot, facts)
  }

  /// The entries that wait on the owner and have a page to fix them on; Google's only once it was read.
  func needs(_ bot: Bot) -> [BotConnectorEntry] {
    entries(bot).filter { entry in
      guard entry.needsOwner else { return false }
      switch entry.kind {
      case .chatApp, .iMessage, .webhooks: return false
      case .google: return google.value != nil
      default: return true
      }
    }
  }

  func needsUpdate(_ entry: BotConnectorEntry) -> Bool {
    guard case .slack(let team?) = entry.kind else { return false }
    return BotSlackFace(slack.value, failure: slack.failure, teamId: team).next == .update
  }

  private func read<Value>(_ key: ReferenceWritableKeyPath<BotConnectorsModel, ConnectorRead<Value>>, _ call: @escaping () async throws -> Value) {
    Task { await reread(key, call) }
  }

  private func reread<Value>(
    _ key: ReferenceWritableKeyPath<BotConnectorsModel, ConnectorRead<Value>>, _ call: () async throws -> Value
  ) async {
    if self[keyPath: key].value == nil { self[keyPath: key].checking = true }
    do {
      let value = try await call()
      self[keyPath: key] = ConnectorRead(value: value)
    } catch {
      // The last good answer stays.
      self[keyPath: key].checking = false
      self[keyPath: key].failure = error as? ConnectorFailure ?? ConnectorFailure(code: "failed", detail: (error as? RPCError)?.message)
    }
  }

  func set(slack: BotSlackStates) { self.slack = ConnectorRead(value: slack) }
  func set(linear: BotLinearState) { self.linear = ConnectorRead(value: linear) }
  func set(github: BotGitHubState) { self.github = ConnectorRead(value: github) }
}

/// Connector words shared by its pages.
enum ConnectorText {
  static let separator = String(localized: "bots.connector.titleSeparator", defaultValue: " · ")

  static let webhooks = String(localized: "bots.webhooks.name", defaultValue: "Webhooks")
  static let viaComposio = String(localized: "bots.composio.viaComposio", defaultValue: "via Composio")
  static let composioApps = String(localized: "bots.composio.toolName", defaultValue: "Composio apps")

  static func titled(_ service: String, _ place: String?) -> String {
    place.flatMap { $0.isEmpty ? nil : $0 }.map { service + separator + $0 } ?? service
  }

  static func names(_ names: [String]) -> String {
    names.formatted(.list(type: .and, width: .narrow))
  }

  /// Why a connector call didn't work, where the service has no words of its own.
  @MainActor static func failure(_ error: Error, service: String, session: HostSession) -> String {
    if session.connectionState != .connected {
      return String(localized: "bots.items.write.offline", defaultValue: "\(session.name) is offline.")
    }
    switch (error as? ConnectorFailure)?.code {
    case "signed_out":
      return String(
        localized: "bots.host.errors.signedOut", defaultValue: "Sign \(session.name) in to Orca Cloud to connect \(service).")
    case "account_changed":
      return String(localized: "bots.host.errors.accountChanged", defaultValue: "\(session.name)’s Orca sign-in changed. Start again.")
    case "rate_limited":
      return String(localized: "bots.slack.errors.rateLimited", defaultValue: "Too many tries. Wait a minute, then try again.")
    case "cloud_unreachable":
      return String(
        localized: "bots.slack.errors.unreachable",
        defaultValue: "Orca Cloud could not be reached. Check your connection and try again.")
    default: return String(localized: "bots.errors.generic", defaultValue: "Something went wrong. Try again.")
    }
  }
}
