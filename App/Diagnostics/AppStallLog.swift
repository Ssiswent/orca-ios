import OrcaCore
import UIKit

/// The app's own log beside each desktop's (diagnostics/js-stall-watch.ts): the main thread falling seconds behind
/// while in front, and a last session that ended without leaving the foreground. Every report includes it.
@MainActor
final class AppStallLog {
  static let shared = AppStallLog()

  private static let hostId = "orca:native-app"
  private static let aliveKey = "orca.app.aliveAt"
  private static let tick: TimeInterval = 2
  private(set) var entries: [ConnectionLogEntry] = []
  private var timer: Timer?
  private var last = ContinuousClock.now
  private var ticks = 0
  /// Held one tick: leaving right after an overdue one means the app was away, not stalled.
  private var suspect: Duration?

  func start() {
    entries = PersistedConnectionLog.shared.load(hostId: Self.hostId)
    let aliveAt = UserDefaults.standard.double(forKey: Self.aliveKey)
    if aliveAt > 0 {
      append(
        "Last session ended without leaving the foreground",
        "Crashed, killed or hung; main thread last ran \(Date(timeIntervalSince1970: aliveAt).ISO8601Format())")
      UserDefaults.standard.removeObject(forKey: Self.aliveKey)
    }
    let center = NotificationCenter.default
    center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.watch() }
    }
    center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.stop() }
    }
    if UIApplication.shared.applicationState == .active { watch() }
  }

  private func watch() {
    guard timer == nil else { return }
    last = .now
    suspect = nil
    markAlive()
    timer = Timer.scheduledTimer(withTimeInterval: Self.tick, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.ticked() }
    }
  }

  private func stop() {
    timer?.invalidate()
    timer = nil
    UserDefaults.standard.removeObject(forKey: Self.aliveKey)
  }

  private func ticked() {
    if let suspect {
      append("App stopped responding to taps", "A 2s timer fired \(suspect.components.seconds)s late")
      self.suspect = nil
    }
    let now = ContinuousClock.now
    let late = now - last - .seconds(Self.tick)
    last = now
    if late >= .seconds(3) { suspect = late }
    ticks += 1
    if ticks % 5 == 0 { markAlive() }
  }

  private func markAlive() { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.aliveKey) }

  private func append(_ message: String, _ detail: String) {
    entries.fold(ConnectionLogEntry(id: "app-\(UUID().uuidString)", level: .warn, message: message, detail: detail, code: .appStalled))
    entries = PersistedConnectionLog.trimmed(entries)
    PersistedConnectionLog.shared.save(hostId: Self.hostId, entries: entries)
  }
}
