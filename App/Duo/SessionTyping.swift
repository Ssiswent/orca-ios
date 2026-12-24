import UIKit

/// Half open like a laptop, a workspace is read above the crease and typed into below it.
extension SessionViewController {
  func followCrease() {
    guard isViewLoaded, let current, current.view.superview === content else { return }
    creaseTyping.follow(current === terminals ? terminals.focused : current as? CreaseTyper, in: view)
    // Several terminals share the upper half; one alone, like a chat, puts its own keys below the crease.
    let bottom = current === terminals && terminals.isSplit ? view.typingCrease.map { $0.minY - view.bounds.maxY } ?? 0 : 0
    if let pageBottom, pageBottom.constant != bottom { pageBottom.constant = bottom }
    if workspaceVisible { immersion.update(self) }
  }

  /// The tabs go with the bar above them.
  func showStrip(_ shown: Bool) {
    strip.alpha = shown ? 1 : 0
    strip.isUserInteractionEnabled = shown
    strip.accessibilityElementsHidden = !shown
    stripTop?.constant = shown ? 0 : -SessionTabStrip.height
    if current is ChatViewController { current?.additionalSafeAreaInsets.top = shown ? SessionTabStrip.height : 0 }
  }
}
