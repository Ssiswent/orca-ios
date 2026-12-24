import OrcaCore
import UIKit

/// The dictation whose chat or terminal is off screen (MobileDictationPill.tsx): tap to go back; ✕ and Stop work from
/// here, and a failure stays until Retry or ✕. It floats over every screen, clear of the composer and the bars there.
final class DictationPill: UIView {
  static let shared = DictationPill()

  private let glass = UIVisualEffectView()
  private let body = UIButton(configuration: .plain())
  private let levels = DictationLevelsView()
  private let alert = LucideView(.circleAlert, size: 18, strokeWidth: 2.2, color: Palette.statusRed)
  private let name = TextLabel(size: 15, weight: .semibold)
  private let status = TextLabel(size: 12, color: Palette.textSecondary, tabular: true)
  private let place = UIImageView()
  private let cancel: UIButton
  private let stop = UIButton(configuration: .plain())
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let retry = UIButton(configuration: .plain())
  private var bottom: NSLayoutConstraint?
  private var clock: Timer?

  private init() {
    let dictation = Dictation.shared
    cancel = ChatTrayCard.iconButton(.x, label: "", color: Palette.textPrimary) { dictation.cancel() }
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    let effect = UIGlassEffect()
    effect.isInteractive = true
    glass.effect = effect
    glass.cornerConfiguration = .capsule()
    glass.translatesAutoresizingMaskIntoConstraints = false
    addSubview(glass)
    glass.pin(to: self)
    place.tintColor = Palette.textMuted
    place.contentMode = .center
    stop.configuration?.image = UIImage(
      systemName: "stop.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold))
    stop.configuration?.baseForegroundColor = Palette.statusRed
    stop.accessibilityLabel = String(localized: "dictation.controls.stop", defaultValue: "Stop and insert")
    stop.addAction(UIAction { _ in dictation.finish() }, for: .primaryActionTriggered)
    retry.configuration?.title = String(localized: "dictation.controls.retryShort", defaultValue: "Retry")
    retry.configuration?.baseForegroundColor = Palette.accentBlue
    retry.accessibilityLabel = String(localized: "dictation.controls.retry", defaultValue: "Retry dictation")
    retry.addAction(UIAction { _ in dictation.retry() }, for: .primaryActionTriggered)
    let line = UIStackView(arrangedSubviews: [status, place, UIView()])
    line.spacing = 5
    line.alignment = .center
    let names = UIStackView(arrangedSubviews: [name, line])
    names.axis = .vertical
    names.spacing = 1
    spinner.keepWidth()
    let row = UIStackView(arrangedSubviews: [levels, alert, names, cancel, stop, spinner, retry])
    row.alignment = .center
    row.spacing = Spacing.md
    row.setCustomSpacing(0, after: cancel)
    row.translatesAutoresizingMaskIntoConstraints = false
    glass.contentView.addSubview(row)
    body.translatesAutoresizingMaskIntoConstraints = false
    body.addAction(
      UIAction { _ in
        guard let link = dictation.home?.link else { return }
        NotificationCenter.default.post(name: .orcaOpenURL, object: link)
      }, for: .primaryActionTriggered)
    glass.contentView.addSubview(body)
    for view in [levels, alert, names, line] as [UIView] { view.isUserInteractionEnabled = false }
    name.lineBreakMode = .byTruncatingTail
    names.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    for view in [cancel, stop, spinner, retry] as [UIView] {
      view.setContentHuggingPriority(.required, for: .horizontal)
      view.setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: 56),
      row.topAnchor.constraint(equalTo: topAnchor),
      row.bottomAnchor.constraint(equalTo: bottomAnchor),
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.sm),
      levels.widthAnchor.constraint(equalToConstant: 28),
      levels.heightAnchor.constraint(equalToConstant: 22),
      stop.widthAnchor.constraint(equalToConstant: 44),
      stop.heightAnchor.constraint(equalToConstant: 44),
      spinner.widthAnchor.constraint(equalToConstant: 44),
      body.topAnchor.constraint(equalTo: topAnchor),
      body.bottomAnchor.constraint(equalTo: bottomAnchor),
      body.leadingAnchor.constraint(equalTo: leadingAnchor),
      body.trailingAnchor.constraint(equalTo: cancel.leadingAnchor),
    ])
    for name in [UIResponder.keyboardDidShowNotification, UIResponder.keyboardDidHideNotification] {
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { DictationPill.shared.settle(animated: true) }
      }
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func hear(_ level: Double) { levels.push(level) }

  /// Shows, redraws or takes away the pill as the dictation stands.
  func update() {
    let dictation = Dictation.shared
    clock?.invalidate()
    clock = nil
    guard dictation.isAway, dictation.phase != .idle, let home = dictation.home else { return leave() }
    guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
    var reason: String?
    var says: String?
    switch dictation.phase {
    case .idle: break
    case .starting: says = String(localized: "dictation.pill.starting", defaultValue: "Starting")
    case .recording: break
    case .finishing: says = String(localized: "dictation.pill.finishing", defaultValue: "Finishing")
    case .kept(let why):
      reason = why + " · " + String(localized: "dictation.failure.recordingKept", defaultValue: "Recording kept")
    }
    let failed = reason != nil, busy = dictation.phase == .finishing
    let stopped = String(localized: "dictation.pill.stopped", defaultValue: "Dictation stopped")
    name.text = failed ? stopped : home.title
    alert.isHidden = !failed
    levels.isHidden = failed
    place.isHidden = dictation.phase != .recording
    place.image = (dictation.place == .phone ? Lucide.smartphone : .laptop).image(size: 13, strokeWidth: 2)
    stop.isHidden = failed || busy
    spinner.isHidden = !busy
    if busy { spinner.startAnimating() } else { spinner.stopAnimating() }
    retry.isHidden = !failed
    cancel.accessibilityLabel = failed
      ? String(localized: "dictation.controls.discard", defaultValue: "Discard recording")
      : String(localized: "dictation.controls.cancel", defaultValue: "Cancel dictation")
    body.accessibilityHint = String(localized: "dictation.pill.hint", defaultValue: "Double-tap to go back")
    status.text = reason ?? says
    body.accessibilityLabel = failed ? "\(stopped), \(home.title)" : home.title
    if superview !== window {
      levels.clear()
      window.addSubview(self)
      let low = bottomAnchor.constraint(equalTo: window.safeAreaLayoutGuide.bottomAnchor)
      bottom = low
      let side = leadingAnchor.constraint(equalTo: window.safeAreaLayoutGuide.leadingAnchor, constant: Spacing.lg)
      side.priority = .init(999)
      NSLayoutConstraint.activate([
        low, side, centerXAnchor.constraint(equalTo: window.safeAreaLayoutGuide.centerXAnchor),
        widthAnchor.constraint(lessThanOrEqualToConstant: 420),
      ])
      alpha = 0
      settle(animated: false)
      UIView.animate(withDuration: 0.2) { self.alpha = 1 }
    }
    tick()
    // The screens under it change too: it keeps clear of their bars.
    clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
      MainActor.assumeIsolated {
        DictationPill.shared.tick()
        DictationPill.shared.settle(animated: true)
      }
    }
  }

  private func leave() {
    guard superview != nil, alpha == 1 else { return }
    UIView.animate(withDuration: 0.2) { self.alpha = 0 } completion: { _ in
      if Dictation.shared.isAway { self.alpha = 1 } else { self.removeFromSuperview() }
    }
  }

  private func tick() {
    let dictation = Dictation.shared
    guard dictation.phase == .recording, let startedAt = dictation.startedAt, let home = dictation.home else { return }
    let seconds = max(0, Int(Date().timeIntervalSince(startedAt)))
    status.text =
      String(localized: "dictation.pill.listening", defaultValue: "Listening") + String(format: " · %d:%02d", seconds / 60, seconds % 60)
    body.accessibilityLabel = String(
      format: String(localized: "dictation.pill.label", defaultValue: "Dictation to %1$@, %2$@"), home.title,
      Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .wide)))
  }

  /// Above the lowest thing the screen in front keeps at its bottom: a composer, a terminal's keys, the tab bar.
  private func settle(animated: Bool) {
    guard let window = superview as? UIWindow, let bottom else { return }
    window.bringSubviewToFront(self)
    let floor = window.bounds.height - window.safeAreaInsets.bottom
    var top = floor
    func look(_ view: UIView) {
      guard view !== self, !view.isHidden, view.alpha > 0.01 else { return }
      if view is ChatComposerView || view is TerminalToolbar || view is UITabBar {
        let frame = view.convert(view.bounds, to: window)
        // Only a bar across the bottom counts, not a rail at the side.
        if frame.width > frame.height, frame.maxY > window.bounds.height / 2, frame.minY < window.bounds.height, frame.minX < window.bounds.maxX,
          frame.maxX > 0
        {
          top = min(top, frame.minY)
        }
        return
      }
      view.subviews.forEach(look)
    }
    look(window)
    let constant = min(0, top - floor) - Spacing.sm
    guard bottom.constant != constant else { return }
    bottom.constant = constant
    if animated { UIView.animate(withDuration: 0.25) { window.layoutIfNeeded() } }
  }
}
