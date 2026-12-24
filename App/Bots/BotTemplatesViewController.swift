import UIKit

/// New bot › Use template (bots/MobileBotTemplatesSheet.tsx): the templates by category with search, then a
/// blank bot. Picking one opens its page; Use template hands it back to New bot.
final class BotTemplatesViewController: UITableViewController, UISearchResultsUpdating {
  private let onPick: (BotTemplate?) -> Void
  private var query = ""
  private var category: String?
  private var groups: [(category: String, templates: [BotTemplate])] = []
  private let chips = UIStackView()

  init(onPick: @escaping (BotTemplate?) -> Void) {
    self.onPick = onPick
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.templates.title", defaultValue: "Bot templates")
    navigationItem.largeTitleDisplayMode = .never
    let search = UISearchController(searchResultsController: nil)
    search.searchResultsUpdater = self
    search.obscuresBackgroundDuringPresentation = false
    search.searchBar.placeholder = String(localized: "bots.templates.search", defaultValue: "Search templates")
    navigationItem.searchController = search
    navigationItem.hidesSearchBarWhenScrolling = false
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    tableView.keyboardDismissMode = .onDrag
    addChips()
    rebuild()
  }

  /// All and the categories, under the search field.
  private func addChips() {
    chips.spacing = Spacing.sm
    chips.translatesAutoresizingMaskIntoConstraints = false
    for value in [nil] + BotTemplate.catalog.categories.map(Optional.some) {
      let button = UIButton()
      button.configurationUpdateHandler = { button in
        var configuration = button.isSelected ? UIButton.Configuration.filled() : .gray()
        configuration.title =
          value.map(BotTemplate.categoryName) ?? String(localized: "bots.templates.allCategories", defaultValue: "All")
        configuration.buttonSize = .small
        configuration.cornerStyle = .capsule
        button.configuration = configuration
      }
      button.isSelected = value == nil
      button.addAction(
        UIAction { [weak self, weak button] _ in
          guard let self else { return }
          UISelectionFeedbackGenerator().selectionChanged()
          self.category = value
          for case let chip as UIButton in self.chips.arrangedSubviews { chip.isSelected = chip === button }
          self.rebuild()
        }, for: .primaryActionTriggered)
      chips.addArrangedSubview(button)
    }
    let scroll = UIScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.showsHorizontalScrollIndicator = false
    scroll.addSubview(chips)
    // The strip keeps to the list's width: beside it an outer screen has its buttons and clock.
    let header = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: 44))
    header.addSubview(scroll)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: header.safeAreaLayoutGuide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: header.safeAreaLayoutGuide.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: header.topAnchor), scroll.bottomAnchor.constraint(equalTo: header.bottomAnchor),
      chips.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: Spacing.lg),
      chips.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -Spacing.lg),
      chips.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      chips.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      chips.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
    ])
    chips.alignment = .center
    tableView.tableHeaderView = header
  }

  func updateSearchResults(for searchController: UISearchController) {
    query = searchController.searchBar.text ?? ""
    rebuild()
  }

  private func rebuild() {
    let catalog = BotTemplate.catalog
    groups = catalog.categories.compactMap { category in
      if let picked = self.category, picked != category { return nil }
      let templates = catalog.templates.filter { $0.category == category && $0.matches(query) }
      return templates.isEmpty ? nil : (category, templates)
    }
    tableView.reloadData()
  }

  // The last section is the blank bot, during a search too.
  override func numberOfSections(in tableView: UITableView) -> Int { groups.count + 1 }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    section < groups.count ? groups[section].templates.count : 1
  }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    if section < groups.count { return BotTemplate.categoryName(groups[section].category) }
    guard groups.isEmpty else { return nil }
    let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return String(format: String(localized: "bots.templates.noMatch", defaultValue: "No templates match “%@”"), words)
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    var content = UIListContentConfiguration.subtitleCell()
    content.secondaryTextProperties.color = Palette.textSecondary
    content.secondaryTextProperties.numberOfLines = 2
    if indexPath.section < groups.count {
      let template = groups[indexPath.section].templates[indexPath.row]
      content.text = template.shownName
      content.secondaryText = template.shownLine
      let avatar = BotAvatarView(size: 32)
      avatar.show(mascot: template.mascot)
      content.image = avatar.snapshotImage()
      content.imageProperties.cornerRadius = 8
      cell.accessoryType = .disclosureIndicator
    } else {
      content.text = String(localized: "bots.templates.blank", defaultValue: "Blank bot")
      content.secondaryText = String(
        localized: "bots.templates.blankLine", defaultValue: "Tell it what it’s for in its first chat.")
      content.image = Lucide.plus.image(size: 20)
      content.imageProperties.tintColor = Palette.textSecondary
      cell.accessoryType = .none
    }
    cell.contentConfiguration = content
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    Haptics.select()
    tableView.deselectRow(at: indexPath, animated: true)
    guard indexPath.section < groups.count else {
      onPick(nil)
      navigationController?.popViewController(animated: true)
      return
    }
    let template = groups[indexPath.section].templates[indexPath.row]
    navigationController?.pushViewController(
      BotTemplateDetailViewController(template: template) { [weak self] picked in
        guard let self else { return }
        self.onPick(picked)
        if let root = self.navigationController?.viewControllers.first {
          self.navigationController?.popToViewController(root, animated: true)
        }
      }, animated: true)
  }
}

/// One template's page (bots/MobileBotTemplateDetail.tsx): what it is, what it does first, and what it comes with.
final class BotTemplateDetailViewController: UITableViewController {
  private enum Row {
    case skill(String), schedule(BotTemplate.Schedule), event(BotTemplate.Event), connector(String)
  }

  private let template: BotTemplate
  private let onUse: (BotTemplate) -> Void
  private var comesWith: [Row] = []
  private let header = UIView()

  init(template: BotTemplate, onUse: @escaping (BotTemplate) -> Void) {
    self.template = template
    self.onUse = onUse
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = template.shownName
    navigationItem.subtitle = String(
      format: String(localized: "bots.templates.byOrca", defaultValue: "%@ · by Orca"),
      BotTemplate.categoryName(template.category))
    navigationItem.largeTitleDisplayMode = .never
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    comesWith = template.skills.map(Row.skill) + template.schedules.map(Row.schedule)
      + template.events.map(Row.event) + template.connectors.map(Row.connector)

    var configuration = UIButton.Configuration.prominentGlass()
    configuration.title = String(localized: "bots.templates.useTemplate", defaultValue: "Use template…")
    configuration.buttonSize = .large
    let use = UIButton(
      configuration: configuration,
      primaryAction: UIAction { [weak self] _ in
        guard let self else { return }
        self.onUse(self.template)
      })
    let avatar = BotAvatarView(size: 64)
    avatar.show(mascot: template.mascot)
    let line = TextLabel(template.shownLine, size: 15, color: Palette.textSecondary, alignment: .center, lines: 0)
    let stack = UIStackView(arrangedSubviews: [avatar, line, use])
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = Spacing.md
    stack.translatesAutoresizingMaskIntoConstraints = false
    header.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: header.topAnchor, constant: Spacing.md),
      stack.leadingAnchor.constraint(equalTo: header.safeAreaLayoutGuide.leadingAnchor, constant: Spacing.xl),
      stack.trailingAnchor.constraint(equalTo: header.safeAreaLayoutGuide.trailingAnchor, constant: -Spacing.xl),
      stack.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -Spacing.sm),
      use.widthAnchor.constraint(equalTo: stack.widthAnchor),
    ])
    stack.setCustomSpacing(Spacing.lg, after: line)
    tableView.tableHeaderView = header
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let fitted = header.systemLayoutSizeFitting(
      CGSize(width: tableView.bounds.width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
    guard abs(header.frame.height - fitted.height) > 0.5 else { return }
    header.frame.size.height = fitted.height
    tableView.tableHeaderView = header
  }

  private var sections: [String] {
    ["example", "firstChat"] + (template.needsSetup == nil ? [] : ["needsSetup"]) + (comesWith.isEmpty ? [] : ["comesWith"])
  }

  override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    sections[section] == "comesWith" ? comesWith.count : 1
  }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    switch sections[section] {
    case "example": String(localized: "bots.templates.exampleReply", defaultValue: "Example reply")
    case "firstChat": String(localized: "bots.templates.firstChat", defaultValue: "What it does first")
    case "needsSetup": String(localized: "bots.templates.needsSetup", defaultValue: "Needs setup")
    default: String(localized: "bots.templates.comesWith", defaultValue: "Comes with")
    }
  }

  override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
    sections[section] == "comesWith"
      ? String(
        localized: "bots.templates.comesWithNote",
        defaultValue: "Schedules start turned off. Automations and connectors are set up in its first chat, once you pick the repo or channel.")
      : nil
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    cell.selectionStyle = .none
    cell.accessoryView = nil
    var content = UIListContentConfiguration.valueCell()
    switch sections[indexPath.section] {
    case "example":
      content = UIListContentConfiguration.cell()
      content.text = template.example.enumerated().map { template.word("example\($0 + 1)", english: $1) }.joined(separator: "\n\n")
    case "firstChat":
      content = UIListContentConfiguration.cell()
      content.text = template.word("firstChat", english: template.firstChat)
    case "needsSetup":
      content = UIListContentConfiguration.cell()
      content.text = template.word("needsSetup", english: template.needsSetup ?? "")
    default:
      switch comesWith[indexPath.row] {
      case .skill(let skill):
        content = UIListContentConfiguration.subtitleCell()
        content.text = BotTemplate.skillName(skill)
        content.secondaryText = BotTemplate.skillLine(skill)
        content.image = Lucide.bookOpen.image(size: 18)
      case .schedule(let schedule):
        content = UIListContentConfiguration.subtitleCell()
        content.text = template.word("schedules.\(schedule.id).when", english: schedule.when)
        content.secondaryText = template.word("schedules.\(schedule.id).what", english: schedule.what)
        content.image = Lucide.calendarClock.image(size: 18)
        cell.accessoryView = Self.state(String(localized: "bots.templates.stateOff", defaultValue: "Off"))
      case .event(let event):
        let parts = event.parts
        content = UIListContentConfiguration.subtitleCell()
        content.text = template.word("events.\(event.id).trigger", english: parts.trigger)
        content.secondaryText = parts.action.map { template.word("events.\(event.id).action", english: $0) }
        content.image = Lucide.zap.image(size: 18)
        cell.accessoryView = Self.state(String(localized: "bots.templates.stateFirstChat", defaultValue: "First chat"))
      case .connector(let connector):
        content.text = BotTemplate.connectorNames[connector] ?? connector
        content.secondaryText = String(localized: "bots.templates.stateNotConnected", defaultValue: "Not connected")
        content.image = Lucide.plug.image(size: 18)
      }
      content.imageProperties.tintColor = Palette.textSecondary
      content.secondaryTextProperties.color = Palette.textSecondary
    }
    content.textProperties.numberOfLines = 0
    content.secondaryTextProperties.numberOfLines = 0
    cell.contentConfiguration = content
    return cell
  }
}

extension BotTemplateDetailViewController {
  private static func state(_ text: String) -> UILabel {
    let label = UILabel()
    label.text = text
    label.textColor = Palette.textMuted
    label.sizeToFit()
    return label
  }
}

extension UIView {
  /// The view drawn once at its own size, for places that take an image.
  func snapshotImage() -> UIImage {
    layoutIfNeeded()
    let size = systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    bounds = CGRect(origin: .zero, size: size)
    layoutIfNeeded()
    return UIGraphicsImageRenderer(bounds: bounds).image { context in layer.render(in: context.cgContext) }
  }
}
