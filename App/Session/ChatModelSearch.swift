import OrcaCore
import UIKit

/// Every model the agent lists, with a search field, for lists too long for a menu.
final class ChatModelSearchController: UITableViewController, UISearchResultsUpdating {
  private let groups: ChatModelGroups
  private var showsMore: Bool
  private let current: String?
  private var shown: [ChatOptions.Model] = []
  private let pick: (String) -> Void
  private let search = UISearchController(searchResultsController: nil)
  /// Past this many models the list is for searching, so the field opens ready to type.
  private static let focusCount = 31

  init(groups: ChatModelGroups, current: String?, pick: @escaping (String) -> Void) {
    self.groups = groups
    // Open where the one in use is.
    showsMore = groups.legacy.contains { $0.id == current }
    self.current = current
    self.pick = pick
    super.init(style: .insetGrouped)
    title = String(localized: "chat.sessionOptionCopy.model", defaultValue: "Model")
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  static func sheet(groups: ChatModelGroups, current: String?, pick: @escaping (String) -> Void) -> UIViewController {
    let navigation = UINavigationController(rootViewController: ChatModelSearchController(groups: groups, current: current, pick: pick))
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
    updateSearchResults(for: search)
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if groups.current.count + groups.legacy.count >= Self.focusCount { search.searchBar.becomeFirstResponder() }
  }

  func updateSearchResults(for searchController: UISearchController) {
    let words = (searchController.searchBar.text ?? "").lowercased().split(separator: " ")
    let all = words.isEmpty ? groups.current + (showsMore ? groups.legacy : []) : groups.current + groups.hidden + groups.legacy
    shown = all.filter { model in
      let text = [model.label, model.id, model.description ?? "", Self.words(about: model) ?? ""].joined(separator: " ").lowercased()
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

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { shown.count + (offersMore ? 1 : 0) }

  private var isSearching: Bool { !(search.searchBar.text ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
  private var offersMore: Bool { !isSearching && !groups.legacy.isEmpty }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "model", for: indexPath)
    guard indexPath.row < shown.count else {
      var more = UIListContentConfiguration.cell()
      more.text = showsMore
        ? String(localized: "chat.sessionOptionRows.fewerModels", defaultValue: "Fewer models")
        : String(localized: "chat.sessionOptionRows.moreModels", defaultValue: "More models")
      more.textProperties.color = Palette.accentBlue
      cell.contentConfiguration = more
      cell.accessoryType = .none
      return cell
    }
    let model = shown[indexPath.row]
    var content = UIListContentConfiguration.subtitleCell()
    content.text = model.label
    content.secondaryText = Self.detail(model, isLegacy: isSearching && groups.legacy.contains { $0.id == model.id })
    content.secondaryTextProperties.color = Palette.textMuted
    cell.contentConfiguration = content
    cell.accessoryType = model.id == current ? .checkmark : .none
    return cell
  }

  /// What sets a model apart in the list: that it is the default, and the host's words about it.
  static func detail(_ model: ChatOptions.Model, isLegacy: Bool = false) -> String? {
    let marker = model.isDefault ? String(localized: "chat.sessionOptionRows.defaultMarker", defaultValue: "Default") : nil
    let legacy = isLegacy ? String(localized: "chat.sessionOptionRows.legacyTag", defaultValue: "Legacy") : nil
    let all = [legacy, marker, words(about: model)].compactMap { $0 }.filter { !$0.isEmpty }
    return all.isEmpty ? nil : all.joined(separator: " · ")
  }

  /// The host's words about a model; Orca's own about the ones it lists itself, in the phone's language.
  static func words(about model: ChatOptions.Model) -> String? {
    switch (model.id, model.description) {
    case ("fable", "Most capable for the hardest, longest-running tasks"):
      String(localized: "agentOptions.modelDescription.claudeFable", defaultValue: "Most capable for the hardest, longest-running tasks")
    case ("opus", "Best for everyday, complex tasks"):
      String(localized: "agentOptions.modelDescription.claudeOpus", defaultValue: "Best for everyday, complex tasks")
    case ("sonnet", "Efficient for routine tasks"):
      String(localized: "agentOptions.modelDescription.claudeSonnet", defaultValue: "Efficient for routine tasks")
    case ("haiku", "Fastest for quick answers"):
      String(localized: "agentOptions.modelDescription.claudeHaiku", defaultValue: "Fastest for quick answers")
    case ("grok-4.7", "xAI's latest frontier model"):
      String(localized: "agentOptions.modelDescription.grok47", defaultValue: "xAI's latest frontier model")
    case ("grok-4.6", "xAI's previous frontier model"):
      String(localized: "agentOptions.modelDescription.grok46", defaultValue: "xAI's previous frontier model")
    case ("grok-4.5", "An earlier xAI frontier model"):
      String(localized: "agentOptions.modelDescription.grok45", defaultValue: "An earlier xAI frontier model")
    default: model.description
    }
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    guard indexPath.row < shown.count else {
      showsMore.toggle()
      tableView.deselectRow(at: indexPath, animated: true)
      updateSearchResults(for: search)
      return
    }
    let id = shown[indexPath.row].id
    Haptics.select()
    // The search field presents over this controller, so the sheet closes from its own presenter.
    navigationController?.presentingViewController?.dismiss(animated: true) { [pick] in pick(id) }
  }
}
