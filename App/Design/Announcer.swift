import UIKit

/// What VoiceOver says about something that happened off to the side of where it is reading.
@MainActor
enum Announcer {
  private static var last: (text: String, at: Date)?
  private static var becameActiveAt = Date.distantPast

  static func say(_ text: String) {
    guard UIAccessibility.isVoiceOverRunning, !text.isEmpty else { return }
    // A copy that shows its own note would be said twice.
    if let last, last.text == text, last.at.timeIntervalSinceNow > -1.5 { return }
    last = (text, Date())
    UIAccessibility.post(notification: .announcement, argument: text)
  }

  /// "Copied" for every copy this app makes, whichever button or menu made it (use-mobile-copy-feedback.tsx).
  static func followCopies() {
    let center = NotificationCenter.default
    center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { becameActiveAt = Date() }
    }
    center.addObserver(forName: UIPasteboard.changedNotification, object: UIPasteboard.general, queue: .main) { _ in
      Task { @MainActor in
        // A menu closing moves the focus, and that speech would cut this one off.
        try? await Task.sleep(for: .milliseconds(400))
        // Coming back to the app reports what another app copied meanwhile.
        guard UIApplication.shared.applicationState == .active, becameActiveAt.timeIntervalSinceNow < -1.5 else { return }
        say(String(localized: "common.copied", defaultValue: "Copied"))
      }
    }
  }
}
