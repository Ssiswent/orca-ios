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
  /// Answers come off the tape alone, and nothing is sent.
  let replays: Bool

  public convenience init(_ base: OrcaConnection, executionHost: String? = nil) {
    self.init(base, executionHost: executionHost, tape: nil, replays: false)
  }

  private init(_ base: OrcaConnection, executionHost: String?, tape: ReplyTape?, replays: Bool) {
    self.tape = tape
    self.replays = replays
    self.base = base
    self.executionHost = executionHost
    route = executionHost.map { ["executionHost": .string($0)] } ?? [:]
  }

  func taped(on tape: ReplyTape, replays: Bool = false) -> HostLink {
    HostLink(base, executionHost: executionHost, tape: tape, replays: replays)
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
    let reply = try await base.request(method, params, timeout: timeout, envelope: envelope.merging(route) { $1 })
    tape?.keep(reply, to: method, params)
    return reply
  }

  public func requestIfConnected(_ method: String, _ params: JSONValue? = nil, timeout: Duration? = nil) async throws -> JSONValue {
    try await base.requestIfConnected(method, params, timeout: timeout, envelope: route)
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
