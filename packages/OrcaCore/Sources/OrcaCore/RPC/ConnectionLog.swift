import Foundation

/// One step of dialing a host, for Network diagnostics (diagnostics/connection/connection-log-types.ts).
/// Messages are the official client's own English lines, so a report reads the same from either app.
public struct ConnectionLogEntry: Sendable, Equatable, Identifiable {
  public enum Level: String, Sendable { case info, success, warn, error }

  /// The evidence the diagnosis reads, as ConnectionDiagnosticCode.
  public enum Code: String, Sendable {
    case clientSessionStarted = "client-session-started"
    case appResumed = "app-resumed"
    case networkChanged = "network-changed"
    case connectTimeout = "connect-timeout"
    case handshakeTimeout = "handshake-timeout"
    case suspendedDial = "suspended-dial"
    case authenticationRejected = "authentication-rejected"
    case socketClosed = "socket-closed"
    case livenessTimeout = "liveness-timeout"
    case retryScheduled = "retry-scheduled"
    case relayDialFailed = "relay-dial-failed"
    case relaySessionFailed = "relay-session-failed"
    case relayConnected = "relay-connected"
    case directConnected = "direct-connected"
    /// The app's own log: its main thread stopped, or its last session never ended.
    case appStalled = "js-thread-stalled"
  }

  public enum Path: String, Sendable { case lan, tailscale, relay }

  /// Unique across launches, so history kept on disk never collides with this run's events.
  public let id: String
  public let date: Date
  public let level: Level
  public let message: String
  public let detail: String?
  public let code: Code?
  public let path: Path?
  /// The relay cell's close code, kept apart so the diagnosis need not parse `detail`.
  public let relayCloseCode: Int?
  /// The relay refused the credential in its own hello, which a bare close with the same code does not say.
  public let relayCredentialRejected: Bool
  /// How often this line repeated, folded into one: `date` is the last time, `firstDate` the first.
  public private(set) var repeatCount = 1
  public private(set) var firstDate: Date?

  /// An event of this run: its counter, behind this launch's own token.
  public init(
    id: Int, date: Date = Date(), level: Level, message: String, detail: String? = nil, code: Code? = nil,
    path: Path? = nil, relayCloseCode: Int? = nil, relayCredentialRejected: Bool = false
  ) {
    self.init(
      id: "\(Self.launchToken)-\(id)", date: date, level: level, message: message, detail: detail, code: code, path: path,
      relayCloseCode: relayCloseCode, relayCredentialRejected: relayCredentialRejected)
  }

  public init(
    id: String, date: Date = Date(), level: Level, message: String, detail: String? = nil, code: Code? = nil,
    path: Path? = nil, relayCloseCode: Int? = nil, relayCredentialRejected: Bool = false
  ) {
    self.id = id
    self.date = date
    self.level = level
    self.message = message
    self.detail = detail
    self.code = code
    self.path = path
    self.relayCloseCode = relayCloseCode
    self.relayCredentialRejected = relayCredentialRejected
  }

  func repeated(_ count: Int, from first: Date, at last: Date) -> ConnectionLogEntry {
    var entry = ConnectionLogEntry(
      id: id, date: last, level: level, message: message, detail: detail, code: code, path: path,
      relayCloseCode: relayCloseCode, relayCredentialRejected: relayCredentialRejected)
    entry.repeatCount = count
    entry.firstDate = first
    return entry
  }

  func says(_ other: ConnectionLogEntry) -> Bool {
    level == other.level && code == other.code && path == other.path && message == other.message && detail == other.detail
      && relayCloseCode == other.relayCloseCode && relayCredentialRejected == other.relayCredentialRejected
  }

  /// Seconds since `base`, as the official log column shows them: finer while short.
  public func elapsedText(since base: Date) -> String {
    let elapsed = max(0, date.timeIntervalSince(base))
    if elapsed < 10 { return String(format: "+%.2fs", elapsed) }
    if elapsed < 100 { return String(format: "+%.1fs", elapsed) }
    return "+\(Int(elapsed.rounded()))s"
  }

  /// The level's glyph in the log column.
  public var glyph: String {
    switch level {
    case .info: "•"
    case .success: "✓"
    case .warn: "!"
    case .error: "✕"
    }
  }

  static let launchToken =
    String(Int(Date().timeIntervalSince1970 * 1000), radix: 36) + "-" + String(UInt32.random(in: 0...UInt32.max), radix: 36)
}

extension [ConnectionLogEntry] {
  /// Adds an event; a retry loop's repeat of a line just above becomes a count on it (connection-log-buffer.ts).
  /// A success or a new session ends an episode, so nothing folds across one.
  public mutating func fold(_ entry: ConnectionLogEntry) {
    for index in indices.suffix(6).reversed() {
      let prior = self[index]
      if prior.level == .success || prior.code == .clientSessionStarted { break }
      if prior.says(entry) {
        remove(at: index)
        append(prior.repeated(prior.repeatCount + 1, from: prior.firstDate ?? prior.date, at: entry.date))
        return
      }
    }
    append(entry)
  }
}

/// A line of the diagnosis. The screen shows it in the app's language; a report keeps the English.
public indirect enum DiagnosisText: Sendable, Equatable {
  case healthy, healthyVia(ConnectionLogEntry.Path), noActionNeeded
  case beforeNetworkChange(DiagnosisText), beforeResume(DiagnosisText)
  case relayOnlyUnusable, relayOnlyNextStep
  case relayResumeRejected, repairPhone, relayCredentialRefusedNextStep
  case relayUnavailable, relayUnavailableRetry(delay: String), keepOpenRetryAuto
  case relayDialBeforeCell, relayHostOffline(code: Int), relayHostOfflineNextStep
  case relayCredentialRefused(code: Int), relayUnreachable(code: Int), relayUnreachableNextStep
  case relayDialClosedRetry(code: Int), relayDialClosedNextStep
  case suspendedDial, suspendedDialNextStep
  /// `relay` false: the connected host.
  case livenessTimeout(relay: Bool), livenessTimeoutNextStep
  case relaySessionFailed, relaySessionFailedNextStep
  case authRejected, authRejectedNextStep
  case tailscaleTimeout, directTimeout, relayRecoveryInProgress, checkNetworkAndDesktop
  case handshakeTimeout, handshakeTimeoutNextStep
  case relayPending, relayPendingNextStep
  case unknown, unknownNextStep

  public var english: String {
    switch self {
    case .healthy: "Connection is healthy."
    case .healthyVia(let path): "Connection is healthy via \(ConnectionDiagnosis.name(of: path))."
    case .noActionNeeded: "No action needed."
    case .beforeNetworkChange(let cause): "Before the last network change: \(cause.english)"
    case .beforeResume(let cause): "Before the app last resumed: \(cause.english)"
    case .relayOnlyUnusable: "Relay only is selected but no usable Relay credential remains."
    case .relayOnlyNextStep: "Retry with Reconnect or choose Automatic in Edit host to allow a direct connection."
    case .relayResumeRejected: "Relay rejected the saved resume credential."
    case .repairPhone: "Re-pair this phone."
    case .relayCredentialRefusedNextStep: "Connect once on the desktop's network to refresh Relay access, or re-pair."
    case .relayUnavailable: "Relay service was temporarily unavailable."
    case .relayUnavailableRetry(let delay): "Relay service was temporarily unavailable and asked Orca to retry in \(delay)."
    case .keepOpenRetryAuto: "Keep Orca open; recovery should retry automatically."
    case .relayDialBeforeCell: "The Relay dial failed before the cell answered."
    case .relayHostOffline(let code):
      "Relay answered, but the desktop is not connected to it (close code \(code), host offline)."
    case .relayHostOfflineNextStep: "Check the desktop is awake, Orca is running, and it is signed in to Orca Cloud."
    case .relayCredentialRefused(let code): "Relay refused this device’s relay credential (close code \(code))."
    case .relayUnreachable(let code): "The phone could not reach the Relay cell (transport close \(code))."
    case .relayUnreachableNextStep: "Check this phone’s network connection; Relay recovery retries automatically."
    case .relayDialClosedRetry(let code): "Relay closed the dial with code \(code); recovery will retry."
    case .relayDialClosedNextStep: "Keep Orca open while Relay recovery retries."
    case .suspendedDial: "Connection deadline delivery was delayed; the app may have been suspended."
    case .suspendedDialNextStep: "Orca is re-dialing to check the connection. Keep the app open while it retries."
    case .livenessTimeout(let relay): "\(relay ? "Relay" : "The connected host") stopped answering authenticated health checks."
    case .livenessTimeoutNextStep: "Orca closed the stale session and started recovery."
    case .relaySessionFailed: "The active Relay session closed unexpectedly."
    case .relaySessionFailedNextStep: "Orca started Relay recovery; the event history includes the cell close reason."
    case .authRejected: "The desktop rejected this device during authentication."
    case .authRejectedNextStep: "Confirm the device is still paired; pair it again if the rejection repeats."
    case .tailscaleTimeout: "The saved Tailscale endpoint did not answer before the connection timeout."
    case .directTimeout: "The saved direct endpoint did not answer before the connection timeout."
    case .relayRecoveryInProgress: "Relay recovery is in progress; keep Orca open while it retries."
    case .checkNetworkAndDesktop: "Check the local/VPN network and confirm the desktop is awake."
    case .handshakeTimeout: "The endpoint opened, but the encrypted Orca handshake did not finish."
    case .handshakeTimeoutNextStep: "Confirm the desktop is running a compatible Orca version and retry."
    case .relayPending: "Relay recovery is selected, but no more specific failure is recorded yet."
    case .relayPendingNextStep: "Keep this page open while the next recovery event is recorded."
    case .unknown: "No single failure cause can be determined from the recorded events."
    case .unknownNextStep: "Run diagnostics and copy the report again after the next connection attempt."
    }
  }
}

/// What the recorded events suggest (connection-diagnostics-analysis.ts).
public struct ConnectionDiagnosis: Sendable, Equatable {
  public var likelyCause: DiagnosisText
  public var nextStep: DiagnosisText
  /// The failure's event id when it is current and Orca Relay's to look into; nil otherwise.
  public var reportableIncidentId: String? = nil

  /// `pending` is the path being tried while nothing is connected.
  public static func diagnose(
    endpoint: String, state: ConnectionState, path: ConnectionLogEntry.Path?, pending: ConnectionLogEntry.Path? = nil,
    entries: [ConnectionLogEntry]
  ) -> ConnectionDiagnosis {
    if state == .relayUnavailable {
      return .init(likelyCause: .relayOnlyUnusable, nextStep: .relayOnlyNextStep)
    }
    if state == .connected {
      return .init(likelyCause: path.map(DiagnosisText.healthyVia) ?? .healthy, nextStep: .noActionNeeded)
    }
    let selected = selectFailure(entries)
    var diagnosis = diagnose(selected?.entry, endpoint: endpoint, path: path, pending: pending)
    // Evidence from before a resume or a network change can explain an unanswered host, but is no current incident.
    switch selected?.staleSince {
    case .networkChanged?: diagnosis.likelyCause = .beforeNetworkChange(diagnosis.likelyCause)
    case .appResumed?: diagnosis.likelyCause = .beforeResume(diagnosis.likelyCause)
    default: return diagnosis
    }
    diagnosis.reportableIncidentId = nil
    return diagnosis
  }

  private static func diagnose(
    _ failure: ConnectionLogEntry?, endpoint: String, path: ConnectionLogEntry.Path?, pending: ConnectionLogEntry.Path?
  ) -> ConnectionDiagnosis {
    guard let failure else {
      return pending == .relay
        ? .init(likelyCause: .relayPending, nextStep: .relayPendingNextStep)
        : .init(likelyCause: .unknown, nextStep: .unknownNextStep)
    }
    // A link-local host is never dialed directly, so only re-pairing can refresh its Relay access.
    let refused: DiagnosisText = HostEndpoint.isLinkLocal(endpoint) ? .repairPhone : .relayCredentialRefusedNextStep
    if let status = directorStatus(failure) {
      guard status == 503 else { return .init(likelyCause: .relayResumeRejected, nextStep: refused) }
      return .init(
        likelyCause: retryDelay(failure).map(DiagnosisText.relayUnavailableRetry) ?? .relayUnavailable, nextStep: .keepOpenRetryAuto)
    }
    switch failure.code {
    case .relayDialFailed:
      // Its close code says whether the desktop or this phone is the one missing.
      guard let code = failure.relayCloseCode else {
        return .init(likelyCause: .relayDialBeforeCell, nextStep: .relayUnreachableNextStep)
      }
      switch code {
      case RelayCloseCode.hostOffline.rawValue:
        return .init(likelyCause: .relayHostOffline(code: code), nextStep: .relayHostOfflineNextStep)
      case RelayCloseCode.badCredential.rawValue where failure.relayCredentialRejected:
        return .init(likelyCause: .relayCredentialRefused(code: code), nextStep: refused)
      case 1006: return .init(likelyCause: .relayUnreachable(code: code), nextStep: .relayUnreachableNextStep)
      default: return .init(likelyCause: .relayDialClosedRetry(code: code), nextStep: .relayDialClosedNextStep)
      }
    case .suspendedDial: return .init(likelyCause: .suspendedDial, nextStep: .suspendedDialNextStep)
    case .livenessTimeout:
      return .init(
        likelyCause: .livenessTimeout(relay: (failure.path ?? path) == .relay), nextStep: .livenessTimeoutNextStep,
        reportableIncidentId: failure.path == .relay ? failure.id : nil)
    case .relaySessionFailed:
      return .init(
        likelyCause: .relaySessionFailed, nextStep: .relaySessionFailedNextStep,
        reportableIncidentId: failure.path == .relay ? failure.id : nil)
    case .authenticationRejected: return .init(likelyCause: .authRejected, nextStep: .authRejectedNextStep)
    case .connectTimeout:
      return .init(
        likelyCause: HostEndpoint.isTailscale(endpoint) ? .tailscaleTimeout : .directTimeout,
        nextStep: pending == .relay ? .relayRecoveryInProgress : .checkNetworkAndDesktop)
    default: return .init(likelyCause: .handshakeTimeout, nextStep: .handshakeTimeoutNextStep)
    }
  }

  /// The newest failure of this session, from after the last resume or network change when there is one.
  private static func selectFailure(_ entries: [ConnectionLogEntry]) -> (entry: ConnectionLogEntry, staleSince: ConnectionLogEntry.Code?)? {
    let isStart = { (entry: ConnectionLogEntry) in
      [.clientSessionStarted, .directConnected, .relayConnected].contains(entry.code) || entry.message == "Authenticated"
    }
    let session = entries.suffix(from: (entries.lastIndex(where: isStart) ?? -1) + 1)
    guard let boundary = session.lastIndex(where: { [.appResumed, .networkChanged].contains($0.code) }) else {
      return newestFailure(session).map { ($0, nil) }
    }
    if let current = newestFailure(session.suffix(from: boundary + 1)) { return (current, nil) }
    return newestFailure(session.prefix(upTo: boundary)).map { ($0, session[boundary].code) }
  }

  /// Relay evidence names the desktop's state, so it outranks a direct timeout that may only mean another network.
  private static func newestFailure(_ entries: ArraySlice<ConnectionLogEntry>) -> ConnectionLogEntry? {
    let failures = entries.reversed().filter { $0.code.map(failureCodes.contains) ?? false }
    return failures.first { $0.path == .relay } ?? failures.first
  }

  private static func directorStatus(_ entry: ConnectionLogEntry) -> Int? {
    entry.detail?.firstMatch(of: #/relay director resolve failed \((401|503)\)/#).flatMap { Int($0.1) }
  }

  private static func retryDelay(_ entry: ConnectionLogEntry) -> String? {
    guard let ms = entry.detail?.firstMatch(of: #/retry-after=(\d+)ms/#).flatMap({ Double($0.1) }) else { return nil }
    return ms < 60_000 ? "\(Int((ms / 1000).rounded()))s" : "\(Int((ms / 60_000).rounded()))m"
  }

  private static let failureCodes: Set<ConnectionLogEntry.Code> = [
    .connectTimeout, .handshakeTimeout, .suspendedDial, .authenticationRejected, .livenessTimeout, .relayDialFailed,
    .relaySessionFailed,
  ]

  static func name(of path: ConnectionLogEntry.Path) -> String {
    switch path {
    case .relay: "Relay"
    case .tailscale: "Tailscale/direct"
    case .lan: "LAN/direct"
    }
  }
}

/// Working connections that failed (connection-recent-drops.ts). A failed dial is not one, and one failure's
/// several lines count once.
public struct ConnectionDrops: Sendable, Equatable {
  struct Drop: Sendable, Equatable {
    let date: Date
    let path: ConnectionLogEntry.Path
    let cause: String
  }

  let all: [Drop]
  /// Those of the last ten minutes.
  public let recent: Int
  /// Fewer than three in ten minutes is ordinary mobile use.
  public var isUnstable: Bool { recent >= 3 }

  public init(_ entries: [ConnectionLogEntry], now: Date = Date()) {
    var drops: [Drop] = []
    var live: ConnectionLogEntry.Path?
    for entry in entries {
      switch entry.code {
      case .relayConnected, .directConnected: live = entry.path
      case .clientSessionStarted: live = nil
      case .relaySessionFailed, .livenessTimeout, .socketClosed:
        guard let path = entry.path, path == live, let code = entry.code else { continue }
        drops.append(
          Drop(
            date: entry.firstDate ?? entry.date, path: path,
            cause: [code.rawValue, entry.relayCloseCode.map(String.init)].compactMap { $0 }.joined(separator: " ")))
        live = nil
      default: continue
      }
    }
    all = drops
    recent = drops.count { $0.date <= now && now.timeIntervalSince($0.date) <= 600 }
  }

  func lines(_ iso: ISO8601DateFormatter) -> [String] {
    ["Recent drops: \(recent) in the last 10 minutes, \(all.count) in this log (Relay: only while the app was open)"]
      + all.suffix(10).map { "- \(iso.string(from: $0.date)) \($0.path.rawValue) \($0.cause)" }
  }
}

/// The shareable report Copy report puts on the clipboard (connection-diagnostics-report.ts).
public enum ConnectionReport {
  /// What the report says about Relay access: versions and expiries only, never tokens.
  public enum RelayAccess {
    case notSetUp
    case credential(RelayCredentialBundle?)
  }

  public static func build(
    hostName: String, endpoint: String, state: ConnectionState, path: ConnectionLogEntry.Path?,
    pending: ConnectionLogEntry.Path? = nil, relay: RelayAccess = .notSetUp,
    lastConnectedAt: Date?, appVersion: String, platform: String, desktopAppVersion: String?,
    entries: [ConnectionLogEntry], appEntries: [ConnectionLogEntry] = [], now: Date = Date()
  ) -> String {
    let diagnosis = ConnectionDiagnosis.diagnose(endpoint: endpoint, state: state, path: path, pending: pending, entries: entries)
    let iso = formatter()
    var lines = header(appVersion: appVersion, platform: platform, now: now, iso: iso)
    let connected = state == .connected
    lines.append("Host Orca version: \(connected ? (desktopAppVersion ?? "unknown") : "unknown (not currently connected)")")
    lines.append("Host: \(ConnectionLogRedaction.redact(hostName))")
    let authority = URL(string: endpoint).flatMap { url in url.host.map { host in url.port.map { "\(host):\($0)" } ?? host } }
    lines.append("Endpoint: \(authority ?? "invalid endpoint")\(HostEndpoint.isTailscale(endpoint) ? " (Tailscale)" : "")")
    lines.append("State: \(state.diagnosticName) (reconnect attempts: \(state.reconnectAttempt))")
    if let path {
      lines.append("Path: active=\(path.rawValue)")
    } else if let pending {
      lines.append("Path: recovery=\(pending.rawValue)")
    }
    if case .credential(let bundle) = relay { lines.append(describe(bundle, now: now, iso: iso)) }
    if let lastConnectedAt {
      lines.append("Last connected: \(iso.string(from: lastConnectedAt)) (\(agoText(now.timeIntervalSince(lastConnectedAt))) ago)")
    } else {
      lines.append("Last connected: never this session")
    }
    let drops = ConnectionDrops(entries, now: now)
    lines += drops.lines(iso) + [""]
    if connected, drops.isUnstable {
      lines += [
        "Likely cause: Connected now, but the connection dropped \(drops.recent) times in the last 10 minutes.",
        "Next step: Share this report; the drops are listed above.",
      ]
    } else {
      lines += ["Likely cause: \(diagnosis.likelyCause.english)", "Next step: \(diagnosis.nextStep.english)"]
    }
    lines += [""] + history(merged(entries, appEntries), iso: iso)
    return lines.joined(separator: "\n")
  }

  /// With no desktop paired there is still the app's own log to share.
  public static func buildWithoutHosts(
    appVersion: String, platform: String, appEntries: [ConnectionLogEntry], now: Date = Date()
  ) -> String {
    let iso = formatter()
    return (header(appVersion: appVersion, platform: platform, now: now, iso: iso) + ["No paired hosts.", ""] + history(appEntries, iso: iso))
      .joined(separator: "\n")
  }

  private static func formatter() -> ISO8601DateFormatter {
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return iso
  }

  private static func header(appVersion: String, platform: String, now: Date, iso: ISO8601DateFormatter) -> [String] {
    [
      "Orca Mobile connection diagnostics", "Generated: \(iso.string(from: now))",
      "App: Orca Mobile \(appVersion) · \(platform)",
    ]
  }

  private static func merged(_ host: [ConnectionLogEntry], _ app: [ConnectionLogEntry]) -> [ConnectionLogEntry] {
    app.isEmpty ? host : (host + app).sorted { $0.date < $1.date }
  }

  private static func history(_ entries: [ConnectionLogEntry], iso: ISO8601DateFormatter) -> [String] {
    guard !entries.isEmpty else { return ["No connection events recorded."] }
    return ["Recent connection history (\(entries.count) events, oldest first):"]
      + entries.map { raw in
        let entry = raw.redacted()
        let evidence = [entry.code?.rawValue, entry.path?.rawValue].compactMap { $0 }.joined(separator: " · ")
        let repeats = entry.repeatCount > 1 ? " (×\(entry.repeatCount) since \(iso.string(from: entry.firstDate ?? entry.date)))" : ""
        return clamp(
          "\(iso.string(from: entry.date)) [\(entry.level.rawValue)]\(evidence.isEmpty ? "" : " [\(evidence)]") "
            + entry.message + repeats + (entry.detail.map { " — \($0)" } ?? ""))
      }
  }

  /// One runaway line must not push the rest out of a size-limited report.
  private static func clamp(_ line: String) -> String {
    let limit = 2 * 1024
    let marker = " … [truncated]"
    guard line.utf8.count > limit else { return line }
    var kept = 0
    let end = line.indices.first { index in
      kept += String(line[index]).utf8.count
      return kept > limit - marker.utf8.count
    }
    return line[..<(end ?? line.endIndex)] + marker
  }

  private static func describe(_ bundle: RelayCredentialBundle?, now: Date, iso: ISO8601DateFormatter) -> String {
    guard let bundle else { return "Relay credential: none" }
    func lease(_ credential: RelayCredential) -> String {
      let expiry = Date(timeIntervalSince1970: credential.expiresAt / 1000)
      return "v\(credential.version) \(expiry > now ? "expires" : "expired") \(iso.string(from: expiry))"
    }
    return "Relay credential: current \(lease(bundle.current)); "
      + (bundle.grace.map { "grace \(lease($0))" } ?? "no grace") + "; pending \(bundle.pending == nil ? "no" : "yes")"
  }

  private static func agoText(_ interval: TimeInterval) -> String {
    let seconds = max(0, Int(interval.rounded()))
    if seconds < 60 { return "\(seconds)s" }
    let minutes = seconds / 60
    if minutes < 60 { return "\(minutes)m \(seconds % 60)s" }
    return "\(minutes / 60)h \(minutes % 60)m"
  }
}

extension ConnectionState {
  /// The official ConnectionState spelling: `connecting`, `auth-failed` and so on.
  public var diagnosticName: String {
    switch self {
    case .disconnected: "disconnected"
    case .connecting: "connecting"
    case .handshaking: "handshaking"
    case .connected: "connected"
    case .reconnecting: "reconnecting"
    case .relayUnavailable: "relay-unavailable"
    case .authFailed: "auth-failed"
    }
  }

  public var reconnectAttempt: Int {
    if case .reconnecting(let attempt) = self { return attempt }
    return 0
  }
}
