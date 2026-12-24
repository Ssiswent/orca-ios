import UIKit

/// Half open like a laptop, a workspace is read above the crease and typed into below it.
extension SessionViewController {
  func followCrease() {
    guard isViewLoaded, let current, current.view.superview === content else { return }
    if main == nil {
      let front = split.front
      creaseTyping.follow(front.current === front.terminals ? front.terminals.focused : front.current as? CreaseTyper, in: view)
    }
    // Several terminals share the upper half; one alone, like a chat, puts its own keys below the crease.
    let bottom = current === terminals && terminals.isSplit ? view.typingCrease.map { $0.minY - view.bounds.maxY } ?? 0 : 0
    if let pageBottom, pageBottom.constant != bottom { pageBottom.constant = bottom }
    if workspaceVisible, main == nil { immersion.update(self) }
  }

  /// The bars make way for a composer pulled up over them.
  func fadeBars(restoring: Bool = false) {
    if let main { return main.fadeBars(restoring: restoring) }
    let written = [self, split.second].compactMap { ($0?.current as? ChatViewController)?.composer.fullScreenProgress }.max() ?? 0
    let shown = restoring ? 1 : 1 - written
    if let bar = fadedBar, bar !== navigationController?.navigationBar {
      bar.alpha = 1
      fadedBar = nil
    }
    if shown < 1 { fadedBar = navigationController?.navigationBar }
    fadedBar?.alpha = shown
    if shown == 1 { fadedBar = nil }
    immersion.fade(shown)
    strip.alpha = immersion.isOn ? 0 : shown
    workerStrip.alpha = shown
  }

  /// The tabs go with the bar above them.
  func showStrip(_ shown: Bool) {
    strip.alpha = shown ? 1 : 0
    strip.isUserInteractionEnabled = shown
    strip.accessibilityElementsHidden = !shown
    stripTop?.constant = shown ? 0 : -SessionTabStrip.height
    split.second?.additionalSafeAreaInsets.top = shown ? SessionTabStrip.height : 0
    if let second = split.second {
      // Only the one typed into hears of the keyboard by itself.
      for pane in [self, second] { pane.current?.viewIfLoaded?.setNeedsLayout() }
    }
    if main == nil, current is ChatViewController { current?.additionalSafeAreaInsets.top = shown ? SessionTabStrip.height : 0 }
  }
}
