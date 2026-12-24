import UIKit

/// Feed with no paired desktop (home/MobileHomeEmptyState.tsx): where the code is, and the two ways to give it.
final class HomeEmptyStateView: UIScrollView {
  var onScan: (() -> Void)?
  var onPaste: (() -> Void)?

  init() {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    alwaysBounceVertical = true
    let logo = OrcaLogoView(size: 44)
    let title = TextLabel(
      String(localized: "home.emptyState.connectComputer", defaultValue: "Connect your computer"), size: 28, weight: .bold,
      letterSpacing: -0.4, alignment: .center, lines: 0)
    title.accessibilityTraits = .header
    let body = TextLabel(
      String(
        localized: "home.emptyState.openSettingsMobile", defaultValue: "Open Orca on your computer, then Settings → Mobile."),
      size: 17, color: Palette.textSecondary, lineHeight: 24, alignment: .center, lines: 0)
    let scan = Self.button(
      .orcaProminent(), icon: .qrCode, String(localized: "app.pairScan.scanCode", defaultValue: "Scan code"))
    scan.addAction(UIAction { [weak self] _ in self?.onScan?() }, for: .primaryActionTriggered)
    let paste = Self.button(
      .glass(), icon: .clipboard, String(localized: "app.pairScan.pasteCode", defaultValue: "Paste code"))
    paste.configuration?.baseForegroundColor = Palette.textPrimary
    paste.addAction(UIAction { [weak self] _ in self?.onPaste?() }, for: .primaryActionTriggered)
    let buttons = UIStackView(arrangedSubviews: [scan, paste])
    buttons.axis = .vertical
    buttons.spacing = Spacing.md

    let column = UIStackView(arrangedSubviews: [logo, title, body, buttons])
    column.axis = .vertical
    column.alignment = .center
    column.spacing = Spacing.md
    column.setCustomSpacing(26, after: logo)
    column.setCustomSpacing(34, after: body)
    column.translatesAutoresizingMaskIntoConstraints = false
    let content = UIView()
    content.translatesAutoresizingMaskIntoConstraints = false
    addSubview(content)
    content.addSubview(column)
    NSLayoutConstraint.activate([
      content.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor),
      content.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor),
      content.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
      content.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
      // Centre in what the navigation and tab bars leave visible.
      content.heightAnchor.constraint(greaterThanOrEqualTo: safeAreaLayoutGuide.heightAnchor),
      column.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Spacing.xl),
      column.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Spacing.xl),
      column.centerYAnchor.constraint(equalTo: content.centerYAnchor),
      column.topAnchor.constraint(greaterThanOrEqualTo: content.topAnchor, constant: Spacing.lg),
      column.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -Spacing.lg),
      buttons.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private static func button(_ configuration: UIButton.Configuration, icon: Lucide, _ title: String) -> UIButton {
    var configuration = configuration
    configuration.title = title
    configuration.image = icon.image(size: 18, strokeWidth: 2.2)
    configuration.imagePadding = Spacing.sm
    configuration.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 22, bottom: 14, trailing: 22)
    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
      var attributes = attributes
      attributes.font = .systemFont(ofSize: 16, weight: .semibold)
      return attributes
    }
    return UIButton(configuration: configuration)
  }
}
