import Foundation
import Observation
import OrcaCore

/// A bot's tools and what its desktop's check says of them. The check starts every server, so it runs only while a
/// page that shows them is open (tools/use-bot-tools-page.ts).
@MainActor
@Observable
final class BotToolsModel {
  enum Scope { case all, apps }

  @ObservationIgnored private unowned let route: BotRoute
  private(set) var tools: BotTools?
  private(set) var error: String?
  private(set) var failed = false
  /// The last check's answer.
  private(set) var problems: [String: ToolProblem] = [:]
  private(set) var checking = false
  /// A check answered since the tools were read.
  private(set) var checked = false
  @ObservationIgnored private var used = false
  @ObservationIgnored private var reading = 0
  @ObservationIgnored private var check = 0
  @ObservationIgnored private var openPages: [ObjectIdentifier: Scope] = [:]

  init(route: BotRoute) { self.route = route }

  private var api: HostAPI { route.session.api }

  /// Reads the list; the last answer stays when a read fails.
  func read() {
    used = true
    Task { await reread() }
  }

  func refresh() { if used { read() } }

  func reread(recheck: Bool = false) async {
    guard route.online else { return }
    used = true
    reading += 1
    let mine = reading
    do {
      let next = try await api.botTools(botId: route.botId)
      guard mine == reading else { return }
      tools = next
      error = nil
      failed = false
      if recheck { runCheck() }
    } catch {
      guard mine == reading else { return }
      self.error = ToolText.error(error, session: route.session)
      failed = tools == nil
    }
  }

  func open(_ page: AnyObject, scope: Scope) {
    openPages[ObjectIdentifier(page)] = scope
    Task { await reread(recheck: true) }
  }

  /// The last page stops the check with it.
  func close(_ page: AnyObject) {
    openPages[ObjectIdentifier(page)] = nil
    if openPages.isEmpty { stopCheck() }
  }

  func runAgain() { Task { await reread(recheck: true) } }

  func runCheck() {
    guard let own = tools?.own, !openPages.isEmpty else { return }
    stopCheck()
    let scope: Scope = openPages.values.contains(.all) ? .all : .apps
    // Only servers whose state isn't already known are checked for apps.
    let asked = scope == .all ? own : own.filter { $0.isURL && !$0.isComposio && $0.signIn == nil && !$0.keyMissing }
    guard !asked.isEmpty else {
      problems = [:]
      return
    }
    check += 1
    let mine = check
    checking = true
    Task {
      var found: [String: ToolProblem]
      do {
        found = try await api.botToolProblems(botId: route.botId, remoteOnly: scope == .apps)
      } catch {
        let text = String(localized: "bots.tools.checkUnfinished", defaultValue: "The check did not finish. Check again to retry.")
        found = Dictionary(
          uniqueKeysWithValues: asked.filter { $0.signIn == nil && !$0.keyMissing }.map {
            ($0.name, ToolProblem(kind: .unconfirmed, detail: text))
          })
      }
      guard mine == check else { return }
      checking = false
      self.checked = true
      problems = found
    }
  }

  private func stopCheck() {
    check += 1
    guard checking else { return }
    checking = false
    Task { [api, id = route.botId] in await api.cancelBotToolProblems(botId: id) }
  }

  func tool(_ name: String) -> BotTool? { tools?.own.first { $0.name == name } }

  /// "Sentry, Playwright · 6 more from Claude Code"; nil until read.
  func line(agent: String) -> String? {
    guard let tools else { return nil }
    let inherited = tools.inherited.count
    let own = tools.own.map { ToolNaming.title($0.name) }
    if own.isEmpty {
      return inherited > 0
        ? String(localized: "bots.tools.from", defaultValue: "\(inherited) from \(agent)")
        : String(localized: "bots.tools.none", defaultValue: "None")
    }
    let names = ConnectorText.names(own)
    return inherited > 0 ? names + " · " + String(localized: "bots.tools.more", defaultValue: "\(inherited) more from \(agent)") : names
  }
}
