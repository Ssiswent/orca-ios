import Foundation

/// Where a sign-in running on the desktop stands (host-account-sign-in-types.ts).
public struct AccountSignInStatus: Sendable, Equatable {
  public enum Phase: String, Sendable {
    case starting, waiting, verifying, signedIn, failed, cancelled

    var isSettled: Bool { self == .signedIn || self == .failed || self == .cancelled }
  }

  public struct Prompt: Sendable, Equatable {
    public var url: URL
    /// Codex: the code to type into the page.
    public var userCode: String?
    /// Claude: the page ends with a code that has to come back here.
    public var needsCode: Bool
  }

  public var flowId: String
  var revision: Int
  public var phase: Phase
  public var prompt: Prompt?
  var error: String?
  var errorCode: String?
  /// The accounts the desktop has saved, once signed in.
  public var accounts: [AgentAccount]

  init(_ json: JSONValue, provider: String) throws {
    guard let flowId = json["flowId"]?.stringValue, !flowId.isEmpty, let revision = json["revision"]?.intValue,
      let phase = json["phase"]?.stringValue.flatMap(Phase.init)
    else { throw RPCError.incompatibleReply(method: "accounts.hostSignIn") }
    self.flowId = flowId
    self.revision = revision
    self.phase = phase
    if let prompt = json["prompt"], let url = prompt["url"]?.stringValue.flatMap(URL.init), Self.isSignInPage(url, provider: provider) {
      self.prompt = Prompt(url: url, userCode: prompt["userCode"]?.stringValue, needsCode: prompt["needsCode"]?.boolValue ?? false)
    }
    error = json["error"]?.stringValue
    errorCode = json["errorCode"]?.stringValue
    accounts = (json[provider]?["accounts"]?.arrayValue ?? []).compactMap(AgentAccount.init)
  }

  /// The desktop names the page and the phone opens it, so only the provider's own pages count.
  static func isSignInPage(_ url: URL, provider: String) -> Bool {
    let hosts = provider == "claude" ? ["claude.com", "claude.ai"] : ["auth.openai.com"]
    return url.scheme?.lowercased() == "https" && url.host().map { hosts.contains($0.lowercased()) } == true
  }
}

public enum AccountSignInError: Error, Sendable, Equatable {
  case cancelled
  /// The desktop dropped the flow after hearing nothing for a while.
  case ownerSilent
  /// Another account change on the desktop stopped it.
  case superseded
  /// Its login command never showed a page.
  case noPrompt
  /// The login's own words, if it had any.
  case failed(String?)

  init(_ status: AccountSignInStatus) {
    self =
      switch status.errorCode {
      case "ownerSilent": .ownerSilent
      case "superseded": .superseded
      case "noPrompt": .noPrompt
      default: .failed(status.error)
      }
  }
}

/// The four calls a sign-in is made of.
public struct AccountSignInTransport: Sendable {
  var start: @Sendable () async throws -> AccountSignInStatus
  var wait: @Sendable (_ flowId: String, _ after: Int, _ timeout: Duration) async throws -> AccountSignInStatus
  var submitCode: @Sendable (_ flowId: String, _ code: String) async throws -> AccountSignInStatus
  var cancel: @Sendable (_ flowId: String) async throws -> AccountSignInStatus

  public init(api: HostAPI, provider: String, accountId: String?) {
    let connection = api.connection
    @Sendable func call(_ method: String, _ params: JSONValue, _ timeout: Duration = .seconds(20)) async throws -> AccountSignInStatus {
      try AccountSignInStatus(try await connection.request(method, params, timeout: timeout), provider: provider)
    }
    start = {
      var params: [String: JSONValue] = ["provider": .string(provider)]
      params["accountId"] = accountId.map(JSONValue.string)
      return try await call("accounts.hostSignInStart", .object(params))
    }
    wait = { try await call("accounts.hostSignInWait", ["flowId": .string($0), "afterRevision": .number(Double($1))], $2) }
    submitCode = { try await call("accounts.hostSignInSubmitCode", ["flowId": .string($0), "code": .string($1)]) }
    cancel = { try await call("accounts.hostSignInCancel", ["flowId": .string($0)]) }
  }

  init(
    start: @escaping @Sendable () async throws -> AccountSignInStatus,
    wait: @escaping @Sendable (String, Int, Duration) async throws -> AccountSignInStatus,
    submitCode: @escaping @Sendable (String, String) async throws -> AccountSignInStatus,
    cancel: @escaping @Sendable (String) async throws -> AccountSignInStatus
  ) {
    self.start = start
    self.wait = wait
    self.submitCode = submitCode
    self.cancel = cancel
  }
}

/// One sign-in this phone runs on a desktop: start it, follow it until it settles, hand back a pasted code,
/// and deliver a Cancel even when the desktop answers late (host-account-sign-in-run.ts).
@MainActor
public final class AccountSignIn {
  public struct Timing: Sendable {
    /// Above the host's 20 s long poll, so an unchanged flow answers at its own deadline.
    public var wait: Duration = .seconds(35)
    public var prompt: Duration = .seconds(90)
    public var retryWindow: Duration = .seconds(80)
    public var retryDelay: Duration = .seconds(2)
    public var maxRetryDelay: Duration = .seconds(15)
    /// How long the desktop keeps a flow nobody asks about: a phone on the sign-in page is suspended.
    public var ownerSilence: Duration = .seconds(600)

    public init() {}
  }

  public private(set) var status: AccountSignInStatus?
  public var onChange: (() -> Void)?

  private let transport: AccountSignInTransport
  private let timing: Timing
  private let clock = ContinuousClock()
  private var cancelRequested = false
  private var cancelDelivered = false
  private var cancelGiveUpAt: ContinuousClock.Instant?
  private var answeredAt = ContinuousClock.now
  private var lostInARow = 0

  public init(_ transport: AccountSignInTransport, timing: Timing = Timing()) {
    self.transport = transport
    self.timing = timing
  }

  /// The signed-in status, or the reason there is none.
  public func run() async throws -> AccountSignInStatus {
    do {
      return try await follow()
    } catch {
      if status?.phase == .signedIn, let status { return status }
      throw cancelRequested ? AccountSignInError.cancelled : error
    }
  }

  /// Asks the desktop to stop. `run` keeps asking for a while if it can't be told yet.
  public func cancel() {
    guard !cancelRequested else { return }
    cancelRequested = true
    cancelGiveUpAt = clock.now + timing.retryWindow
    Task { try? await deliverCancel() }
  }

  public func submit(code: String) async throws {
    guard let flowId = status?.flowId, !cancelRequested else { throw AccountSignInError.cancelled }
    advance(try await transport.submitCode(flowId, code))
  }

  private func advance(_ next: AccountSignInStatus) {
    answeredAt = clock.now
    lostInARow = 0
    // A slow answer, or one about another flow, never takes it back.
    if let status, next.flowId != status.flowId || next.revision <= status.revision { return }
    status = next
    onChange?()
  }

  private func deliverCancel() async throws {
    guard let flowId = status?.flowId, !cancelDelivered else { return }
    advance(try await transport.cancel(flowId))
    cancelDelivered = true
  }

  /// The request never got an answer; a refusal is final.
  private static func isLostAnswer(_ error: Error) -> Bool {
    switch error {
    case ConnectionError.authenticationRejected, ConnectionError.closed: false
    default: error is ConnectionError
    }
  }

  private func retrying(
    until deadline: ContinuousClock.Instant, _ request: () async throws -> AccountSignInStatus
  ) async throws -> AccountSignInStatus {
    while true {
      do {
        return try await request()
      } catch {
        guard Self.isLostAnswer(error), clock.now < deadline, !cancelRequested || status != nil else { throw error }
        try await Task.sleep(for: timing.retryDelay)
      }
    }
  }

  private func follow() async throws -> AccountSignInStatus {
    guard !cancelRequested else { throw AccountSignInError.cancelled }
    // The desktop answers a repeated start with the flow this phone already has.
    advance(try await retrying(until: clock.now + timing.retryWindow) { try await transport.start() })
    let promptDeadline = clock.now + timing.prompt
    while let status, !status.phase.isSettled {
      if status.phase == .starting, !cancelRequested, clock.now >= promptDeadline {
        try? await deliverCancel()
        if let status = self.status, status.phase == .signedIn { return status }
        throw AccountSignInError.noPrompt
      }
      if cancelRequested, !cancelDelivered {
        try? await deliverCancel()
        if cancelDelivered { continue }
      }
      try await waitOnce(status, promptDeadline: promptDeadline)
    }
    guard let status else { throw AccountSignInError.cancelled }
    // The desktop saved the account before it heard a Cancel: say so.
    if status.phase == .signedIn { return status }
    if cancelRequested || status.phase == .cancelled { throw AccountSignInError.cancelled }
    throw AccountSignInError(status)
  }

  private func waitOnce(_ status: AccountSignInStatus, promptDeadline: ContinuousClock.Instant) async throws {
    let beforePrompt = status.phase == .starting && !cancelRequested
    let timeout = beforePrompt ? max(.milliseconds(1), min(timing.wait, promptDeadline - clock.now)) : timing.wait
    do {
      advance(try await transport.wait(status.flowId, status.revision, timeout))
    } catch {
      if self.status?.phase.isSettled == true { return }
      let now = clock.now
      guard Self.isLostAnswer(error) else { throw error }
      if beforePrompt, now >= promptDeadline { return }
      if let cancelGiveUpAt, now >= cancelGiveUpAt { throw error }
      if now - answeredAt >= timing.ownerSilence { throw AccountSignInError.ownerSilent }
      let delay = beforePrompt ? timing.retryDelay : min(timing.maxRetryDelay, timing.retryDelay * (1 << min(lostInARow, 5)))
      lostInARow += 1
      try await Task.sleep(for: delay)
    }
  }
}
