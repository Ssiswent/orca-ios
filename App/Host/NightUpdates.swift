import BackgroundTasks
import OrcaCore
import UIKit
import UserNotifications

/// Desktops to bring onto a newer Orca overnight. The desktop has no timer for this, so the system wakes this app in
/// the small hours; it restarts Orca only when nothing there would stop, and tries again later otherwise.
@MainActor @Observable
final class NightUpdates {
  static let shared = NightUpdates()

  enum Miss: String, Codable { case busy, away, failed }

  struct Plan: Codable, Equatable {
    var version: String
    /// Why the last night went by without it.
    var miss: Miss?
  }

  private(set) var plans: [PairedHost.ID: Plan]
  @ObservationIgnored private static let task = "com.thm.orcaios.night-update"
  @ObservationIgnored private static let key = "orca.nightUpdates"

  private init() {
    plans = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([PairedHost.ID: Plan].self, from: $0) } ?? [:]
  }

  /// Before launch finishes, as the system asks.
  func register() {
    BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.task, using: .main) { task in
      MainActor.assumeIsolated { NightUpdates.shared.run(task) }
    }
    if !plans.isEmpty { submit() }
  }

  func plan(_ version: String, for id: PairedHost.ID) {
    plans[id] = Plan(version: version)
    save()
    submit()
  }

  func cancel(_ id: PairedHost.ID) {
    guard plans.removeValue(forKey: id) != nil else { return }
    save()
    if plans.isEmpty { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.task) }
  }

  /// Off in Settings, the system never wakes the app.
  var canRun: Bool { UIApplication.shared.backgroundRefreshStatus == .available }

  private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(plans), forKey: Self.key) }

  private func submit() {
    let request = BGProcessingTaskRequest(identifier: Self.task)
    request.requiresNetworkConnectivity = true
    request.earliestBeginDate = NightHours.next(after: Date())
    do { try BGTaskScheduler.shared.submit(request) } catch { NSLog("night update not scheduled: %@", "\(error)") }
  }

  private func run(_ task: BGTask) {
    // Woken after sunrise, it waits for the next night.
    guard NightHours.contains(Date()), UIApplication.shared.applicationState != .active else {
      submit()
      return task.setTaskCompleted(success: true)
    }
    let work = Task {
      await updateAll()
      if !plans.isEmpty { submit() }
      if UIApplication.shared.applicationState == .background { await AppModel.shared.park() }
      task.setTaskCompleted(success: !Task.isCancelled)
    }
    task.expirationHandler = { work.cancel() }
  }

  private func updateAll() async {
    let model = AppModel.shared
    await model.load()
    for id in Array(plans.keys) where !Task.isCancelled {
      guard let session = model.session(for: id) else {
        // An unread Keychain is not a removed computer.
        if model.loaded, !model.credentialsUnavailable { cancel(id) }
        continue
      }
      guard await reach(session) else {
        note(.away, for: id)
        continue
      }
      let result = await session.orcaUpdate.updateQuietly()
      switch result {
      case .updated(let version):
        cancel(id)
        await tell(session, version)
      case .current: cancel(id)
      case .busy: note(.busy, for: id)
      case .failed: note(.failed, for: id)
      }
    }
  }

  private func note(_ miss: Miss, for id: PairedHost.ID) {
    guard plans[id] != nil else { return }
    plans[id]?.miss = miss
    save()
  }

  private func reach(_ session: HostSession) async -> Bool {
    await session.setParked(false)
    session.revive(.appResume)
    let deadline = ContinuousClock.now + .seconds(60)
    while ContinuousClock.now < deadline, !Task.isCancelled {
      if session.connectionState == .connected { return true }
      try? await Task.sleep(for: .milliseconds(500))
    }
    return false
  }

  private func tell(_ session: HostSession, _ version: String) async {
    let content = UNMutableNotificationContent()
    content.title = session.name
    content.body = String(format: String(localized: "orcaios.hostUpdate.updated", defaultValue: "Orca was updated to %1$@ overnight"), version)
    try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "night-update-\(session.host.id)", content: content, trigger: nil))
  }
}
