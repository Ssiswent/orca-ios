import OrcaCore
import UIKit

/// A list that marks the row whose page is open beside it on a wide screen, or above it half open like a laptop.
@MainActor
protocol OpenRowList: UIViewController {
  /// The page on show changed: the rows on screen are drawn again.
  func showOpenRow()
}

extension UIViewController {
  /// The page open next to this list, if both are on screen.
  private var pageBeside: UIViewController? {
    if let session = parent as? SessionViewController { return session }
    return (splitViewController as? ColumnsController)?.detailPage
  }

  func isOpen(workspace id: String, on session: HostSession) -> Bool {
    guard let page = pageBeside as? SessionViewController else { return false }
    return page.worktreeId == id && page.session === session
  }

  func isOpen(agent row: AgentListRow) -> Bool {
    guard let page = pageBeside as? SessionViewController, page.worktreeId == row.worktreeId, page.session.host.id == row.hostId
    else { return false }
    return page.shows(sessionId: row.agent.orcaSessionId, paneKey: row.agent.paneKey)
  }

  func isOpen(group id: String, on session: HostSession) -> Bool {
    guard let page = pageBeside as? BotGroupViewController else { return false }
    return page.groupId == id && page.session === session
  }

  func isOpen(sharedAgent id: String) -> Bool { (pageBeside as? SharedAgentViewController)?.shareId == id }

  /// A row's background: `color`, raised while its page is open next to the list.
  func rowBackground(_ color: UIColor = Palette.bgBase, isOpen: Bool = false) -> UIBackgroundConfiguration {
    var background = UIBackgroundConfiguration.listCell()
    background.backgroundColor = isOpen ? Palette.bgRaised : color
    return background
  }

  /// Tells every list under this page.
  func openRowChanged() {
    (self as? OpenRowList)?.showOpenRow()
    children.forEach { $0.openRowChanged() }
  }
}

extension UICollectionViewDiffableDataSource {
  /// Draws the rows on screen again, in place.
  func redraw(_ collection: UICollectionView) {
    var snapshot = snapshot()
    let shown = collection.indexPathsForVisibleItems.compactMap(itemIdentifier).filter { snapshot.indexOfItem($0) != nil }
    guard !shown.isEmpty else { return }
    snapshot.reconfigureItems(shown)
    apply(snapshot, animatingDifferences: false)
  }
}
