import Foundation

/// What a desktop pushes this phone (mobile-push-contract.ts MobilePushFilter).
public struct PushFilter: Sendable, Equatable {
  public var onlyWhenDesktopAway: Bool
  public var onlyWhenAgentNeedsInput: Bool
  public var sound: Bool
  public var badge: Bool

  public init(onlyWhenDesktopAway: Bool = false, onlyWhenAgentNeedsInput: Bool = false, sound: Bool = true, badge: Bool = true) {
    self.onlyWhenDesktopAway = onlyWhenDesktopAway
    self.onlyWhenAgentNeedsInput = onlyWhenAgentNeedsInput
    self.sound = sound
    self.badge = badge
  }

  var json: JSONValue {
    [
      "onlyWhenDesktopAway": .bool(onlyWhenDesktopAway), "onlyWhenAgentNeedsInput": .bool(onlyWhenAgentNeedsInput),
      "sound": .bool(sound), "badge": .bool(badge),
      // The app clears its icon count whenever it opens, so an unchanged count needs no resend.
      "clearBadgeOnOpen": true,
    ]
  }
}

extension HostAPI {
  /// Hands the desktop this phone's push token, which it forwards to its push gateway. `sandbox` for a
  /// development-signed build, `production` otherwise: APNs refuses a token sent to the other one.
  /// Returns whether the desktop registered it.
  @discardableResult
  public func registerPush(token: String, sandbox: Bool, filter: PushFilter) async throws -> Bool {
    let result = try await connection.request(
      "notifications.registerPush",
      [
        "platform": "ios", "token": .string(token), "apnsEnvironment": .string(sandbox ? "sandbox" : "production"),
        "filter": filter.json,
      ], timeout: .seconds(5))
    return result["registered"]?.boolValue ?? false
  }

  /// Asks the desktop to push this phone a test.
  public func testPush() async throws -> PushTestResult {
    let result = try await connection.request("notifications.testPush", timeout: .seconds(20))
    return PushTestResult(
      accepted: result["accepted"]?.boolValue ?? false, reason: result["reason"]?.stringValue,
      clockSkewSeconds: result["clockSkewSeconds"]?.intValue)
  }

  public func unregisterPush(timeout: Duration = .seconds(5)) async throws {
    _ = try await connection.request("notifications.unregisterPush", timeout: timeout)
  }
}

public struct PushTestResult: Sendable, Equatable {
  public var accepted: Bool
  /// The desktop's word for why it wasn't sent.
  public var reason: String?
  /// The push service refused the desktop's sign-in because its clock is this far ahead (negative: behind).
  public var clockSkewSeconds: Int?
}

/// Which desktops hold a push registration of this phone, and which still have to drop theirs. Kept across
/// launches, so turning notifications off reaches a desktop that was offline at the time.
public struct PushRegistrations: Sendable, Equatable, Codable {
  public private(set) var registered: Set<UUID> = []
  public private(set) var pendingUnregister: Set<UUID> = []

  public init() {}

  public mutating func didRegister(_ id: UUID) {
    registered.insert(id)
    pendingUnregister.remove(id)
  }

  public mutating func didUnregister(_ id: UUID) {
    registered.remove(id)
    pendingUnregister.remove(id)
  }

  /// Notifications went off: every desktop that has this phone must drop it.
  public mutating func turnOff() {
    pendingUnregister.formUnion(registered)
  }

  public mutating func turnOn() {
    pendingUnregister = []
  }
}
