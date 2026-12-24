import UIKit

/// Half open like a laptop, a workspace is read above the crease and typed into below it.
extension SessionViewController {
  func followCrease() {
    guard isViewLoaded, let current, current.view.superview === content else { return }
    creaseTyping.follow(current === terminals ? terminals.focused : current as? CreaseTyper, in: view)
    // Several terminals share the upper half; one alone, like a chat, puts its own keys below the crease.
    let bottom = current === terminals && terminals.isSplit ? view.typingCrease.map { $0.minY - view.bounds.maxY } ?? 0 : 0
    if let pageBottom, pageBottom.constant != bottom { pageBottom.constant = bottom }
  }
}
