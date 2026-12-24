import Foundation

/// A bot's webhook, as its host lists it (rpc-contract/webhooks-params.ts).
public struct Webhook: Sendable, Equatable, Identifiable {
  public enum State: String, Sendable { case pending, live, paused, orphaned }
  /// Who signs the calls.
  public enum Sender: String, Sendable, CaseIterable {
    case standard, github, sentry, linear, pagerduty, stripe

    public var name: String {
      switch self {
      case .standard: "Standard Webhooks"
      case .github: "GitHub"
      case .sentry: "Sentry"
      case .linear: "Linear"
      case .pagerduty: "PagerDuty"
      case .stripe: "Stripe"
      }
    }

    /// Orca can make its secret.
    public var generates: Bool { self == .standard || self == .github }
    /// It has a secret of its own to paste; Standard Webhooks senders may.
    public var pastes: Bool { self != .github }
  }

  public enum ResultsTo: Sendable, Equatable {
    case chat, thread, owner, nowhere
    /// A channel or a Linear issue, by its name.
    case place(String)

    init(_ json: JSONValue?) {
      switch json?.stringValue {
      case "chat"?: self = .chat
      case "thread"?: self = .thread
      case "owner"?: self = .owner
      case "none"?: self = .nowhere
      default:
        let place = json?["label"] ?? json?["channel"] ?? json?["linearIssue"]
        self = place?.stringValue.map(ResultsTo.place) ?? .nowhere
      }
    }
  }

  public struct Clause: Sendable, Equatable {
    public enum Test: Sendable, Equatable { case isOne, isNot, contains, exists, missing }
    public var path: String
    public var test: Test
    public var values: [String]
  }

  public struct LastCall: Sendable, Equatable {
    /// Milliseconds since 1970.
    public var at: Double
    public var signed: Bool
  }

  public var id: String
  public var state: State
  /// Without its key.
  public var url: String
  public var sender: Sender?
  public var lastCall: LastCall?
  public var hostOnline: Bool
  /// The bot's computer is too old for its hooks.
  public var hostNeedsUpdate: Bool
  public var automation: String
  /// Nothing else starts its automation, so deleting it deletes both.
  public var deletesAutomation: Bool
  public var resultsTo: ResultsTo
  public var clauses: [Clause]
  public var textContains: String?
  public var subject: String?
  public var quotes: [String]
  public var pendingCalls: Int
  public var keyGeneration: Int

  /// One a newer host words differently is left out alone.
  init?(_ json: JSONValue) {
    guard let id = json["hookId"]?.stringValue, let state = json["state"]?.stringValue.flatMap(State.init), let url = json["url"]?.stringValue,
      let automation = json["automationName"]?.stringValue
    else { return nil }
    self.id = id
    self.state = state
    self.url = url
    self.automation = automation
    sender = json["adapter"]?.stringValue.flatMap(Sender.init)
    lastCall = json["lastCall"].flatMap { call in
      call["at"]?.doubleValue.map { LastCall(at: $0, signed: call["signatureValid"]?.boolValue ?? false) }
    }
    hostOnline = json["host"].map { $0 == "online" } ?? true
    hostNeedsUpdate = json["host"] == "host_needs_update"
    deletesAutomation = json["deletesAutomation"]?.boolValue ?? false
    resultsTo = ResultsTo(json["resultsTo"])
    let filters = json["filters"]
    clauses = (filters?["where"]?.arrayValue ?? []).compactMap { clause in
      guard let path = clause["path"]?.stringValue, let op = clause["op"]?.stringValue else { return nil }
      let tests: [String: Clause.Test] = [
        "=": .isOne, "in": .isOne, "!=": .isNot, "contains": .contains, "exists": .exists, "!exists": .missing,
      ]
      return tests[op].map { Clause(path: path, test: $0, values: (clause["values"]?.arrayValue ?? []).compactMap(\.stringValue)) }
    }
    textContains = filters?["textContains"]?.stringValue
    subject = filters?["subject"]?.stringValue
    quotes = (filters?["pick"]?.arrayValue ?? []).compactMap(\.stringValue)
    pendingCalls = json["pendingCalls"]?.intValue ?? 0
    keyGeneration = json["keyGeneration"]?.intValue ?? 0
  }
}

/// One line of a hook's recent calls.
public enum WebhookCall: Sendable, Equatable {
  /// `queued`, `ignored`, `paused`, `delivered`, `cancelled`, `waiting_capacity`, `started`, `folded`, `refused`,
  /// `missed`, `unavailable`, `completed`, `failed` or `unverifiable`.
  case call(state: String, at: Double, sample: Bool, run: Int?, reason: String?)
  /// A minute's `refused`, `over_budget` or `duplicate` calls.
  case rollUp(kind: String, minute: Double, count: Int)

  public static let states: Set<String> = [
    "queued", "ignored", "paused", "delivered", "cancelled", "waiting_capacity", "started", "folded", "refused", "missed", "unavailable",
    "completed", "failed", "unverifiable",
  ]

  init?(_ json: JSONValue) {
    guard let kind = json["kind"]?.stringValue else { return nil }
    if kind == "call" {
      guard let state = json["state"]?.stringValue, Self.states.contains(state), let at = json["receivedAt"]?.doubleValue else { return nil }
      self = .call(
        state: state, at: at, sample: json["sample"]?.boolValue ?? false, run: json["runNumber"]?.intValue, reason: json["reason"]?.stringValue)
    } else {
      guard ["refused", "over_budget", "duplicate"].contains(kind), let minute = json["minute"]?.doubleValue, let count = json["count"]?.intValue
      else { return nil }
      self = .rollUp(kind: kind, minute: minute, count: count)
    }
  }

  public var at: Double {
    switch self {
    case .call(_, let at, _, _, _): at
    case .rollUp(_, let minute, _): minute
    }
  }
}

/// Why a webhook call was refused.
public enum WebhookProblem: Sendable, Equatable {
  case deleted, unavailable, hostOffline, hostNeedsUpdate, failed

  public init(_ error: Error) {
    self =
      switch (error as? RPCError)?.code {
      case "webhook_not_found"?: .deleted
      case "webhooks_unavailable"?: .unavailable
      case "host_offline"?: .hostOffline
      case "host_needs_update"?, "method_not_found"?: .hostNeedsUpdate
      default: .failed
      }
  }
}

extension HostAPI {
  private func hook(_ id: String, _ more: [String: JSONValue] = [:], once: Bool = false) -> JSONValue {
    var params = more
    params["hookId"] = .string(id)
    // A fresh id per press, so a repeat of the same press runs once.
    if once { params["operationId"] = .string(UUID().uuidString.lowercased()) }
    return .object(params)
  }

  public func webhooks(botId: String) async throws -> [Webhook] {
    (try await connection.request("webhooks.list", ["botId": .string(botId)])["hooks"]?.arrayValue ?? []).compactMap(Webhook.init)
  }

  /// Newest first.
  public func webhookCalls(_ id: String) async throws -> [WebhookCall] {
    (try await connection.request("webhooks.calls", hook(id))["calls"]?.arrayValue ?? []).compactMap(WebhookCall.init)
  }

  /// The address with its key in it: copied, never shown.
  public func webhookAddress(_ id: String) async throws -> String {
    guard let url = try await connection.request("webhooks.reveal", hook(id))["url"]?.stringValue else { throw Self.invalidBotReply }
    return url
  }

  public func sampleWebhook(_ id: String) async throws { _ = try await connection.request("webhooks.sample", hook(id, once: true)) }

  public func pauseWebhook(_ id: String, _ paused: Bool) async throws {
    _ = try await connection.request("webhooks.pause", hook(id, ["paused": .bool(paused)]))
  }

  public func rotateWebhook(_ id: String, stopNow: Bool) async throws {
    _ = try await connection.request("webhooks.rotate", hook(id, ["stopNow": .bool(stopNow)], once: true))
  }

  /// No `secret` has the host make one, which comes back once to be copied.
  public func setWebhookSecret(_ id: String, sender: Webhook.Sender, secret: String?) async throws -> String? {
    let own: [String: JSONValue] = secret.map { ["secret": .string($0)] } ?? ["generate": true]
    return try await connection.request("webhooks.secret", hook(id, own.merging(["adapter": .string(sender.rawValue)]) { $1 }, once: true))[
      "secret"]?.stringValue
  }

  public func deleteWebhook(_ id: String) async throws { _ = try await connection.request("webhooks.delete", hook(id)) }
}
