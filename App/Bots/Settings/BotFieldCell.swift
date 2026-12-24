import OrcaCore
import UIKit

/// A text field as a row the page keeps, with a leading icon and a button that shows once there is something to save.
final class BotFieldCell: UITableViewCell, UITextFieldDelegate {
  let field = UITextField()
  private let icon = UIImageView()
  private let button = UIButton(configuration: .plain())
  var onChange: ((String) -> Void)?
  var onReturn: (() -> Void)?

  var text: String {
    get { field.text ?? "" }
    set { if field.text != newValue { field.text = newValue } }
  }
  var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

  init(placeholder: String, label: String? = nil, icon: Lucide? = nil, code: Bool = false, secure: Bool = false) {
    super.init(style: .default, reuseIdentifier: nil)
    backgroundColor = Palette.bgRaised
    selectionStyle = .none
    field.placeholder = placeholder
    field.accessibilityLabel = label ?? placeholder
    field.font = code ? .monospacedSystemFont(ofSize: 15, weight: .regular) : .systemFont(ofSize: 16)
    field.textColor = Palette.textPrimary
    field.isSecureTextEntry = secure
    field.clearButtonMode = code || secure ? .whileEditing : .never
    field.returnKeyType = .done
    if code || secure {
      field.autocapitalizationType = .none
      field.autocorrectionType = .no
      field.spellCheckingType = .no
      field.smartQuotesType = .no
      field.smartDashesType = .no
    }
    field.delegate = self
    field.addAction(UIAction { [weak self] _ in self.map { $0.onChange?($0.text) } }, for: .editingChanged)
    field.setContentHuggingPriority(.defaultLow, for: .horizontal)
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    self.icon.image = icon?.image(size: 18, strokeWidth: 2).withRenderingMode(.alwaysTemplate)
    self.icon.tintColor = Palette.textMuted
    self.icon.isHidden = icon == nil
    self.icon.setContentHuggingPriority(.required, for: .horizontal)
    button.isHidden = true
    button.setContentHuggingPriority(.required, for: .horizontal)
    button.setContentCompressionResistancePriority(.required, for: .horizontal)
    let row = UIStackView(arrangedSubviews: [self.icon, field, button])
    row.spacing = Spacing.md
    row.alignment = .center
    contentView.addSubview(row)
    row.pin(to: contentView, insets: UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16))
    row.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
    field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Shows a trailing text button, or none.
  func setButton(_ title: String?, enabled: Bool = true, action: @escaping () -> Void = {}) {
    button.isHidden = title == nil
    button.configuration?.title = title
    button.configuration?.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 0)
    button.isEnabled = enabled
    button.removeAction(identifiedBy: UIAction.Identifier("press"), for: .primaryActionTriggered)
    button.addAction(UIAction(identifier: UIAction.Identifier("press")) { _ in action() }, for: .primaryActionTriggered)
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    if let onReturn { onReturn() } else { textField.resignFirstResponder() }
    return false
  }
}

/// Rows a home file, a tool list or a server list shows while it isn't read.
extension SettingsPageViewController {
  func failedSection(_ title: String, detail: String?, retry: @escaping () -> Void) -> Section {
    Section(rows: [
      .status(icon: .triangleAlert, color: Palette.statusRed, title: title, detail: detail),
      .button(title: String(localized: "bots.homeFile.retry", defaultValue: "Retry"), action: retry),
    ])
  }

  func noteCell(_ text: String) -> UITableViewCell {
    let cell = UITableViewCell()
    cell.backgroundColor = Palette.bgRaised
    cell.selectionStyle = .none
    cell.contentConfiguration = NoteRowConfiguration(
      text: text, insets: NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
    return cell
  }
}
