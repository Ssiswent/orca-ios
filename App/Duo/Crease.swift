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

/// A page that keeps its own controls below the crease, and so leaves the rest of the lower half free.
@MainActor
protocol CreasePage: UIViewController {
  /// Where its controls end.
  var controlsBottom: NSLayoutYAxisAnchor { get }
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
    let band = view.crease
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
