import Foundation
import Observation

/// Orca's own version numbers, compared as semantic versions (app-lifecycle/identity/app-version.ts).
public struct AppVersion {
  let core: [Int]
  let prerelease: [String]

  init?(_ text: String) {
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    let bare = trimmed.hasPrefix("v") || trimmed.hasPrefix("V") ? String(trimmed.dropFirst()) : trimmed
    let release = bare.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)[0]
    let parts = release.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
    let core = parts[0].split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
    guard core.count == 3, !core.contains(nil) else { return nil }
    self.core = core.compactMap { $0 }
    prerelease = parts.count > 1 ? parts[1].split(separator: ".").map(String.init) : []
  }

  /// Whether `version` is a release past `installed`; unreadable versions never are.
  public static func isNewer(_ version: String, than installed: String) -> Bool {
    AppVersion(version) != nil && AppVersion(installed) != nil && !reached(installed, version)
  }

  /// Whether `current` is at or past `target`; unreadable versions never are.
  static func reached(_ current: String?, _ target: String?) -> Bool {
    guard let current = current.flatMap(AppVersion.init), let target = target.flatMap(AppVersion.init) else { return false }
    if current.core != target.core { return target.core.lexicographicallyPrecedes(current.core) }
    if current.prerelease.isEmpty || target.prerelease.isEmpty { return current.prerelease.isEmpty }
    for (left, right) in zip(current.prerelease, target.prerelease) where left != right {
      switch (Int(left), Int(right)) {
      case let (left?, right?): return left > right
      case (nil, .some): return true
      case (.some, nil): return false
      case (nil, nil): return left > right
      }
    }
    return current.prerelease.count >= target.prerelease.count
  }
}

/// Where a desktop's updater stands (`updater.getStatus`, `.check`, `.download`).
public struct OrcaUpdaterSnapshot: Sendable, Equatable {
  public enum State: Sendable, Equatable {
    /// Also any state this app doesn't know.
    case idle
    case checking
    /// `delayed`: a release exists that the desktop's policy holds back.
    case notAvailable(delayed: Bool)
    case available(version: String)
    case downloading(version: String, percent: Double)
    case downloaded(version: String)
    case failed(message: String, code: String?, reason: String?)
  }

  public var appVersion: String
  public var runtimeId: String
  public var support: HostUpdateSupport?
  public var state: State
  var pinnedVersion: String?
  var takesPinnedVersion: Bool

  init(_ json: JSONValue) throws {
    guard let appVersion = json["appVersion"]?.stringValue, let runtimeId = json["runtimeId"]?.stringValue,
      let kind = json["status"]?["state"]?.stringValue
    else { throw OrcaUpdateFailure.statusUnavailable }
    self.appVersion = appVersion
    self.runtimeId = runtimeId
    support = HostUpdateSupport(json["support"])
    pinnedVersion = json["pinnedVersion"]?.stringValue
    takesPinnedVersion = json["pinnedVersionSupported"]?.boolValue == true
    let status = json["status"]
    let version = status?["version"]?.stringValue
    switch (kind, version) {
    case ("checking", _): state = .checking
    case ("not-available", _): state = .notAvailable(delayed: status?["delayedUpdate"]?["version"] != nil)
    case ("available", let version?): state = .available(version: version)
    case ("downloading", let version?): state = .downloading(version: version, percent: status?["percent"]?.doubleValue ?? 0)
    case ("downloaded", let version?): state = .downloaded(version: version)
    case ("error", _):
      state = .failed(
        message: status?["message"]?.stringValue ?? "", code: status?["messageCode"]?.stringValue,
        reason: status?["messageParams"]?["reason"]?.stringValue)
    default: state = .idle
    }
  }

  /// The version offered, on its way down, or ready to restart into.
  public var offeredVersion: String? {
    switch state {
    case .available(let version), .downloading(let version, _), .downloaded(let version): version
    default: nil
    }
  }
}

public enum OrcaUpdateFailure: Error, Sendable, Equatable {
  case policyBlocked
  case serverPolicyBlocked
  case manualRequired
  case versionMismatch
  /// Orca restarted since this phone last looked; what it knew may be wrong now.
  case runtimeChanged
  case gone
  case statusUnavailable
  case downloadInterrupted
  case updaterTimeout
  /// The desktop restarted for the update and has not come back.
  case notBack
  case offline
  /// The desktop's own words; `code` names the ones the app can translate.
  case host(message: String, code: String?, reason: String?)

  init(_ error: Error) {
    switch error {
    case let error as OrcaUpdateFailure: self = error
    case is ConnectionError, is RelayError, is CancellationError: self = .offline
    case let error as RPCError: self = Self.named(error.message) ?? .host(message: error.message, code: nil, reason: nil)
    default: self = .host(message: error.localizedDescription, code: nil, reason: nil)
    }
  }

  private static func named(_ message: String) -> OrcaUpdateFailure? {
    switch message {
    case "remote_update_manual_required": .manualRequired
    case "remote_update_policy_blocked": .policyBlocked
    case "remote_update_server_policy_blocked": .serverPolicyBlocked
    case "remote_update_version_mismatch": .versionMismatch
    case "remote_update_runtime_changed": .runtimeChanged
    case "remote_update_not_available", "remote_update_status_unavailable", "remote_update_requested_version_unavailable": .gone
    case "remote_update_download_incomplete", "remote_update_not_downloaded": .downloadInterrupted
    case "remote_update_updater_timeout": .updaterTimeout
    default: nil
    }
  }
}

/// What restarting the desktop for an update would stop.
public struct OrcaRestartImpact: Sendable, Equatable {
  public struct Chat: Sendable, Equatable {
    public var sessionId: String
    public var agent: String?
    public var title: String?
  }

  public struct SSHTerminal: Sendable, Equatable {
    public var targetId: String
    public var label: String?
  }

  public var chats: [Chat]
  public var terminalCount: Int
  public var sshTerminals: [SSHTerminal]

  init(_ json: JSONValue) throws {
    guard let chats = json["chats"]?.arrayValue, let terminals = json["terminalPtyIds"]?.arrayValue else {
      throw OrcaUpdateFailure.statusUnavailable
    }
    self.chats = chats.compactMap { row in
      row["sessionId"]?.stringValue.map { Chat(sessionId: $0, agent: row["agent"]?.stringValue, title: row["title"]?.stringValue) }
    }
    terminalCount = terminals.count
    sshTerminals = (json["plainSshTerminals"]?.arrayValue ?? []).compactMap { row in
      row["targetId"]?.stringValue.map { SSHTerminal(targetId: $0, label: row["label"]?.stringValue) }
    }
  }

  public var isEmpty: Bool { chats.isEmpty && terminalCount == 0 && sshTerminals.isEmpty }

  /// Whether everything `next` would stop is already on this list.
  func covers(_ next: OrcaRestartImpact) -> Bool {
    Set(next.chats.map(\.sessionId)).isSubset(of: chats.map(\.sessionId))
      && Set(next.sshTerminals.map(\.targetId)).isSubset(of: sshTerminals.map(\.targetId))
      && next.terminalCount <= terminalCount
  }
}

/// One Orca's update as the phone follows it: a desktop's, or a server's behind it. It lives with the pairing, so closing the sheet never stops it.
@MainActor
@Observable
public final class HostOrcaUpdate {
  public enum Phase: Sendable, Equatable {
    case checking
    case downloading(percent: Double)
    /// Ready; only the user's word restarts the desktop.
    case downloaded
    case restarting
    case updated(version: String)
    /// The desktop got there without this phone.
    case current(version: String)
    case failed(OrcaUpdateFailure)
  }

  public enum Impact: Sendable, Equatable {
    case loading
    case ready(OrcaRestartImpact)
    /// The desktop didn't say, which must not read as "nothing stops".
    case unknown
  }

  struct Timing {
    var operation = Duration.seconds(600)
    var reconnect = Duration.seconds(180)
    var poll = Duration.seconds(1)
  }

  private struct Install {
    let runtimeId: String
    let targetVersion: String
  }

  public private(set) var snapshot: OrcaUpdaterSnapshot?
  public private(set) var phase: Phase?
  public private(set) var targetVersion: String?
  public private(set) var impact: Impact?
  public private(set) var isBusy = false

  @ObservationIgnored private let connection: HostLink
  @ObservationIgnored private let timing: Timing
  /// The process this update was started against; another one means the desktop restarted meanwhile.
  @ObservationIgnored private var runtimeId: String?
  @ObservationIgnored private var install: Install?

  init(connection: HostLink, timing: Timing = Timing()) {
    self.connection = connection
    self.timing = timing
  }

  /// The version to offer: one this phone is still bringing in, else what the updater has.
  public func dueVersion(installed: String?) -> String? {
    let latest: String?
    switch phase {
    case .updated, .current, nil: latest = snapshot?.offeredVersion
    case .failed: latest = AppVersion.reached(installed, targetVersion) ? snapshot?.offeredVersion : targetVersion ?? snapshot?.offeredVersion
    default: latest = targetVersion ?? snapshot?.offeredVersion
    }
    return latest == installed ? nil : latest
  }

  /// Reads where the updater stands. It never starts a check, which would show on the desktop's own screen.
  @discardableResult
  public func read() async -> Bool {
    guard let next = try? await status() else { return false }
    if snapshot != next { snapshot = next }
    return true
  }

  /// Opens the update: straight to the confirm when it is already downloaded.
  public func prepare(installed: String?) async {
    if case .failed = phase, AppVersion.reached(installed, targetVersion) { clear() }
    if phase == .downloaded {
      await readImpact()
    } else if phase == nil, case .downloaded = snapshot?.state {
      await download()
    }
  }

  /// Forgets an update that ended well, once it has been shown.
  public func settle() {
    switch phase {
    case .updated, .current: clear()
    default: break
    }
  }

  private func clear() {
    guard !isBusy else { return }
    phase = nil
    impact = nil
    install = nil
    targetVersion = nil
    runtimeId = nil
  }

  // MARK: Download

  public func download() async {
    await stage {
      self.install = nil
      let fresh = try await self.status()
      self.snapshot = fresh
      if self.runtimeId == nil || self.targetVersion == nil {
        self.runtimeId = fresh.runtimeId
        self.targetVersion = fresh.offeredVersion
      }
      try self.fence(fresh)
      try await self.bringDown(from: fresh)
    }
  }

  /// After a restart made what the phone knew stale: checks the running Orca again and offers what it finds.
  public func recheck() async {
    await stage {
      let prerelease = self.targetVersion.flatMap(AppVersion.init).map { !$0.prerelease.isEmpty } ?? false
      self.install = nil
      self.runtimeId = nil
      self.targetVersion = nil
      self.phase = .checking
      let found = try await self.check(prerelease: prerelease, tag: nil)
      self.runtimeId = found.runtimeId
      self.targetVersion = found.offeredVersion
      switch found.state {
      case .available(let version) where version != found.appVersion:
        self.phase = nil
      case .downloading, .downloaded:
        try await self.bringDown(from: found)
      case .notAvailable(delayed: true):
        throw OrcaUpdateFailure.policyBlocked
      default:
        self.phase = .current(version: found.appVersion)
      }
    }
  }

  private func bringDown(from start: OrcaUpdaterSnapshot) async throws {
    var from = start
    if from.offeredVersion == nil {
      phase = .checking
      let target = targetVersion.flatMap(AppVersion.init)
      from = try await check(
        prerelease: target.map { !$0.prerelease.isEmpty } ?? false,
        tag: from.takesPinnedVersion && target != nil ? targetVersion.map { $0.hasPrefix("v") ? $0 : "v" + $0 } : nil)
      if case .notAvailable(let delayed) = from.state {
        guard targetVersion == nil || AppVersion.reached(from.appVersion, targetVersion) else {
          throw delayed ? OrcaUpdateFailure.policyBlocked : .gone
        }
        phase = .current(version: from.appVersion)
        return
      }
      if let pinned = from.pinnedVersion, let offered = from.offeredVersion, pinned != offered {
        throw OrcaUpdateFailure.versionMismatch
      }
    }
    guard let version = from.offeredVersion else { throw OrcaUpdateFailure.gone }
    targetVersion = version
    if case .downloaded = from.state {
      phase = .downloaded
      return
    }
    var percent = 0.0
    if case .downloading(_, let already) = from.state { percent = already }
    phase = .downloading(percent: percent)
    if case .available = from.state {
      try fence(try OrcaUpdaterSnapshot(try await connection.request("updater.download", nil)))
    }
    let done = try await poll(until: {
      if case .downloading(_, let percent) = $0.state { self.phase = .downloading(percent: percent) }
      if case .downloaded = $0.state { return true }
      return false
    })
    guard done.offeredVersion == version else { throw OrcaUpdateFailure.versionMismatch }
    phase = .downloaded
  }

  private func check(prerelease: Bool, tag: String?) async throws -> OrcaUpdaterSnapshot {
    var params: [String: JSONValue] = ["includePrerelease": .bool(prerelease)]
    if let tag { params["targetTag"] = .string(tag) }
    var found = try OrcaUpdaterSnapshot(try await connection.request("updater.check", .object(params)))
    try fence(found)
    try Self.refuse(found)
    if case .checking = found.state {
      let pinned = found.pinnedVersion
      found = try await poll(until: { $0.state != .checking })
      found.pinnedVersion = pinned
    }
    snapshot = found
    return found
  }

  private func poll(until accept: (OrcaUpdaterSnapshot) -> Bool) async throws -> OrcaUpdaterSnapshot {
    let deadline = ContinuousClock.now + timing.operation
    while ContinuousClock.now < deadline {
      let next = try await status()
      try fence(next)
      try Self.refuse(next)
      if accept(next) {
        snapshot = next
        return next
      }
      try await Task.sleep(for: timing.poll)
    }
    throw OrcaUpdateFailure.updaterTimeout
  }

  // MARK: Restart

  /// Reads again what a restart would stop, for the confirm.
  public func readImpact() async {
    impact = .loading
    impact = await currentImpact()
  }

  private func currentImpact() async -> Impact {
    guard let reply = try? await connection.request("updater.restartImpact", nil, timeout: .seconds(15)),
      let impact = try? OrcaRestartImpact(reply)
    else { return .unknown }
    return .ready(impact)
  }

  /// Restarts the desktop onto the update, only after the confirm; or waits again for a restart already asked for.
  public func restart() async {
    guard phase == .downloaded || install != nil else { return }
    await stage {
      if self.install == nil {
        let accepted = self.impact
        let now = await self.currentImpact()
        self.impact = now
        // Anything that would now stop and wasn't on the list the user accepted is shown first.
        guard Self.accepts(accepted, now) else { return }
        try self.fence(try await self.status())
        let params: JSONValue = self.targetVersion.map { ["expectedVersion": .string($0)] } ?? [:]
        let reply = try await self.connection.request("updater.install", params)
        guard let runtimeId = reply["runtimeId"]?.stringValue, let target = reply["targetVersion"]?.stringValue else {
          throw OrcaUpdateFailure.statusUnavailable
        }
        self.targetVersion = target
        self.install = Install(runtimeId: runtimeId, targetVersion: target)
      }
      self.phase = .restarting
      let replacement = try await self.awaitReplacement(self.install!)
      self.snapshot = replacement
      self.phase = .updated(version: replacement.appVersion)
    }
  }

  public enum QuietResult: Sendable, Equatable {
    case updated(version: String)
    /// Nothing newer is offered any more.
    case current
    /// A restart would stop something, or the desktop didn't say.
    case busy
    case failed
  }

  /// The whole update with nobody watching: it restarts the desktop only when nothing there would stop.
  public func updateQuietly() async -> QuietResult {
    guard !isBusy, await read() else { return .failed }
    if case .failed = phase { clear() }
    guard dueVersion(installed: snapshot?.appVersion) != nil else { return .current }
    if phase == .downloaded { await readImpact() } else { await download() }
    if phase == .downloaded {
      guard case .ready(let stops) = impact, stops.isEmpty else { return .busy }
      await restart()
    }
    switch phase {
    case .updated(let version): return .updated(version: version)
    case .current: return .current
    case .downloaded: return .busy
    // Still installing, as far as anyone knows: that stays on show.
    case .failed(.notBack): return .failed
    default:
      clear()
      return .failed
    }
  }

  private static func accepts(_ shown: Impact?, _ now: Impact) -> Bool {
    switch (shown, now) {
    case (.unknown, _): true
    case (.ready(let shown), .ready(let now)): shown.covers(now)
    default: false
    }
  }

  private func awaitReplacement(_ install: Install) async throws -> OrcaUpdaterSnapshot {
    let deadline = ContinuousClock.now + timing.reconnect
    var probed = false
    while ContinuousClock.now < deadline {
      // The new process may be up long before the next backoff dial.
      if await connection.state != .connected { await connection.base.nudge() }
      if let next = try? await status(timeout: .seconds(10)) {
        if next.runtimeId != install.runtimeId, AppVersion.reached(next.appVersion, install.targetVersion) { return next }
        // The install call returns before the installer runs, so an error on the first look belongs to an earlier try.
        if probed || next.runtimeId != install.runtimeId { try Self.refuse(next) }
        probed = true
      }
      try await Task.sleep(for: timing.poll)
    }
    // A locked phone reaches the deadline without having looked.
    if let last = try? await status(timeout: .seconds(10)), last.runtimeId != install.runtimeId,
      AppVersion.reached(last.appVersion, install.targetVersion)
    {
      return last
    }
    throw OrcaUpdateFailure.notBack
  }

  // MARK: Plumbing

  private func stage(_ work: @MainActor () async throws -> Void) async {
    guard !isBusy else { return }
    isBusy = true
    do {
      try await work()
    } catch {
      phase = .failed(OrcaUpdateFailure(error))
    }
    isBusy = false
    if phase == .downloaded, impact == nil || impact == .loading { await readImpact() }
  }

  private func status(timeout: Duration = .seconds(15)) async throws -> OrcaUpdaterSnapshot {
    try OrcaUpdaterSnapshot(try await connection.request("updater.getStatus", nil, timeout: timeout))
  }

  private func fence(_ snapshot: OrcaUpdaterSnapshot) throws {
    if let runtimeId, runtimeId != snapshot.runtimeId { throw OrcaUpdateFailure.runtimeChanged }
  }

  private static func refuse(_ snapshot: OrcaUpdaterSnapshot) throws {
    if case .failed(let message, let code, let reason) = snapshot.state {
      throw OrcaUpdateFailure.host(message: message, code: code, reason: reason)
    }
  }
}

// MARK: - Agent CLIs

/// The user's own agent CLI on a desktop, with a newer release out (`agentCliUpdate.check`).
public struct AgentCLIUpdate: Sendable, Equatable {
  public enum Manual: Sendable, Equatable {
    case command(String)
    case page(URL)
    case message(String)
  }

  public var agent: String
  public var installedVersion: String
  public var latestVersion: String
  public var command: String
  public var message: String?
  /// The desktop can run this update itself.
  public var isRunnable: Bool
  /// Models the newer release brings.
  public var models: [String]

  init?(_ json: JSONValue) {
    guard let agent = json["agent"]?.stringValue, let installed = json["installedVersion"]?.stringValue,
      let latest = json["latestVersion"]?.stringValue, let command = json["command"]?.stringValue,
      let runnable = json["runnable"]?.boolValue
    else { return nil }
    self.agent = agent
    installedVersion = installed
    latestVersion = latest
    self.command = command
    message = json["message"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    isRunnable = runnable
    models = (json["models"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }
  }

  /// What the user does by hand when the desktop can't run it.
  public var manual: Manual? {
    if isRunnable { return nil }
    if let message { return .message(message) }
    if command.lowercased().hasPrefix("http"), let url = URL(string: command), url.host != nil { return .page(url) }
    return .command(command)
  }
}

/// A desktop's agent CLI updates, and the ones this phone runs there. A run outlives the page that started it.
@MainActor
@Observable
public final class HostAgentCLIUpdates {
  /// Every agent this app can name, in the order the list shows them.
  public static let products: [(agent: String, name: String)] = [
    ("claude", "Claude Code"), ("codex", "Codex CLI"), ("grok", "Grok Build"), ("opencode", "OpenCode"),
    ("opencode2", "OpenCode 2"), ("omp", "OMP"), ("copilot", "GitHub Copilot CLI"), ("kimi", "Kimi Code"),
    ("cursor", "Cursor CLI"), ("hermes", "Hermes Agent"), ("goose", "Goose CLI"), ("aug", "Auggie"), ("kilo", "Kilo CLI"),
    ("mimo-code", "MiMo Code"), ("qwen-code", "Qwen Code"), ("devin", "Devin CLI"), ("codebuddy", "CodeBuddy Code"),
    ("antigravity", "Antigravity CLI"), ("dsh", "DeepSeek Harness"),
  ]

  public enum Run: Sendable, Equatable {
    /// Waiting for one of the few updates a desktop runs at once.
    case queued
    case running
    /// `output` is nil when the desktop never answered; `target` is the release it tried to reach, when it said.
    case failed(output: String?, command: String?, target: String? = nil)
  }

  public struct Row: Sendable, Equatable {
    public var agent: String
    public var name: String
    public var update: AgentCLIUpdate?
    public var run: Run?
    /// Updated on this visit, to this version.
    public var updatedTo: String?

    public var canStart: Bool { update?.isRunnable == true && run != .queued && run != .running }
  }

  public private(set) var updates: [AgentCLIUpdate] = []
  public private(set) var runs: [String: Run] = [:]
  private var done: [String: String] = [:]

  @ObservationIgnored private let connection: OrcaConnection
  @ObservationIgnored private var checkedAt: ContinuousClock.Instant?
  @ObservationIgnored private var check: Task<Void, Never>?
  @ObservationIgnored private var active = 0
  @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []
  private static let atOnce = 3

  init(connection: OrcaConnection) {
    self.connection = connection
  }

  public var rows: [Row] {
    Self.products.compactMap { product in
      let update = updates.first { $0.agent == product.agent }
      let run = offered(runs[product.agent], update)
      let updatedTo = update == nil && run == nil ? done[product.agent] : nil
      guard update != nil || run != nil || updatedTo != nil else { return nil }
      return Row(agent: product.agent, name: product.name, update: update, run: run, updatedTo: updatedTo)
    }
  }

  /// A failure to reach an older release says nothing about the one offered now.
  private func offered(_ run: Run?, _ update: AgentCLIUpdate?) -> Run? {
    guard case .failed(_, _, let target?) = run, let latest = update?.latestVersion, AppVersion.reached(latest, target),
      !AppVersion.reached(target, latest)
    else { return run }
    return nil
  }

  /// Updated rows leave the list the next time the page opens.
  public func forgetDone() {
    done.removeAll()
  }

  /// Asks which CLIs are behind; an answer from the last seconds is reused unless `force`.
  public func read(force: Bool = false) async {
    if let check {
      await check.value
      if !force { return }
    }
    if !force, let checkedAt, ContinuousClock.now - checkedAt < .seconds(10) { return }
    let task = Task {
      guard
        let reply = try? await connection.request(
          "agentCliUpdate.check", ["agents": .array(Self.products.map { .string($0.agent) })], timeout: .seconds(120))
      else { return }
      checkedAt = .now
      take(reply)
    }
    check = task
    await task.value
    if check == task { check = nil }
  }

  func take(_ reply: JSONValue) {
    let found = (reply["updates"]?.arrayValue ?? []).compactMap(AgentCLIUpdate.init)
    // One updated a moment ago can still be listed by a check that began before it finished.
    updates = found.filter { done[$0.agent] == nil || done[$0.agent] != $0.latestVersion }
    for update in updates { done[update.agent] = nil }
    // A CLI at its latest release settles a failure, or a run whose answer was lost.
    for agent in (reply["current"]?.arrayValue ?? []).compactMap(\.stringValue) {
      if case .failed = runs[agent] { runs[agent] = nil }
    }
  }

  /// Runs one update on the desktop. True when it failed.
  @discardableResult
  public func run(_ agent: String) async -> Bool {
    guard runs[agent] != .queued, runs[agent] != .running else { return false }
    let target = updates.first { $0.agent == agent }?.latestVersion ?? ""
    runs[agent] = .queued
    if active >= Self.atOnce {
      await withCheckedContinuation { waiting.append($0) }
    } else {
      active += 1
    }
    runs[agent] = .running
    defer {
      if waiting.isEmpty { active -= 1 } else { waiting.removeFirst().resume() }
    }
    do {
      let reply = try await connection.request("agentCliUpdate.run", ["agent": .string(agent)], timeout: .seconds(32 * 60))
      if reply["ok"]?.boolValue == true {
        runs[agent] = nil
        updates.removeAll { $0.agent == agent }
        done[agent] = target
        return false
      }
      runs[agent] = .failed(
        output: reply["output"]?.stringValue ?? "", command: reply["command"]?.stringValue,
        target: reply["latestVersion"]?.stringValue)
    } catch let error as RPCError {
      runs[agent] = .failed(output: error.message, command: nil)
    } catch {
      // The update may well go on there; its finish event or the next check settles the row.
      runs[agent] = .failed(output: nil, command: nil)
      await read(force: true)
      return runs[agent] != nil
    }
    return true
  }

  /// `agentCliUpdateFinished`: someone's update ended there, this phone's lost one included.
  func finished(_ agent: String) {
    guard checkedAt != nil, runs[agent] != .running else { return }
    Task { await read(force: true) }
  }
}

extension HostStatus {
  /// The phone can download and install this desktop's Orca update itself.
  public var takesOrcaUpdateFromPhone: Bool {
    supports(HostCapability.updaterFromPhone) && supports(HostCapability.updaterRemoteControl) && updateSupport?.automatic == true
  }
}
