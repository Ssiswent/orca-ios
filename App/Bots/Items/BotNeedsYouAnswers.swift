import Observation
import OrcaCore
import UIKit

/// An answer given on a Needs you row (items/needs-you-held-answers.ts): the row hides at once and the answer waits
/// out its Undo, since no host can take one back. It goes early when another is given, the list closes or the app
/// leaves the screen. A failed send brings the row back and says why.
@MainActor
@Observable
final class BotNeedsYouAnswers {
  static let shared = BotNeedsYouAnswers()

  private struct Entry {
    var id = UUID()
    /// The request inside the row, so the next one of the same chat or worker still shows.
    var request: String?
    var sent = false
    var send: () async -> String?
    var timer: Task<Void, Never>?
  }

  private var entries: [String: Entry] = [:]
  @ObservationIgnored private var background: (any NSObjectProtocol)?

  static func key(_ item: BotItem) -> String { "item:\(item.uid)@\(item.question?.eventId ?? "")" }

  func hides(_ key: String) -> Bool { entries[key] != nil }
  func holds(request: String) -> Bool { entries.values.contains { $0.request == request } }

  /// `send` answers nil once the host took it, else why it didn't ("" when it said so itself).
  func hold(_ key: String, request: String? = nil, toast: String, send: @escaping () async -> String?) {
    flush()
    if background == nil {
      background = NotificationCenter.default.addObserver(
        forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
      ) { _ in MainActor.assumeIsolated { BotNeedsYouAnswers.shared.flush() } }
    }
    var entry = Entry(request: request, send: send)
    let id = entry.id
    entry.timer = Task { [weak self] in
      guard (try? await Task.sleep(for: .seconds(5))) != nil else { return }
      self?.commit(key, id)
    }
    entries[key] = entry
    BotUndoToast.show(toast) { [weak self] in
      guard let self else { return }
      guard let entry = entries[key], entry.id == id, !entry.sent else {
        return Toast.shared.show(String(localized: "bots.needs.alreadySent", defaultValue: "It was already sent."))
      }
      entry.timer?.cancel()
      entries[key] = nil
    }
  }

  /// Sends every held answer now.
  func flush() {
    BotUndoToast.hide()
    for (key, entry) in entries where !entry.sent { commit(key, entry.id) }
  }

  private func commit(_ key: String, _ id: UUID) {
    guard let entry = entries[key], entry.id == id, !entry.sent else { return }
    entry.timer?.cancel()
    entries[key]?.sent = true
    let assertion = UIApplication.shared.beginBackgroundTask()
    Task {
      let failure = await entry.send()
      if let failure {
        if entries[key]?.id == id { entries[key] = nil }
        if !failure.isEmpty { Toast.shared.show(failure, kind: .error) }
      } else {
        // The host's reads move on well within this; a later ask has a key of its own.
        Task {
          try? await Task.sleep(for: .seconds(30))
          if entries[key]?.id == id { entries[key] = nil }
        }
      }
      UIApplication.shared.endBackgroundTask(assertion)
    }
  }
}

/// A line at the bottom of the screen with Undo, up as long as the action it names can be taken back.
@MainActor
enum BotUndoToast {
  private static weak var current: UIView?

  static func show(_ text: String, undo: @escaping () -> Void) {
    hide()
    guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
    let glass = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    glass.cornerConfiguration = .capsule()
    let label = TextLabel(text, size: 15, color: Palette.textPrimary, lines: 2)
    // On one line wherever the screen is wide enough.
    label.preferredMaxLayoutWidth = window.safeAreaLayoutGuide.layoutFrame.width - 140
    let button = UIButton(
      configuration: .plain(),
      primaryAction: UIAction(title: String(localized: "bots.access.undo", defaultValue: "Undo")) { _ in
        Haptics.select()
        hide()
        undo()
      })
    button.tintColor = Palette.accentBlue
    button.setContentCompressionResistancePriority(.required, for: .horizontal)
    button.setContentHuggingPriority(.required, for: .horizontal)
    let row = UIStackView(arrangedSubviews: [label, button])
    row.alignment = .center
    row.spacing = Spacing.sm
    row.translatesAutoresizingMaskIntoConstraints = false
    glass.contentView.addSubview(row)
    glass.translatesAutoresizingMaskIntoConstraints = false
    window.addSubview(glass)
    NSLayoutConstraint.activate([
      row.topAnchor.constraint(equalTo: glass.contentView.topAnchor, constant: 4),
      row.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor, constant: -4),
      row.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor, constant: 18),
      row.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor, constant: -6),
      row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      glass.centerXAnchor.constraint(equalTo: window.centerXAnchor),
      glass.bottomAnchor.constraint(equalTo: window.safeAreaLayoutGuide.bottomAnchor, constant: -12),
      glass.widthAnchor.constraint(lessThanOrEqualTo: window.safeAreaLayoutGuide.widthAnchor, constant: -32),
    ])
    current = glass
    UIAccessibility.post(notification: .announcement, argument: text)
    Task { [weak glass] in
      try? await Task.sleep(for: .seconds(5))
      glass?.removeFromSuperview()
    }
  }

  static func hide() {
    current?.removeFromSuperview()
    current = nil
  }
}
