import UIKit

/// The thin line under the navigation bar that sweeps while what is on screen is read again in the background
/// (NavBarRefreshLine, refresh-hint.ts). A quick read never shows it, and once shown it stays long enough to be seen.
final class RefreshLine: UIView {
  private let segment = UIView()
  private var change: Task<Void, Never>?
  private var shownAt: Date?
  private var isRefreshing = false

  /// Sits at the top of `view`'s safe area; in a scroll view it stays there while the content moves.
  init(over view: UIView) {
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    isHidden = true
    clipsToBounds = true
    layer.zPosition = 1
    translatesAutoresizingMaskIntoConstraints = false
    segment.backgroundColor = Palette.textSecondary
    segment.layer.cornerRadius = 1
    addSubview(segment)
    view.addSubview(self)
    NSLayoutConstraint.activate([
      topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      heightAnchor.constraint(equalToConstant: 2),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// `refreshing`: rows are on screen and newer ones are being read. A page with nothing to show has its own spinner.
  func set(_ refreshing: Bool) {
    guard refreshing != isRefreshing else { return }
    isRefreshing = refreshing
    change?.cancel()
    let wait = refreshing ? 0.4 : shownAt.map { max(0, 0.4 + $0.timeIntervalSinceNow) } ?? 0
    guard refreshing == isHidden else { return }
    change = Task { [weak self] in
      guard (try? await Task.sleep(for: .seconds(wait))) != nil, let self else { return }
      self.isHidden = !refreshing
      self.shownAt = refreshing ? Date() : nil
      self.sweep()
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let still = UIAccessibility.isReduceMotionEnabled
    segment.alpha = still ? 0.45 : 1
    let frame = CGRect(x: 0, y: 0, width: bounds.width * (still ? 1 : 0.28), height: bounds.height)
    guard segment.bounds.size != frame.size else { return }
    segment.frame = frame
    sweep()
  }

  // Leaving the screen drops the animation.
  override func didMoveToWindow() {
    super.didMoveToWindow()
    sweep()
  }

  private func sweep() {
    segment.layer.removeAllAnimations()
    guard !isHidden, window != nil, !UIAccessibility.isReduceMotionEnabled, segment.bounds.width > 0 else { return }
    let move = CABasicAnimation(keyPath: "transform.translation.x")
    move.fromValue = -segment.bounds.width
    move.toValue = segment.bounds.width * 3.6
    move.duration = 1.4
    move.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.55, 1)
    move.repeatCount = .infinity
    segment.layer.add(move, forKey: "sweep")
  }
}
