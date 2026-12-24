import UIKit

/// Source control, files, a pull request or a bot's items beside the session or diff they belong to, where the screen
/// has room for both (an unfolded iPhone Duo, an iPad); the list steps aside meanwhile where three don't fit. Elsewhere
/// the caller pushes the page instead.
extension ColumnsController {
  private static let dockWidth: CGFloat = 340
  /// What the page beside keeps at the least.
  private static let mainWidth: CGFloat = 360

  private var dock: UINavigationController? { viewController(for: .inspector) as? UINavigationController }

  private var hasRoomForDock: Bool {
    !isCollapsed && detailPage != nil
      && view.safeAreaLayoutGuide.layoutFrame.width >= Self.dockWidth + Self.mainWidth
  }

  /// Shows `page` in the dock, or closes the dock when `name` is what it holds already. False without room.
  func toggleDock(_ page: UIViewController, name: String) -> Bool {
    guard hasRoomForDock else { return false }
    if isShowing(.inspector), dock?.restorationIdentifier == name {
      closeDock()
      return true
    }
    let close = UIBarButtonItem(
      systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.closeDock() })
    page.navigationItem.leftBarButtonItem = close
    let navigation = DockNavigationController(rootViewController: page)
    navigation.restorationIdentifier = name
    minimumInspectorColumnWidth = 320
    maximumInspectorColumnWidth = 480
    fitDock()
    setViewController(navigation, for: .inspector)
    show(.inspector)
    return true
  }

  func isDocked(_ name: String) -> Bool { hasRoomForDock && isShowing(.inspector) && dock?.restorationIdentifier == name }

  func closeDock() {
    guard dock != nil else { return }
    hide(.inspector)
    setViewController(nil, for: .inspector)
  }

  /// The dock's pages, to go on top of the page they belong to as the columns become one.
  func takeDockedPages() -> [UIViewController] {
    guard isShowing(.inspector), let dock else { return [] }
    let pages = dock.viewControllers
    pages.first?.navigationItem.leftBarButtonItem = nil
    dock.setViewControllers([], animated: false)
    return pages
  }

  /// The dock belongs to the page beside it, and to a screen wide enough for both.
  func trimDock() {
    guard dock != nil else { return }
    if hasRoomForDock { fitDock() } else { closeDock() }
  }

  /// Held partly open like a book, the dock is the half past the crease.
  private func fitDock() {
    let width = bookCrease.map { view.safeAreaLayoutGuide.layoutFrame.maxX - $0.maxX } ?? Self.dockWidth
    if preferredInspectorColumnWidth != width { preferredInspectorColumnWidth = width }
  }
}

/// The dock's own stack: a diff or a file opens in it, another session takes the page beside it.
private final class DockNavigationController: UINavigationController {
  override func pushViewController(_ viewController: UIViewController, animated: Bool) {
    if viewController is SessionViewController, let columns = splitViewController as? ColumnsController {
      return columns.showDetail(viewController)
    }
    super.pushViewController(viewController, animated: animated)
  }
}

extension UIViewController {
  /// Opens a page that goes with this one: beside it with room, else over it.
  func openAlongside(_ page: UIViewController, as name: String) {
    if let columns = splitViewController as? ColumnsController, columns.detailNavigation === navigationController, columns.toggleDock(page, name: name)
    {
      return
    }
    navigationController?.pushViewController(page, animated: true)
  }
}
