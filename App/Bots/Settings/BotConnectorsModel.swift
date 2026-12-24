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
  private(set) var discordOwners: [String] = []
  @ObservationIgnored private var readAt: [String: Date] = [:]
  @ObservationIgnored private var used = false

  init(route: BotRoute) { self.route = route }

  private var api: HostAPI { route.session.api }

  /// A page that shows connectors opened.
  func open() {
    used = true
    read(force: true)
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

  private func read<Value>(_ key: ReferenceWritableKeyPath<BotConnectorsModel, ConnectorRead<Value>>, _ call: @escaping () async throws -> Value) {
    if self[keyPath: key].value == nil { self[keyPath: key].checking = true }
    Task {
      do {
        let value = try await call()
        self[keyPath: key] = ConnectorRead(value: value)
      } catch {
        // The last good answer stays.
        self[keyPath: key].checking = false
        self[keyPath: key].failure = error as? ConnectorFailure ?? ConnectorFailure(code: "failed")
      }
    }
  }

  func set(slack: BotSlackStates) { self.slack = ConnectorRead(value: slack) }
  func set(linear: BotLinearState) { self.linear = ConnectorRead(value: linear) }
  func set(github: BotGitHubState) { self.github = ConnectorRead(value: github) }
}

/// Connector words shared by its pages.
enum ConnectorText {
  static let separator = String(localized: "bots.connector.titleSeparator", defaultValue: " · ")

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
