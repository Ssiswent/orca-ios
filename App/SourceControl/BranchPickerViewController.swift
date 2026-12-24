import OrcaCore
import UIKit

/// Switch branch (source-control/panel/MobileSourceControlModals.tsx): the workspace's local branches with a search,
/// the current one checked. A list that can't be read shows as empty, with a retry.
final class BranchPickerViewController: UITableViewController, UISearchResultsUpdating {
  private let api: HostAPI
  private let worktreeId: String
  private let onPick: (String) -> Void
  private var branches: GitLocalBranches?
  private var shown: [String] = []
  private var failed = false

  init(api: HostAPI, worktreeId: String, onPick: @escaping (String) -> Void) {
    self.api = api
    self.worktreeId = worktreeId
    self.onPick = onPick
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "sourceControl.modals.switchBranchTitle", defaultValue: "Switch branch")
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "branch")
    let search = UISearchController(searchResultsController: nil)
    search.searchResultsUpdater = self
    search.obscuresBackgroundDuringPresentation = false
    search.hidesNavigationBarDuringPresentation = false
    search.searchBar.placeholder = String(localized: "pullRequest.createSheet.searchBranches", defaultValue: "Search branches")
    search.searchBar.autocapitalizationType = .none
    navigationItem.searchController = search
    navigationItem.hidesSearchBarWhenScrolling = false
    load()
  }

  private func load() {
    failed = false
    updateRows()
    Task {
      do {
        branches = try await api.gitLocalBranches(worktreeId: worktreeId)
      } catch {
        failed = true
      }
      updateRows()
    }
  }

  func updateSearchResults(for searchController: UISearchController) { updateRows() }

  private func updateRows() {
    let query = navigationItem.searchController?.searchBar.text?.trimmingCharacters(in: .whitespaces) ?? ""
    let all = branches?.branches ?? []
    shown = query.isEmpty ? all : all.filter { $0.localizedCaseInsensitiveContains(query) }
    tableView.reloadData()
    if branches == nil, !failed {
      contentUnavailableConfiguration = UIContentUnavailableConfiguration.loading()
    } else if shown.isEmpty {
      var empty = UIContentUnavailableConfiguration.empty()
      empty.text = String(localized: "pullRequest.createSheet.noBranches", defaultValue: "No matching branches")
      if failed {
        empty.button = .gray()
        empty.button.title = String(localized: "common.retry", defaultValue: "Retry")
        empty.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.load() }
      }
      contentUnavailableConfiguration = empty
    } else {
      contentUnavailableConfiguration = nil
    }
  }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { shown.count }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "branch", for: indexPath)
    let name = shown[indexPath.row]
    var content = cell.defaultContentConfiguration()
    content.text = name
    content.textProperties.numberOfLines = 2
    content.textProperties.lineBreakMode = .byTruncatingMiddle
    cell.contentConfiguration = content
    cell.accessoryType = name == branches?.current ? .checkmark : .none
    cell.tintColor = Palette.textPrimary
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    Haptics.select()
    let name = shown[indexPath.row]
    let current = branches?.current
    // A search field that is up dismisses first, so the sheet itself goes too.
    (presentingViewController ?? self).dismiss(animated: true) { [onPick] in
      if name != current { onPick(name) }
    }
  }
}
