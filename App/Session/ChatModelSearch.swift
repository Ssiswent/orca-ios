import OrcaCore
import UIKit

/// Every model the agent lists, with a search field, for lists too long for a menu.
final class ChatModelSearchController: UITableViewController, UISearchResultsUpdating {
  private let models: [ChatOptions.Model]
  private let current: String?
  private var shown: [ChatOptions.Model]
  private let pick: (String) -> Void
  private let search = UISearchController(searchResultsController: nil)
  /// Past this many models the list is for searching, so the field opens ready to type.
  private static let focusCount = 31

  init(models: [ChatOptions.Model], current: String?, pick: @escaping (String) -> Void) {
    self.models = models
    self.current = current
    self.pick = pick
    shown = models
    super.init(style: .insetGrouped)
    title = String(localized: "chat.sessionOptionCopy.model", defaultValue: "Model")
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  static func sheet(models: [ChatOptions.Model], current: String?, pick: @escaping (String) -> Void) -> UIViewController {
    let navigation = UINavigationController(rootViewController: ChatModelSearchController(models: models, current: current, pick: pick))
    navigation.sheetPresentationController?.detents = [.medium(), .large()]
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    return navigation
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    search.searchResultsUpdater = self
    search.obscuresBackgroundDuringPresentation = false
    search.searchBar.placeholder = String(localized: "chat.sessionOptionPickers.searchModels", defaultValue: "Search models")
    search.searchBar.autocorrectionType = .no
    search.searchBar.autocapitalizationType = .none
    navigationItem.searchController = search
    navigationItem.hidesSearchBarWhenScrolling = false
    navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
      self?.dismiss(animated: true)
    })
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "model")
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if models.count >= Self.focusCount { search.searchBar.becomeFirstResponder() }
  }

  func updateSearchResults(for searchController: UISearchController) {
    let words = (searchController.searchBar.text ?? "").lowercased().split(separator: " ")
    shown = models.filter { model in
      let text = [model.label, model.id, model.description ?? ""].joined(separator: " ").lowercased()
      return words.allSatisfy { text.contains($0) }
    }
    if shown.isEmpty {
      var empty = UIContentUnavailableConfiguration.search()
      empty.text = String(
        format: String(localized: "chat.sessionOptionPickers.noModelsMatch", defaultValue: "No models match “%1$@”"),
        searchController.searchBar.text ?? "")
      empty.secondaryText = nil
      contentUnavailableConfiguration = empty
    } else {
      contentUnavailableConfiguration = nil
    }
    tableView.reloadData()
  }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { shown.count }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let model = shown[indexPath.row]
    let cell = tableView.dequeueReusableCell(withIdentifier: "model", for: indexPath)
    var content = UIListContentConfiguration.subtitleCell()
    content.text = model.label
    content.secondaryText = Self.detail(model)
    content.secondaryTextProperties.color = Palette.textMuted
    cell.contentConfiguration = content
    cell.accessoryType = model.id == current ? .checkmark : .none
    return cell
  }

  /// What sets a model apart in the list: that it is the default, and the host's words about it.
  static func detail(_ model: ChatOptions.Model) -> String? {
    let marker = model.isDefault ? String(localized: "chat.sessionOptionRows.defaultMarker", defaultValue: "Default") : nil
    let all = [marker, model.description].compactMap { $0 }.filter { !$0.isEmpty }
    return all.isEmpty ? nil : all.joined(separator: " · ")
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    let id = shown[indexPath.row].id
    Haptics.select()
    // The search field presents over this controller, so the sheet closes from its own presenter.
    navigationController?.presentingViewController?.dismiss(animated: true) { [pick] in pick(id) }
  }
}
