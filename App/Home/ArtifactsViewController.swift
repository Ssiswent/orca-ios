import OrcaCore
import UIKit

/// The files one desktop published (artifacts/MobileArtifacts.tsx).
final class ArtifactsViewController: UIViewController {
  private enum Item: Hashable {
    case artifact(String)
    case more
  }
  private enum Status {
    case loading, ready
    case failed(ArtifactLibrary.Refusal?)
  }

  private let session: HostSession
  private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: layout())
  private var dataSource: UICollectionViewDiffableDataSource<String, Item>!
  private let search = UISearchController(searchResultsController: nil)
  private var query = ""
  private var library = ArtifactLibrary()
  private var status = Status.loading
  private var isFetching = false
  private var moreFailed = false
  private var titles: [String: String] = [:]
  private var clock: Task<Void, Never>?
  private lazy var refreshButton = UIBarButtonItem(
    image: Lucide.refreshCw.image(size: 19, strokeWidth: 2), primaryAction: UIAction { [weak self] _ in self?.reload() })

  static func modal(session: HostSession) -> UIViewController {
    let navigation = UINavigationController(rootViewController: ArtifactsViewController(session: session))
    navigation.modalPresentationStyle = .fullScreen
    return navigation
  }

  init(session: HostSession) {
    self.session = session
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    navigationItem.title = String(localized: "home.more.artifacts", defaultValue: "Artifacts")
    navigationItem.subtitle = session.name
    let close = UIBarButtonItem(
      systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    close.accessibilityLabel = String(localized: "artifacts.close", defaultValue: "Close artifacts")
    navigationItem.leftBarButtonItem = close
    refreshButton.accessibilityLabel = String(localized: "artifacts.refresh", defaultValue: "Refresh artifacts")
    navigationItem.rightBarButtonItem = refreshButton
    search.searchBar.placeholder = String(localized: "artifacts.search", defaultValue: "Search artifacts")
    search.searchResultsUpdater = self
    search.obscuresBackgroundDuringPresentation = false
    navigationItem.hidesSearchBarWhenScrolling = false

    collection.backgroundColor = Palette.bgBase
    collection.delegate = self
    collection.keyboardDismissMode = .onDrag
    collection.refreshControl = UIRefreshControl(frame: .zero, primaryAction: UIAction { [weak self] _ in self?.reload() })
    view.addSubview(collection)
    collection.pin(to: view)
    configureDataSource()
    reload()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    show()
    // Links expire, and Today ends, while the list is open.
    clock = Task { [weak self] in
      while (try? await Task.sleep(for: .seconds(60))) != nil { self?.show() }
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    clock?.cancel()
  }

  override func updateProperties() {
    super.updateProperties()
    _ = session.connectionState
    show()
  }

  // MARK: Reading

  /// Starts from the first page again.
  private func reload() {
    guard !isFetching else { return }
    if library.items.isEmpty { status = .loading }
    fetch(cursor: nil)
  }

  private func fetch(cursor: String?) {
    isFetching = true
    moreFailed = false
    show()
    Task {
      do {
        try await confirmAvailable()
        let page = try await session.api.artifacts(cursor: cursor)
        if cursor == nil { library = ArtifactLibrary() }
        library.append(page)
        status = .ready
      } catch {
        if cursor != nil, !(error is ArtifactLibrary.Refusal) {
          moreFailed = true
        } else {
          status = .failed(error as? ArtifactLibrary.Refusal)
        }
      }
      isFetching = false
      collection.refreshControl?.endRefreshing()
      show()
    }
  }

  /// A desktop that reconnected since it was asked may have turned sharing off.
  private func confirmAvailable() async throws {
    guard !ArtifactHosts.shared.isCurrent(session) else { return }
    guard session.connectionState == .connected else { throw ConnectionError.closed }
    guard let available = await ArtifactHosts.shared.check(session) else { throw ArtifactLibrary.Refusal.checkFailed }
    if !available { throw ArtifactLibrary.Refusal.disabled }
  }

  // MARK: Showing

  private func show() {
    guard isViewLoaded, dataSource != nil else { return }
    refreshButton.isEnabled = !isFetching
    var snapshot = NSDiffableDataSourceSnapshot<String, Item>()
    titles = [:]
    var state: UIView?
    if session.connectionState != .connected, library.items.isEmpty || !isFetching {
      state = HomeListState.view(
        String(localized: "artifacts.offline", defaultValue: "Computer disconnected"),
        String(localized: "artifacts.reconnect", defaultValue: "Reconnect your computer to see its artifacts."),
        action: (String(localized: "artifacts.close", defaultValue: "Close artifacts"), { [weak self] in self?.dismiss(animated: true) }))
    } else {
      switch status {
      case .loading:
        state = HomeListState.view(String(localized: "artifacts.loading", defaultValue: "Loading artifacts…"), loading: true)
      case .failed(let refusal): state = failure(refusal)
      case .ready: state = fill(&snapshot)
      }
    }
    // Shown only with something to search, as long as no search is on.
    let searchable = search.isActive || (state == nil && !library.items.isEmpty)
    if (navigationItem.searchController != nil) != searchable { navigationItem.searchController = searchable ? search : nil }
    collection.backgroundView = state
    snapshot.reconfigureItems(snapshot.itemIdentifiers)
    dataSource.apply(snapshot, animatingDifferences: false)
  }

  /// The list's sections, or what to say when it has none.
  private func fill(_ snapshot: inout NSDiffableDataSourceSnapshot<String, Item>) -> UIView? {
    if !query.isEmpty {
      let found = library.matching(query)
      if found.isEmpty {
        // More pages may still hold it.
        if library.nextCursor != nil {
          snapshot.appendSections(["more"])
          snapshot.appendItems([.more])
        }
        return HomeListState.view(
          String(localized: "artifacts.noResults", defaultValue: "No matches in loaded artifacts"),
          action: (
            String(localized: "artifacts.clear", defaultValue: "Clear search"), { [weak self] in self?.search.searchBar.text = "" }
          ))
      }
      titles["results"] = String(localized: "artifacts.results", defaultValue: "Search results") + "  \(found.count)"
      snapshot.appendSections(["results"])
      snapshot.appendItems(found.map { .artifact($0.id) })
    } else {
      guard !library.items.isEmpty else {
        return HomeListState.view(
          String(localized: "artifacts.empty", defaultValue: "No artifacts yet"),
          String(localized: "artifacts.emptyHint", defaultValue: "HTML and Markdown files you publish from Orca will appear here."))
      }
      for (age, items) in library.byAge(now: Date()) {
        let id = "\(age)"
        titles[id] = switch age {
        case .today: String(localized: "artifacts.today", defaultValue: "Today")
        case .week: String(localized: "artifacts.week", defaultValue: "Previous 7 days")
        case .older: String(localized: "artifacts.older", defaultValue: "Older")
        }
        snapshot.appendSections([id])
        snapshot.appendItems(items.map { .artifact($0.id) })
      }
    }
    if library.nextCursor != nil {
      snapshot.appendSections(["more"])
      snapshot.appendItems([.more])
    }
    return nil
  }

  private func failure(_ refusal: ArtifactLibrary.Refusal?) -> UIView {
    let failed = String(localized: "artifacts.error", defaultValue: "Couldn’t load artifacts")
    let words: (String, String?) = switch refusal {
    case .signIn:
      (
        String(localized: "artifacts.signIn", defaultValue: "Sign in on your computer"),
        String(localized: "artifacts.signInHint", defaultValue: "Sign in to Orca on \(session.name), then try again.")
      )
    case .disabled: (failed, String(localized: "artifacts.disabled", defaultValue: "Artifact sharing is off on this computer."))
    case .unconfigured:
      (failed, String(localized: "artifacts.unconfigured", defaultValue: "Artifacts aren’t configured on this computer."))
    case .checkFailed:
      (
        failed,
        String(
          localized: "artifacts.checkFailed", defaultValue: "Couldn’t check artifact sharing. Try again to check this computer.")
      )
    case nil: (failed, nil)
    }
    return HomeListState.view(
      words.0, words.1,
      action: (
        String(localized: "artifacts.retry", defaultValue: "Try again"),
        { [weak self] in
          self?.status = .loading
          self?.reload()
        }
      ))
  }

  private func layout() -> UICollectionViewLayout {
    UICollectionViewCompositionalLayout { [weak self] index, environment in
      var list = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
      list.backgroundColor = Palette.bgBase
      list.headerMode = self?.dataSource?.sectionIdentifier(for: index) == "more" ? .none : .supplementary
      list.separatorConfiguration.color = Palette.borderSubtle
      let section = NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
      section.contentInsetsReference = .safeArea
      section.contentInsets.leading = Spacing.lg
      section.contentInsets.trailing = Spacing.lg
      return section
    }
  }

  private func configureDataSource() {
    func panel() -> UIBackgroundConfiguration {
      var background = UIBackgroundConfiguration.listCell()
      background.backgroundColor = Palette.bgPanel
      return background
    }
    let cell = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, id in
      guard let artifact = self?.library.items.first(where: { $0.id == id }) else { return }
      let expired = artifact.isExpired(now: Date())
      var content = UIListContentConfiguration.subtitleCell()
      content.text = artifact.title
      content.textProperties.font = .systemFont(ofSize: 16)
      content.textProperties.color = Palette.textPrimary
      content.textProperties.numberOfLines = 2
      let kind = artifact.isMarkdown ? "Markdown" : "HTML"
      let aside = expired
        ? String(localized: "artifacts.expired", defaultValue: "Link expired") : artifact.updatedAt.map(Self.time) ?? ""
      content.secondaryText = [kind, aside].filter { !$0.isEmpty }.joined(separator: " · ")
      content.secondaryTextProperties.font = .systemFont(ofSize: 13)
      content.secondaryTextProperties.color = expired ? Palette.statusAmber : Palette.textSecondary
      content.image = (artifact.isMarkdown ? Lucide.fileText : .panelsTopLeft).image(size: 19, strokeWidth: 1.75)
      content.imageProperties.tintColor = Palette.textPrimary
      cell.contentConfiguration = content
      cell.accessories = expired ? [] : [.disclosureIndicator(options: .init(tintColor: Palette.textMuted))]
      cell.backgroundConfiguration = panel()
    }
    let moreCell = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { [weak self] cell, _, _ in
      guard let self else { return }
      var content = UIListContentConfiguration.cell()
      content.text = self.isFetching
        ? String(localized: "artifacts.loading", defaultValue: "Loading artifacts…")
        : self.moreFailed
          ? String(localized: "artifacts.retryMore", defaultValue: "Try loading more again")
          : String(localized: "artifacts.more", defaultValue: "Load more artifacts")
      content.textProperties.color = self.isFetching ? Palette.textMuted : Palette.accentBlue
      content.textProperties.font = .systemFont(ofSize: 15)
      cell.contentConfiguration = content
      cell.backgroundConfiguration = panel()
    }
    let header = UICollectionView.SupplementaryRegistration<HomeSectionHeader>(
      elementKind: UICollectionView.elementKindSectionHeader
    ) { [weak self] header, _, path in
      header.label.text = self?.dataSource.sectionIdentifier(for: path.section).flatMap { self?.titles[$0] }
    }
    dataSource = UICollectionViewDiffableDataSource(collectionView: collection) { collection, path, item in
      switch item {
      case .artifact(let id): collection.dequeueConfiguredReusableCell(using: cell, for: path, item: id)
      case .more: collection.dequeueConfiguredReusableCell(using: moreCell, for: path, item: item)
      }
    }
    dataSource.supplementaryViewProvider = { collection, _, path in
      collection.dequeueConfiguredReusableSupplementary(using: header, for: path)
    }
  }

  private static func time(_ date: Date) -> String {
    if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
    if Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) {
      return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
    return date.formatted(date: .abbreviated, time: .omitted)
  }
}

extension ArtifactsViewController: UICollectionViewDelegate, UISearchResultsUpdating {
  func updateSearchResults(for searchController: UISearchController) {
    let text = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard text != query else { return }
    query = text
    show()
  }

  func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
    guard case .artifact(let id) = dataSource.itemIdentifier(for: indexPath) else { return !isFetching }
    return library.items.first { $0.id == id }?.isExpired(now: Date()) == false
  }

  func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    collectionView.deselectItem(at: indexPath, animated: true)
    Haptics.select()
    switch dataSource.itemIdentifier(for: indexPath) {
    case .artifact(let id):
      guard let artifact = library.items.first(where: { $0.id == id }) else { return }
      navigationController?.pushViewController(ArtifactViewerViewController(artifact: artifact), animated: true)
    case .more:
      if let cursor = library.nextCursor { fetch(cursor: cursor) }
    case nil: break
    }
  }
}
