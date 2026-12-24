import UIKit

/// One page in place of another without a push: the old one goes as a picture that fades while the new one eases in
/// under it.
@MainActor
enum PageTurn {
  /// Changes the page in `place` with `change`, which returns the new one; it comes from `way`, in points.
  static func run(in host: UIView, over place: CGRect, below: UIView? = nil, from way: CGVector, _ change: () -> UIView?) {
    let old = host.window == nil || place.isEmpty
      ? nil : host.resizableSnapshotView(from: place, afterScreenUpdates: false, withCapInsets: .zero)
    let page = change()
    guard let old else { return }
    old.frame = place
    old.isUserInteractionEnabled = false
    if let below, below.superview === host { host.insertSubview(old, belowSubview: below) } else { host.addSubview(old) }
    let still = UIAccessibility.isReduceMotionEnabled
    if !still {
      UIView.performWithoutAnimation {
        host.layoutIfNeeded()
        page?.transform = CGAffineTransform(translationX: way.dx, y: way.dy)
      }
    }
    UIView.animate(springDuration: 0.36, bounce: 0, options: [.allowUserInteraction]) { page?.transform = .identity }
    UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
      old.alpha = 0
      if !still { old.transform = CGAffineTransform(translationX: -way.dx * 0.6, y: -way.dy * 0.6) }
    } completion: { _ in old.removeFromSuperview() }
  }
}
