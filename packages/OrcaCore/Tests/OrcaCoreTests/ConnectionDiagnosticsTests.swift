import Foundation
import Testing

@testable import OrcaCore

@Suite struct ConnectionDiagnosticsTests {
  static let lan = "ws://192.168.1.10:6768"

  static func entry(
    _ id: Int, at seconds: TimeInterval = 0, _ code: ConnectionLogEntry.Code?, level: ConnectionLogEntry.Level = .warn,
    path: ConnectionLogEntry.Path? = nil, close: Int? = nil, detail: String? = nil, refused: Bool = false
  ) -> ConnectionLogEntry {
    ConnectionLogEntry(
      id: "e\(id)", date: Date(timeIntervalSince1970: seconds), level: level, message: code?.rawValue ?? "m", detail: detail, code: code,
      path: path, relayCloseCode: close, relayCredentialRejected: refused)
  }

  static func diagnose(_ entries: [ConnectionLogEntry], endpoint: String = lan, pending: ConnectionLogEntry.Path? = nil)
    -> ConnectionDiagnosis
  {
    ConnectionDiagnosis.diagnose(endpoint: endpoint, state: .reconnecting(attempt: 1), path: nil, pending: pending, entries: entries)
  }

  @Test func evidenceFromBeforeANetworkChangeIsNotACurrentIncident() {
    let failure = Self.entry(1, .livenessTimeout, path: .relay)
    #expect(Self.diagnose([failure]).reportableIncidentId == "e1")
    let stale = Self.diagnose([failure, Self.entry(2, .networkChanged)])
    #expect(stale.likelyCause == .beforeNetworkChange(.livenessTimeout(relay: true)))
    #expect(stale.reportableIncidentId == nil)
    // A failure after the change is the one to read.
    let current = Self.diagnose([failure, Self.entry(2, .appResumed), Self.entry(3, .connectTimeout, path: .lan)])
    #expect(current.likelyCause == .directTimeout)
    // A connection in between ends the older evidence.
    #expect(Self.diagnose([failure, Self.entry(2, .directConnected), Self.entry(3, .appResumed)]).likelyCause == .unknown)
  }

  @Test func readsWhatTheDirectorAndTheCellSaid() {
    let refused = Self.entry(1, .relayDialFailed, path: .relay, detail: "relay director resolve failed (401)")
    #expect(Self.diagnose([refused]).nextStep == .relayCredentialRefusedNextStep)
    #expect(Self.diagnose([refused], endpoint: "ws://169.254.1.2:6768").nextStep == .repairPhone)
    let busy = Self.entry(1, .relayDialFailed, path: .relay, detail: "relay director resolve failed (503); retry-after=90000ms")
    #expect(Self.diagnose([busy]).likelyCause == .relayUnavailableRetry(delay: "2m"))
    // 4401 says something about the credential only inside the relay's own hello.
    #expect(Self.diagnose([Self.entry(1, .relayDialFailed, path: .relay, close: 4401)]).likelyCause == .relayDialClosedRetry(code: 4401))
    #expect(
      Self.diagnose([Self.entry(1, .relayDialFailed, path: .relay, close: 4401, refused: true)]).likelyCause
        == .relayCredentialRefused(code: 4401))
    #expect(Self.diagnose([], pending: .relay).likelyCause == .relayPending)
    #expect(Self.diagnose([Self.entry(1, .connectTimeout, path: .lan)], pending: .relay).nextStep == .relayRecoveryInProgress)
  }

  @Test func foldsARetryLoopWithinOneEpisode() {
    var log: [ConnectionLogEntry] = []
    for index in 0..<3 {
      log.fold(Self.entry(index * 2, at: Double(index), .connectTimeout, path: .lan))
      log.fold(Self.entry(index * 2 + 1, at: Double(index), .retryScheduled, level: .info))
    }
    #expect(log.map(\.repeatCount) == [3, 3])
    #expect(log[0].firstDate == Date(timeIntervalSince1970: 0) && log[0].date == Date(timeIntervalSince1970: 2))
    log.fold(Self.entry(10, at: 3, .directConnected, level: .success, path: .lan))
    log.fold(Self.entry(11, at: 4, .connectTimeout, path: .lan))
    #expect(log.count == 4)
    #expect(ConnectionLogEntry(stored: log[0].stored) == log[0])
  }

  @Test func countsAFailureOnceAndOnlyOnTheLivePath() {
    let entries = [
      Self.entry(1, at: 0, .relayConnected, path: .relay), Self.entry(2, at: 10, .connectTimeout, path: .lan),
      Self.entry(3, at: 20, .livenessTimeout, path: .relay), Self.entry(4, at: 20, .relaySessionFailed, path: .relay, close: 1006),
      Self.entry(5, at: 700, .directConnected, path: .lan), Self.entry(6, at: 710, .socketClosed, path: .lan),
    ]
    let drops = ConnectionDrops(entries, now: Date(timeIntervalSince1970: 720))
    #expect(drops.all.map(\.cause) == ["liveness-timeout", "socket-closed"])
    #expect(drops.recent == 1 && !drops.isUnstable)
  }

  @Test func reportNamesRelayAccessAndDropsWithoutSecrets() {
    let now = Date(timeIntervalSince1970: 1000)
    var entries: [ConnectionLogEntry] = []
    for index in 0..<3 {
      entries.append(Self.entry(index * 2, at: 900 + Double(index), .directConnected, level: .success, path: .lan))
      entries.append(Self.entry(index * 2 + 1, at: 900 + Double(index), .socketClosed, path: .lan, detail: String(repeating: "é", count: 3000)))
    }
    let bundle = RelayCredentialBundle(current: RelayCredential(token: "secret-token", hash: "secret-hash", version: 4, expiresAt: 2_000_000))
    let report = ConnectionReport.build(
      hostName: "mac", endpoint: Self.lan, state: .connected, path: .lan, relay: .credential(bundle), lastConnectedAt: nil,
      appVersion: "1.0", platform: "ios", desktopAppVersion: nil, entries: entries, now: now)
    #expect(report.contains("Relay credential: current v4 expires 1970-01-01T00:33:20.000Z; no grace; pending no"))
    #expect(report.contains("dropped 3 times in the last 10 minutes"))
    #expect(!report.contains("secret"))
    #expect(report.components(separatedBy: "\n").allSatisfy { $0.utf8.count <= 2048 })
    #expect(report.contains(" … [truncated]"))
  }

  @Test func crashStackNamesTheCrashedThreadFirst() {
    let json = #"""
      {"callStacks":[
        {"threadAttributed":false,"callStackRootFrames":[{"binaryName":"libdyld","offsetIntoBinaryTextSegment":1}]},
        {"threadAttributed":true,"callStackRootFrames":[{"binaryName":"Orca","binaryUUID":"U-1","offsetIntoBinaryTextSegment":42,
          "subFrames":[{"binaryName":"UIKitCore","offsetIntoBinaryTextSegment":7}]}]}
      ],"callStackPerThread":true}
      """#
    #expect(
      CrashStack.text(Data(json.utf8)) == "Crashed thread:\n0  Orca U-1 +42\n1  UIKitCore +7\n\nThread 1:\n0  libdyld +1")
    #expect(CrashStack.text(Data("{}".utf8)).isEmpty)
  }
}
