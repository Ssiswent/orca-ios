import OrcaCore
import UIKit

/// The lower half of a workspace while the device stands half open like a laptop: under the page's own controls, the
/// sessions to switch to. A page without controls of its own keeps to the upper half.
extension SessionViewController {
  func followCrease() {
    guard isViewLoaded, let current, current.view.superview === content else { return }
    guard let band = view.crease else {
      if let pageBottom, pageBottom.constant != 0 { pageBottom.constant = 0 }
      guard let shelf else { return }
      shelf.willMove(toParent: nil)
      shelf.view.removeFromSuperview()
      shelf.removeFromParent()
      self.shelf = nil
      shelfTop = nil
      return
    }
    // The keyboard takes the whole lower half, and the page's controls sit right over it.
    let typing = view.keyboardLayoutGuide.layoutFrame.minY < band.maxY
    // A tall composer leaves it a sliver.
    if let shelf { shelf.view.isHidden = typing || (1..<120).contains(shelf.view.frame.height) }
    let controls = (current === terminals ? (terminals.isSplit ? nil : terminals.focused) : current as? CreasePage)
    pageBottom?.constant = controls == nil ? band.minY - view.bounds.maxY : 0
    let anchor = controls?.controlsBottom
    guard shelf == nil || shelfBelow !== (controls ?? self) else { return }
    let shelf = self.shelf ?? makeShelf()
    self.shelf = shelf
    shelfBelow = controls ?? self
    shelfTop?.isActive = false
    shelfTop =
      anchor.map { shelf.view.topAnchor.constraint(equalTo: $0, constant: Spacing.sm) }
      ?? shelf.view.topAnchor.constraint(equalTo: view.topAnchor, constant: band.maxY)
    shelfTop?.isActive = true
  }

  private func makeShelf() -> AgentsViewController {
    let shelf = AgentsViewController()
    shelf.onOpen = { [weak self] in self?.show($1, on: $0) }
    addChild(shelf)
    shelf.view.translatesAutoresizingMaskIntoConstraints = false
    view.insertSubview(shelf.view, aboveSubview: content)
    NSLayoutConstraint.activate([
      shelf.view.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      shelf.view.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      shelf.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    shelf.didMove(toParent: self)
    return shelf
  }

  /// A session picked below: in this workspace its tab comes forward, else its workspace takes this one's place.
  private func show(_ row: AgentListRow, on host: HostSession) {
    if host === session, row.worktreeId == worktreeId {
      return focus(sessionId: row.agent.orcaSessionId, paneKey: row.agent.paneKey)
    }
    guard let navigationController else { return }
    let next = SessionViewController(
      session: host, worktreeId: row.worktreeId, sessionId: row.agent.orcaSessionId, paneKey: row.agent.paneKey)
    navigationController.setViewControllers(navigationController.viewControllers.dropLast() + [next], animated: false)
  }
}
