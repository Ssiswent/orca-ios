import CryptoKit
import Foundation

/// The desktop as a push names it: a digest of the public key this phone paired with
/// (payload-identity/push-host-fingerprint.ts).
public enum HostFingerprint {
  public static func derive(publicKeyB64: String) -> String? {
    guard let key = Base64.decodeCanonical(publicKeyB64, length: 32) ?? Base64.decodeLenient(publicKeyB64),
      key.count == 32
    else { return nil }
    let digest = Data(SHA256.hash(data: Data(key))).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    return String(digest.prefix(16))
  }
}

/// One delivery of an alert. The epoch is the lifetime of the desktop's counter, so sequence numbers
/// only compare within one.
public struct AlertIdentity: Sendable, Hashable, Codable {
  public var notificationId: String
  public var notificationEpoch: String
  public var notificationSeq: Int

  public init?(id: String?, epoch: String?, seq: Int?) {
    guard let id, !id.isEmpty, id.utf16.count <= 2048, let epoch, !epoch.isEmpty, epoch.utf16.count <= 128,
      let seq, seq >= 0
    else { return nil }
    notificationId = id
    notificationEpoch = epoch
    notificationSeq = seq
  }

  init?(_ json: JSONValue) {
    self.init(
      id: json["notificationId"]?.stringValue, epoch: json["notificationEpoch"]?.stringValue, seq: json["notificationSeq"]?.intValue)
  }

  var json: JSONValue {
    [
      "notificationId": .string(notificationId), "notificationEpoch": .string(notificationEpoch),
      "notificationSeq": .number(Double(notificationSeq)),
    ]
  }

  /// The ids one alert goes by: a push may carry the redacted form of what the socket names in full.
  public static func names(of notificationId: String) -> Set<String> {
    if notificationId.wholeMatch(of: /redacted:[0-9a-f]{64}/) != nil { return [notificationId] }
    let hex = SHA256.hash(data: Data(notificationId.utf8)).map { String(format: "%02x", $0) }.joined()
    return [notificationId, "redacted:\(hex)"]
  }
}

/// An alert the desktop raised, as `notifications.subscribe` reports it.
public struct HostAlert: Sendable, Equatable {
  public enum AgentState: String, Sendable {
    case needsInput = "needs-input"
    case finished
  }

  public var source: String
  public var title: String
  public var body: String
  public var notificationId: String?
  public var notificationEpoch: String
  public var notificationSeq: Int
  public var worktreeId: String?
  public var paneKey: String?
  public var executionHost: String?
  public var agentState: AgentState?
  public var attentionKey: String?
  public var desktopAllowed: Bool
  public var desktopAway: Bool
  public var emittedAt: Date?

  /// nil for an event the phone has no alert for (mobilePushAlertContent).
  init?(_ json: JSONValue) {
    guard let source = json["source"]?.stringValue, ["agent-task-complete", "terminal-bell", "plugin"].contains(source),
      let title = json["title"]?.stringValue, let body = json["body"]?.stringValue,
      let epoch = json["notificationEpoch"]?.stringValue, let seq = json["notificationSeq"]?.intValue
    else { return nil }
    if source == "agent-task-complete" {
      guard let state = Self.agentState(json["agentState"]?.stringValue) else { return nil }
      agentState = state
    }
    self.source = source
    self.title = Self.clip(title, 80)
    self.body = Self.clip(body, 180)
    notificationId = json["notificationId"]?.stringValue
    notificationEpoch = epoch
    notificationSeq = seq
    worktreeId = json["worktreeId"]?.stringValue
    paneKey = json["paneKey"]?.stringValue
    executionHost = json["executionHost"]?.stringValue
    attentionKey = json["attentionKey"]?.stringValue
    desktopAllowed = json["desktopAllowed"]?.boolValue ?? true
    desktopAway = json["desktopAway"]?.boolValue ?? true
    emittedAt = json["emittedAt"]?.doubleValue.map { Date(timeIntervalSince1970: $0 / 1000) }
  }

  /// The two states a phone alert tells apart; nil for one that alerts nobody, such as working.
  static func agentState(_ raw: String?) -> AgentState? {
    switch raw {
    case "blocked", "waiting", "needs-input": .needsInput
    case nil, "done", "finished": .finished
    default: nil
    }
  }

  private static func clip(_ text: String, _ limit: Int) -> String {
    let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return flat.count <= limit ? flat : flat.prefix(limit - 1) + "…"
  }
}

extension PushFilter {
  /// Whether an alert of this kind may show. Older desktops ignore the filter they were registered
  /// with, so their pushes are checked here too.
  public func allows(source: String?, agentState: String?) -> Bool {
    !onlyWhenAgentNeedsInput || source != "agent-task-complete" || HostAlert.agentState(agentState) == .needsInput
  }

  public func allows(_ alert: HostAlert) -> Bool {
    alert.desktopAllowed && (!onlyWhenDesktopAway || alert.desktopAway)
      && allows(source: alert.source, agentState: alert.agentState?.rawValue)
  }
}

/// Alerts about one thing in quick succession show once (notification-burst-cooldown.ts).
public struct AlertCooldown: Sendable {
  private static let window: TimeInterval = 5
  private static let limit = 50
  private var recent: [String: Date] = [:]

  public init() {}

  /// Whether `alert` may show, holding back the next ones about the same thing if so.
  public mutating func admits(_ alert: HostAlert) -> Bool {
    guard let now = alert.emittedAt else { return true }
    let key = alert.attentionKey ?? alert.worktreeId ?? "global"
    // Two-sided: stamps can arrive out of order, and a clock set back must not hold a key forever.
    if let last = recent[key], abs(now.timeIntervalSince(last)) < Self.window { return false }
    recent[key] = now
    if recent.count > Self.limit {
      recent = recent.filter { abs(now.timeIntervalSince($0.value)) < Self.window }
      while recent.count > Self.limit, let oldest = recent.min(by: { $0.value < $1.value }) { recent[oldest.key] = nil }
    }
    return true
  }
}

/// Which alerts were already handled elsewhere, so a push that arrives late for one doesn't show.
/// Kept a day (push-dismissal-watermarks.ts).
public struct DismissalWatermarks: Sendable, Equatable, Codable {
  private struct Mark: Sendable, Equatable, Codable {
    var seq: Int
    var expiresAt: Date
  }

  private static let retention: TimeInterval = 24 * 60 * 60
  private var marks: [String: Mark] = [:]

  public init() {}

  private static func key(_ alert: AlertIdentity, _ fingerprint: String) -> String {
    "\(fingerprint)\n\(alert.notificationEpoch)\n\(alert.notificationId)"
  }

  public mutating func remember(_ alert: AlertIdentity, fingerprint: String, now: Date = Date()) {
    marks = marks.filter { $0.value.expiresAt > now }
    let key = Self.key(alert, fingerprint)
    marks[key] = Mark(seq: max(marks[key]?.seq ?? 0, alert.notificationSeq), expiresAt: now + Self.retention)
  }

  public func covers(_ alert: AlertIdentity, fingerprint: String, now: Date = Date()) -> Bool {
    guard let mark = marks[Self.key(alert, fingerprint)], mark.expiresAt > now else { return false }
    return mark.seq >= alert.notificationSeq
  }
}

/// An alert answered on the desktop or another phone.
public struct AlertDismissal: Sendable, Equatable {
  public var notificationId: String
  /// The delivery it ends, and every earlier one of the same alert; nil for a desktop that counts none.
  public var upTo: AlertIdentity?

  init?(_ json: JSONValue) {
    let target = json["dismissedDelivery"].flatMap { $0["notificationId"] == nil ? nil : $0 } ?? json
    guard let id = target["notificationId"]?.stringValue, !id.isEmpty else { return nil }
    notificationId = id
    upTo = AlertIdentity(target)
  }

  /// Every fence to remember: one per name the alert goes by.
  public var fences: [AlertIdentity] {
    guard let upTo else { return [] }
    return AlertIdentity.names(of: notificationId).compactMap {
      AlertIdentity(id: $0, epoch: upTo.notificationEpoch, seq: upTo.notificationSeq)
    }
  }

  /// Whether a delivered alert with these fields is the one dismissed.
  public func covers(id: String?, epoch: String?, seq: Int?) -> Bool {
    guard let id, AlertIdentity.names(of: notificationId).contains(id) else { return false }
    guard let upTo else { return epoch == nil && seq == nil }
    return epoch == upTo.notificationEpoch && seq.map { $0 <= upTo.notificationSeq } ?? false
  }
}

public enum HostNotificationEvent: Sendable, Equatable {
  /// The stream is up: time to ask what was handled while the phone wasn't listening.
  case ready
  case alert(HostAlert)
  case dismissed(AlertDismissal)

  init?(_ json: JSONValue) {
    switch json["type"]?.stringValue {
    case "ready": self = .ready
    case "notification":
      guard let alert = HostAlert(json) else { return nil }
      self = .alert(alert)
    case "dismiss":
      guard let dismissal = AlertDismissal(json) else { return nil }
      self = .dismissed(dismissal)
    default: return nil
    }
  }
}

extension HostAPI {
  /// The desktop's alerts and their dismissals, for as long as it is read.
  public func notificationEvents() async -> AsyncThrowingStream<HostNotificationEvent, Error> {
    let subscription = await connection.subscribe(
      "notifications.subscribe", ["includeDesktopSuppressed": true], release: .readyId(method: "notifications.unsubscribe"))
    return AsyncThrowingStream { continuation in
      let task = Task {
        do {
          for try await json in subscription.events {
            if let event = HostNotificationEvent(json) { continuation.yield(event) }
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  /// Which of the alerts still in Notification Center were handled elsewhere.
  public func handledAlerts(among delivered: [AlertIdentity]) async throws -> [AlertIdentity] {
    var handled: [AlertIdentity] = []
    for start in stride(from: 0, to: min(delivered.count, 2048), by: 256) {
      let chunk = Array(delivered[start..<min(start + 256, delivered.count, 2048)])
      // The largest counter asks for no history: only the tray is reconciled.
      let result = try await connection.request(
        "notifications.getMissedSince",
        ["lastSeenSeq": .number(9_007_199_254_740_991), "deliveredPushes": .array(chunk.map(\.json))])
      let asked = Set(chunk)
      handled += (result["dismissedPushes"]?.arrayValue ?? []).compactMap(AlertIdentity.init).filter(asked.contains)
    }
    return handled
  }
}

/// Where a tapped alert leads (notification-routing.ts).
public enum AlertDestination: Sendable, Equatable {
  case host
  case botGroup(String)
  case workspace(id: String, paneKey: String?)

  public init(worktreeId: String?, paneKey: String?, executionHost: String?) {
    // This app has no pages for a desktop's own paired servers; their alerts open the desktop.
    if let executionHost, !executionHost.isEmpty, executionHost != "local" {
      self = .host
      return
    }
    let room = "bot-group-room:"
    if let paneKey, paneKey.hasPrefix(room), paneKey.count > room.count {
      self = .botGroup(String(paneKey.dropFirst(room.count)))
    } else if let worktreeId, !worktreeId.isEmpty {
      self = .workspace(id: worktreeId, paneKey: paneKey)
    } else {
      self = .host
    }
  }
}
