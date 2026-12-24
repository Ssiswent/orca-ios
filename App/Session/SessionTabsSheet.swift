import OrcaCore
import UIKit

/// Every tab of the workspace (session/tabs/MobileSessionSidebarTabs.tsx): what needs you, what works, the rest, and
/// the ways on from here: the workspace's places, the computer's other workspaces and a new tab.
final class SessionTabsSheet: UITableViewController {
  struct Place {
    var title: String
    var icon: Lucide
    var color: UIColor?
    var badge = 0
    var open: () -> Void
  }

  struct Content {
    var tabs: [SessionTab]
    var shownId: String?
    /// A tab that can't be closed: a bot's Home chat.
    var homeId: String?
    var marks: [String: UIImage] = [:]
  }

  private enum Row: Equatable {
    case place(Int)
    case tab(SessionTab, pane: Bool)
    case split(SessionTabEntry)
    case older(Int)
    case closeFinished(Int)
    case workspace(OtherWorkspace)
  }

  private enum Placement: Equatable { case needsYou, working, other, older }

  private let places: [Place]
  private let content: () -> Content
  private let workspaces: () -> [OtherWorkspace]
  private var sections: [(title: String?, rows: [Row])] = []
  /// Where each entry sat when the sheet opened: a row doesn't move under the finger as its agent works on.
  private var placed: [String: Placement] = [:]
  private var olderOpen = false

  var onSelect: ((SessionTab) -> Void)?
  /// The view the tap was on, for a confirm to point at.
  var onClose: ((SessionTab, UIView) -> Void)?
  var onCloseFinished: (([SessionTab], UIView) -> Void)?
  var onWorkspace: ((OtherWorkspace) -> Void)?
  var onNewTab: (() -> Void)?
  var menu: ((SessionTab, UIView) -> UIMenu?)?

  init(workspaceName: String?, places: [Place], content: @escaping () -> Content, workspaces: @escaping () -> [OtherWorkspace]) {
    self.places = places
    self.content = content
    self.workspaces = workspaces
    super.init(style: .insetGrouped)
    title = workspaceName
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func sheet() -> UINavigationController {
    let navigation = UINavigationController(rootViewController: self)
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    let add = UIBarButtonItem(
      image: Lucide.plus.image(size: 20, strokeWidth: 2), primaryAction: UIAction { [weak self] _ in self?.leave { $0.onNewTab?() } })
    add.accessibilityLabel = String(localized: "session.sheets.newTab", defaultValue: "New tab")
    navigationItem.leftBarButtonItem = add
    if let sheet = navigation.sheetPresentationController {
      sheet.detents = [.medium(), .large()]
      sheet.prefersGrabberVisible = true
    }
    return navigation
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    tableView.register(SessionTabCell.self, forCellReuseIdentifier: "tab")
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
    reload()
  }

  private var now: Double { Date().timeIntervalSince1970 * 1000 }

  /// Reads the tabs again, keeping every row that is still there in its place.
  func reload() {
    guard isViewLoaded else { return }
    let content = content()
    let now = now
    let entries = content.tabs.entries(now: now)
    let older = content.tabs.older(now: now, shown: content.shownId)
    for entry in entries where placed[entry.id] == nil {
      let place: Placement =
        switch entry.group {
        case .needsYou: .needsYou
        case .working: .working
        case .other: older.contains(entry.id) ? .older : .other
        }
      placed[entry.id] = place
    }
    let rows = { (placement: Placement) -> [Row] in
      entries.filter { self.placed[$0.id] == placement }.flatMap { entry -> [Row] in
        entry.panes.count == 1 ? [.tab(entry.panes[0], pane: false)] : [.split(entry)] + entry.panes.map { .tab($0, pane: true) }
      }
    }
    var next: [(title: String?, rows: [Row])] = []
    if !places.isEmpty { next.append((nil, places.indices.map(Row.place))) }
    let waiting = rows(.needsYou)
    let working = rows(.working)
    var other = rows(.other)
    let folded = entries.filter { placed[$0.id] == .older }.count
    if folded > 0 { other.append(.older(folded)) }
    if olderOpen { other += rows(.older) }
    let finished = content.tabs.finished(now: now, shown: content.shownId).filter { $0.id != content.homeId }
    if !finished.isEmpty { other.append(.closeFinished(finished.count)) }
    if !waiting.isEmpty {
      next.append((String(localized: "session.tabsSheet.needsYou", defaultValue: "Needs you"), waiting))
    }
    if !working.isEmpty { next.append((String(localized: "session.tabsSheet.working", defaultValue: "Working"), working)) }
    if !other.isEmpty {
      // Alone, the rest needs no name.
      let named = !waiting.isEmpty || !working.isEmpty
      next.append(
        (named ? String(localized: "session.tabsSheet.everythingElse", defaultValue: "Everything else") : nil, other))
    }
    let workspaces = workspaces()
    if !workspaces.isEmpty {
      next.append(
        (String(localized: "session.sidebar.otherWorkspaces", defaultValue: "Other workspaces"), workspaces.map(Row.workspace)))
    }
    sections = next
    tableView.reloadData()
  }

  private func leave(_ then: @escaping (SessionTabsSheet) -> Void) {
    dismiss(animated: true) { [self] in then(self) }
  }

  override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].title }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let row = sections[indexPath.section].rows[indexPath.row]
    if case .tab(let tab, let pane) = row {
      let cell = tableView.dequeueReusableCell(withIdentifier: "tab", for: indexPath) as! SessionTabCell
      let content = content()
      cell.show(tab, pane: pane, shown: tab.id == content.shownId, closable: tab.id != content.homeId, mark: content.marks[tab.id], now: now)
      cell.onClose = { [weak self] source in self?.onClose?(tab, source) }
      return cell
    }
    let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
    var content = UIListContentConfiguration.valueCell()
    content.textProperties.color = Palette.textPrimary
    content.secondaryTextProperties.color = Palette.textSecondary
    content.imageProperties.tintColor = Palette.textSecondary
    content.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
    cell.accessoryView = nil
    cell.accessoryType = .none
    cell.accessibilityLabel = nil
    switch row {
    case .place(let index):
      let place = places[index]
      content.text = place.title
      content.image = place.icon.image(size: 18)
      content.imageProperties.tintColor = place.color ?? Palette.textPrimary
      content.secondaryText = place.badge > 0 ? "\(place.badge)" : nil
      cell.accessoryType = .disclosureIndicator
    case .split(let entry):
      let count = entry.panes.count
      content.text =
        count == 1
        ? String(format: String(localized: "session.tabsSheet.panes_one", defaultValue: "%1$lld pane"), count)
        : String(format: String(localized: "session.tabsSheet.panes_other", defaultValue: "%1$lld panes"), count)
      content.image = Lucide.panelsTopLeft.image(size: 18)
      cell.accessoryView = entry.state.map { SessionTabCell.mark($0, unread: entry.unread) } ?? nil
    case .older(let count):
      content.text = String(format: String(localized: "session.tabsSheet.olderCount", defaultValue: "%1$lld older"), count)
      content.textProperties.color = Palette.textSecondary
      let chevron = UIImageView(image: UIImage(systemName: olderOpen ? "chevron.up" : "chevron.down"))
      chevron.tintColor = Palette.textMuted
      chevron.preferredSymbolConfiguration = .init(pointSize: 13, weight: .semibold)
      chevron.sizeToFit()
      cell.accessoryView = chevron
    case .closeFinished(let count):
      content.text = TabCloseWords.closeFinished(count)
      content.textProperties.color = Palette.accentBlue
    case .workspace(let workspace):
      content = .subtitleCell()
      content.text = workspace.name
      content.textProperties.color = Palette.textPrimary
      content.secondaryText = workspace.waiting.map { TabAsk.line(for: $0, title: $0.listName(typeLabel: ""), now: now) }
      content.secondaryTextProperties.color = Palette.textSecondary
      content.secondaryTextProperties.numberOfLines = 2
      content.image = Lucide.folder.image(size: 18)
      content.imageProperties.tintColor = Palette.textSecondary
      content.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
      if workspace.needsYou > 0 {
        let count = TextLabel("\(workspace.needsYou)", size: 13, weight: .semibold, color: AgentColor.attention)
        count.accessibilityLabel = Self.needYou(workspace.needsYou)
        count.translatesAutoresizingMaskIntoConstraints = true
        count.sizeToFit()
        cell.accessoryView = count
      } else {
        cell.accessoryType = .disclosureIndicator
      }
    case .tab: break
    }
    cell.contentConfiguration = content
    return cell
  }

  /// "2 need you".
  static func needYou(_ count: Int) -> String {
    count == 1
      ? String(format: String(localized: "session.tabBar.needYou_one", defaultValue: "%1$lld needs you"), count)
      : String(format: String(localized: "session.tabBar.needYou_other", defaultValue: "%1$lld need you"), count)
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    switch sections[indexPath.section].rows[indexPath.row] {
    case .place(let index): leave { $0.places[index].open() }
    case .tab(let tab, _): leave { $0.onSelect?(tab) }
    case .split(let entry): leave { $0.onSelect?(entry.defaultPane) }
    case .workspace(let workspace): leave { $0.onWorkspace?(workspace) }
    case .older:
      olderOpen.toggle()
      reload()
    case .closeFinished:
      let content = content()
      let finished = content.tabs.finished(now: now, shown: content.shownId).filter { $0.id != content.homeId }
      if !finished.isEmpty, let cell = tableView.cellForRow(at: indexPath) { onCloseFinished?(finished, cell) }
    }
  }

  override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint)
    -> UIContextMenuConfiguration?
  {
    guard case .tab(let tab, _) = sections[indexPath.section].rows[indexPath.row], let cell = tableView.cellForRow(at: indexPath),
      let menu = menu?(tab, cell)
    else { return nil }
    return UIContextMenuConfiguration(actionProvider: { _ in menu })
  }
}

/// A tab: its agent's mark, its name, what it waits on, and its × .
private final class SessionTabCell: UITableViewCell {
  var onClose: ((UIView) -> Void)?
  private let close = UIButton(configuration: .plain())

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    close.configuration?.image = Lucide.x.image(size: 14, strokeWidth: 2.2)
    close.configuration?.baseForegroundColor = Palette.textMuted
    close.configuration?.contentInsets = .init(top: 10, leading: 10, bottom: 10, trailing: 4)
    close.addAction(
      UIAction { [weak self] _ in
        guard let self else { return }
        self.onClose?(self.close)
      }, for: .primaryActionTriggered)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  static func mark(_ state: AgentListState, unread: Bool) -> UIView? {
    guard state != .idle, state != .done || unread else { return nil }
    let dot = AgentStatusDot()
    dot.set(status: state.rawValue)
    dot.isAccessibilityElement = true
    dot.accessibilityLabel = unread ? String(localized: "agents.list.unread", defaultValue: "Unread") : state.word
    let box = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 14))
    box.addSubview(dot)
    NSLayoutConstraint.activate([
      dot.centerXAnchor.constraint(equalTo: box.centerXAnchor), dot.centerYAnchor.constraint(equalTo: box.centerYAnchor),
    ])
    return box
  }

  func show(_ tab: SessionTab, pane: Bool, shown: Bool, closable: Bool, mark picture: UIImage?, now: Double) {
    var content = UIListContentConfiguration.subtitleCell()
    let state = tab.state(now: now)
    content.text = tab.label
    content.textProperties.numberOfLines = 1
    content.textProperties.lineBreakMode = tab.titleIsPath ? .byTruncatingHead : .byTruncatingTail
    content.textProperties.font = .systemFont(ofSize: 17, weight: shown || tab.unread ? .semibold : .regular)
    content.textProperties.color = Palette.textPrimary
    if state?.group == .needsYou, let agent = tab.status {
      content.secondaryText = TabAsk.line(for: agent, title: tab.label, now: now)
      content.secondaryTextProperties.color = Palette.textSecondary
      content.secondaryTextProperties.numberOfLines = 2
    }
    content.image = picture ?? tab.image(size: 18)
    content.imageProperties.tintColor = Palette.textSecondary
    content.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
    if pane { content.directionalLayoutMargins.leading += Spacing.lg }
    contentConfiguration = content
    close.accessibilityLabel = String(
      format: String(localized: "session.tabsSheet.closeTab", defaultValue: "Close %1$@"), tab.label)
    let mark = state.flatMap { Self.mark($0, unread: tab.unread) }
    let accessory = UIView(frame: CGRect(x: 0, y: 0, width: (mark == nil ? 0 : 18) + (closable ? 36 : 0), height: 40))
    mark?.frame.origin.y = 13
    mark.map(accessory.addSubview)
    if closable {
      close.frame = CGRect(x: accessory.bounds.width - 36, y: 0, width: 36, height: 40)
      accessory.addSubview(close)
    }
    accessoryView = accessory
    backgroundConfiguration = nil
    if shown {
      var background = defaultBackgroundConfiguration()
      background.backgroundColor = Palette.accentBlue.withAlphaComponent(0.12)
      backgroundConfiguration = background
    }
    accessibilityTraits = shown ? [.button, .selected] : .button
    let words = [tab.label, state == nil || state == .idle ? nil : state?.word, content.secondaryText]
    accessibilityLabel = words.compactMap { $0 }.joined(separator: ", ")
  }
}
