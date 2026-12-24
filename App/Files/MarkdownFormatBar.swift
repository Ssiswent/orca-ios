import OrcaCore
import UIKit

/// The format row over the keyboard while a note is edited (MobileRichMarkdownToolbar.tsx).
final class MarkdownFormatBar: UIInputView, UIInputViewAudioFeedback {
  private weak var editor: UITextView?
  /// Where a link or a picture points: asked for by the page, which can put a question up.
  var askAddress: ((MarkdownFormat, @escaping (String) -> Void) -> Void)?
  private var buttons: [(format: MarkdownFormat, button: UIButton)] = []

  private static let height: CGFloat = 48
  var enableInputClicksWhenVisible: Bool { true }

  init(_ editor: UITextView) {
    self.editor = editor
    super.init(frame: CGRect(x: 0, y: 0, width: 0, height: Self.height + Spacing.sm), inputViewStyle: .keyboard)
    allowsSelfSizing = true
    backgroundColor = .clear
    let pill = GlassSurface(interactive: true)
    pill.cornerConfiguration = .capsule()
    let scroll = UIScrollView()
    scroll.showsHorizontalScrollIndicator = false
    let row = UIStackView()
    for format in MarkdownFormat.allCases {
      let button = Self.button(Self.icon(format, level: 0), Self.name(format)) { [weak self] in self?.apply(format) }
      buttons.append((format, button))
      row.addArrangedSubview(button)
    }
    let dismiss = Self.button(.keyboard, String(localized: "session.accessoryKeys.dismissKeyboard", defaultValue: "Dismiss keyboard")) {
      [weak editor] in editor?.resignFirstResponder()
    }
    for part in [pill, scroll, row, dismiss] as [UIView] { part.translatesAutoresizingMaskIntoConstraints = false }
    addSubview(pill)
    let content = pill.contentView
    content.clipsToBounds = true
    content.addSubview(scroll)
    content.addSubview(dismiss)
    scroll.addSubview(row)
    let safe = safeAreaLayoutGuide
    NSLayoutConstraint.activate([
      pill.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: Spacing.md),
      pill.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -Spacing.md),
      pill.topAnchor.constraint(equalTo: topAnchor),
      pill.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.sm),
      pill.heightAnchor.constraint(equalToConstant: Self.height),
      scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Spacing.xs),
      scroll.trailingAnchor.constraint(equalTo: dismiss.leadingAnchor),
      scroll.topAnchor.constraint(equalTo: content.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
      row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
      row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
      row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
      dismiss.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Spacing.xs),
      dismiss.topAnchor.constraint(equalTo: content.topAnchor),
      dismiss.bottomAnchor.constraint(equalTo: content.bottomAnchor),
    ])
    refresh()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Lights the styles at the caret.
  func refresh() {
    guard let editor else { return }
    let text = editor.text ?? ""
    let selection = editor.selectedRange
    for (format, button) in buttons {
      let isOn = format.isActive(text, selection)
      if format == .heading {
        button.configuration?.image = Self.icon(format, level: MarkdownFormat.headingLevel(text, selection)).image(size: 19)
      }
      button.isSelected = isOn
      button.configuration?.baseForegroundColor = isOn ? Palette.accentBlue : Palette.textPrimary
    }
  }

  private func apply(_ format: MarkdownFormat) {
    guard let editor else { return }
    UIDevice.current.playInputClick()
    guard format == .link || format == .image else { return write(format, over: editor.selectedRange, address: "") }
    let selection = editor.selectedRange
    askAddress?(format) { [weak self] address in
      guard let self, let editor = self.editor, NSMaxRange(selection) <= editor.text.utf16.count else { return }
      self.write(format, over: selection, address: address)
      editor.becomeFirstResponder()
    }
  }

  private func write(_ format: MarkdownFormat, over selection: NSRange, address: String) {
    guard let editor else { return }
    // Text still being composed isn't in the note yet.
    editor.unmarkText()
    let edit = format.edit(editor.text, NSMaxRange(selection) <= editor.text.utf16.count ? selection : editor.selectedRange, address: address)
    guard let start = editor.position(from: editor.beginningOfDocument, offset: edit.range.location),
      let end = editor.position(from: start, offset: edit.range.length), let range = editor.textRange(from: start, to: end)
    else { return }
    // As typing does it, so undo takes it back.
    editor.replace(range, withText: edit.text)
    editor.selectedRange = edit.selection
    editor.delegate?.textViewDidChange?(editor)
    refresh()
  }

  private static func button(_ icon: Lucide, _ name: String, run: @escaping () -> Void) -> UIButton {
    var configuration = UIButton.Configuration.plain()
    configuration.image = icon.image(size: 19)
    configuration.baseForegroundColor = Palette.textPrimary
    configuration.background.backgroundColor = .clear
    configuration.contentInsets = .zero
    let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in run() })
    button.accessibilityLabel = name
    button.widthAnchor.constraint(equalToConstant: 42).isActive = true
    return button
  }

  private static func icon(_ format: MarkdownFormat, level: Int) -> Lucide {
    switch format {
    case .bold: .bold
    case .italic: .italic
    case .strike: .strikethrough
    case .heading: [.heading, .heading1, .heading2, .heading3][min(level, 3)]
    case .bulletList: .list
    case .taskList: .listTodo
    case .inlineCode: .code2
    case .link: .link
    case .orderedList: .listOrdered
    case .quote: .quote
    case .codeBlock: .fileCode2
    case .image: .imageIcon
    }
  }

  static func name(_ format: MarkdownFormat) -> String {
    switch format {
    case .bold: String(localized: "components.richMarkdownToolbar.bold", defaultValue: "Bold")
    case .italic: String(localized: "components.richMarkdownToolbar.italic", defaultValue: "Italic")
    case .strike: String(localized: "components.richMarkdownToolbar.strike", defaultValue: "Strike")
    case .heading: String(localized: "components.richMarkdownToolbar.heading", defaultValue: "Heading")
    case .bulletList: String(localized: "components.richMarkdownToolbar.bulletList", defaultValue: "Bullet list")
    case .taskList: String(localized: "components.richMarkdownToolbar.checklist", defaultValue: "Checklist")
    case .inlineCode: String(localized: "components.richMarkdownToolbar.inlineCode", defaultValue: "Inline code")
    case .link: String(localized: "components.richMarkdownToolbar.link", defaultValue: "Link")
    case .orderedList: String(localized: "components.richMarkdownToolbar.numberedList", defaultValue: "Numbered list")
    case .quote: String(localized: "components.richMarkdownToolbar.quote", defaultValue: "Quote")
    case .codeBlock: String(localized: "components.richMarkdownToolbar.codeBlock", defaultValue: "Code block")
    case .image: String(localized: "components.richMarkdownToolbar.image", defaultValue: "Image")
    }
  }
}
