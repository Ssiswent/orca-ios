import OrcaCore
import UIKit

/// "Worker · Closes in 1:42 · Keep open" over a finished worker's tab (MobileWorkerAutoCloseStrip.tsx).
final class WorkerAutoCloseStrip: UIVisualEffectView {
  private let api: HostAPI
  private let badge = TextLabel(size: 12, weight: .semibold, color: Palette.textSecondary)
  private let countdown = TextLabel(size: 13, color: Palette.textPrimary)
  private var subject: TabSubject?
  private var pollTask: Task<Void, Never>?
  private var tickTask: Task<Void, Never>?
  private(set) var state: WorkerAutoClose? {
    didSet { if state != oldValue { update() } }
  }

  init(api: HostAPI) {
    self.api = api
    let glass = UIGlassEffect(style: .regular)
    glass.isInteractive = true
    super.init(effect: glass)
    cornerConfiguration = .capsule()
    translatesAutoresizingMaskIntoConstraints = false
    isHidden = true
    badge.text = String(localized: "session.workerAutoClose.badge", defaultValue: "Worker")
    badge.accessibilityLabel = String(localized: "session.workerAutoClose.badgeTooltip", defaultValue: "Orchestration worker")
    countdown.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    var configuration = UIButton.Configuration.plain()
    configuration.title = String(localized: "session.workerAutoClose.keepOpen", defaultValue: "Keep open")
    configuration.baseForegroundColor = Palette.accentBlue
    configuration.contentInsets = .init(top: 8, leading: 8, bottom: 8, trailing: 12)
    configuration.titleTextAttributesTransformer = .init { attributes in
      var attributes = attributes
      attributes.font = .systemFont(ofSize: 13, weight: .semibold)
      return attributes
    }
    let keep = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.setKept(true) })
    let row = UIStackView(arrangedSubviews: [badge, countdown, keep])
    row.spacing = Spacing.sm
    row.alignment = .center
    row.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(row)
    row.pin(to: contentView, insets: UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 0))
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit {
    pollTask?.cancel()
    tickTask?.cancel()
  }

  /// Follows the tab on screen; nil while there is none, or the page is covered.
  func follow(_ next: TabSubject?) {
    guard next != subject || (next != nil && pollTask == nil) else { return }
    if next != subject { state = nil }
    subject = next
    pollTask?.cancel()
    pollTask = nil
    guard let next else { return }
    let api = api
    pollTask = Task { [weak self] in
      while !Task.isCancelled {
        let read = await api.workerAutoClose(next)
        guard !Task.isCancelled, let self, self.subject == next else { return }
        self.state = read
        guard (try? await Task.sleep(for: read?.pollInterval ?? .seconds(60))) != nil else { return }
      }
    }
  }

  func pause() {
    pollTask?.cancel()
    pollTask = nil
    tickTask?.cancel()
    tickTask = nil
  }

  func resume() {
    follow(subject)
    update()
  }

  func setKept(_ keep: Bool) {
    guard let subject else { return }
    if keep { state = .keptOpen }
    Task { [weak self, api] in
      let next = (try? await api.keepWorkerOpen(subject, keep)) ?? nil
      let settled = next == nil ? await api.workerAutoClose(subject) : next
      guard let self, self.subject == subject else { return }
      self.state = settled
    }
  }

  private func update() {
    let closes = state?.closesAt
    isHidden = closes == nil
    badge.isHidden = state?.isBound == true
    tickTask?.cancel()
    tickTask = nil
    guard let closes else { return }
    tickTask = Task { [weak self] in
      while !Task.isCancelled {
        self?.countdown.text = String(
          format: String(localized: "session.workerAutoClose.finished", defaultValue: "Closes in %1$@"),
          WorkerAutoClose.countdown(to: closes, now: Date()))
        guard self != nil, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
      }
    }
  }
}
