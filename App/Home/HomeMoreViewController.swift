import OrcaCore
import UIKit

/// More (tabs/HomeMoreSheet.tsx): every destination, in the order that decides which three sit in the tab bar.
final class HomeMoreViewController: UIViewController {
  private enum Section: Int { case bar, more, settings }
  private enum Item: Hashable {
    case tab(HomeTab)
    case settings
  }

  private let badge: (HomeTab) -> Int
  /// nil is Settings.
  private let onOpen: (HomeTab?) -> Void
  private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: Self.layout())
  private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!

  static func sheet(badge: @escaping (HomeTab) -> Int, onOpen: @escaping (HomeTab?) -> Void) -> UIViewController {
    let navigation = UINavigationController(rootViewController: HomeMoreViewController(badge: badge, onOpen: onOpen))
    navigation.sheetPresentationController?.detents = [.medium(), .large()]
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    return navigation
  }

  private init(badge: @escaping (HomeTab) -> Int, onOpen: @escaping (HomeTab?) -> Void) {
    self.badge = badge
    self.onOpen = onOpen
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "home.tabs.more", defaultValue: "More")
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      title: String(localized: "home.more.resetOrder", defaultValue: "Reset"),
      primaryAction: UIAction { [weak self] _ in
        HomeTab.order = HomeTab.defaultOrder
        self?.show(animated: true)
      })
    let lock = UIBarButtonItem(
      title: String(localized: "orcaios.rotationLock", defaultValue: "Lock screen orientation"),
      image: UIImage(systemName: "lock.rotation"),
      primaryAction: UIAction { [weak self] action in
        Haptics.select()
        RotationLock.toggle(in: self?.view.window?.windowScene)
        (action.sender as? UIBarButtonItem)?.isSelected = RotationLock.isOn
      })
    lock.isSelected = RotationLock.isOn
    navigationItem.rightBarButtonItems = [
      UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }), lock,
    ]
    // The half-height sheet keeps its Liquid Glass behind the rows.
    collection.backgroundColor = .clear
    collection.delegate = self
    view.addSubview(collection)
    collection.pin(to: view)
    configureDataSource()
    show(animated: false)
  }

  private func show(animated: Bool) {
    let bar = HomeTab.bar
    var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
    snapshot.appendSections([.bar, .more, .settings])
    snapshot.appendItems([.tab(.feed)] + bar.map(Item.tab), toSection: .bar)
    snapshot.appendItems(HomeTab.listed.filter { !bar.contains($0) }.map(Item.tab), toSection: .more)
    snapshot.appendItems([.settings], toSection: .settings)
    snapshot.reconfigureItems(snapshot.itemIdentifiers)
    dataSource.apply(snapshot, animatingDifferences: animated)
    navigationItem.leftBarButtonItem?.isHidden = HomeTab.order == HomeTab.defaultOrder
  }

  private static func layout() -> UICollectionViewLayout {
    var list = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
    list.headerMode = .supplementary
    list.footerMode = .supplementary
    list.backgroundColor = .clear
    return UICollectionViewCompositionalLayout.list(using: list)
  }

  private func configureDataSource() {
    let cell = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { [weak self] cell, _, item in
      var content = UIListContentConfiguration.valueCell()
      switch item {
      case .settings:
        content.text = String(localized: "home.more.settings", defaultValue: "Settings")
        content.image = Lucide.settings.image(size: 20)
        cell.accessories = [.disclosureIndicator()]
      case .tab(let tab):
        content.text = tab.title
        content.image = tab.icon.image(size: 20)
        let count = self?.badge(tab) ?? 0
        content.secondaryText = tab == .feed
          ? String(localized: "home.more.alwaysFirst", defaultValue: "Always first") : count > 0 ? "\(count)" : nil
        content.secondaryTextProperties.color = tab == .feed ? Palette.textMuted : Palette.statusRed
        cell.accessories = tab == .feed ? [] : [.reorder(displayed: .always)]
      }
      content.imageProperties.tintColor = Palette.textPrimary
      cell.contentConfiguration = content
    }
    let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
      elementKind: UICollectionView.elementKindSectionHeader
    ) { [weak self] header, _, path in
      var content = UIListContentConfiguration.header()
      if self?.dataSource.sectionIdentifier(for: path.section) == .more {
        content.text = String(localized: "home.more.inMore", defaultValue: "In More")
      }
      header.contentConfiguration = content
    }
    let footer = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
      elementKind: UICollectionView.elementKindSectionFooter
    ) { [weak self] footer, _, path in
      var content = UIListContentConfiguration.footer()
      if self?.dataSource.sectionIdentifier(for: path.section) == .bar {
        content.text = String(
          localized: "home.more.reorderExplainer", defaultValue: "Drag to reorder. The top 3 show in your tab bar.")
      }
      footer.contentConfiguration = content
    }
    dataSource = UICollectionViewDiffableDataSource(collectionView: collection) { collection, path, item in
      collection.dequeueConfiguredReusableCell(using: cell, for: path, item: item)
    }
    dataSource.supplementaryViewProvider = { collection, kind, path in
      kind == UICollectionView.elementKindSectionHeader
        ? collection.dequeueConfiguredReusableSupplementary(using: header, for: path)
        : collection.dequeueConfiguredReusableSupplementary(using: footer, for: path)
    }
    dataSource.reorderingHandlers.canReorderItem = { item in
      if case .tab(let tab) = item { tab != .feed } else { false }
    }
    dataSource.reorderingHandlers.didReorder = { [weak self] transaction in
      let moved = transaction.finalSnapshot.itemIdentifiers.compactMap { item -> HomeTab? in
        if case .tab(let tab) = item, tab != .feed { tab } else { nil }
      }
      HomeTab.order = HomeTab.applying(moved, to: HomeTab.order)
      // The bar holds three, so a row dropped into it pushes the last one out.
      DispatchQueue.main.async { self?.show(animated: true) }
    }
  }
}

extension HomeMoreViewController: UICollectionViewDelegate {
  func collectionView(
    _ collectionView: UICollectionView, targetIndexPathForMoveOfItemFromOriginalIndexPath originalIndexPath: IndexPath,
    atCurrentIndexPath currentIndexPath: IndexPath, toProposedIndexPath proposedIndexPath: IndexPath
  ) -> IndexPath {
    if proposedIndexPath.section == Section.settings.rawValue { return currentIndexPath }
    if proposedIndexPath == IndexPath(item: 0, section: 0) { return IndexPath(item: 1, section: 0) }
    return proposedIndexPath
  }

  func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
    Haptics.select()
    dismiss(animated: true) { [onOpen] in
      if case .tab(let tab) = item { onOpen(tab) } else { onOpen(nil) }
    }
  }
}
