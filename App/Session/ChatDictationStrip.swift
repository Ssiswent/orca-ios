import OrcaCore
import UIKit

/// What stands in for the composer's controls while it dictates: ✕, how loud and how long, where it is written out,
/// and Stop; after a failure, why, and Retry (MobileDictationLiveControls.tsx).
final class ChatDictationStrip: UIView {
  private let cancel: UIButton
  private let levels = DictationLevelsView()
  private let note = TextLabel(size: Typography.bodySize, color: Palette.textSecondary, lines: 1)
  private let kept = TextLabel(size: 12, color: Palette.textMuted, lines: 1)
  private let time = TextLabel(size: 14, color: Palette.textSecondary, tabular: true)
  private let place = UIImageView()
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let stop = UIButton(configuration: .plain())
  private let retry = UIButton(configuration: .glass())
  private var clock: Timer?

  init() {
    let dictation = Dictation.shared
    cancel = ChatTrayCard.iconButton(.x, label: "", color: Palette.textPrimary) { dictation.cancel() }
    super.init(frame: .zero)
    place.tintColor = Palette.textMuted
    place.contentMode = .center
    stop.configuration?.image = UIImage(
      systemName: "stop.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold))
    stop.configuration?.baseForegroundColor = Palette.statusRed
    stop.accessibilityLabel = String(localized: "dictation.controls.stop", defaultValue: "Stop and insert")
    stop.addAction(UIAction { _ in dictation.finish() }, for: .primaryActionTriggered)
    retry.configuration?.title = String(localized: "dictation.controls.retryShort", defaultValue: "Retry")
    retry.configuration?.cornerStyle = .capsule
    retry.configuration?.baseForegroundColor = Palette.textPrimary
    retry.accessibilityLabel = String(localized: "dictation.controls.retry", defaultValue: "Retry dictation")
    retry.addAction(UIAction { _ in dictation.retry() }, for: .primaryActionTriggered)
    let words = UIStackView(arrangedSubviews: [note, kept])
    words.axis = .vertical
    spinner.keepWidth()
    let row = UIStackView(arrangedSubviews: [cancel, levels, words, time, place, spinner, stop, retry])
    row.alignment = .center
    row.spacing = Spacing.sm
    row.setCustomSpacing(Spacing.md, after: levels)
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    for view in [time, place, stop, retry] as [UIView] {
      view.setContentHuggingPriority(.required, for: .horizontal)
      view.setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    levels.isAccessibilityElement = true
    levels.accessibilityTraits = .updatesFrequently
    NSLayoutConstraint.activate([
      row.topAnchor.constraint(equalTo: topAnchor),
      row.bottomAnchor.constraint(equalTo: bottomAnchor),
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.md),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.md),
      levels.heightAnchor.constraint(equalToConstant: 28),
      stop.widthAnchor.constraint(equalToConstant: 44),
      stop.heightAnchor.constraint(equalToConstant: 44),
      spinner.widthAnchor.constraint(equalToConstant: 44),
      place.widthAnchor.constraint(equalToConstant: 20),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Covers the controls under it, its gaps too.
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { bounds.contains(point) }

  /// Whether a finger let go here means cancel.
  func cancels(at point: CGPoint, in view: UIView) -> Bool {
    cancel.convert(cancel.bounds, to: view).insetBy(dx: -12, dy: -12).contains(point)
  }

  func hear(_ level: Double) { levels.push(level) }

  func update() {
    let dictation = Dictation.shared
    let computer = dictation.host?.name
    var says: String?
    var reason: String?
    switch dictation.phase {
    case .idle: break
    case .starting: says = String(localized: "dictation.controls.starting", defaultValue: "Starting dictation")
    case .recording where dictation.justMoved:
      says = computer.map { String(format: String(localized: "dictation.status.movedTo", defaultValue: "Moved to %1$@"), $0) }
        ?? String(localized: "dictation.status.movedToComputer", defaultValue: "Moved to the computer")
    case .recording: break
    case .finishing:
      if dictation.place == .phone {
        says = String(localized: "dictation.controls.finishing", defaultValue: "Finishing dictation")
      } else {
        says = computer.map { String(format: String(localized: "dictation.status.finishingOn", defaultValue: "Finishing on %1$@"), $0) }
          ?? String(localized: "dictation.status.finishingOnComputer", defaultValue: "Finishing on the computer")
      }
    case .kept(let why): reason = why
    }
    let recording = dictation.phase == .recording
    let failed = reason != nil
    note.text = reason ?? says
    note.textColor = failed ? Palette.statusRed : Palette.textSecondary
    note.isHidden = note.text == nil
    kept.text = String(localized: "dictation.failure.recordingKept", defaultValue: "Recording kept")
    kept.isHidden = !failed
    levels.isHidden = says != nil || failed
    time.isHidden = !recording
    place.isHidden = failed || dictation.phase == .starting
    place.image = (dictation.place == .phone ? Lucide.smartphone : .monitor).image(size: 16, strokeWidth: 2)
    stop.isHidden = !(recording || dictation.phase == .starting)
    let busy = dictation.phase == .finishing
    spinner.isHidden = !busy
    if busy { spinner.startAnimating() } else { spinner.stopAnimating() }
    retry.isHidden = !failed
    cancel.accessibilityLabel = failed
      ? String(localized: "dictation.controls.discard", defaultValue: "Discard recording")
      : String(localized: "dictation.controls.cancel", defaultValue: "Cancel dictation")
    clock?.invalidate()
    clock = nil
    if dictation.phase == .idle { levels.clear() }
    guard recording else { return }
    tick()
    clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
  }

  private func tick() {
    let dictation = Dictation.shared
    guard let startedAt = dictation.startedAt else { return }
    let seconds = max(0, Int(Date().timeIntervalSince(startedAt)))
    time.text = String(format: "%d:%02d", seconds / 60, seconds % 60)
    let duration = Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .wide))
    if dictation.place == .phone {
      levels.accessibilityLabel = String(
        format: String(localized: "dictation.controls.meterOnPhone", defaultValue: "Recording, %1$@, on this phone"), duration)
    } else if let computer = dictation.host?.name {
      levels.accessibilityLabel = String(
        format: String(localized: "dictation.controls.meterOn", defaultValue: "Recording, %1$@, on %2$@"), duration, computer)
    } else {
      levels.accessibilityLabel = String(
        format: String(localized: "dictation.controls.meterOnComputer", defaultValue: "Recording, %1$@, on the computer"), duration)
    }
  }
}

/// The last few seconds' loudness as bars, the newest at the right.
final class DictationLevelsView: UIView {
  private var levels: [Double] = []
  private static let step: CGFloat = 6

  init() {
    super.init(frame: .zero)
    backgroundColor = .clear
    contentMode = .redraw
    setContentHuggingPriority(.init(1), for: .horizontal)
    setContentCompressionResistancePriority(.init(1), for: .horizontal)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func push(_ level: Double) {
    levels.append(level)
    if levels.count > 200 { levels.removeFirst(100) }
    setNeedsDisplay()
  }

  func clear() {
    levels = []
    setNeedsDisplay()
  }

  override func draw(_ rect: CGRect) {
    Palette.textSecondary.setFill()
    let count = Int(bounds.width / Self.step)
    let shown = levels.suffix(count)
    for index in 0..<count {
      let missing = count - shown.count
      let level = index < missing ? 0 : shown[shown.startIndex + index - missing]
      // Speech sits low in the range; the root lifts it.
      let height = max(3, min(1, level.squareRoot() * 1.2) * bounds.height)
      let bar = CGRect(x: CGFloat(index) * Self.step, y: (bounds.height - height) / 2, width: 3, height: height)
      UIBezierPath(roundedRect: bar, cornerRadius: 1.5).fill()
    }
  }
}

extension ChatComposerView {
  var isDictating: Bool { dictationStrip != nil }

  /// Tap to listen, tap again to stop. Holding the mic listens until the finger lifts, and lifting it over ✕ throws it away.
  func startDictation(held: Bool = false) {
    let place = dictationPlace?()
    Dictation.shared.start(
      dictationListener(), host: place?.host, worktreeId: place?.worktreeId, held: held, home: held ? nil : dictationHome?())
    showDictation()
    dictationChanged()
  }

  private func dictationListener() -> Dictation.Listener {
    let late = onLateDictation
    return .init(
      onChange: { [weak self] in self?.dictationChanged() },
      onLevel: { [weak self] in self?.dictationStrip?.hear($0) },
      onText: { [weak self] text in
        self?.dictationChanged()
        // The chat may be gone by the time the words come; they wait in its draft.
        if let self { self.insertDictation(text) } else { late?(text) }
      },
      onProblem: { [weak self] message in
        self?.dictationChanged()
        if let self, self.window != nil { self.onError?(message) } else { Toast.shared.show(message, kind: .error) }
      },
      onNotice: { Toast.shared.show($0) },
      onSetup: { [weak self] host in
        self?.dictationChanged()
        self?.onDictationSetup?(host)
      })
  }

  /// Leaving the chat carries it on in a pill over the other screens.
  func leaveDictation() {
    if isDictating { Dictation.shared.leave() }
  }

  /// Back in the chat, or in a new copy of its screen.
  func resumeDictation() {
    guard let home = dictationHome?(), Dictation.shared.comeBack(to: home.key, dictationListener()) else { return }
    showDictation()
    dictationChanged()
  }

  func endDictation() {
    if isDictating { Dictation.shared.finish() }
  }

  @objc func micHeld(_ gesture: UILongPressGestureRecognizer) {
    switch gesture.state {
    case .began:
      if !isDictating { startDictation(held: true) }
    case .ended:
      guard isDictating else { return }
      if dictationStrip?.cancels(at: gesture.location(in: self), in: self) == true {
        Dictation.shared.cancel()
      } else {
        Dictation.shared.finish()
      }
    case .cancelled, .failed:
      endDictation()
    default: break
    }
  }

  private func insertDictation(_ words: String) {
    let (text, caret) = DictationText.insert(words, into: textView.text ?? "", at: textView.selectedRange)
    textView.text = text
    textView.selectedRange = NSRange(location: caret, length: 0)
    refresh()
    onDraftChange?()
  }
}
