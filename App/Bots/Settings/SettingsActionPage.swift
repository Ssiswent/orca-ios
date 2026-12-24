import UIKit

/// A settings page whose rows can carry a picture or a coloured line, and whose confirms point at the row that asked.
class SettingsActionPageController: SettingsPageViewController {
  struct Decor {
    var image: UIImage? = nil
    var lineColor: UIColor? = nil
    /// Lines the subtitle may take; 0 for all of it.
    var lines = 1
    var code = false
    /// The title's and the icon's colour, as a row that opens a page elsewhere wears.
    var titleColor: UIColor? = nil
    /// Puts a picture in once the cell is made.
    var fill: ((UITableViewCell) -> Void)? = nil
    /// A control at the row's end: a button or a ⋯ menu.
    var accessory: UIView? = nil
  }

  typealias Styled = (row: Row, decor: Decor?)

  /// The table section a page's first one becomes.
  var firstSection: Int { 0 }

  /// Rows with what each wears.
  func add(_ rows: [Styled], header: String? = nil, footer: String? = nil, to sections: inout [Section]) {
    for (row, styled) in rows.enumerated() where styled.decor != nil {
      decor[IndexPath(row: row, section: firstSection + sections.count)] = styled.decor
    }
    sections.append(Section(header: header, footer: footer, rows: rows.map(\.row)))
  }

  /// A row's own small button, such as Fix key.
  static func rowButton(_ title: String, enabled: Bool = true, label: String? = nil, action: @escaping () -> Void) -> UIButton {
    var configuration = UIButton.Configuration.plain()
    configuration.attributedTitle = AttributedString(
      title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 14, weight: .medium)]))
    configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 0)
    let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
    button.isEnabled = enabled
    button.accessibilityLabel = label ?? title
    button.sizeToFit()
    return button
  }

  static func rowMenu(_ label: String, enabled: Bool, _ menu: UIMenu) -> UIButton {
    var configuration = UIButton.Configuration.plain()
    configuration.image = Lucide.moreHorizontal.image(size: 18)
    configuration.baseForegroundColor = Palette.textSecondary
    configuration.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 0)
    let button = UIButton(configuration: configuration)
    button.menu = menu
    button.showsMenuAsPrimaryAction = true
    button.isEnabled = enabled
    button.accessibilityLabel = label
    button.sizeToFit()
    return button
  }

  /// What a row wears beyond its plain form.
  var decor: [IndexPath: Decor] = [:]
  /// The cell last tapped, for a confirm to point at.
  private(set) weak var tapped: UITableViewCell?

  func push(_ page: UIViewController) { navigationController?.pushViewController(page, animated: true) }

  /// A confirm pointing at the row that asked.
  func confirm(title: String, message: String?, action: String, destructive: Bool = true, at row: UIView?, run: @escaping () -> Void) {
    let sheet = UIAlertController(title: title, message: message, preferredStyle: .actionSheet)
    sheet.addAction(UIAlertAction(title: action, style: destructive ? .destructive : .default) { _ in run() })
    sheet.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    let source = row ?? view!
    sheet.popoverPresentationController?.sourceView = source
    sheet.popoverPresentationController?.sourceRect = source.bounds
    present(sheet, animated: true)
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tapped = tableView.cellForRow(at: indexPath)
    super.tableView(tableView, didSelectRowAt: indexPath)
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = super.tableView(tableView, cellForRowAt: indexPath)
    guard let decor = decor[indexPath], var content = cell.contentConfiguration as? UIListContentConfiguration else { return cell }
    if let image = decor.image {
      content.image = image
      content.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 0)
      content.imageProperties.maximumSize = CGSize(width: 24, height: 24)
      content.imageProperties.cornerRadius = Radius.mark
    }
    if let color = decor.titleColor {
      content.textProperties.color = color
      content.imageProperties.tintColor = color
    }
    if let color = decor.lineColor { content.secondaryTextProperties.color = color }
    content.secondaryTextProperties.numberOfLines = decor.lines
    if decor.code { content.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 12, weight: .regular) }
    cell.contentConfiguration = content
    if let accessory = decor.accessory { cell.accessoryView = accessory }
    decor.fill?(cell)
    return cell
  }
}
