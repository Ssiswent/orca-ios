import UIKit

/// A text attachment read in full before it goes.
final class TextAttachmentPreview: UIViewController {
  private let text: String

  init(name: String, text: String) {
    self.text = text
    super.init(nibName: nil, bundle: nil)
    title = name
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    let field = UITextView()
    field.isEditable = false
    field.alwaysBounceVertical = true
    field.backgroundColor = .clear
    field.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
    field.textColor = Palette.textPrimary
    field.textContainerInset = UIEdgeInsets(top: Spacing.lg, left: Spacing.md, bottom: Spacing.lg, right: Spacing.md)
    field.text = text
    view.addSubview(field)
    field.pin(to: view)
    navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
      self?.dismiss(animated: true)
    })
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      title: String(localized: "common.copy", defaultValue: "Copy"), primaryAction: UIAction { [text] _ in
        UIPasteboard.general.string = text
        Haptics.select()
      })
  }
}
