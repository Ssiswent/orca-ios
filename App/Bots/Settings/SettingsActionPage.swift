import UIKit

/// A settings page whose rows can carry a picture or a coloured line, and whose confirms point at the row that asked.
class SettingsActionPageController: SettingsPageViewController {
  struct Decor {
    var image: UIImage? = nil
    var lineColor: UIColor? = nil
    /// Lines the subtitle may take; 0 for all of it.
    var lines = 1
    var code = false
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
    if let color = decor.lineColor { content.secondaryTextProperties.color = color }
    content.secondaryTextProperties.numberOfLines = decor.lines
    if decor.code { content.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 12, weight: .regular) }
    cell.contentConfiguration = content
    return cell
  }
}
