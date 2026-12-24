import Foundation
import Observation
import OrcaCore
import UIKit

/// What a host's MCP pages read and change (mcp-servers/use-mcp-servers-data.ts, use-mcp-server-actions.ts).
@MainActor
@Observable
final class McpServersModel {
  @ObservationIgnored let session: HostSession
  private(set) var list: McpServerList?
  private(set) var error: String?
  /// Servers set up inside its agents; nil when the host can't look yet.
  private(set) var discovered: [DiscoveredMcpServer]?
  /// The installed agents servers reach.
  private(set) var agents: [String]?
  private(set) var agentsFailed = false
  private(set) var folders: [McpWorkspace]?
  private(set) var problems: [String: ToolProblem] = [:]
  private(set) var agentsBusy = false
  private(set) var sharedBusy = false
  @ObservationIgnored private var events: Task<Void, Never>?
  @ObservationIgnored private var reading: Task<Void, Never>?
  @ObservationIgnored private var readsAgain = false
  /// What the last check covered; a change of address or a new server asks for another.
  @ObservationIgnored private var checked: String?
  @ObservationIgnored private var check = 0
  @ObservationIgnored private var checking = false
  @ObservationIgnored private var writes: Task<Bool, Never>?

  init(session: HostSession) { self.session = session }

  var api: HostAPI { session.api }
  var online: Bool { session.connectionState == .connected }
  var capable: Bool { session.status?.supports(HostCapability.mcpServers) == true }

  /// The workspaces a server can be limited to; nil until both catalogs are read.
  var workspaces: [McpWorkspace]? {
    guard let folders else { return nil }
    let bound = list?.boundBotHomes ?? []
    return session.repos.filter { $0.connectionId == nil && ($0.executionHostId ?? "local") == "local" }
      .map { McpWorkspace(key: $0.id, name: $0.displayName) } + folders.filter { !bound.contains($0.key) }
  }
  var workspaceKeys: Set<String>? { workspaces.map { Set($0.map(\.key)) } }

  func server(_ id: String) -> McpServer? { list?.servers.first { $0.id == id } }

  // MARK: Reads

  func open() {
    guard events == nil else { return }
    let stream = session.hostEvents()
    events = Task { [weak self] in
      for await event in stream {
        switch event["type"]?.stringValue {
        case "mcpServersChanged": self?.read()
        case "reposChanged": self?.readFolders()
        case "ready":
          self?.checked = nil
          self?.read()
        default: break
        }
      }
    }
    read()
  }

  /// Checking starts the servers, so it ends with the pages.
  func close() {
    events?.cancel()
    events = nil
    stopCheck()
    checked = nil
  }

  func read() {
    guard online, capable else { return }
    // A read already out may predate this change.
    guard reading == nil else { return readsAgain = true }
    reading = Task {
      repeat {
        readsAgain = false
        await readLists()
      } while readsAgain && online
      reading = nil
    }
  }

  /// Pull to refresh: everything, and the check again.
  func reread() async {
    checked = nil
    agents = nil
    folders = nil
    await readLists()
  }

  private func readLists() async {
    async let found = try? api.discoveredMcpServers()
    if agents == nil { Task { await readAgents() } }
    if folders == nil { readFolders() }
    do {
      list = try await api.mcpServers()
      error = nil
      runCheck()
    } catch {
      self.error = ToolText.error(error, session: session)
    }
    if let found = await found { discovered = found }
  }

  private func readAgents() async {
    do {
      agents = try await api.mcpAgents()
      agentsFailed = false
    } catch { agentsFailed = agents == nil }
  }

  private func readFolders() { Task { if let read = try? await api.mcpFolders() { folders = read } } }

  private func runCheck() {
    guard events != nil, online, let servers = list?.servers.filter({ $0.signIn == nil }) else { return }
    let covers = servers.map { "\($0.id)\u{1}\($0.isCommand)\u{1}\($0.detail)" }.joined(separator: "\0")
    guard covers != checked else { return }
    stopCheck()
    checked = covers
    problems = [:]
    guard !servers.isEmpty else { return }
    let mine = check
    checking = true
    Task {
      let found = try? await api.mcpServerProblems()
      guard mine == check else { return }
      checking = false
      if let found { problems = found } else { checked = nil }
    }
  }

  private func stopCheck() {
    check += 1
    guard checking else { return }
    checking = false
    Task { [api] in await api.cancelMcpServerProblems() }
  }

  // MARK: Changes

  /// A change's answer shows at once; the read after it catches what else changed.
  func apply(_ servers: [McpServer]) {
    for server in servers {
      if let index = list?.servers.firstIndex(where: { $0.id == server.id }) {
        list?.servers[index] = server
      } else {
        list?.servers.append(server)
      }
    }
    read()
  }

  @discardableResult
  func change(_ work: (HostAPI) async throws -> McpServer) async -> Bool {
    do {
      apply([try await work(api)])
      sayApplies()
      return true
    } catch {
      Toast.shared.show(ToolText.error(error, session: session), kind: .error)
      return false
    }
  }

  func setAgents(_ server: McpServer, _ agents: [String], on: Bool, allowing files: [String] = []) {
    guard !agentsBusy else { return }
    agentsBusy = true
    Task {
      var last: McpServer?
      do {
        for agent in files { list?.allowedFiles = try await api.allowMcpAgentFile(agent: agent) }
        for agent in agents { last = try await api.setMcpServer(id: server.id, agent: agent, enabled: on) }
      } catch {
        Toast.shared.show(ToolText.error(error, session: session), kind: .error)
      }
      agentsBusy = false
      if let last {
        apply([last])
        sayApplies()
      }
    }
  }

  func setShared(_ server: McpServer, _ on: Bool) {
    guard !sharedBusy else { return }
    sharedBusy = true
    Task {
      await change { try await $0.setMcpServer(id: server.id, sharedProcess: on) }
      sharedBusy = false
    }
  }

  /// Writes go one at a time in the order they were made; one built on a write that failed stops with it.
  func setWorkspaces(_ id: String, _ next: McpServer.Workspaces, base: McpServer.Workspaces?) async {
    let before = writes
    let write = Task {
      if let before, await !before.value { return false }
      return await change { try await $0.setMcpServer(id: id, workspaces: next, base: base) }
    }
    writes = write
    _ = await write.value
    if writes == write { writes = nil }
  }

  func remove(_ server: McpServer) async -> Bool {
    do {
      try await api.removeMcpServer(id: server.id)
      list?.servers.removeAll { $0.id == server.id }
      read()
      sayApplies()
      return true
    } catch {
      Toast.shared.show(ToolText.error(error, session: session), kind: .error)
      return false
    }
  }

  /// "Applies to new sessions", with Restart when idle terminals still run the old list.
  func sayApplies() {
    Task {
      let applies = String(localized: "mcpServers.appliesToNew", defaultValue: "Applies to new sessions")
      // A host without the count yet still says it applies.
      let stale = try? await api.staleMcpSessions()
      guard let stale, stale.restartable > 0 || stale.busy > 0 else { return Toast.shared.show(applies) }
      guard stale.restartable > 0 else {
        return Toast.shared.show(
          String(localized: "mcpServers.appliesBusy", defaultValue: "Applies to new sessions · \(stale.busy) busy sessions"))
      }
      Toast.shared.show(
        stale.busy > 0
          ? String(localized: "mcpServers.appliesWithBusy", defaultValue: "Applies to new sessions · \(stale.busy) busy") : applies,
        action: (String(localized: "mcpServers.restartAction", defaultValue: "Restart"), { self.restart() }))
    }
  }

  private func restart() {
    Task {
      do {
        let done = try await api.restartMcpSessions()
        let words =
          switch done {
          case (0, 1...):
            String(
              localized: "mcpServers.restartSkippedOnly", defaultValue: "Couldn’t restart \(done.skipped) sessions (busy or closed)")
          case (0, _): String(localized: "mcpServers.restartNoneLeft", defaultValue: "No sessions needed a restart")
          case (_, 1...):
            String(
              localized: "mcpServers.restartedWithSkipped",
              defaultValue: "Restarted \(done.restarted) sessions · \(String(done.skipped)) skipped")
          default: String(localized: "mcpServers.restarted", defaultValue: "Restarted \(done.restarted) sessions")
          }
        Toast.shared.show(words)
      } catch {
        Toast.shared.show(ToolText.error(error, session: session), kind: .error)
      }
    }
  }
}

/// How an MCP server reads on its row (mcp-servers/mcp-server-words.ts).
@MainActor
enum McpText {
  static let signIn = String(localized: "mcpServers.signIn", defaultValue: "Sign in")
  static let signInAgain = String(localized: "mcpServers.signInAgain", defaultValue: "Sign in again")
  static let needsSignIn = String(localized: "mcpServers.needsSignIn", defaultValue: "Needs sign-in")

  static func agent(_ id: String) -> String { id == "gemini" ? "Gemini CLI" : BotRowText.agentName(id) }

  /// "All agents" or "6 of 9"; nil until they're read.
  static func agents(off: [String], of agents: [String]?) -> String? {
    let all = String(localized: "mcpServers.allAgents", defaultValue: "All agents")
    guard let agents else { return off.isEmpty ? all : nil }
    let on = agents.filter { !off.contains($0) }.count
    return on == agents.count
      ? all : String(localized: "mcpServers.agentsOf", defaultValue: "\(String(on)) of \(String(agents.count))")
  }

  /// "All", "All but orca-docs", "orca" or "None". Past two names a row counts them.
  static func workspaces(_ chosen: McpServer.Workspaces, of known: [McpWorkspace]?) -> String {
    let all = String(localized: "mcpServers.workspacesAll", defaultValue: "All")
    let none = String(localized: "mcpServers.workspacesNone", defaultValue: "None")
    func count(_ count: Int) -> String { String(localized: "mcpServers.workspacesCount", defaultValue: "\(count) workspaces") }
    func allBut(_ count: Int) -> String { String(localized: "mcpServers.workspacesAllButCount", defaultValue: "All but \(count)") }
    guard let known else {
      return chosen.later ? (chosen.off.isEmpty ? all : allBut(chosen.off.count)) : (chosen.on.isEmpty ? none : count(chosen.on.count))
    }
    // A deleted workspace's id never shows.
    func names(_ keys: [String]) -> [String] { keys.compactMap { key in known.first { $0.key == key }?.name } }
    let off = names(chosen.off)
    let on = names(chosen.on)
    if chosen.later {
      if off.isEmpty { return all }
      return off.count > 2
        ? allBut(off.count) : String(localized: "mcpServers.workspacesAllBut", defaultValue: "All but \(ConnectorText.names(off))")
    }
    return on.isEmpty ? none : on.count > 2 ? count(on.count) : ConnectorText.names(on)
  }

  static func signedIn(_ app: String) -> String { String(localized: "mcpServers.signedInTo", defaultValue: "Signed in to \(app)") }

  /// A catalog app's logo; any other server by what it is.
  static func mark(_ entry: McpCatalogEntry?, isCommand: Bool) -> UIImage {
    let plain = (entry == nil && isCommand ? Lucide.squareTerminal : .globe).image(size: 18, strokeWidth: 2)
    return entry.flatMap { AppLogos.shared.image($0.id) } ?? plain
  }
}
