import ActivityKit
import Foundation
import Observation
import OrcaCore
import UIKit
import UserNotifications
import os

private let log = Logger(subsystem: "com.thm.orcaios", category: "push")

/// Gets this phone's pushes from every paired desktop.
///
/// The official gateway only serves the official app, so a desktop that should push here is pointed at the
/// gateway in this repo (`gateway/`, `ORCA_PUSH_GATEWAY_URL`). The desktop forwards the token it is given
/// without reading it, so the token carries what the gateway needs besides the APNs device token: the Live
/// Activity push-to-start token, each running activity's update token, and the desktop's name and id here.
@MainActor
final class PushCenter: NSObject {
  static let shared = PushCenter()

  /// The user's choices, kept on this phone and sent with every registration. A missing value takes the
  /// official default (notification-delivery-preferences.ts): only when away, with sound, every alert type.
  struct Settings: Equatable {
    var enabled = true
    var filter = PushFilter(onlyWhenDesktopAway: true, onlyWhenAgentNeedsInput: false, sound: true)
    /// Skip a foreground alert for the workspace on screen. Only this phone reads it; desktops never see it.
    var suppressWhileViewing = true

    private static let defaults = UserDefaults.standard

    @MainActor static var current: Settings {
      get {
        var settings = Settings()
        func read(_ key: String, into value: inout Bool) {
          if defaults.object(forKey: key) != nil { value = defaults.bool(forKey: key) }
        }
        read("orca.push.enabled", into: &settings.enabled)
        read("orca.push.onlyAway", into: &settings.filter.onlyWhenDesktopAway)
        read("orca.push.onlyNeedsInput", into: &settings.filter.onlyWhenAgentNeedsInput)
        read("orca.push.sound", into: &settings.filter.sound)
        read("orca.push.suppressWhileViewing", into: &settings.suppressWhileViewing)
        return settings
      }
      set {
        let old = current
        defaults.set(newValue.enabled, forKey: "orca.push.enabled")
        defaults.set(newValue.filter.onlyWhenDesktopAway, forKey: "orca.push.onlyAway")
        defaults.set(newValue.filter.onlyWhenAgentNeedsInput, forKey: "orca.push.onlyNeedsInput")
        defaults.set(newValue.filter.sound, forKey: "orca.push.sound")
        defaults.set(newValue.suppressWhileViewing, forKey: "orca.push.suppressWhileViewing")
        // The suppress switch stays on this phone, so changing only it re-registers nowhere.
        if old.enabled != newValue.enabled || old.filter != newValue.filter { PushCenter.shared.settingsChanged() }
      }
    }
  }

  /// The workspace on screen, for "Suppress while focused" (notification-viewing-policy.ts). The session
  /// screen sets it when it appears and clears it (nil) when it goes: `hostKey` is the paired host's id as
  /// the push names it (`PairedHost.ID.uuidString`), `executionHost` the route's server, nil for the
  /// desktop's own workspaces.
  static var viewing: (hostKey: String, worktreeId: String, executionHost: String?)?

  /// Whether an alert is about the workspace being looked at, and the user asked not to be told about that one.
  private static func suppressesWhileViewing(_ alert: Payload, host: PairedHost) -> Bool {
    guard Settings.current.suppressWhileViewing, UIApplication.shared.applicationState == .active, let viewing,
      let worktreeId = alert.worktreeId
    else { return false }
    return isViewing(hostId: host.id, worktreeId: worktreeId, server: alert.server)
  }

  /// Whether `worktreeId` on host `hostId`, or on a server behind it, is the workspace on screen now.
  static func isViewing(hostId: UUID, worktreeId: String, server: String? = nil) -> Bool {
    guard let viewing else { return false }
    return viewing.hostKey.caseInsensitiveCompare(hostId.uuidString) == .orderedSame
      && workspaceId(viewing.worktreeId) == workspaceId(worktreeId) && viewing.executionHost == server
  }

  /// A workspace id as the desktop compares them (normalizeWorkspaceSessionKeyToWorkspaceId): a push may
  /// name it host-qualified (`local|repo::path`) or as a key (`worktree:repo::path`), the app's list bare.
  static func workspaceId(_ value: String) -> String {
    var id = value
    if id.hasPrefix("worktree:") { id = String(id.dropFirst("worktree:".count)) }
    if let bar = id.firstIndex(of: "|") {
      let host = id[..<bar]
      if host.isEmpty || host == "local" || host.hasPrefix("ssh:") || host.hasPrefix("runtime:") {
        id = String(id[id.index(after: bar)...])
      }
    }
    if id.hasPrefix("worktree:") { id = String(id.dropFirst("worktree:".count)) }
    return id
  }

  private var model: AppModel?
  private var deviceToken: String?
  /// Why the phone has no push token, when iOS said so (most often: the build is signed without push).
  private(set) var tokenError: String?
  /// Desktops that took this phone's registration.
  var registeredCount: Int { registrations.registered.count }

  /// Where push stands on this phone, in words, for Settings › Notifications.
  var statusLine: String {
    if let tokenError {
      return String(
        format: String(
          localized: "orcaios.push.statusNoToken",
          defaultValue: "No push token: %1$@ The app was most likely signed without the Push Notifications entitlement."),
        tokenError)
    }
    if deviceToken == nil {
      return String(localized: "orcaios.push.statusWaiting", defaultValue: "Waiting for a push token from iOS.")
    }
    if registeredCount == 0 {
      return String(
        localized: "orcaios.push.statusUnregistered",
        defaultValue: "Push token ready; no desktop has taken it yet. Keep the app open while connected.")
    }
    return String(
      format: String(localized: "orcaios.push.statusRegistered", defaultValue: "Registered with %1$lld desktop(s)."),
      registeredCount)
  }

  func didFailToRegister(_ error: Error) {
    tokenError = error.localizedDescription
  }

  var hasToken: Bool { deviceToken != nil }
  private var startToken: String?
  private var activityTokens: [String: String] = [:]
  /// What each desktop was last given, so an unchanged registration isn't sent again until its lease is due.
  private var sent: [UUID: String] = [:]
  private var registrations = PushRegistrations()
  /// Desktops that answered the registration with a refusal (no push gateway set up there).
  private(set) var refusedBy: Set<UUID> = []
  private var pending: Task<Void, Never>?
  private var renewal: Task<Void, Never>?
  private var started = false
  private var startedAt = Date()

  private var followers: [UUID: (session: ObjectIdentifier, task: Task<Void, Never>)] = [:]
  private var cooldowns: [UUID: AlertCooldown] = [:]
  private var dismissals = DismissalWatermarks()
  /// Alerts shown while the app was open, so the push of one the socket already showed stays quiet.
  private var shown: [String] = []

  private static let registrationsKey = "orca.push.registrations"
  private static let dismissalsKey = "orca.push.dismissals"

  private override init() {}

  /// Asks for permission once there is a desktop to hear from, then follows tokens and connections.
  func start(model: AppModel) {
    guard !started else { return }
    started = true
    startedAt = Date()
    self.model = model
    UNUserNotificationCenter.current().delegate = self
    restore()
    NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.becameActive() } }
    NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.renewal?.cancel() } }
    becameActive()
    observe(model)
    followActivityTokens()
  }

  private func restore() {
    let defaults = UserDefaults.standard
    if let data = defaults.data(forKey: Self.dismissalsKey), let saved = try? JSONDecoder().decode(DismissalWatermarks.self, from: data) {
      dismissals = saved
    }
    if let data = defaults.data(forKey: Self.registrationsKey), let saved = try? JSONDecoder().decode(PushRegistrations.self, from: data) {
      registrations = saved
    } else if !Settings.current.enabled {
      // Builds before this record forgot which desktops still had to drop the phone: ask them all once.
      for host in model?.hosts ?? [] { registrations.didRegister(host.id) }
      registrations.turnOff()
      saveRegistrations()
    }
  }

  private func saveRegistrations() {
    guard let data = try? JSONEncoder().encode(registrations) else { return }
    UserDefaults.standard.set(data, forKey: Self.registrationsKey)
  }

  /// The icon count is what happened since the app was last open. A desktop's registration is a lease that
  /// runs out after a week, renewed each time the app opens and every 15 minutes while it stays open.
  private func becameActive() {
    UNUserNotificationCenter.current().setBadgeCount(0)
    sent = [:]
    scheduleRegistration()
    renewal?.cancel()
    renewal = Task { [weak self] in
      while (try? await Task.sleep(for: .seconds(15 * 60))) != nil {
        self?.sent = [:]
        self?.scheduleRegistration()
      }
    }
  }

  private func observe(_ model: AppModel) {
    withObservationTracking {
      for host in model.hosts {
        guard let session = model.session(for: host.id) else { continue }
        _ = (session.connectionState, session.status, session.signedInDeviceId)
      }
    } onChange: { [weak self] in
      Task { @MainActor in
        self?.scheduleRegistration()
        self?.observe(model)
      }
    }
    follow(model)
    scheduleRegistration()
  }

  /// A desktop was paired again: what it was given before no longer counts.
  func forget(_ id: PairedHost.ID) {
    sent[id] = nil
    refusedBy.remove(id)
    registrations.didUnregister(id)
    saveRegistrations()
    scheduleRegistration()
  }

  /// Asks a desktop that is being removed to stop alerting this phone, briefly: removal must not hang on it.
  func unregister(removed id: PairedHost.ID) async {
    if let session = model?.session(for: id), session.connectionState == .connected,
      registrations.registered.contains(id) || registrations.pendingUnregister.contains(id)
    {
      try? await session.api.unregisterPush(timeout: .seconds(2))
    }
    followers.removeValue(forKey: id)?.task.cancel()
    cooldowns[id] = nil
    sent[id] = nil
    refusedBy.remove(id)
    registrations.didUnregister(id)
    saveRegistrations()
    let gone = await UNUserNotificationCenter.current().deliveredNotifications()
      .filter { Payload($0.request.content.userInfo)?.host == id }.map(\.request.identifier)
    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: gone)
  }

  func requestPermissionIfNeeded() async -> Bool {
    let center = UNUserNotificationCenter.current()
    let settings = await center.notificationSettings()
    switch settings.authorizationStatus {
    case .notDetermined:
      return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    case .denied:
      return false
    default:
      return true
    }
  }

  // MARK: Tokens

  func didRegister(deviceToken data: Data) {
    deviceToken = data.map { String(format: "%02x", $0) }.joined()
    log.info("APNs device token received")
    scheduleRegistration()
  }

  /// Activity tokens arrive on their own; each change is a new registration.
  private func followActivityTokens() {
    Task {
      for await data in Activity<AgentActivityAttributes>.pushToStartTokenUpdates {
        startToken = data.map { String(format: "%02x", $0) }.joined()
        scheduleRegistration()
      }
    }
    Task {
      for activity in Activity<AgentActivityAttributes>.activities { follow(activity) }
      for await activity in Activity<AgentActivityAttributes>.activityUpdates { follow(activity) }
    }
  }

  private func follow(_ activity: Activity<AgentActivityAttributes>) {
    guard let worktreeId = Self.worktreeId(in: activity.attributes.deepLink) else { return }
    Task {
      for await data in activity.pushTokenUpdates {
        activityTokens[worktreeId] = data.map { String(format: "%02x", $0) }.joined()
        scheduleRegistration()
      }
    }
    Task {
      for await state in activity.activityStateUpdates where state == .ended || state == .dismissed {
        activityTokens[worktreeId] = nil
        scheduleRegistration()
      }
    }
  }

  private static func worktreeId(in link: URL) -> String? {
    URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "worktree" }?.value
  }

  // MARK: Registration

  /// While pairing is on screen its own page asks about alerts, so registering must not raise the system's question.
  var holdsPermissionPrompt = false {
    didSet { if oldValue, !holdsPermissionPrompt { scheduleRegistration() } }
  }

  private func settingsChanged() {
    sent = [:]
    if Settings.current.enabled { registrations.turnOn() } else { registrations.turnOff() }
    saveRegistrations()
    scheduleRegistration()
  }

  /// Coalesces bursts (a reconnect and a token at once) into one registration per desktop.
  private func scheduleRegistration() {
    pending?.cancel()
    pending = Task {
      try? await Task.sleep(for: .milliseconds(800))
      guard !Task.isCancelled else { return }
      await registerAll()
    }
  }

  private func registerAll() async {
    guard let model, !model.hosts.isEmpty else { return }
    let settings = Settings.current
    if settings.enabled, deviceToken == nil {
      guard !holdsPermissionPrompt, await requestPermissionIfNeeded() else { return }
      UIApplication.shared.registerForRemoteNotifications()
      return
    }
    for host in model.hosts {
      guard let session = model.session(for: host.id), session.connectionState == .connected else { continue }
      if !settings.enabled {
        guard registrations.pendingUnregister.contains(host.id), (try? await session.api.unregisterPush()) != nil else { continue }
        registrations.didUnregister(host.id)
        saveRegistrations()
        continue
      }
      // Unanswered is not unsupported: the capabilities' arrival brings another pass.
      guard let status = session.status, status.supports(HostCapability.remotePush) else { continue }
      guard let token = blob(hostId: host.id, hostName: session.name) else { continue }
      // A phone that signs in as a new device has a new, empty registration on the desktop.
      let memo = "\(session.signedInDeviceId ?? "")\n\(token)"
      guard sent[host.id] != memo else { continue }
      do {
        let accepted = try await session.api.registerPush(token: token, sandbox: Self.sandbox, filter: settings.filter)
        log.info("push registration with \(session.name, privacy: .public): \(accepted ? "registered" : "refused", privacy: .public)")
        guard model.hosts.contains(where: { $0.id == host.id }) else { continue }
        if accepted {
          sent[host.id] = memo
          refusedBy.remove(host.id)
          registrations.didRegister(host.id)
          // Turned off while the desktop was answering: it has to hear that too.
          if !Settings.current.enabled {
            registrations.turnOff()
            scheduleRegistration()
          }
          saveRegistrations()
        } else {
          refusedBy.insert(host.id)
        }
      } catch {
        // A dropped connection: the next reconnect tries again.
        log.error("push registration failed: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  /// The token the gateway reads: `orcaios1.` and base64url JSON.
  private func blob(hostId: UUID, hostName: String) -> String? {
    guard let deviceToken else { return nil }
    var json: [String: Any] = [
      "d": deviceToken, "t": Bundle.main.bundleIdentifier ?? "com.thm.orcaios", "h": hostName, "k": hostId.uuidString,
    ]
    if let startToken { json["s"] = startToken }
    if !activityTokens.isEmpty { json["a"] = activityTokens }
    guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) else { return nil }
    let base64 = data.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
    return "orcaios1.\(base64)"
  }

  // MARK: Alerts over the connection

  /// Reads each desktop's alerts and dismissals for as long as it is paired.
  private func follow(_ model: AppModel) {
    let live = Set(model.hosts.map(\.id))
    for id in followers.keys where !live.contains(id) { followers.removeValue(forKey: id)?.task.cancel() }
    for host in model.hosts {
      guard let session = model.session(for: host.id), session.connectionState == .connected else { continue }
      let identity = ObjectIdentifier(session)
      guard followers[host.id]?.session != identity else { continue }
      followers[host.id]?.task.cancel()
      let api = session.api
      let id = host.id
      followers[id] = (
        identity,
        Task { [weak self] in
          while !Task.isCancelled {
            do {
              for try await event in await api.notificationEvents() { await self?.received(event, hostId: id) }
            } catch let error as RPCError where error.isMethodUnavailable || error.code == "forbidden" {
              return
            } catch ConnectionError.authenticationRejected, ConnectionError.closed {
              return
            } catch {}
            guard (try? await Task.sleep(for: .seconds(5))) != nil else { return }
          }
        }
      )
    }
  }

  private func received(_ event: HostNotificationEvent, hostId: UUID) async {
    guard let host = model?.hosts.first(where: { $0.id == hostId }) else { return }
    switch event {
    case .ready: await catchUp(host)
    case .dismissed(let dismissal):
      if let fingerprint = host.fingerprint { remember(dismissal.fences, fingerprint: fingerprint) }
      await removeDelivered(from: host) { dismissal.covers(id: $0.notificationId, epoch: $0.epoch, seq: $0.seq) }
    case .alert(let alert):
      // Not awaited: the stream goes on while the push token is still in question.
      Task { await present(alert, from: host) }
    }
  }

  /// Clears what was handled on the desktop or another phone while this one wasn't listening.
  private func catchUp(_ host: PairedHost) async {
    guard let session = model?.session(for: host.id) else { return }
    let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
      .compactMap { Payload($0.request.content.userInfo) }
      .filter { $0.isFrom(host) }.compactMap(\.identity)
    guard !delivered.isEmpty, let handled = try? await session.api.handledAlerts(among: Array(Set(delivered))), !handled.isEmpty
    else { return }
    if let fingerprint = host.fingerprint { remember(handled, fingerprint: fingerprint) }
    await removeDelivered(from: host) { payload in
      guard let identity = payload.identity else { return false }
      return handled.contains {
        $0.notificationId == identity.notificationId && $0.notificationEpoch == identity.notificationEpoch
          && identity.notificationSeq <= $0.notificationSeq
      }
    }
  }

  private func remember(_ alerts: [AlertIdentity], fingerprint: String) {
    guard !alerts.isEmpty else { return }
    for alert in alerts { dismissals.remember(alert, fingerprint: fingerprint) }
    if let data = try? JSONEncoder().encode(dismissals) { UserDefaults.standard.set(data, forKey: Self.dismissalsKey) }
  }

  private func removeDelivered(from host: PairedHost, where matches: (Payload) -> Bool) async {
    let center = UNUserNotificationCenter.current()
    let ids = await center.deliveredNotifications().filter {
      guard let payload = Payload($0.request.content.userInfo), payload.isFrom(host) else { return false }
      return matches(payload)
    }.map(\.request.identifier)
    if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
  }

  /// Shows an alert here when no push of it can come: the phone has no push token, or the desktop can't push.
  private func present(_ alert: HostAlert, from host: PairedHost) async {
    if deviceToken == nil, tokenError == nil {
      // iOS usually answers within moments of launch.
      try? await Task.sleep(for: .seconds(max(0, 2 - Date().timeIntervalSince(startedAt))))
    }
    let settings = Settings.current
    guard settings.enabled, settings.filter.allows(alert), let session = model?.session(for: host.id),
      deviceToken == nil || refusedBy.contains(host.id) || session.status.map({ !$0.supports(HostCapability.remotePush) }) ?? false,
      let fingerprint = host.fingerprint, cooldowns[host.id, default: AlertCooldown()].admits(alert)
    else { return }
    var orca: [String: Any] = [
      "host": host.id.uuidString, "hostFingerprint": fingerprint, "notificationEpoch": alert.notificationEpoch,
      "notificationSeq": alert.notificationSeq, "source": alert.source,
    ]
    orca["notificationId"] = alert.notificationId
    orca["worktreeId"] = alert.worktreeId
    orca["paneKey"] = alert.paneKey
    orca["executionHost"] = alert.executionHost
    orca["agentState"] = alert.agentState?.rawValue
    guard let payload = Payload(["orca": orca]), !isSuppressed(payload) else { return }
    let content = UNMutableNotificationContent()
    content.title = alert.title
    content.body = alert.body
    content.sound = settings.filter.sound ? .default : nil
    content.threadIdentifier = alert.worktreeId ?? fingerprint
    content.userInfo = ["orca": orca]
    let id = [fingerprint, alert.notificationEpoch, String(alert.notificationSeq)].joined(separator: "|")
    try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
  }

  /// The `orca` object of an alert, from the gateway or from `present`.
  struct Payload {
    var host: UUID?
    var fingerprint: String?
    var worktreeId: String?
    var paneKey: String?
    var executionHost: String?
    var notificationId: String?
    var epoch: String?
    var seq: Int?
    var source: String?
    var agentState: String?

    init?(_ userInfo: [AnyHashable: Any]) {
      guard let orca = userInfo["orca"] as? [String: Any] else { return nil }
      host = (orca["host"] as? String).flatMap(UUID.init)
      fingerprint = orca["hostFingerprint"] as? String
      worktreeId = orca["worktreeId"] as? String
      paneKey = orca["paneKey"] as? String
      executionHost = orca["executionHost"] as? String
      notificationId = orca["notificationId"] as? String
      epoch = orca["notificationEpoch"] as? String
      seq = orca["notificationSeq"] as? Int
      source = orca["source"] as? String
      agentState = orca["agentState"] as? String
    }

    /// The server behind the desktop it came from; a folder reached over SSH is still the desktop's own.
    var server: String? { executionHost.flatMap { $0.hasPrefix("runtime:") ? $0 : nil } }

    var identity: AlertIdentity? { AlertIdentity(id: notificationId, epoch: epoch, seq: seq) }

    func isFrom(_ paired: PairedHost) -> Bool {
      if let fingerprint { return fingerprint == paired.fingerprint }
      return host == paired.id
    }
  }

  /// Whether an alert should stay quiet while the app is open. One from a desktop no longer paired leads
  /// nowhere, and the phone can't turn it off there.
  private func isSuppressed(_ alert: Payload) -> Bool {
    let settings = Settings.current
    guard settings.enabled, settings.filter.allows(source: alert.source, agentState: alert.agentState),
      let host = model?.hosts.first(where: alert.isFrom)
    else { return true }
    if Self.suppressesWhileViewing(alert, host: host) { return true }
    guard let identity = alert.identity else { return false }
    return dismissals.covers(identity, fingerprint: host.fingerprint ?? "")
  }

  /// How an alert that arrives while the app is open shows.
  fileprivate func presentation(of userInfo: [AnyHashable: Any]) -> UNNotificationPresentationOptions {
    let sound: UNNotificationPresentationOptions = Settings.current.filter.sound ? [.sound] : []
    guard let alert = Payload(userInfo) else { return [.banner, .list, .sound] }
    guard !isSuppressed(alert) else { return [] }
    if let epoch = alert.epoch, let seq = alert.seq {
      let key = [alert.fingerprint ?? "", epoch, alert.notificationId ?? "", String(seq)].joined(separator: "\n")
      guard !shown.contains(key) else { return [] }
      shown.append(key)
      if shown.count > 512 { shown.removeFirst() }
    }
    return sound.union([.banner, .list])
  }

  /// The link that opens what a tapped alert is about; nil when its desktop is no longer paired.
  fileprivate func link(for userInfo: [AnyHashable: Any]) -> URL? {
    guard let alert = Payload(userInfo), var components = URLComponents(string: "orca://open") else { return nil }
    // At launch the paired desktops are still loading; the id the gateway echoes is enough.
    guard let host = model?.hosts.first(where: alert.isFrom)?.id ?? (model?.loaded == true ? nil : alert.host) else { return nil }
    components.queryItems = [URLQueryItem(name: "host", value: host.uuidString)]
    if let server = alert.server { components.queryItems?.append(URLQueryItem(name: "server", value: server)) }
    switch AlertDestination(worktreeId: alert.worktreeId, paneKey: alert.paneKey) {
    case .host: break
    case .botGroup(let id): components.queryItems?.append(URLQueryItem(name: "group", value: id))
    case .workspace(let id, let paneKey):
      components.queryItems?.append(URLQueryItem(name: "worktree", value: Self.workspaceId(id)))
      if let paneKey { components.queryItems?.append(URLQueryItem(name: "pane", value: paneKey)) }
    }
    return components.url
  }

  /// Development-signed builds get sandbox tokens; the provisioning profile says which this is.
  private static let sandbox: Bool = {
    guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
      let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .isoLatin1),
      let key = text.range(of: "<key>aps-environment</key>")
    else {
      #if targetEnvironment(simulator)
        return true
      #else
        // No profile is an App Store or TestFlight build.
        return false
      #endif
    }
    return text[key.upperBound...].prefix(80).contains("development")
  }()
}

extension PushCenter: UNUserNotificationCenterDelegate {
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    // userInfo is a plain property list; it is only read on the main actor to compare against the screen.
    nonisolated(unsafe) let info = notification.request.content.userInfo
    DispatchQueue.main.async { completionHandler(PushCenter.shared.presentation(of: info)) }
  }

  /// A tapped notification opens its workspace. The completion-handler form, answered on the main thread:
  /// the async form finishes off it, and UIKit aborts when told the tap was handled from another thread.
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    nonisolated(unsafe) let info = response.notification.request.content.userInfo
    DispatchQueue.main.async {
      if let url = PushCenter.shared.link(for: info) { NotificationCenter.default.post(name: .orcaOpenURL, object: url) }
      completionHandler()
    }
  }
}

extension PairedHost {
  /// The desktop as its pushes name it.
  var fingerprint: String? { HostFingerprint.derive(publicKeyB64: publicKeyB64) }
}

extension Notification.Name {
  /// An orca:// link to open from inside the app, such as a tapped notification's workspace.
  static let orcaOpenURL = Notification.Name("orca.openURL")
}
