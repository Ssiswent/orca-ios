import OrcaCore
import UIKit

/// Reorder bots (bots/MobileBotsReorderSheet.tsx): a desktop's bots and rooms in the one order its sidebar keeps,
/// dragged here while it sorts them Manual.
final class BotsReorderViewController: UITableViewController {
  private let session: HostSession
  private var shown: [BotSidebarView.Entry] = []
  /// The order a drop made, shown until the desktop's own catches up.
  private var dropped: [String]?

  /// Rooms that couldn't be read would be left out of the order, so it waits for them.
  static func offered(by session: HostSession) -> Bool {
    guard session.connectionState == .connected, session.bots.view.sort == .manual, let status = session.status else { return false }
    let takesGroups = status.supports(HostCapability.botGroups)
    return (!takesGroups || session.botGroupListingState == .ready(incomplete: false)) && session.bots.bots.count + session.botGroups.count > 1
  }

  init(session: HostSession) {
    self.session = session
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.section.reorderTitle", defaultValue: "Reorder bots")
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    view.backgroundColor = Palette.bgBase
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    tableView.rowHeight = 60
    tableView.separatorInset.left = Spacing.lg + 32 + Spacing.md
    tableView.isEditing = true
  }

  override func updateProperties() {
    super.updateProperties()
    // Leaving Manual on the desktop ends the drag, as it drags only then.
    if !Self.offered(by: session), presentedViewController == nil, viewIfLoaded?.window != nil { return dismiss(animated: true) }
    let live = liveEntries
    if let kept = dropped, BotSidebarView.ordered(live, by: kept).map(\.id) == live.map(\.id) { dropped = nil }
    let next = dropped.map { BotSidebarView.ordered(live, by: $0) } ?? live
    guard !tableView.hasUncommittedUpdates, next.map(\.id) != shown.map(\.id) || next.map(\.name) != shown.map(\.name) else { return }
    shown = next
    tableView.reloadData()
  }

  private var liveEntries: [BotSidebarView.Entry] {
    var view = BotSidebarView()
    view.sort = .manual
    return view.arranged(
      session.bots.bots.map {
        BotSidebarView.Entry(
          id: $0.id, name: $0.name, isBot: true, order: $0.sidebarOrder, createdAt: $0.createdAt ?? 0, activityAt: 0)
      }
        + session.botGroups.map {
          BotSidebarView.Entry(
            id: "group:\($0.id)", name: $0.name, isBot: false, order: $0.sidebarOrder, createdAt: $0.createdAt, activityAt: 0)
        })
  }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { shown.count }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    let entry = shown[indexPath.row]
    for view in cell.contentView.subviews { view.removeFromSuperview() }
    let face: UIView
    if let group = group(entry) {
      let stack = BotFaceStackView(size: 32)
      stack.show(group.members.compactMap { session.bot(id: $0.botId) }, session: session)
      face = stack
    } else {
      let avatar = BotAvatarView(size: 32, circular: true)
      if let bot = session.bot(id: entry.id) { avatar.show(bot, session: session) } else { avatar.show(initialOf: entry.name) }
      face = avatar
    }
    let name = TextLabel(entry.name, size: 16, weight: .medium)
    for view in [face, name] as [UIView] { cell.contentView.addSubview(view) }
    NSLayoutConstraint.activate([
      face.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: Spacing.lg),
      face.centerYAnchor.constraint(equalTo: cell.contentView.centerYAnchor),
      name.leadingAnchor.constraint(equalTo: face.trailingAnchor, constant: Spacing.md),
      name.trailingAnchor.constraint(lessThanOrEqualTo: cell.contentView.trailingAnchor, constant: -Spacing.sm),
      name.centerYAnchor.constraint(equalTo: cell.contentView.centerYAnchor),
    ])
    cell.backgroundColor = Palette.bgPanel
    cell.selectionStyle = .none
    cell.accessibilityLabel = entry.name
    return cell
  }

  private func group(_ entry: BotSidebarView.Entry) -> BotGroup? {
    entry.isBot ? nil : session.botGroups.first { "group:\($0.id)" == entry.id }
  }

  override func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle { .none }
  override func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool { false }
  override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool { true }

  override func tableView(_ tableView: UITableView, moveRowAt from: IndexPath, to: IndexPath) {
    guard from != to else { return }
    shown.insert(shown.remove(at: from.row), at: to.row)
    let ids = shown.map(\.id)
    dropped = ids
    let live = liveEntries
    let moved = zip(BotSidebarView.ordered(live, by: ids), BotSidebarView.places(live)).map { ($0, $1) }
    Task { await save(moved) }
  }

  /// Every row is written: a second drop can land before the desktop says what the first saved.
  private func save(_ moved: [(BotSidebarView.Entry, Double)]) async {
    let api = session.api
    do {
      try await withThrowingTaskGroup(of: Void.self) { group in
        for (entry, order) in moved {
          group.addTask {
            if entry.isBot {
              _ = try await api.updateBot(botId: entry.id, ["sidebarOrder": .number(order)])
            } else {
              try await api.reorderBotGroup(id: String(entry.id.dropFirst("group:".count)), sidebarOrder: order)
            }
          }
        }
        try await group.waitForAll()
      }
    } catch {
      // The desktop's order stands; the list shows it again.
      dropped = nil
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      let alert = UIAlertController(title: BotFailureText.text(error), message: nil, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default))
      present(alert, animated: true)
    }
    await session.refresh()
    setNeedsUpdateProperties()
  }
}
