import OrcaCore
import UIKit

/// The keyboard for a streamed page (use-mobile-browser-live-typing.ts): an unseen field whose every change goes
/// to the page as it happens, with the page's own keys over the keyboard.
final class BrowserPageKeyboard: UITextField, UITextFieldDelegate {
  var onSteps: (([BrowserInputStep]) -> Void)?

  /// What the page has been sent of this field's text.
  private var sent = ""
  /// Past this, typing goes on in an emptied field.
  private static let longest = 256

  init(hostPlatform: String?) {
    super.init(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    alpha = 0.011
    accessibilityElementsHidden = true
    autocapitalizationType = .none
    autocorrectionType = .no
    spellCheckingType = .no
    smartQuotesType = .no
    smartDashesType = .no
    smartInsertDeleteType = .no
    delegate = self
    inputAccessoryView = BrowserPageKeyRow(
      hostPlatform: hostPlatform,
      onKey: { [weak self] in self?.press($0) }, onDone: { [weak self] in _ = self?.resignFirstResponder() })
    addAction(UIAction { [weak self] _ in self?.changed() }, for: .editingChanged)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// The page's focus may have moved: what was typed there is no longer this field's to edit.
  func forget() {
    sent = ""
    text = ""
  }

  private func changed() {
    // Text still being composed isn't the page's yet.
    guard markedTextRange == nil else { return }
    let next = text ?? ""
    let steps = BrowserTyping.steps(from: sent, to: next)
    sent = next
    if next.count > Self.longest { forget() }
    if !steps.isEmpty { onSteps?(steps) }
  }

  private func press(_ key: String) {
    forget()
    onSteps?([.key(key)])
  }

  override func deleteBackward() {
    guard (text ?? "").isEmpty, markedTextRange == nil else { return super.deleteBackward() }
    onSteps?([.key("Backspace")])
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    changed()
    press("Enter")
    return false
  }

  override var keyCommands: [UIKeyCommand]? {
    guard markedTextRange == nil else { return nil }
    let keys: [(String, UIKeyModifierFlags, String)] = [
      (UIKeyCommand.inputEscape, [], "Escape"), ("\t", [], "Tab"), ("\t", .shift, "Shift+Tab"),
      (UIKeyCommand.inputUpArrow, [], "ArrowUp"), (UIKeyCommand.inputDownArrow, [], "ArrowDown"),
      (UIKeyCommand.inputLeftArrow, [], "ArrowLeft"), (UIKeyCommand.inputRightArrow, [], "ArrowRight"),
    ]
    return keys.map { input, modifiers, key in
      let command = UIKeyCommand(
        title: "", action: #selector(pressCommand(_:)), input: input, modifierFlags: modifiers, propertyList: key)
      command.wantsPriorityOverSystemBehavior = true
      return command
    }
  }

  @objc private func pressCommand(_ command: UIKeyCommand) {
    if let key = command.propertyList as? String { press(key) }
  }
}

/// Esc, Tab, the arrows and Hide keyboard; holding Esc or Tab offers it with each of the host's modifiers.
private final class BrowserPageKeyRow: UIInputView {
  init(hostPlatform: String?, onKey: @escaping (String) -> Void, onDone: @escaping () -> Void) {
    super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 48), inputViewStyle: .keyboard)
    allowsSelfSizing = true
    let modifiers = Self.modifiers(hostPlatform)
    let row = UIStackView()
    row.spacing = Spacing.xs
    for (key, title) in [
      ("Escape", "Esc"), ("Tab", "Tab"), ("Shift+Tab", "⇧Tab"), ("ArrowUp", "↑"), ("ArrowDown", "↓"), ("ArrowLeft", "←"),
      ("ArrowRight", "→"),
    ] {
      let button = Self.button(title: title) { onKey(key) }
      if !key.hasPrefix("Arrow") {
        button.menu = UIMenu(
          children: modifiers.filter { !key.hasPrefix($0.name + "+") }.map { modifier in
            UIAction(
              title: String(
                format: String(localized: "browser.pageKeys.modified", defaultValue: "%1$@ %2$@"), modifier.label, title)
            ) { _ in onKey("\(modifier.name)+\(key)") }
          })
      }
      row.addArrangedSubview(button)
    }
    row.addArrangedSubview(UIView())
    let hide = Self.button(title: nil, action: onDone)
    hide.configuration?.image = Lucide.chevronDown.image(size: 18)
    hide.accessibilityLabel = String(localized: "browser.pageKeys.hideKeyboard", defaultValue: "Hide keyboard")
    row.addArrangedSubview(hide)
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: Spacing.sm),
      row.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -Spacing.sm),
      row.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.xs),
      row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.xs),
      row.heightAnchor.constraint(equalToConstant: 38),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private static func button(title: String?, action: @escaping () -> Void) -> UIButton {
    var configuration = UIButton.Configuration.gray()
    configuration.attributedTitle = title.map { AttributedString($0, attributes: AttributeContainer([.font: Typography.font(15)])) }
    configuration.baseForegroundColor = Palette.textPrimary
    configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: Spacing.xs, bottom: 0, trailing: Spacing.xs)
    configuration.titleLineBreakMode = .byClipping
    let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
    button.widthAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
    return button
  }

  /// The host's own names, so a page on Windows or Linux never offers Command.
  private static func modifiers(_ platform: String?) -> [(name: String, label: String)] {
    if platform == "darwin" { return [("Meta", "⌘"), ("Alt", "⌥"), ("Control", "⌃"), ("Shift", "⇧")] }
    let pc = [("Control", "Ctrl"), ("Alt", "Alt"), ("Shift", "Shift")]
    return platform == nil ? [("Meta", "Cmd")] + pc : pc
  }
}
