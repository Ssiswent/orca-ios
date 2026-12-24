import Foundation

/// How the phone reaches the host right now.
public enum ConnectionPath: String, Sendable, Equatable {
  /// Straight to the desktop's WebSocket, on the LAN or a tailnet.
  case direct
  /// Through Orca's relay service, from anywhere.
  case relay
}

/// Per-pairing route order. Automatic remembers the last working path for this session only.
public enum HostConnectionMode: String, CaseIterable, Sendable {
  case automatic
  case relayPreferred
  /// Never dial the direct endpoint, even if no relay credential is available.
  case relayOnly
}

public enum ConnectionState: Sendable, Equatable {
  case disconnected
  case connecting
  case handshaking
  case connected
  case reconnecting(attempt: Int)
  /// Relay only has no eligible credential. Editing the mode can resume this connection.
  case relayUnavailable
  /// The host no longer accepts this device's token; only pairing again recovers.
  case authFailed
}

/// A refusal the host answered with: `{ ok: false, error }`.
public struct RPCError: LocalizedError, Sendable, Equatable {
  public let code: String
  public let message: String
  public let data: JSONValue?

  public var errorDescription: String? { message.isEmpty ? code : message }
}

public enum ConnectionError: Error, Sendable, Equatable {
  case invalidEndpoint
  case timedOut(method: String)
  /// The socket went away with the request written; the host may or may not have run it.
  case interrupted
  /// The request never reached a socket, so asking again is safe.
  case notSent
  case closed
  case authenticationRejected
  case handshakeFailed
  /// A streaming request answered with a plain reply instead of opening.
  case streamEndedBeforeReady
}

/// How an open stream is released on the host when its consumer stops.
/// Mirrors the three families in `rpc-client-stream-registry.ts` of stablyai/orca.
public enum StreamRelease: Sendable {
  /// The host has no release call for this stream; it ends with the socket.
  case none
  /// The host names the registration in its `ready` frame, and only that id releases it.
  case readyId(method: String)
  /// The release echoes selector params plus the opener's request id. `afterFirstFrame` holds the
  /// release until the stream has answered once, for hosts that only register with that frame.
  case requestKeyed(method: String, afterFirstFrame: Bool = false, params: @Sendable (_ openerId: String) -> JSONValue)
}

/// An open streaming request: its id, for calls that name it, and every frame the host sends for it.
public struct RPCSubscription: Sendable {
  public let requestId: String
  public let events: AsyncThrowingStream<JSONValue, Error>
}

/// A frame of a stream that also carries binary data.
public enum InboundFrame: Sendable, Equatable {
  case reply(JSONValue)
  case binary([UInt8])
}

/// A streaming request whose JSON replies and the socket's binary frames arrive in one ordered sequence.
/// A terminal needs that order: its `subscribed` reply names the stream the following binary frames belong to.
public struct RPCBinarySubscription: Sendable {
  public let requestId: String
  public let frames: AsyncThrowingStream<InboundFrame, Error>
}

/// One paired host: E2EE v2, token auth, then JSON RPC, over the direct endpoint or the relay.
/// Reconnects according to the host's routing policy and replays open subscriptions.
/// Mirrors `DirectRpcClient` and the relay session of stablyai/orca.
public actor OrcaConnection {
  public struct Configuration: Sendable {
    /// The direct WebSocket endpoint; empty when only the relay can reach the host.
    public var endpoint: String
    /// Applied each time a connection is planned. A new pairing starts in Automatic.
    public var connectionMode: HostConnectionMode = .automatic
    public var deviceToken: String
    public var hostPublicKeyB64: String
    /// Capability strings this client asks the host to honour for this socket.
    public var clientCapabilities: [String]
    /// This phone's own key for the host. Once active it signs in instead of the token.
    public var deviceKey: DeviceKey?
    /// The host revoked this device's key; only pairing again recovers.
    public var onDeviceKeyRevoked: (@Sendable (DeviceKey) -> Void)?
    public var requestTimeout: Duration = .seconds(30)
    public var connectTimeout: Duration = .seconds(12)
    public var handshakeTimeout: Duration = .seconds(10)
    public var relayOpenTimeout: Duration = .seconds(30)
    public var relayHelloTimeout: Duration = .seconds(12)
    public var relayHandshakeTimeout: Duration = .seconds(35)
    public var liveness = LivenessTiming.direct
    public var relayLiveness = LivenessTiming.relay
    /// After a resume or a network change one short probe decides, instead of three patient ones.
    public var decisiveProbeTimeout: Duration = .seconds(4)
    public var lanResumeProbeTimeout: Duration = .milliseconds(1500)
    /// A dial this old when the phone moves or wakes is waiting on a network that is gone.
    public var staleDialAge: Duration = .seconds(2)
    public var networkFollowUp: Duration = .seconds(4)
    public var authRejectionLimit = 3
    public var reconnectBaseDelay: Duration = .milliseconds(500)
    public var relay: RelayEndpoint?
    public var relayCredential: RelayCredentialSource?
    /// The relay assignment or credentials changed and must be saved with the host.
    public var onRelayUpdate: (@Sendable (RelayEndpoint, RelayCredentialBundle) -> Void)?
    /// A host paired without a relay may gain one later. The install in progress is saved through
    /// `onRelayInstall` before the host hears of it; without that callback no install is attempted.
    public var relayInstall: RelayCredentialBundle.Pending?
    public var onRelayInstall: (@Sendable (RelayCredentialBundle.Pending?) async -> Bool)?
    /// The path that last worked on the network the phone is on now, and where to note the next one.
    public var rememberedPath: (@Sendable () -> ConnectionPath?)?
    public var onPathConnected: (@Sendable (ConnectionPath) -> Void)?
    /// How long a direct dial may take before the relay is tried, when there is one.
    public var directTimeoutWithRelay: Duration = .seconds(4)
    /// A host another person shared an agent from: it never gave this phone a token, and `relayInstall` replaces the
    /// invite the first connection spends.
    var signsInWithKeyOnly = false
    /// Off for a pairing over the relay's invite, whose first request goes out as soon as the desktop has let the
    /// phone in, and whose replies stay plain text (relay-rpc-client.ts).
    var negotiatesCapabilities = true

    public init(endpoint: String, deviceToken: String, hostPublicKeyB64: String, clientCapabilities: [String] = []) {
      self.endpoint = endpoint
      self.deviceToken = deviceToken
      self.hostPublicKeyB64 = hostPublicKeyB64
      self.clientCapabilities = clientCapabilities
    }

    /// A connection for pairing: the direct endpoint, and the relay with the offer's invite.
    public init(offer: PairingOffer, clientCapabilities: [String] = []) {
      self.init(
        endpoint: offer.endpoint, deviceToken: offer.deviceToken,
        hostPublicKeyB64: offer.publicKeyB64, clientCapabilities: clientCapabilities)
      if let relay = offer.relay {
        self.relay = RelayEndpoint(offer: relay)
        relayCredential = .invite(relay.inviteToken)
      }
    }
  }

  static let livenessIdPrefix = "mobile-liveness-"
  static let capabilityUpdateMethod = "runtime.clientCapabilities.update"

  private struct PendingRequest {
    let continuation: CheckedContinuation<JSONValue, Error>
    let timer: Task<Void, Never>
  }

  private struct StreamEntry {
    let method: String
    var params: JSONValue?
    /// Goes with every frame of this stream: the opening one, its replays and its release.
    let envelope: [String: JSONValue]
    let release: StreamRelease
    let yield: @Sendable (InboundFrame) -> Void
    let finish: @Sendable (Error?) -> Void
    let receivesBinary: Bool
    let replays: Bool
    var sent = false
    var answered = false
    var subscriptionId: String?
    /// The consumer stopped before the stream could be released; release it at the next chance.
    var cancelled = false
  }

  public private(set) var state: ConnectionState = .disconnected
  /// The path of the open socket, or of the last one.
  public private(set) var path: ConnectionPath?

  private var configuration: Configuration
  private let dialer: any WebSocketDialer
  private let director: any RelayDirector
  private var relay: RelayEndpoint?
  private var relayCredential: RelayCredentialSource?
  /// Skip refused versions during automatic retries until the user explicitly retries.
  private var rejectedRelayVersions: Set<Int> = []
  private var pendingRelayRefused = false
  private var inviteLookups = 0
  private var relayPacing = RelayPacing()
  private var relayReachability = RelayReachabilityLatch()
  /// Checks a refused relay credential again now and then, so a relay-only phone can recover.
  private var refusalRetry: Task<Void, Never>?
  private var schedule: ReconnectSchedule { ReconnectSchedule(base: configuration.reconnectBaseDelay) }
  /// Failed rounds since the last connection that lasted.
  private var attempt = 0
  /// This socket signed in with the device key, so its requests carry no token.
  private var keyAuthenticated = false
  /// A downgraded host refused the key but still takes the token.
  private var keyRefused = false
  /// Which host process answered last; it changes when the desktop restarts.
  public private(set) var runtimeId: String?
  private var parked = false
  /// The user hung up; only the user dials again.
  private var held = false
  private var resumedAt: ContinuousClock.Instant?
  private var networkHintAt: ContinuousClock.Instant?
  private var networkFollowUpTask: Task<Void, Never>?
  private var dialStartedAt: ContinuousClock.Instant?
  private var connectedAt: ContinuousClock.Instant?
  private var lastFocusProbeAt: ContinuousClock.Instant?
  private var healthObservers: [Int: AsyncStream<ConnectionHealth>.Continuation] = [:]
  public private(set) var health = ConnectionHealth()
  /// A route edit invalidates the remaining candidates, even during a handshake or cell lookup.
  private var needsReplan = false
  private var preferDirectOnce = false
  /// The socket being tried, distinct from the last authenticated path.
  private var dialingPath: ConnectionPath? {
    didSet { publishHealth() }
  }
  private var handshakeRead: OnceResult<WebSocketMessage>?
  /// One completion per authenticated socket. Closing the path need not wait for its next frame.
  private var sessionEnd: OnceResult<Void>?
  private let clock = ContinuousClock()

  private var runTask: Task<Void, Never>?
  private var backoffTask: Task<Void, Never>?
  private var socket: (any WebSocketTransport)?
  private var e2ee: E2EEV2ClientSession?
  private var closed = false
  private var reachedConnected = false
  private var counter = 0
  private var lastInboundAt: ContinuousClock.Instant
  private var pending: [String: PendingRequest] = [:]
  private var streams: [String: StreamEntry] = [:]
  private var connectWaiters: [Int: CheckedContinuation<Void, Error>] = [:]
  private var stateObservers: [Int: AsyncStream<ConnectionState>.Continuation] = [:]
  private var binaryObservers: [Int: AsyncStream<[UInt8]>.Continuation] = [:]
  private var log: [ConnectionLogEntry] = []
  private var logObservers: [Int: AsyncStream<ConnectionLogEntry>.Continuation] = [:]
  /// How far the socket being dialed got, so a failure can say which step timed out.
  private var dialStage = DialStage.opening
  private enum DialStage { case opening, handshaking, open }

  /// The newest events kept for Network diagnostics.
  static let logLimit = 300

  public init(
    configuration: Configuration, dialer: any WebSocketDialer = URLSessionWebSocketDialer(),
    director: any RelayDirector = HTTPRelayDirector()
  ) {
    self.configuration = configuration
    self.dialer = dialer
    self.director = director
    self.relay = configuration.relay
    self.relayCredential = configuration.relayCredential
    self.lastInboundAt = clock.now
    relayPacing.base = configuration.reconnectBaseDelay
  }

  /// The relay credentials as they stand now, for pairing to save.
  public var relayState: (endpoint: RelayEndpoint, credential: RelayCredentialSource)? {
    guard let relay, let relayCredential else {
      return nil
    }
    return (relay, relayCredential)
  }

  // MARK: Lifecycle

  /// Starts dialing. Safe to call again; a closed connection stays closed.
  public func start() {
    guard runTask == nil, !closed, !held else {
      return
    }
    record(.info, "Mobile client session started", code: .clientSessionStarted)
    if configuration.deviceKey?.state == .revoked {
      failAuthentication()
      return
    }
    runTask = Task { await self.run() }
  }

  public func close() {
    guard !closed else {
      return
    }
    closed = true
    runTask?.cancel()
    backoffTask?.cancel()
    refusalRetry?.cancel()
    networkFollowUpTask?.cancel()
    handshakeRead?.resolve(.failure(ConnectionError.closed))
    sessionEnd?.resolve(.failure(ConnectionError.closed))
    socket?.close()
    setState(.disconnected)
    failPending(ConnectionError.closed)
    for (_, entry) in streams {
      entry.finish(ConnectionError.closed)
    }
    streams.removeAll()
    for (_, observer) in stateObservers {
      observer.finish()
    }
    for (_, observer) in binaryObservers {
      observer.finish()
    }
    for (_, observer) in logObservers {
      observer.finish()
    }
    for (_, observer) in healthObservers {
      observer.finish()
    }
  }

  private func failAuthentication() {
    closed = true
    setState(.authFailed)
    failPending(ConnectionError.authenticationRejected)
    for (_, entry) in streams {
      entry.finish(ConnectionError.authenticationRejected)
    }
    streams.removeAll()
  }

  /// Wake a backoff. Only a user-initiated retry should reconsider a previously refused credential.
  public func nudge(retryRelay: Bool = false) {
    if retryRelay {
      relayPacing.lift()
    }
    if retryRelay, state != .connected, !closed {
      // The fallback has no remaining relay candidate, so it can otherwise block Reconnect for 10s.
      let retryPreferred = configuration.connectionMode == .relayPreferred
        && dialingPath == .direct && !relayRoutes().isEmpty
      if retryPreferred || !rejectedRelayVersions.isEmpty || pendingRelayRefused {
        forgetRelayRefusals()
        replan()
        return
      }
    }
    backoffTask?.cancel()
  }

  /// The phone woke or moved: check an open socket at once, and stop waiting on a dead dial or a backoff.
  public func revive(_ reason: RevivalReason) {
    guard !closed, !held else {
      return
    }
    let now = clock.now
    switch reason {
    case .focus:
      break
    case .appResume:
      resumedAt = now
      record(.info, "App resumed", code: .appResumed)
    case .networkChange:
      record(.info, "Network changed", code: .networkChanged)
    }
    if reason != .focus {
      relayPacing.lift()
    }
    if state == .connected {
      probeAfter(reason)
      return
    }
    if reason == .appResume, connectedAt != nil {
      setAttempt(0)
    }
    if reason == .networkChange {
      let quiet = networkHintAt.map { now - $0 >= .seconds(30) } ?? true
      if quiet {
        networkHintAt = now
        redialNow()
      }
      // Hints come in bursts while the phone settles on a network; one later look covers the rest.
      if networkFollowUpTask == nil {
        networkFollowUpTask = Task { [weak self, delay = configuration.networkFollowUp] in
          guard (try? await Task.sleep(for: delay)) != nil else { return }
          await self?.followUpNetworkHint()
        }
      }
      return
    }
    redialNow(staleDialsToo: reason == .appResume)
  }

  private func followUpNetworkHint() {
    networkFollowUpTask = nil
    if state != .connected {
      redialNow()
    }
  }

  private func redialNow(staleDialsToo: Bool = true) {
    if let dialStartedAt, staleDialsToo, clock.now - dialStartedAt >= configuration.staleDialAge {
      replan(startingOver: false)
    } else {
      backoffTask?.cancel()
    }
  }

  private func probeAfter(_ reason: RevivalReason) {
    guard let end = sessionEnd else {
      return
    }
    let lan = path == .direct && !HostEndpoint.isTailscale(configuration.endpoint)
    let timeout: Duration
    var misses = 1
    switch reason {
    case .appResume:
      timeout = lan ? configuration.lanResumeProbeTimeout : configuration.decisiveProbeTimeout
    case .networkChange:
      timeout = configuration.decisiveProbeTimeout
      misses = lan ? 1 : 2
    case .focus:
      if let last = lastFocusProbeAt, clock.now - last < .seconds(10) { return }
      lastFocusProbeAt = clock.now
      timeout = path == .relay ? configuration.relayLiveness.probeTimeout : configuration.liveness.probeTimeout
      misses = path == .relay ? configuration.relayLiveness.missedLimit : configuration.liveness.missedLimit
    }
    Task { await self.probe(timeout: timeout, misses: misses, until: end) }
  }

  /// Parked while the app is about to be suspended: nothing redials, and a relay socket, which the relay
  /// would keep carrying for nobody, is let go. Unparking dials again at once.
  public func setParked(_ parked: Bool) {
    guard self.parked != parked, !closed else {
      return
    }
    self.parked = parked
    if parked {
      if state == .connected, path == .relay {
        sessionEnd?.resolve(.failure(ConnectionError.interrupted))
        socket?.close()
      }
    } else {
      backoffTask?.cancel()
    }
  }

  private func forgetRelayRefusals() {
    rejectedRelayVersions.removeAll()
    pendingRelayRefused = false
    refusalRetry?.cancel()
    refusalRetry = nil
  }

  /// Edit the direct address without changing the current routing policy.
  public func updateEndpoint(_ endpoint: String) {
    updateRouting(endpoint: endpoint, mode: configuration.connectionMode)
  }

  /// Apply a saved host edit atomically. Keep a live socket when it already satisfies the new policy.
  public func updateRouting(endpoint: String, mode: HostConnectionMode) {
    let addressChanged = configuration.endpoint != endpoint
    guard !closed, addressChanged || configuration.connectionMode != mode else {
      return
    }
    if configuration.connectionMode != mode, mode != .automatic {
      // Explicitly selecting Relay should give it a new attempt, just like tapping Reconnect.
      forgetRelayRefusals()
      relayPacing.lift()
    }
    configuration.endpoint = endpoint
    configuration.connectionMode = mode
    if state == .connected {
      let keepDirect = mode == .automatic || (mode == .relayPreferred && relayRoutes().isEmpty)
      if path == .relay || (!addressChanged && keepDirect) {
        return
      }
    }
    replan()
  }

  /// Leaves the relay for a direct address another socket just signed in at.
  func returnToDirect() {
    guard state == .connected, path == .relay, pending.isEmpty, !closed else {
      return
    }
    preferDirectOnce = true
    replan()
  }

  /// `startingOver` when the user changed something; a dial cut short by the network still counts its failures.
  private func replan(startingOver: Bool = true) {
    if state == .relayUnavailable {
      setState(.connecting)
      start()
      return
    }
    needsReplan = true
    if startingOver {
      setAttempt(0)
    }
    if state == .connected {
      setState(.connecting)
    }
    // Some transports never wake a pending read on close. Release the handshake's waiter directly.
    handshakeRead?.resolve(.failure(ConnectionError.interrupted))
    sessionEnd?.resolve(.failure(ConnectionError.interrupted))
    socket?.close()
    backoffTask?.cancel()
  }

  /// The events kept so far, then every new one, for Network diagnostics.
  public func logEvents() -> AsyncStream<ConnectionLogEntry> {
    let id = nextCounter()
    let (stream, continuation) = AsyncStream<ConnectionLogEntry>.makeStream()
    for entry in log {
      continuation.yield(entry)
    }
    logObservers[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { await self?.removeLogObserver(id) }
    }
    return stream
  }

  /// A dial or open socket that ended: which step it reached says what went wrong.
  private func recordFailure(_ error: Error, path: ConnectionLogEntry.Path) {
    switch (dialStage, error) {
    case (_, let suspended as DialSuspended):
      record(
        .warn, dialStage == .opening ? "WebSocket connect interrupted" : "Handshake interrupted",
        "Connection deadline delayed for \(suspended.late.components.seconds / 60)m; app may have been suspended",
        code: .suspendedDial, path: path)
    case (.opening, ConnectionError.handshakeFailed):
      record(.warn, "WebSocket connect timeout", HostEndpoint.display(configuration.endpoint), code: .connectTimeout, path: path)
    case (.handshaking, ConnectionError.handshakeFailed):
      record(.warn, "Handshake timeout", "The desktop did not finish the encrypted handshake", code: .handshakeTimeout, path: path)
    case (.open, let closed as WebSocketClosedError) where path == .relay:
      record(
        .error, "Active relay session failed", "Close code \(closed.code); reconnect scheduled", code: .relaySessionFailed, path: path,
        relayCloseCode: closed.code)
    case (_, let closed as WebSocketClosedError):
      record(.warn, "WebSocket closed", "Close code \(closed.code); reconnect scheduled", code: .socketClosed, path: path)
    default:
      record(.warn, "WebSocket closed", Self.describe(error), code: .socketClosed, path: path)
    }
  }

  /// A deadline that fired long after it was due: the app slept through the dial.
  private struct DialSuspended: Error {
    let late: Duration
  }

  /// The attempts, path being dialed and relay verdict, now and after every change.
  public func healthUpdates() -> AsyncStream<ConnectionHealth> {
    let id = nextCounter()
    let (stream, continuation) = AsyncStream<ConnectionHealth>.makeStream(bufferingPolicy: .bufferingNewest(1))
    continuation.yield(health)
    healthObservers[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { await self?.removeHealthObserver(id) }
    }
    return stream
  }

  private func removeHealthObserver(_ id: Int) {
    healthObservers[id] = nil
  }

  private func setAttempt(_ value: Int) {
    attempt = value
    publishHealth()
  }

  private func publishHealth() {
    let next = ConnectionHealth(
      // Between dials the last one still says which way the host is being tried.
      pendingPath: state == .connected ? nil : dialingPath ?? health.pendingPath,
      reconnectAttempts: attempt, relay: relayReachability.reported)
    guard next != health else {
      return
    }
    health = next
    for (_, observer) in healthObservers {
      observer.yield(next)
    }
  }

  private static func describe(_ error: Error) -> String {
    // The log stays in the official client's English; the app words these for the screen.
    if error is ConnectionError { return String(describing: error) }
    return (error as? LocalizedError)?.errorDescription ?? String(describing: error)
  }

  private func removeLogObserver(_ id: Int) {
    logObservers[id] = nil
  }

  private func record(
    _ level: ConnectionLogEntry.Level, _ message: String, _ detail: String? = nil, code: ConnectionLogEntry.Code? = nil,
    path: ConnectionLogEntry.Path? = nil, relayCloseCode: Int? = nil, relayCredentialRejected: Bool = false
  ) {
    let entry = ConnectionLogEntry(
      id: nextCounter(), level: level, message: message, detail: detail, code: code, path: path, relayCloseCode: relayCloseCode,
      relayCredentialRejected: relayCredentialRejected)
    log.append(entry)
    if log.count > Self.logLimit {
      log.removeFirst(log.count - Self.logLimit)
    }
    for (_, observer) in logObservers {
      observer.yield(entry)
    }
  }

  /// The direct path's kind, as the diagnosis names it.
  private var directLogPath: ConnectionLogEntry.Path {
    HostEndpoint.isTailscale(configuration.endpoint) ? .tailscale : .lan
  }

  /// The current state, then every change.
  public func states() -> AsyncStream<ConnectionState> {
    let id = nextCounter()
    let (stream, continuation) = AsyncStream<ConnectionState>.makeStream(bufferingPolicy: .bufferingNewest(16))
    continuation.yield(state)
    if closed {
      continuation.finish()
      return stream
    }
    stateObservers[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { await self?.removeStateObserver(id) }
    }
    return stream
  }

  /// Decrypted binary frames (terminal output, screencasts), in arrival order.
  public func binaryFrames() -> AsyncStream<[UInt8]> {
    let id = nextCounter()
    let (stream, continuation) = AsyncStream<[UInt8]>.makeStream()
    binaryObservers[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { await self?.removeBinaryObserver(id) }
    }
    return stream
  }

  // MARK: Requests

  /// Sends one request and returns its `result`. Waits for the connection first, within the same timeout.
  public func request(
    _ method: String, _ params: JSONValue? = nil, timeout: Duration? = nil, envelope: [String: JSONValue] = [:]
  ) async throws -> JSONValue {
    try Task.checkCancellation()
    let timeout = timeout ?? configuration.requestTimeout
    let deadline = clock.now + timeout
    try await waitUntilConnected(timeout: timeout, method: method)
    let id = nextRequestId()
    do {
      return try await perform(method, params, id: id, timeout: max(deadline - clock.now, .seconds(1)), envelope: envelope)
    } catch let error as RPCError where error.code == StagedReply.code {
      // The reply is larger than one frame; the host keeps it to be read in parts, in the same time.
      return try await readStagedReply(error, to: id, method: method, deadline: deadline)
    }
  }

  private func readStagedReply(
    _ error: RPCError, to id: String, method: String, deadline: ContinuousClock.Instant
  ) async throws -> JSONValue {
    var reader = try StagedReply(error.data)
    while !reader.isComplete {
      let remaining = deadline - clock.now
      guard remaining > .zero else {
        throw ConnectionError.timedOut(method: method)
      }
      let part = try await perform(
        StagedReply.readMethod, ["replyId": .string(reader.replyId), "offset": .number(Double(reader.offset))], timeout: remaining)
      try reader.append(part)
    }
    return try reader.result(for: id)
  }

  /// Offers this phone's key to the host over the open, token-authenticated socket. Returns the device id it was given.
  /// The proof covers this socket's transcript, so it is made and written in one actor turn.
  func registerDeviceKey(_ key: DeviceKey, label: String) async throws -> String {
    guard state == .connected, let transcriptHashB64 = e2ee?.transcriptHashB64 else {
      throw ConnectionError.notSent
    }
    let reply = try await perform(
      "pairing.registerDeviceKey",
      [
        "devicePublicKeyB64": .string(key.publicKeyB64),
        "deviceProofB64": .string(try key.proof(.register, transcriptHashB64: transcriptHashB64)),
        "deviceLabel": .string(label),
      ], timeout: configuration.requestTimeout)
    guard let deviceId = reply["deviceId"]?.stringValue, !deviceId.isEmpty else {
      throw ConnectionError.handshakeFailed
    }
    return deviceId
  }

  /// The key the next socket signs in with.
  func adoptDeviceKey(_ key: DeviceKey) {
    configuration.deviceKey = key
    keyRefused = false
  }

  /// Dials again once nothing is waiting for a reply on this socket, to sign in with a new credential.
  func reconnectWhenIdle() async {
    let end = sessionEnd
    while state == .connected, sessionEnd === end {
      if pending.isEmpty {
        replan()
        return
      }
      guard (try? await Task.sleep(for: .seconds(1))) != nil else {
        return
      }
    }
  }

  /// Hangs up at the user's word and stays down until `connect()`.
  func disconnect() {
    guard !held, !closed else {
      return
    }
    held = true
    if runTask == nil {
      setState(.disconnected)
      return
    }
    replan()
  }

  func connect() {
    guard held else {
      return
    }
    held = false
    if runTask == nil {
      start()
    }
  }

  /// The device id this socket signed in with; nil on a token socket.
  var authenticatedDeviceId: String? {
    keyAuthenticated && state == .connected ? configuration.deviceKey?.deviceId : nil
  }

  /// One round trip on the open socket.
  func sampleRoundTrip(timeout: Duration = .seconds(2)) async -> Duration? {
    let start = clock.now
    guard state == .connected, (try? await perform("status.get", ["probe": true], timeout: timeout)) != nil else {
      return nil
    }
    return clock.now - start
  }

  /// As `request`, but fails at once without an open socket: for input that must not land late.
  public func requestIfConnected(
    _ method: String, _ params: JSONValue? = nil, timeout: Duration? = nil, envelope: [String: JSONValue] = [:]
  ) async throws -> JSONValue {
    guard state == .connected else {
      throw ConnectionError.interrupted
    }
    return try await perform(method, params, timeout: timeout ?? configuration.requestTimeout, envelope: envelope)
  }

  /// Opens a streaming request. Every reply to it is yielded until the host ends it or the consumer stops.
  /// The request is replayed after a reconnect, so a consumer sees a fresh opening reply then.
  public func subscribe(
    _ method: String, _ params: JSONValue? = nil, release: StreamRelease = .none, envelope: [String: JSONValue] = [:]
  ) -> RPCSubscription {
    let id = nextRequestId()
    let (stream, continuation) = AsyncThrowingStream<JSONValue, Error>.makeStream()
    continuation.onTermination = { [weak self] _ in
      Task { await self?.dropStream(id) }
    }
    open(
      id, method, params, envelope, release, receivesBinary: false,
      yield: { frame in
        if case .reply(let reply) = frame {
          continuation.yield(reply)
        }
      },
      finish: { continuation.finish(throwing: $0) })
    return RPCSubscription(requestId: id, events: stream)
  }

  /// Opens a streaming request that also receives the socket's binary frames, in arrival order with its replies.
  /// With `replays` off a drop ends it with `ConnectionError.interrupted` after the last frame, for a consumer
  /// whose next request depends on how far it got. One opened while disconnected still goes out on connecting.
  public func subscribeWithBinary(
    _ method: String, _ params: JSONValue? = nil, release: StreamRelease = .none, replays: Bool = true,
    envelope: [String: JSONValue] = [:]
  ) -> RPCBinarySubscription {
    let id = nextRequestId()
    let (stream, continuation) = AsyncThrowingStream<InboundFrame, Error>.makeStream()
    continuation.onTermination = { [weak self] _ in
      Task { await self?.dropStream(id) }
    }
    open(
      id, method, params, envelope, release, receivesBinary: true, replays: replays,
      yield: { continuation.yield($0) },
      finish: { continuation.finish(throwing: $0) })
    return RPCBinarySubscription(requestId: id, frames: stream)
  }

  private func open(
    _ id: String, _ method: String, _ params: JSONValue?, _ envelope: [String: JSONValue], _ release: StreamRelease,
    receivesBinary: Bool, replays: Bool = true,
    yield: @escaping @Sendable (InboundFrame) -> Void, finish: @escaping @Sendable (Error?) -> Void
  ) {
    if closed {
      finish(ConnectionError.closed)
      return
    }
    streams[id] = StreamEntry(
      method: method, params: params, envelope: envelope, release: release, yield: yield, finish: finish,
      receivesBinary: receivesBinary, replays: replays)
    if state == .connected {
      streams[id]?.sent = write(frame(id: id, method: method, params: params, envelope: envelope))
    }
  }

  /// Ends a stream from the consumer's side and releases it on the host. Dropping every reference to
  /// `events` does the same; this is for a consumer that keeps the subscription value around.
  public func unsubscribe(_ requestId: String) {
    guard let entry = streams[requestId] else {
      return
    }
    dropStream(requestId)
    entry.finish(nil)
  }

  /// Replaces the params a stream is replayed with after a reconnect (a terminal's current viewport).
  public func updateReplayParams(of requestId: String, _ params: JSONValue?) {
    streams[requestId]?.params = params
  }

  /// Fire-and-forget: queues a request whose reply nobody waits for. False when there is no open socket.
  @discardableResult
  public func notify(_ method: String, _ params: JSONValue? = nil, envelope: [String: JSONValue] = [:]) -> Bool {
    state == .connected && write(frame(id: nextRequestId(), method: method, params: params, envelope: envelope))
  }

  // MARK: Run loop

  private func run() async {
    var authRejections = 0
    while !closed {
      needsReplan = false
      if held {
        setState(.disconnected)
        failPending(ConnectionError.closed)
        runTask = nil
        return
      }
      var routes = plannedRoutes()
      let relayHeld = relayPacing.isHeld(at: clock.now) && !relayRoutes().isEmpty
      if routes.isEmpty, configuration.connectionMode == .relayOnly, !relayHeld {
        // No amount of backoff can provide a missing, expired or refused credential.
        setState(.relayUnavailable)
        failPending(RelayError.noUsableCredential)
        runTask = nil
        if !rejectedRelayVersions.isEmpty || pendingRelayRefused {
          scheduleRefusalRetry()
        }
        return
      }
      setState(attempt == 0 ? .connecting : .reconnecting(attempt: attempt))
      reachedConnected = false
      var resolvedDirector = false
      while !routes.isEmpty, !closed, !reachedConnected, !needsReplan {
        let route = routes.removeFirst()
        do {
          try await runSession(route, quickDirect: routes.contains { $0.isRelay } || relayHeld)
        } catch where needsReplan || closed {
          break
        } catch let rejection as AuthRejection {
          let disposition = rejection.disposition(for: usableDeviceKey)
          switch configuration.signsInWithKeyOnly && disposition == .useToken ? .reject : disposition {
          case .retry:
            record(.warn, "Authentication deferred", "The desktop could not read its device list", path: route.isRelay ? .relay : directLogPath)
          case .useToken:
            record(.warn, "Device key refused; using the device token", rejection.code)
            keyRefused = true
            routes.insert(route, at: 0)
          case .revoked:
            record(.warn, "Device revoked", "The desktop removed this device", code: .authenticationRejected)
            if var key = configuration.deviceKey {
              key.state = .revoked
              configuration.deviceKey = key
              configuration.onDeviceKeyRevoked?(key)
            }
            failAuthentication()
            return
          case .reject:
            record(.warn, "Authentication rejected", "The desktop refused this device's token", code: .authenticationRejected)
            authRejections += 1
            if authRejections >= configuration.authRejectionLimit {
              failAuthentication()
              return
            }
          }
        } catch let error where route.isRelay && !reachedConnected {
          // A cell's refusal says what to try next.
          let code = Self.relayCode(of: error)
          record(
            .warn, "Relay: cell dial failed", code.map { "Close code \($0)" } ?? Self.describe(error), code: .relayDialFailed,
            path: .relay, relayCloseCode: code ?? (error is RelayError ? nil : 1006),
            relayCredentialRejected: error is RelayError && code == RelayCloseCode.badCredential.rawValue)
          noteRelayFailure(error)
          if code == RelayCloseCode.badCredential.rawValue, let credential = route.relayCredential, credential != .invite {
            refuse(credential)
            continue
          }
          // A spent or expired invite: only a new one connects.
          if code == RelayCloseCode.badCredential.rawValue, configuration.signsInWithKeyOnly { relayCredential = nil }
          routes.removeAll { $0.isRelay }
          let moved = code == RelayCloseCode.wrongCell.rawValue || code == RelayCloseCode.draining.rawValue || code == nil
          if moved, !resolvedDirector, let token = route.relayToken {
            let found = route.relayCredential == .invite ? await resolveInviteCell(token: token) : await resolveCell(token: token)
            if found {
              resolvedDirector = true
              routes.insert(route, at: 0)
            }
          }
        } catch {
          // Any other failure is a dropped or refused socket: try the next path, then redial.
          recordFailure(error, path: route.isRelay ? .relay : directLogPath)
          if route.isRelay, Self.namesSignOut(error) {
            relayReachability.record(.signedOut, explicit: true)
          }
        }
      }
      if reachedConnected {
        authRejections = 0
        // A relay session that keeps dying young is still failing; only one that lasted starts over.
        if path == .direct || connectedAt.map({ clock.now - $0 >= .seconds(30) }) == true {
          setAttempt(0)
        }
      }
      // Writes on the old socket have an unknown outcome and must not be replayed. Requests that
      // are still waiting for their first socket can follow a route edit within their original deadline.
      failPending(ConnectionError.interrupted, includingWaiters: !needsReplan)
      for (id, entry) in streams {
        if entry.cancelled {
          // Its registration died with the socket.
          streams[id] = nil
          continue
        }
        if !entry.replays, entry.sent {
          streams[id] = nil
          entry.finish(ConnectionError.interrupted)
          continue
        }
        streams[id]?.sent = false
        streams[id]?.answered = false
        streams[id]?.subscriptionId = nil
      }
      if closed {
        return
      }
      if needsReplan {
        continue
      }
      setAttempt(attempt + 1)
      setState(.reconnecting(attempt: attempt))
      if reachedConnected, !parked, let resumed = resumedAt, clock.now - resumed < .seconds(5) {
        // The socket had died while the app slept; waiting adds nothing.
        resumedAt = nil
        continue
      }
      await backoff()
    }
  }

  private func backoff() async {
    while parked, !closed, !needsReplan {
      let pause = Task { _ = try? await Task.sleep(for: .seconds(3600)) }
      backoffTask = pause
      await pause.value
      backoffTask = nil
      if !parked {
        return
      }
    }
    let now = clock.now
    // Jitter keeps several hosts from redialing in step.
    let tailscale = HostEndpoint.isTailscale(configuration.endpoint)
    var delay = schedule.delay(attempt: attempt, dormantTailnet: tailscale && connectedAt == nil) * Double.random(in: 0.8...1.2)
    if let hint = networkHintAt, now - hint < .seconds(10) {
      // The first dial after joining a network often runs before it carries traffic.
      delay = min(delay, configuration.reconnectBaseDelay * 4)
    }
    if !relayRoutes().isEmpty {
      // The relay keeps its own pace, which outlasts and undercuts the direct schedule.
      let held = relayPacing.notBefore.map { max($0 - now, .zero) }
      if configuration.connectionMode == .relayOnly {
        delay = max(held ?? .zero, min(delay, schedule.base * 60))
      } else {
        delay = min(delay, max(held ?? schedule.base * 60, configuration.reconnectBaseDelay))
      }
    }
    let milliseconds = delay.components.seconds * 1000 + delay.components.attoseconds / 1_000_000_000_000_000
    record(.info, "Reconnect scheduled in \(milliseconds)ms", "Attempt \(attempt)", code: .retryScheduled)
    let task = Task {
      _ = try? await Task.sleep(for: delay)
    }
    backoffTask = task
    await task.value
    backoffTask = nil
  }

  /// What a failed relay dial says about the desktop, and how soon the relay is worth another.
  private func noteRelayFailure(_ error: Error) {
    let now = clock.now
    defer { publishHealth() }
    if Self.namesSignOut(error) {
      relayReachability.record(.signedOut, explicit: true)
      relayPacing.hostOffline(attachTimeout: false, at: now)
      return
    }
    switch Self.relayCode(of: error) {
    case RelayCloseCode.hostOffline.rawValue:
      let reason = (error as? WebSocketClosedError)?.reason
      relayReachability.record(.hostOffline)
      relayPacing.hostOffline(attachTimeout: reason == "attach-timeout", at: now)
    case RelayCloseCode.badCredential.rawValue:
      // Only a refusal inside the relay's hello is about the credential; a bare close proves nothing.
      relayReachability.record(error is RelayError ? .credentialRefused : .connecting, explicit: error is RelayError)
    case nil where !(error is RelayError) && dialStage == .opening:
      relayReachability.record(.unreachable)
    default:
      relayReachability.record(.connecting)
    }
  }

  private static func namesSignOut(_ error: Error) -> Bool {
    (error as? WebSocketClosedError)?.reason == "signed-out"
  }

  private func refuse(_ credential: Route.RelayCredentialKind) {
    switch credential {
    case .invite: break
    case .version(let version): rejectedRelayVersions.insert(version)
    case .pending: pendingRelayRefused = true
    }
    if relayRoutes().isEmpty {
      scheduleRefusalRetry()
    }
  }

  private func scheduleRefusalRetry() {
    guard refusalRetry == nil else {
      return
    }
    let delay = relayPacing.refusedDelay()
    refusalRetry = Task { [weak self] in
      guard (try? await Task.sleep(for: delay)) != nil else { return }
      await self?.retryRefusedRelay()
    }
  }

  private func retryRefusedRelay() {
    refusalRetry = nil
    guard !closed, state != .connected else {
      return
    }
    rejectedRelayVersions.removeAll()
    pendingRelayRefused = false
    if state == .relayUnavailable {
      replan()
    }
  }

  private enum Route {
    enum RelayCredentialKind: Equatable {
      case invite
      case version(Int)
      /// Its install may have been committed without this phone hearing so.
      case pending
    }

    case direct(URL)
    case relay(token: String, credential: RelayCredentialKind)

    var isRelay: Bool {
      if case .relay = self {
        return true
      }
      return false
    }

    var relayToken: String? {
      if case .relay(let token, _) = self {
        return token
      }
      return nil
    }

    var relayCredential: RelayCredentialKind? {
      if case .relay(_, let credential) = self {
        return credential
      }
      return nil
    }
  }

  /// A saved assignment alone does not guarantee an eligible relay credential.
  private func relayRoutes() -> [Route] {
    guard relay != nil, let relayCredential else {
      return []
    }
    switch relayCredential {
    case .invite(let token):
      return [.relay(token: token, credential: .invite)]
    case .resume(let bundle):
      var routes = bundle.usable(nowMs: Date().timeIntervalSince1970 * 1000)
        .filter { !rejectedRelayVersions.contains($0.version) }
        .map { Route.relay(token: $0.token, credential: .version($0.version)) }
      if let pending = bundle.pending, !pendingRelayRefused, routes.isEmpty {
        routes.append(.relay(token: pending.token, credential: .pending))
      }
      return routes
    }
  }

  /// Build the eligible paths afresh on every round. No direct fallback is added in relay-only mode.
  private func plannedRoutes() -> [Route] {
    var relayed = relayRoutes()
    let hasRelay = !relayed.isEmpty
    if !hasRelay {
      let reason: String
      if !rejectedRelayVersions.isEmpty {
        reason = "Credential refused. Tap Reconnect to retry."
      } else if relayCredential == nil || relay == nil {
        reason = "This pairing has no relay credential."
      } else {
        reason = "No unexpired relay credential."
      }
      let level: ConnectionLogEntry.Level = relay == nil && configuration.connectionMode == .automatic ? .info : .warn
      record(level, "Relay skipped", reason, path: .relay)
    }
    var direct: [Route] = []
    // Older desktops advertised link-local and loopback addresses, which no phone can reach.
    let undialable = hasRelay && (HostEndpoint.isLinkLocal(configuration.endpoint) || HostEndpoint.isLoopback(configuration.endpoint))
    if configuration.connectionMode != .relayOnly, !undialable, let url = URL(string: configuration.endpoint),
      ["ws", "wss"].contains(url.scheme?.lowercased() ?? "")
    {
      direct = [.direct(url)]
    }
    if relayPacing.isHeld(at: clock.now) {
      relayed = []
    }
    let directFirst = preferDirectOnce
    preferDirectOnce = false
    switch configuration.connectionMode {
    case .automatic:
      // What worked on this network last leads; without a memory of it, what worked last at all.
      let last = configuration.rememberedPath?() ?? path
      return last == .relay && !directFirst ? relayed + direct : direct + relayed
    case .relayPreferred:
      return relayed + direct
    case .relayOnly:
      return relayed
    }
  }

  private static func relayCode(of error: Error) -> Int? {
    switch error {
    case RelayError.closed(let code):
      return code
    case let closed as WebSocketClosedError where (4000..<5000).contains(closed.code):
      return closed.code
    default:
      return nil
    }
  }

  /// Asks the director where the host is served now. True when it named a different cell.
  private func resolveCell(token: String) async -> Bool {
    guard let current = relay else {
      return false
    }
    let resolved: RelayEndpoint
    do {
      resolved = try await director.resolve(current, resumeToken: token)
    } catch {
      if case RelayError.directorRefused(let status, let retryAfter) = error {
        if let retryAfter { relayPacing.pause(.seconds(retryAfter), at: clock.now) }
        record(
          .warn, "Relay: finding the host's cell failed",
          "relay director resolve failed (\(status))" + (retryAfter.map { "; retry-after=\(Int($0 * 1000))ms" } ?? ""),
          code: .relayDialFailed, path: .relay)
        if status == 401 {
          relayReachability.record(.credentialRefused)
          publishHealth()
        }
      }
      return false
    }
    guard !closed, !needsReplan, resolved != current else {
      return false
    }
    relay = resolved
    if case .resume(let bundle) = relayCredential {
      configuration.onRelayUpdate?(resolved, bundle)
    }
    return true
  }

  /// An invite is not a resume token, so its cell is asked for over the director's own socket
  /// (pairing/mobile-relay-invite-director.ts). Only a strictly newer assignment counts.
  private func resolveInviteCell(token: String) async -> Bool {
    guard let current = relay, inviteLookups < 3, let url = current.connectURL(base: current.directorUrl) else {
      return false
    }
    inviteLookups += 1
    let socket = dialer.dial(url)
    self.socket = socket
    defer {
      socket.close()
      self.socket = nil
    }
    send(.text(RelayHandshake.auth(credential: token)), on: socket)
    guard case .text(let text)? = try? await receive(on: socket, opening: .seconds(5), reply: .seconds(5)),
      let reply = JSONValue.parse(text), reply["type"]?.stringValue == "relay-moved",
      let cellUrl = reply["cellUrl"]?.stringValue, HTTPRelayDirector.isOrigin(cellUrl),
      let epoch = reply["assignmentEpoch"]?.intValue, epoch > current.assignmentEpoch
    else {
      return false
    }
    relay?.cellUrl = cellUrl
    relay?.assignmentEpoch = epoch
    return true
  }

  private func runSession(_ route: Route, quickDirect: Bool) async throws {
    let url: URL
    let transport: E2EETransport
    switch route {
    case .direct(let directURL):
      url = directURL
      transport = .direct
    case .relay:
      guard let connectURL = relay?.connectURL() else {
        throw ConnectionError.invalidEndpoint
      }
      url = connectURL
      transport = .relay
    }
    dialStage = .opening
    if route.isRelay {
      record(.info, "Relay: dialing cell", url.host, path: .relay)
    } else {
      record(.info, attempt > 0 ? "Reconnecting (attempt \(attempt + 1))" : "Opening WebSocket", HostEndpoint.display(configuration.endpoint))
    }
    let session = try E2EEV2ClientSession(
      desktopPublicKeyB64: configuration.hostPublicKeyB64, transport: transport,
      relayHostId: transport == .relay ? relay?.relayHostId : nil)
    dialingPath = route.isRelay ? .relay : .direct
    let socket = dialer.dial(url)
    session.precomputeSharedSecret()
    self.socket = socket
    dialStartedAt = clock.now
    let budget: DialBudget
    if route.isRelay {
      budget = DialBudget(open: configuration.relayOpenTimeout, reply: configuration.relayHandshakeTimeout)
    } else {
      budget = DialBudget(
        open: quickDirect ? configuration.directTimeoutWithRelay : configuration.connectTimeout, reply: configuration.handshakeTimeout)
    }
    var background: [Task<Void, Never>] = []
    defer {
      for task in background {
        task.cancel()
      }
      socket.close()
      sessionEnd = nil
      dialingPath = nil
      dialStartedAt = nil
      keyAuthenticated = false
      self.socket = nil
      self.e2ee = nil
    }

    var opening: Duration? = budget.open
    if case .relay(let token, let credential) = route {
      // The cell checks the relay credential in the clear; everything after it is end to end.
      send(.text(RelayHandshake.auth(credential: token)), on: socket)
      let hello: RelayHandshake.Hello
      do {
        guard case .text(let text) = try await receive(on: socket, opening: opening, reply: configuration.relayHelloTimeout) else {
          throw RelayError.invalidHello
        }
        hello = try RelayHandshake.readHello(text)
      }
      guard hello.kind == (credential == .invite ? "invite" : "resume") else {
        throw RelayError.invalidHello
      }
      opening = nil
      dialStage = .handshaking
      record(.success, "Relay: cell accepted credential", "Starting E2EE handshake", path: .relay)
    }
    send(.text(session.helloText), on: socket)
    record(.info, "Sent e2ee_hello (v2)", "Awaiting server e2ee_ready")
    setState(.handshaking)
    guard case .text(let ready) = try await receive(on: socket, opening: opening, reply: budget.reply) else {
      throw ConnectionError.handshakeFailed
    }
    guard session.acceptReady(ready) else {
      if session.isFromAnotherHost(ready) {
        // A reused address can lead to someone else's Orca, so this never counts against the pairing.
        record(
          .warn, "Host key mismatch", "Another Orca answered at this address, or this one was reinstalled; pair again if it repeats",
          path: route.isRelay ? .relay : directLogPath)
      }
      throw ConnectionError.handshakeFailed
    }
    dialStage = .handshaking
    let key = usableDeviceKey
    record(.success, "Received e2ee_ready (v2)", key == nil ? "Sending device token" : "Signing in with the device key")
    if let key {
      let capabilities = configuration.clientCapabilities + [CompressedFrame.clientCapability, StagedReply.clientCapability]
      send(.text(try session.sealDeviceKeyAuth(key, clientCapabilities: configuration.signsInWithKeyOnly ? capabilities : nil)), on: socket)
    } else {
      send(.text(try session.sealTokenAuth(deviceToken: configuration.deviceToken)), on: socket)
    }
    let sealedReply: WebSocketMessage
    do {
      sealedReply = try await receive(on: socket, opening: nil, reply: budget.reply)
    } catch let closed as WebSocketClosedError where closed.code == Self.unauthorizedCloseCode {
      throw AuthRejection()
    }
    guard case .text(let sealed) = sealedReply, let reply = session.openText(sealed) else {
      throw ConnectionError.handshakeFailed
    }
    guard session.isAuthenticatedReply(reply) else {
      throw AuthRejection(reply: reply) ?? ConnectionError.handshakeFailed as Error
    }
    e2ee = session
    keyAuthenticated = key != nil
    lastInboundAt = clock.now
    path = route.isRelay ? .relay : .direct
    dialStage = .open
    record(
      .success, route.isRelay ? "Relay: authenticated" : "Authenticated", "Channel ready for RPC",
      code: route.isRelay ? .relayConnected : .directConnected, path: route.isRelay ? .relay : directLogPath)

    let end = OnceResult<Void>()
    sessionEnd = end
    background.append(Task {
      await self.negotiateCapabilities()
      await self.maintainRelayCredential(used: route.relayCredential)
      await self.installRelay()
    })
    background.append(Task { await self.watchLiveness(until: end) })
    // A path can disappear without the transport completing receive(), even after close(). Keep
    // one ordered reader for the socket and let the watchdog or a route edit end this session.
    background.append(Task { [weak self] in
      do {
        while !Task.isCancelled {
          let message = try await socket.receive()
          guard let self else {
            throw ConnectionError.closed
          }
          try await self.handle(message, from: end)
        }
      } catch {
        end.resolve(.failure(error))
      }
    })
    do {
      try await withCheckedThrowingContinuation { end.attach($0) }
    } catch let closed as WebSocketClosedError where closed.code == Self.unauthorizedCloseCode {
      throw AuthRejection()
    }
  }

  /// The host closes with this when it no longer accepts the device.
  static let unauthorizedCloseCode = 4001

  private var usableDeviceKey: DeviceKey? {
    guard let key = configuration.deviceKey, key.state == .active, key.deviceId != nil, !keyRefused else {
      return nil
    }
    return key
  }

  /// The socket is up and the desktop said nothing to `method`.
  func noteUnanswered(_ method: String) {
    guard e2ee != nil, !closed else { return }
    record(.warn, path == .relay ? "Relay: request unanswered" : "Request unanswered", method, path: path == .relay ? .relay : directLogPath)
  }

  private func negotiateCapabilities() async {
    if configuration.negotiatesCapabilities {
      do {
        _ = try await perform(
          Self.capabilityUpdateMethod,
          // Every socket of this client inflates compressed frames, so it always asks for them.
          ["clientCapabilities": .array(
            (configuration.clientCapabilities + [CompressedFrame.clientCapability, StagedReply.clientCapability]).map(JSONValue.string))],
          timeout: .seconds(5))
      } catch ConnectionError.timedOut {
        noteUnanswered(Self.capabilityUpdateMethod)
      } catch {
        // A refusal only means the host has no such capabilities; the connection still stands.
      }
    }
    guard !Task.isCancelled, e2ee != nil, !closed, !needsReplan else {
      return
    }
    reachedConnected = true
    connectedAt = clock.now
    networkHintAt = nil
    networkFollowUpTask?.cancel()
    networkFollowUpTask = nil
    relayReachability.clear()
    if path == .relay {
      relayPacing.connected()
      rejectedRelayVersions.removeAll()
      pendingRelayRefused = false
    } else {
      relayPacing.lift()
    }
    dialStartedAt = nil
    if let path { configuration.onPathConnected?(path) }
    setState(.connected)
    publishHealth()
    for (_, waiter) in connectWaiters {
      waiter.resume()
    }
    connectWaiters.removeAll()
    for (id, entry) in streams where !entry.sent {
      streams[id]?.sent = write(frame(id: id, method: entry.method, params: entry.params, envelope: entry.envelope))
    }
  }

  /// Keeps the relay credential alive: confirms the one just used, and replaces it a week before it lapses.
  /// Runs over whichever path connected, so a phone that only ever sees the desktop on the LAN still keeps
  /// a working relay credential for the day it leaves.
  private func maintainRelayCredential(used: Route.RelayCredentialKind?) async {
    if case .invite = relayCredential, configuration.signsInWithKeyOnly, let pending = configuration.relayInstall, let endpoint = relay {
      if let installed = try? await install(pending, replacing: nil), !Task.isCancelled, state == .connected {
        configuration.relayInstall = nil
        saveRelay(installed.endpoint ?? endpoint, RelayCredentialBundle(installed: pending, result: installed.result))
      }
      return
    }
    guard !Task.isCancelled, state == .connected,
      case .resume(var bundle) = relayCredential, var endpoint = relay
    else {
      return
    }
    var changed = false
    if case .version(let usedVersion) = used {
      let reply = try? await perform(
        "pairing.getEndpoints", ["resumeConfirmReqId": .string(RelayCrypto.newRequestId("confirm"))], timeout: .seconds(10))
      guard !Task.isCancelled, state == .connected else {
        return
      }
      if let confirmation = reply?["resumeConfirmation"] {
        bundle.applyConfirmation(confirmation, usedVersion: usedVersion)
        changed = true
      }
      if let moved = RelayEndpoint(reply?["relay"]), moved.relayHostId == endpoint.relayHostId, moved != endpoint {
        endpoint = moved
        changed = true
      }
    }
    // Publish confirmation and pending install together. A failed install must never be followed
    // by a save of the pre-rotation bundle, which would lose the request id needed on reconnect.
    if bundle.pending == nil, bundle.needsRotation(nowMs: Date().timeIntervalSince1970 * 1000) {
      let token = RelayCrypto.newToken()
      bundle.pending = .init(token: token, hash: RelayCrypto.hash(token), reqId: RelayCrypto.newRequestId("rotate"))
      changed = true
    }
    if changed {
      saveRelay(endpoint, bundle)
    }
    if let pending = bundle.pending, let rotated = try? await rotate(bundle, pending: pending),
      !Task.isCancelled, state == .connected
    {
      saveRelay(rotated.endpoint ?? endpoint, rotated.bundle)
    }
  }

  private func saveRelay(_ endpoint: RelayEndpoint, _ bundle: RelayCredentialBundle) {
    relay = endpoint
    relayCredential = .resume(bundle)
    configuration.onRelayUpdate?(endpoint, bundle)
  }

  /// Reconcile the existing install before asking the host to make any change.
  private func rotate(
    _ bundle: RelayCredentialBundle, pending: RelayCredentialBundle.Pending
  ) async throws -> (bundle: RelayCredentialBundle, endpoint: RelayEndpoint?) {
    let installed = try await install(pending, replacing: bundle.current.hash)
    return (bundle.installing(pending, result: installed.result), installed.endpoint)
  }

  private func install(
    _ pending: RelayCredentialBundle.Pending, replacing currentHash: String?
  ) async throws -> (result: JSONValue, endpoint: RelayEndpoint?) {
    var endpoints = try await perform("pairing.getEndpoints", ["installReqId": .string(pending.reqId)], timeout: .seconds(15))
    if endpoints["installStatus"]?["state"]?.stringValue != "committed" {
      var params: [String: JSONValue] = ["reqId": .string(pending.reqId), "newResumeTokenHash": .string(pending.hash)]
      if let currentHash { params["expectedCurrentHash"] = .string(currentHash) }
      _ = try await perform("pairing.provisionRelay", .object(params), timeout: .seconds(15))
      endpoints = try await perform("pairing.getEndpoints", ["installReqId": .string(pending.reqId)], timeout: .seconds(15))
    }
    // Only the host's own record of the install makes the new token current.
    guard let installed = endpoints["installStatus"]?["result"], endpoints["installStatus"]?["state"]?.stringValue == "committed" else {
      throw RelayError.noUsableCredential
    }
    return (installed, RelayEndpoint(endpoints["relay"]))
  }

  /// Gives a host paired on the LAN alone a relay route once its desktop has one, without pairing again.
  /// Mirrors mobile-relay-direct-upgrade.ts: the token is saved before the host hears its hash.
  private func installRelay() async {
    guard relay == nil, relayCredential == nil, path == .direct, let save = configuration.onRelayInstall else {
      return
    }
    for round in 0..<2 {
      // A desktop that is just signing in gets a minute, then the next connection asks again.
      if round > 0, (try? await Task.sleep(for: .seconds(60))) == nil {
        return
      }
      guard !Task.isCancelled, state == .connected, relay == nil else {
        return
      }
      do {
        if try await tryInstallRelay(save) {
          return
        }
      } catch let error as RPCError where error.isMethodUnavailable {
        if configuration.relayInstall != nil {
          configuration.relayInstall = nil
          _ = await save(nil)
        }
        return
      } catch {
        // A lost reply leaves the saved install to be reconciled on the next connection.
        return
      }
    }
  }

  /// False when the desktop has no relay yet.
  private func tryInstallRelay(_ save: @Sendable (RelayCredentialBundle.Pending?) async -> Bool) async throws -> Bool {
    var params: JSONValue = [:]
    if let saved = configuration.relayInstall { params = ["installReqId": .string(saved.reqId)] }
    var endpoints = try await perform("pairing.getEndpoints", params, timeout: .seconds(15))
    if endpoints["installStatus"]?["state"]?.stringValue != "committed" || configuration.relayInstall == nil {
      guard RelayEndpoint(endpoints["relay"]) != nil else {
        return false
      }
      if configuration.relayInstall == nil {
        let token = RelayCrypto.newToken()
        let pending = RelayCredentialBundle.Pending(token: token, hash: RelayCrypto.hash(token), reqId: RelayCrypto.newRequestId("install"))
        guard await save(pending) else {
          return true
        }
        configuration.relayInstall = pending
      }
      guard let pending = configuration.relayInstall else {
        return true
      }
      let installed = try await perform(
        "pairing.provisionRelay", ["reqId": .string(pending.reqId), "newResumeTokenHash": .string(pending.hash)], timeout: .seconds(15))
      guard installed["reqId"]?.stringValue == pending.reqId, installed["authorizationMode"]?.stringValue == "authenticated-direct" else {
        throw RelayError.noUsableCredential
      }
      endpoints = try await perform("pairing.getEndpoints", ["installReqId": .string(pending.reqId)], timeout: .seconds(15))
    }
    guard let pending = configuration.relayInstall, endpoints["installStatus"]?["state"]?.stringValue == "committed",
      let result = endpoints["installStatus"]?["result"], result["reqId"]?.stringValue == pending.reqId,
      let endpoint = RelayEndpoint(endpoints["relay"])
    else {
      throw RelayError.noUsableCredential
    }
    configuration.relayInstall = nil
    saveRelay(endpoint, RelayCredentialBundle(installed: pending, result: result))
    record(.success, "Relay access installed", "This desktop can now be reached away from its network", path: .relay)
    return true
  }

  private func watchLiveness(until end: OnceResult<Void>) async {
    let timing = path == .relay ? configuration.relayLiveness : configuration.liveness
    while !Task.isCancelled {
      let quiet = clock.now - lastInboundAt
      // A caller waiting on a reply hears about a dead link sooner than an idle screen.
      let allowed = pending.isEmpty ? timing.idle : min(timing.idle, .seconds(4))
      guard quiet >= allowed else {
        guard (try? await Task.sleep(for: min(allowed - quiet, .seconds(4)))) != nil, sessionEnd === end else {
          return
        }
        continue
      }
      if state == .connected {
        guard await probe(timeout: timing.probeTimeout, misses: timing.missedLimit, patient: true, until: end) else {
          return
        }
      } else if (try? await Task.sleep(for: min(timing.idle, .seconds(4)))) == nil || sessionEnd !== end {
        return
      }
    }
  }

  /// Asks the host for a sign of life and ends the session after `misses` silent waits. False once it is over.
  /// `patient` probes, sent on a timer, forgive a relay link that is still busy with a request.
  @discardableResult
  private func probe(timeout: Duration, misses: Int, patient: Bool = false, until end: OnceResult<Void>) async -> Bool {
    var missed = 0
    while sessionEnd === end, state == .connected {
      let before = lastInboundAt
      let sentAt = clock.now
      // Older hosts ignore the probe flag and answer the full status; either reply proves liveness.
      _ = write(frame(id: Self.livenessIdPrefix + String(nextCounter()), method: "status.get", params: ["probe": true]))
      guard (try? await Task.sleep(for: timeout)) != nil, sessionEnd === end else {
        return false
      }
      if lastInboundAt != before {
        return true
      }
      let silent = clock.now - lastInboundAt
      if LivenessTiming.wasSuspended(waited: clock.now - sentAt, for: timeout) { continue }
      if patient, path == .relay, !pending.isEmpty, silent < configuration.requestTimeout { continue }
      missed += 1
      if missed >= misses {
        record(
          .warn, "Connection health check failed",
          "\(missed) liveness probes unanswered; last heard \(silent.components.seconds)s ago", code: .livenessTimeout,
          path: path == .relay ? .relay : directLogPath)
        end.resolve(.failure(ConnectionError.interrupted))
        return false
      }
    }
    return false
  }

  // MARK: Inbound

  private func handle(_ message: WebSocketMessage, from end: OnceResult<Void>) throws {
    // A late read on the previous transport must not enter the replacement session.
    guard sessionEnd === end, !needsReplan, !closed, let session = e2ee else {
      throw ConnectionError.interrupted
    }
    lastInboundAt = clock.now
    switch message {
    case .text(let frame):
      // Frames are ordered; one that does not open means this socket's counters no longer agree.
      guard let text = session.openText(frame) else {
        throw ConnectionError.handshakeFailed
      }
      try handleReply(text)
    case .binary(let frame):
      guard let sealed = session.openBinary(frame) else {
        throw ConnectionError.handshakeFailed
      }
      var bytes = sealed
      switch try CompressedFrame.inflate(sealed) {
      case .text(let text):
        try handleReply(text)
        return
      case .binary(let inflated):
        bytes = inflated
      case nil:
        break
      }
      for (_, observer) in binaryObservers {
        observer.yield(bytes)
      }
      for (_, entry) in streams where entry.receivesBinary && entry.sent && !entry.cancelled {
        entry.yield(.binary(bytes))
      }
    }
  }

  private func handleReply(_ text: String) throws {
    guard let reply = JSONValue.parse(text), let id = reply["id"]?.stringValue else {
      return
    }
    if let answering = reply["_meta"]?["runtimeId"]?.stringValue {
      runtimeId = answering
    }
    if id.hasPrefix(Self.livenessIdPrefix) {
      return
    }
    let outcome: Result<JSONValue, Error>
    if reply["ok"]?.boolValue == true {
      outcome = .success(reply["result"] ?? .null)
    } else {
      let error = RPCError(reply: reply)
      outcome = .failure(error)
      if error.code == "unauthorized" {
        settle(id, outcome)
        throw AuthRejection(code: error.code)
      }
    }

    if var entry = streams[id] {
      switch outcome {
      case .failure(let error):
        streams[id] = nil
        entry.finish(error)
      case .success(let result):
        let type = result["type"]?.stringValue
        if type == "end" {
          // The host ended it, so there is nothing left to release.
          streams[id] = nil
          entry.yield(.reply(result))
          entry.finish(nil)
        } else if reply["streaming"]?.boolValue == true || type == "scrollback" {
          entry.answered = true
          if type == "ready", let subscriptionId = result["subscriptionId"]?.stringValue {
            entry.subscriptionId = subscriptionId
          }
          streams[id] = entry
          if entry.cancelled {
            dropStream(id)
          } else {
            entry.yield(.reply(result))
          }
        } else {
          streams[id] = nil
          entry.finish(ConnectionError.streamEndedBeforeReady)
        }
      }
      return
    }
    settle(id, outcome)
  }

  // MARK: Outbound

  private func perform(
    _ method: String, _ params: JSONValue?, id: String? = nil, timeout: Duration, envelope: [String: JSONValue] = [:]
  ) async throws -> JSONValue {
    // A task can be cancelled after its connection waiter was resumed but before it gets actor time.
    try Task.checkCancellation()
    let id = id ?? nextRequestId()
    return try await withCheckedThrowingContinuation { continuation in
      let timer = Task { [weak self] in
        guard (try? await Task.sleep(for: timeout)) != nil else {
          return
        }
        await self?.settle(id, .failure(ConnectionError.timedOut(method: method)))
      }
      pending[id] = PendingRequest(continuation: continuation, timer: timer)
      if !write(frame(id: id, method: method, params: params, envelope: envelope)) {
        settle(id, .failure(ConnectionError.notSent))
      }
    }
  }

  private func settle(_ id: String, _ outcome: Result<JSONValue, Error>) {
    guard let request = pending.removeValue(forKey: id) else {
      return
    }
    request.timer.cancel()
    request.continuation.resume(with: outcome)
  }

  private func failPending(_ error: Error, includingWaiters: Bool = true) {
    for id in Array(pending.keys) {
      settle(id, .failure(error))
    }
    guard includingWaiters else {
      return
    }
    // These were never written, whatever happened to the ones that were.
    let unsent = error as? ConnectionError == .interrupted ? ConnectionError.notSent : error
    for (_, waiter) in connectWaiters {
      waiter.resume(throwing: unsent)
    }
    connectWaiters.removeAll()
  }

  /// Whether the connection is up within `timeout`, for a caller about to repeat a request a drop cut off.
  func waitUntilConnected(for timeout: Duration) async -> Bool {
    (try? await waitUntilConnected(timeout: timeout, method: "")) != nil
  }

  private func waitUntilConnected(timeout: Duration, method: String) async throws {
    if state == .relayUnavailable {
      throw RelayError.noUsableCredential
    }
    if state == .connected {
      return
    }
    if closed {
      throw state == .authFailed ? ConnectionError.authenticationRejected : ConnectionError.closed
    }
    if held {
      throw ConnectionError.notSent
    }
    if attempt >= ReconnectSchedule.attemptLimit, backoffTask != nil {
      // The next dial may be minutes away; say so now rather than when the request times out.
      throw ConnectionError.notSent
    }
    let id = nextCounter()
    let timer = Task { [weak self] in
      guard (try? await Task.sleep(for: timeout)) != nil else {
        return
      }
      await self?.failConnectWaiter(id, error: ConnectionError.timedOut(method: method))
    }
    defer {
      timer.cancel()
    }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        connectWaiters[id] = continuation
      }
    } onCancel: {
      Task { await self.failConnectWaiter(id, error: CancellationError()) }
    }
  }

  private func failConnectWaiter(_ id: Int, error: Error) {
    connectWaiters.removeValue(forKey: id)?.resume(throwing: error)
  }

  private func frame(id: String, method: String, params: JSONValue?, envelope: [String: JSONValue] = [:]) -> JSONValue {
    // Fields a method reads beside its params never replace the request's own.
    var object = envelope
    object["id"] = .string(id)
    object["method"] = .string(method)
    if !keyAuthenticated {
      object["deviceToken"] = .string(configuration.deviceToken)
    }
    if let params {
      object["params"] = params
    }
    return .object(object)
  }

  /// Seals and queues one frame. Sealing and queueing happen in one actor turn, which keeps counters in wire order.
  private func write(_ value: JSONValue) -> Bool {
    guard !closed, !needsReplan, let socket, let e2ee, let sealed = try? e2ee.sealText(value.serialized()) else {
      return false
    }
    socket.send(.text(sealed)) { [sessionEnd] error in
      if let error {
        sessionEnd?.resolve(.failure(error))
      }
    }
    return true
  }

  /// One handshake read that gives up when its time is over: `opening` for the socket to open, when that is
  /// still to come, then `reply` for the host to answer. A socket dialled to an address that never answers
  /// neither delivers nor fails a read, even once closed, so the read is raced against the clock here.
  private func receive(
    on socket: any WebSocketTransport, opening: Duration?, reply: Duration
  ) async throws -> WebSocketMessage {
    let outcome = OnceResult<WebSocketMessage>()
    handshakeRead = outcome
    let read = Task {
      do {
        outcome.resolve(.success(try await socket.receive()))
      } catch {
        outcome.resolve(.failure(error))
      }
    }
    let timeout = Task {
      var deadline = ContinuousClock.now + (opening ?? reply)
      guard (try? await Task.sleep(until: deadline)) != nil else {
        return
      }
      if opening != nil, let openedAt = socket.openedAt {
        self.noteOpened()
        deadline = max(deadline, openedAt + reply)
        guard (try? await Task.sleep(until: deadline)) != nil else {
          return
        }
      }
      let late = ContinuousClock.now - deadline
      if outcome.resolve(.failure(late > .seconds(60) ? DialSuspended(late: late) : ConnectionError.handshakeFailed)) {
        socket.close()
      }
    }
    // Do not leave a timer per frame, or a suspended read after an interrupted dial. Some transports
    // ignore cancellation, so the winning result must not wait for the other task to finish.
    defer {
      handshakeRead = nil
      read.cancel()
      timeout.cancel()
    }
    let message = try await withCheckedThrowingContinuation { outcome.attach($0) }
    guard !needsReplan, !closed else {
      throw ConnectionError.interrupted
    }
    return message
  }

  private func noteOpened() {
    if dialStage == .opening {
      dialStage = .handshaking
    }
  }

  /// Queues a handshake frame without waiting for the system to confirm it. A socket to an address that
  /// never answers never confirms or fails a send, so waiting here would hold the dial past its watchdog;
  /// a failed send closes the socket instead, and the read that follows ends.
  private func send(_ message: WebSocketMessage, on socket: any WebSocketTransport) {
    socket.send(message) { error in
      if error != nil {
        socket.close()
      }
    }
  }

  // MARK: Bookkeeping

  private func dropStream(_ id: String) {
    guard let entry = streams[id] else {
      return
    }
    // An opener that never reached the socket registered nothing.
    guard entry.sent, state == .connected else {
      streams[id] = nil
      return
    }
    switch entry.release {
    case .none:
      streams[id] = nil
    case .readyId(let method):
      guard let subscriptionId = entry.subscriptionId else {
        streams[id]?.cancelled = true
        return
      }
      streams[id] = nil
      _ = write(frame(id: nextRequestId(), method: method, params: ["subscriptionId": .string(subscriptionId)], envelope: entry.envelope))
    case .requestKeyed(let method, let afterFirstFrame, let params):
      if afterFirstFrame, !entry.answered {
        streams[id]?.cancelled = true
        return
      }
      streams[id] = nil
      _ = write(frame(id: nextRequestId(), method: method, params: params(id), envelope: entry.envelope))
    }
  }

  private func removeStateObserver(_ id: Int) {
    stateObservers[id] = nil
  }

  private func removeBinaryObserver(_ id: Int) {
    binaryObservers[id] = nil
  }

  private func setState(_ next: ConnectionState) {
    guard state != next else {
      return
    }
    state = next
    for (_, observer) in stateObservers {
      observer.yield(next)
    }
  }

  private func nextCounter() -> Int {
    counter += 1
    return counter
  }

  private func nextRequestId() -> String {
    "rpc-\(nextCounter())-\(Int(Date().timeIntervalSince1970 * 1000))"
  }
}

/// A continuation resumed by whichever of several racers finishes first.
final class OnceResult<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Value, Error>?
  private var early: Result<Value, Error>?

  func attach(_ continuation: CheckedContinuation<Value, Error>) {
    let ready: Result<Value, Error>? = lock.withLock {
      if let early {
        return early
      }
      self.continuation = continuation
      return nil
    }
    if let ready {
      continuation.resume(with: ready)
    }
  }

  /// True for the racer that won.
  @discardableResult
  func resolve(_ result: Result<Value, Error>) -> Bool {
    let (waiting, won): (CheckedContinuation<Value, Error>?, Bool) = lock.withLock {
      if let continuation {
        self.continuation = nil
        early = result
        return (continuation, true)
      }
      if early == nil {
        early = result
        return (nil, true)
      }
      return (nil, false)
    }
    waiting?.resume(with: result)
    return won
  }
}
