import OrcaCore
import UIKit

/// The one computer a Home tab shows (home/tabs/home-tab-host.ts): the last one picked, kept between launches, and
/// the pill that picks it.
@MainActor
final class HomeTabHost {
  let button = UIButton(configuration: .glass())
  /// Called after another computer is picked.
  var onPick: (() -> Void)?
  private let model = AppModel.shared
  private let key: String
  private let menuTitle: String
  private(set) var id: PairedHost.ID?

  init(tab: HomeTab, menuTitle: String) {
    key = "orca.homeTabHost.\(tab.rawValue)"
    self.menuTitle = menuTitle
    id = UserDefaults.standard.string(forKey: key).flatMap(UUID.init(uuidString:))
    button.configuration?.cornerStyle = .capsule
    // MobileHomeHostPill.tsx: 32 pt tall, 12 pt before the dot and 10 after the name.
    button.configuration?.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: Spacing.md, bottom: 7, trailing: 10)
    button.configuration?.baseForegroundColor = Palette.textPrimary
    button.showsMenuAsPrimaryAction = true
    button.contentHorizontalAlignment = .leading
  }

  /// Read in `updateProperties`, so the pill follows the computers. Until one is picked a connected computer
  /// stands in, and stays while it reconnects.
  func session() -> HostSession? {
    let hosts = model.orderedHosts
    guard model.loaded, !hosts.isEmpty else { return nil }
    if !hosts.contains(where: { $0.id == id }) {
      id = (hosts.first { model.session(for: $0.id)?.connectionState == .connected } ?? hosts[0]).id
    }
    guard let session = id.flatMap(model.session(for:)) else { return nil }
    let status = HostConnectionPresentation(session)
    var title = AttributedString("● ", attributes: AttributeContainer([.foregroundColor: status.dot, .font: UIFont.systemFont(ofSize: 11)]))
    title += AttributedString(
      session.name, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 14), .foregroundColor: Palette.textSecondary]))
    button.configuration?.attributedTitle = title
    button.accessibilityLabel = String(
      format: String(localized: "home.tabs.chooseComputer", defaultValue: "%1$@, choose another computer"), session.name)
    button.accessibilityValue = status.label
    button.menu = UIMenu(
      title: menuTitle,
      children: hosts.map { host in
        let other = model.session(for: host.id)
        return UIAction(
          title: other?.name ?? host.name, subtitle: HostConnectionPresentation(other).label, state: host.id == id ? .on : .off
        ) { [weak self] _ in self?.pick(host.id) }
      })
    return session
  }

  func pick(_ id: PairedHost.ID) {
    UserDefaults.standard.set(id.uuidString, forKey: key)
    guard id != self.id else { return }
    self.id = id
    onPick?()
  }
}
