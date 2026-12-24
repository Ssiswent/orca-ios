import UIKit

/// The band the crease takes while the device stands half open like a laptop, in window coordinates; nil in every
/// other posture and on every other device. Set by the columns, read by any page under them.
struct CreaseTrait: UITraitDefinition {
  static let defaultValue: CGRect? = nil
  static let name = "Crease"
}

extension UITraitCollection {
  var crease: CGRect? { self[CreaseTrait.self] }
}

extension UIMutableTraits {
  var crease: CGRect? {
    get { self[CreaseTrait.self] }
    set { self[CreaseTrait.self] = newValue }
  }
}

extension UIView {
  /// The laptop posture's crease in this view, when it runs through it: what is read goes above, what is touched below.
  var crease: CGRect? {
    guard let band = traitCollection.crease, let window, window.bounds.contains(band) else { return nil }
    let own = convert(band, from: window)
    return own.minY > bounds.minY && own.maxY < bounds.maxY ? own : nil
  }
}

extension UIView {
  /// The crease while the keyboard has the lower half; a page with nothing to type into below keeps the whole screen.
  var typingCrease: CGRect? {
    guard let band = crease, keyboardLayoutGuide.layoutFrame.minY < band.maxY + 80 else { return nil }
    return band
  }
}

/// A page someone types into: standing like a laptop, its keyboard is up without a tap, under what they read.
@MainActor
protocol CreaseTyper: UIViewController {
  func startTyping()
  func stopTyping()
}

/// Raises the keyboard once as a page comes to stand like a laptop. Put away by hand, it stays away.
@MainActor
final class CreaseTyping {
  private weak var page: CreaseTyper?

  /// Call as the page's view lays out, and when another page takes its place.
  func follow(_ next: CreaseTyper?, in view: UIView) {
    guard view.window != nil else { return }
    guard view.crease != nil else {
      let page = page
      self.page = nil
      if let page { DispatchQueue.main.async { page.stopTyping() } }
      return
    }
    guard let next, next !== page else { return }
    page = next
    // Once the page has settled in its new place: moving takes the keyboard from it.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
      // Not from under a sheet, nor for a page left behind.
      guard self?.page === next, next.viewIfLoaded?.window != nil, next.view.window?.rootViewController?.presentedViewController == nil else { return }
      next.startTyping()
    }
  }
}

extension UIView {
  /// Puts `bottom` over the keyboard, and over the crease where the keyboard reaches up to it.
  func aboveCrease(_ bottom: NSLayoutYAxisAnchor, _ band: CGRect) -> [NSLayoutConstraint] {
    let rests = bottom.constraint(equalTo: keyboardLayoutGuide.topAnchor)
    rests.priority = .defaultHigh
    return [
      rests, bottom.constraint(lessThanOrEqualTo: keyboardLayoutGuide.topAnchor),
      bottom.constraint(lessThanOrEqualTo: topAnchor, constant: band.minY),
    ]
  }
}

/// A page's constraints for the laptop posture, in place of the ones it has otherwise.
@MainActor
final class CreaseLayout {
  /// What the page uses in every other posture.
  var rest: [NSLayoutConstraint] = []
  private var folded: [NSLayoutConstraint] = []
  private(set) var band: CGRect?

  /// Whether the posture changed. Call as the page lays out; `make` builds the constraints around the crease.
  @discardableResult
  func update(_ view: UIView, _ make: (CGRect) -> [NSLayoutConstraint]) -> Bool {
    let band = view.typingCrease
    guard band != self.band else { return false }
    self.band = band
    NSLayoutConstraint.deactivate(folded)
    if let band {
      NSLayoutConstraint.deactivate(rest)
      folded = make(band)
      NSLayoutConstraint.activate(folded)
    } else {
      folded = []
      NSLayoutConstraint.activate(rest)
    }
    return true
  }
}
