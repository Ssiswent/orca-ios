import UIKit

/// The files under review by folder, with a search and a viewed box each (MobileDiffReviewFilesSheet.tsx).
final class ReviewFilesSheet: UITableViewController, UISearchResultsUpdating {
  struct State {
    /// Nil where the file can't be marked: working-tree edits and past commits.
    var viewed: Bool?
    var hasNotes: Bool
  }

  private let items: [GitDiffItem]
  private let current: Int
  private let state: (GitDiffItem) -> State
  private let setViewed: (GitDiffItem, Bool) -> Void
  private let open: (GitDiffItem) -> Void
  private var folders: [(name: String, items: [GitDiffItem])] = []

  init(
    items: [GitDiffItem], current: Int, state: @escaping (GitDiffItem) -> State, setViewed: @escaping (GitDiffItem, Bool) -> Void,
    open: @escaping (GitDiffItem) -> Void
  ) {
    self.items = items
    self.current = current
    self.state = state
    self.setViewed = setViewed
    self.open = open
    super.init(style: .insetGrouped)
    title = String(localized: "components.diffReviewFilesSheet.title", defaultValue: "Files")
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func presented() -> UINavigationController {
    let navigation = UINavigationController(rootViewController: self)
    navigation.sheetPresentationController?.detents = [.medium(), .large()]
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    return navigation
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "file")
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    let search = UISearchController()
    search.searchResultsUpdater = self
    search.obscuresBackgroundDuringPresentation = false
    search.hidesNavigationBarDuringPresentation = false
    search.searchBar.placeholder = String(localized: "components.diffReviewFilesSheet.search", defaultValue: "Jump to file")
    navigationItem.searchController = search
    navigationItem.hidesSearchBarWhenScrolling = false
    apply("")
    updateSubtitle()
  }

  func updateSearchResults(for searchController: UISearchController) { apply(searchController.searchBar.text ?? "") }

  private func apply(_ query: String) {
    let query = query.trimmingCharacters(in: .whitespaces)
    let shown = query.isEmpty ? items : items.filter { $0.path.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    // Folders in the order their first file is read, so the sheet follows the review.
    var order: [String] = []
    var grouped: [String: [GitDiffItem]] = [:]
    for item in shown {
      let folder = (item.path as NSString).deletingLastPathComponent
      if grouped[folder] == nil { order.append(folder) }
      grouped[folder, default: []].append(item)
    }
    folders = order.map { ($0, grouped[$0] ?? []) }
    var empty: UIContentUnavailableConfiguration?
    if folders.isEmpty {
      empty = .search()
      empty?.text = String(localized: "components.diffReviewFilesSheet.noMatches", defaultValue: "No files match")
      empty?.secondaryText = nil
    }
    contentUnavailableConfiguration = empty
    tableView.reloadData()
  }

  private func updateSubtitle() {
    let markable = items.compactMap { state($0).viewed }
    guard !markable.isEmpty else {
      navigationItem.subtitle = String.localizedStringWithFormat(
        String(localized: "session.diffReviewScreenModel.commitFiles", defaultValue: "%lld files"), items.count)
      return
    }
    navigationItem.subtitle = String(
      format: String(localized: "session.diffReviewScreenModel.viewedOfCount", defaultValue: "%1$@ of %2$lld viewed"),
      "\(markable.filter { $0 }.count)", markable.count)
  }

  override func numberOfSections(in tableView: UITableView) -> Int { folders.count }
  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { folders[section].items.count }
  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    folders[section].name.isEmpty ? nil : folders[section].name
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "file", for: indexPath)
    let item = folders[indexPath.section].items[indexPath.row]
    let state = state(item)
    var content = UIListContentConfiguration.cell()
    let name = NSMutableAttributedString(
      string: GitFileCell.letter(item.status) + "  ",
      attributes: [.font: Typography.mono(Typography.metaSize), .foregroundColor: GitFileCell.color(item.status)])
    name.append(
      NSAttributedString(
        string: (item.path as NSString).lastPathComponent,
        attributes: [
          .font: Typography.font(Typography.bodySize, item == items[current] ? .semibold : .regular),
          .foregroundColor: Palette.textPrimary,
        ]))
    content.attributedText = name
    let counts = NSMutableAttributedString()
    for (text, color) in CommitDetailViewController.lineStat(added: item.counts.added, removed: item.counts.removed) {
      counts.append(NSAttributedString(string: text, attributes: [.foregroundColor: color, .font: Typography.mono(Typography.metaSize)]))
    }
    content.secondaryAttributedText = counts
    content.prefersSideBySideTextAndSecondaryText = true
    cell.contentConfiguration = content

    let accessories = UIStackView()
    accessories.spacing = Spacing.sm
    accessories.alignment = .center
    if state.hasNotes { accessories.addArrangedSubview(LucideView(.messageSquare, size: 15, color: Palette.accentBlue)) }
    if let viewed = state.viewed {
      var configuration = UIButton.Configuration.plain()
      configuration.image = (viewed ? Lucide.squareCheck : Lucide.square).image(size: 20)
      configuration.baseForegroundColor = viewed ? Palette.accentBlue : Palette.textMuted
      configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 0)
      let box = UIButton(
        configuration: configuration,
        primaryAction: UIAction { [weak self] _ in
          guard let self else { return }
          Haptics.select()
          setViewed(item, !viewed)
          self.tableView.reconfigureRows(at: [indexPath])
          updateSubtitle()
        })
      box.accessibilityLabel = String(
        format: String(localized: "components.diffReviewFilesSheet.viewedFile", defaultValue: "%1$@ viewed"), item.path)
      box.accessibilityTraits = viewed ? [.button, .selected] : .button
      accessories.addArrangedSubview(box)
    }
    accessories.frame.size = accessories.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    cell.accessoryView = accessories.arrangedSubviews.isEmpty ? nil : accessories
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    let item = folders[indexPath.section].items[indexPath.row]
    let open = open
    presentingViewController?.dismiss(animated: true) { open(item) }
  }
}
