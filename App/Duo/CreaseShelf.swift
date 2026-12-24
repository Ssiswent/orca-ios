import UIKit

/// A page to read that, half open like a laptop, keeps to the upper half with the list it was opened from below it.
@MainActor
protocol CreaseReader: UIViewController {
  var shelf: CreaseShelf { get set }
}

/// A list such pages open from, able to stand below one of them.
@MainActor
protocol CreaseLister: UIViewController {
  /// Another of the same list, at the same place.
  func another() -> UIViewController
}

/// The lower half under a `CreaseReader`: its list, with its own bar and its own way deeper. A file picked there takes
/// the reader's place; the shelf moves on to the new page, so the list stays as it was scrolled.
@MainActor
final class CreaseShelf {
  /// Where the page above ends: the crease with a list below it, else the page's own foot.
  let end = UILayoutGuide()
  private var endOffset: NSLayoutConstraint?
  private var list: ShelfNavigationController?
  private(set) var isUp = false

  /// Call once from `viewDidLoad`.
  func install(in page: CreaseReader) {
    page.view.addLayoutGuide(end)
    endOffset = end.topAnchor.constraint(equalTo: page.view.bottomAnchor)
    endOffset?.isActive = true
    page.registerForTraitChanges([CreaseTrait.self]) { (page: UIViewController, _) in page.view.setNeedsLayout() }
  }

  /// Call from `viewWillLayoutSubviews`. True when the list came or went.
  @discardableResult
  func follow(_ page: CreaseReader) -> Bool {
    guard let endOffset else { return false }
    let was = isUp
    if let band = page.view.crease, let navigation = page.parent as? UINavigationController, raise(over: page, in: navigation, at: band) {
      endOffset.constant = band.minY - page.view.bounds.height
      isUp = true
    } else {
      endOffset.constant = 0
      isUp = false
      drop()
    }
    return isUp != was
  }

  private func raise(over page: CreaseReader, in navigation: UINavigationController, at band: CGRect) -> Bool {
    if let list, list.parent === page { return true }
    let list: ShelfNavigationController
    if let known = self.list {
      list = known
    } else {
      // The lists the page was reached through, so the way back up is there as well.
      let below = navigation.viewControllers.prefix { $0 !== page }
      let trail = below.reversed().prefix { $0 is CreaseLister }.reversed().compactMap { ($0 as? CreaseLister)?.another() }
      guard !trail.isEmpty else { return false }
      list = ShelfNavigationController()
      list.setViewControllers(trail, animated: false)
    }
    self.list = list
    list.reader = page
    page.addChild(list)
    list.view.translatesAutoresizingMaskIntoConstraints = false
    page.view.addSubview(list.view)
    NSLayoutConstraint.activate([
      list.view.topAnchor.constraint(equalTo: page.view.topAnchor, constant: band.maxY),
      list.view.leadingAnchor.constraint(equalTo: page.view.leadingAnchor),
      list.view.trailingAnchor.constraint(equalTo: page.view.trailingAnchor),
      list.view.bottomAnchor.constraint(equalTo: page.view.bottomAnchor),
    ])
    list.didMove(toParent: page)
    return true
  }

  private func drop() {
    guard let list else { return }
    detach()
    list.reader = nil
    self.list = nil
  }

  private func detach() {
    guard let list, list.parent != nil else { return }
    list.willMove(toParent: nil)
    list.view.removeFromSuperview()
    list.removeFromParent()
  }

  /// Takes the list along to the page that follows.
  fileprivate func hand(to next: CreaseReader) {
    detach()
    next.shelf.list = list
    list = nil
  }
}

/// The list below the crease. What it opens to read goes above; its own folders and commits open in place, and
/// anything else takes the whole screen.
final class ShelfNavigationController: UINavigationController {
  fileprivate weak var reader: CreaseReader?

  override func pushViewController(_ viewController: UIViewController, animated: Bool) {
    guard let reader, let outer = reader.navigationController, !viewControllers.isEmpty, !(viewController is CreaseLister) else {
      return super.pushViewController(viewController, animated: animated)
    }
    guard let next = viewController as? CreaseReader else {
      return outer.pushViewController(viewController, animated: animated)
    }
    reader.shelf.hand(to: next)
    outer.setViewControllers(outer.viewControllers.dropLast() + [next], animated: false)
  }
}
