import SwiftUI
import Translation
import UIKit

/// The system's translation panel for words in a chat, pointed at where they are.
@MainActor
enum ChatTranslate {
  static let title = String(localized: "orcaios.chat.translate", defaultValue: "Translate")

  static func action(title: String = title, _ perform: @escaping () -> Void) -> UIAction {
    UIAction(title: title, image: UIImage(systemName: "translate")) { _ in perform() }
  }

  /// A selection's menu without the system's own command, which it lists but doesn't show for text drawn by hand.
  static func removed(from elements: [UIMenuElement]) -> [UIMenuElement] {
    elements.compactMap { element in
      if let menu = element as? UIMenu {
        let children = removed(from: menu.children)
        return children.isEmpty ? nil : menu.replacingChildren(children)
      }
      let command = (element as? UICommand).map { NSStringFromSelector($0.action).lowercased() }
      return command?.contains("translate") == true ? nil : element
    }
  }

  static func show(_ text: String, from source: UIView, at rect: CGRect) {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, let page = source.owner else { return }
    var place = source.convert(rect, to: page.view).intersection(page.view.bounds)
    if place.isEmpty { place = CGRect(x: page.view.bounds.midX, y: page.view.bounds.midY, width: 1, height: 1) }
    weak var shown: UIViewController?
    let host = UIHostingController(rootView: TranslatePanel(text: text) {
      shown?.willMove(toParent: nil)
      shown?.view.removeFromSuperview()
      shown?.removeFromParent()
    })
    shown = host
    host.safeAreaRegions = []
    host.view.backgroundColor = .clear
    host.view.isUserInteractionEnabled = false
    page.addChild(host)
    host.view.frame = place
    page.view.addSubview(host.view)
    host.didMove(toParent: page)
  }
}

private struct TranslatePanel: View {
  let text: String
  let onDone: () -> Void
  @State private var isShown = false

  var body: some View {
    Color.clear
      .translationPresentation(isPresented: $isShown, text: text)
      .onAppear { isShown = true }
      .onChange(of: isShown) { _, shown in if !shown { onDone() } }
  }
}

private extension UIView {
  /// The page this view is drawn in.
  var owner: UIViewController? {
    var next: UIResponder? = self
    while let responder = next {
      if let page = responder as? UIViewController { return page }
      next = responder.next
    }
    return nil
  }
}
