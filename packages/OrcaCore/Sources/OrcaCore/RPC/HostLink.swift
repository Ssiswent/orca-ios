import Foundation

/// The way to one machine: a paired desktop, or a server behind it reached over the same connection.
/// Every frame to a server names it, and the desktop passes those on; one that left without the name would
/// run on the desktop itself, so nothing here can drop it.
public final class HostLink: Sendable {
  /// The paired desktop's own connection. Only what concerns the pairing uses it directly.
  public let base: OrcaConnection
  /// `runtime:<id>` of a server; nil is the desktop itself.
  public let executionHost: String?
  private let route: [String: JSONValue]
  private let tape: ReplyTape?
  /// Sends a call about a server's project to that server; nil sends every call the same way.
  private let routes: RepoRoutes?
  /// Answers come off the tape alone, and nothing is sent.
  let replays: Bool

  public convenience init(_ base: OrcaConnection, executionHost: String? = nil) {
    self.init(base, executionHost: executionHost, tape: nil, routes: nil, replays: false)
  }

  private init(_ base: OrcaConnection, executionHost: String?, tape: ReplyTape?, routes: RepoRoutes?, replays: Bool) {
    self.tape = tape
    self.routes = routes
    self.replays = replays
    self.base = base
    self.executionHost = executionHost
    route = executionHost.map { ["executionHost": .string($0)] } ?? [:]
  }

  func taped(on tape: ReplyTape, replays: Bool = false) -> HostLink {
    HostLink(base, executionHost: executionHost, tape: tape, routes: routes, replays: replays)
  }

  func routed(by routes: RepoRoutes) -> HostLink {
    HostLink(base, executionHost: executionHost, tape: tape, routes: routes, replays: replays)
  }

  private func route(of params: JSONValue?) -> [String: JSONValue] {
    guard executionHost == nil, let server = routes?.server(for: params) else { return route }
    return ["executionHost": .string(server)]
  }

  public var state: ConnectionState {
    get async { await base.state }
  }

  func waitUntilConnected(for timeout: Duration) async -> Bool { await base.waitUntilConnected(for: timeout) }

  public func request(
    _ method: String, _ params: JSONValue? = nil, timeout: Duration? = nil, envelope: [String: JSONValue] = [:]
  ) async throws -> JSONValue {
    if replays {
      guard let reply = tape?.reply(to: method, params) else { throw ConnectionError.notSent }
      return reply
    }
    let reply = try await base.request(method, params, timeout: timeout, envelope: envelope.merging(route(of: params)) { $1 })
    tape?.keep(reply, to: method, params)
    return reply
  }

  public func requestIfConnected(_ method: String, _ params: JSONValue? = nil, timeout: Duration? = nil) async throws -> JSONValue {
    try await base.requestIfConnected(method, params, timeout: timeout, envelope: route(of: params))
  }

  public func subscribe(_ method: String, _ params: JSONValue? = nil, release: StreamRelease = .none) async -> RPCSubscription {
    await base.subscribe(method, params, release: release, envelope: route)
  }

  public func subscribeWithBinary(
    _ method: String, _ params: JSONValue? = nil, release: StreamRelease = .none, replays: Bool = true
  ) async -> RPCBinarySubscription {
    await base.subscribeWithBinary(method, params, release: release, replays: replays, envelope: route)
  }

  public func unsubscribe(_ requestId: String) async { await base.unsubscribe(requestId) }

  public func updateReplayParams(of requestId: String, _ params: JSONValue?) async {
    await base.updateReplayParams(of: requestId, params)
  }

  @discardableResult
  public func notify(_ method: String, _ params: JSONValue? = nil) async -> Bool {
    await base.notify(method, params, envelope: route)
  }

  /// Hangs up on the desktop; a server only borrows the connection.
  public func close() async {
    if executionHost == nil { await base.close() }
  }
}

/// Which server behind the desktop each project is on, for lists that hold several machines' projects
/// (mobile/src/tasks/repositories/task-repo-host-routing.ts). One it doesn't know is the desktop's.
public final class RepoRoutes: Sendable {
  private let servers = LockedValue<[String: String]>([:])

  public init() {}

  /// Project ids with their `runtime:<id>`.
  public func set(_ servers: [String: String]) { self.servers.withLock { $0 = servers } }

  func server(for params: JSONValue?) -> String? {
    guard let repo = params?["repo"]?.stringValue, repo.hasPrefix("id:") else { return nil }
    return servers.withLock { $0[String(repo.dropFirst(3))] }
  }
}

extension HostAPI {
  func routed(by routes: RepoRoutes) -> HostAPI { HostAPI(link: connection.routed(by: routes), clientId: clientId, answers: answers) }
}
