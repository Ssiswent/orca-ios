import OrcaCore
import UIKit

/// A teammate's agent (bots/shared-agents/MobileSharedAgentPage.tsx): New chat, then your own chats with it. Opens
/// while its owner's computer is away too, saying so.
final class SharedAgentViewController: UITableViewController, DetailPage {
  var shareId: String { row.id }
  private enum Section { case start, chats }

  private var row: SharedAgents.Row
  private var model: BotChatsModel?
  private var drawn = BotChatsModel.Drawn()
  private var lines: [BotChatLine] = []
  private var gone = false
  private var starting = false
  /// The read the agent's host last answered while it was reached.
  private var wasLive = false
  private let bar = SharedAgentTitleView()

  init(row: SharedAgents.Row) {
    self.row = row
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.titleView = bar
    navigationItem.largeTitleDisplayMode = .never
    navigationItem.backButtonDisplayMode = .minimal
    tableView.backgroundColor = Palette.bgBase
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    tableView.refreshControl = UIRefreshControl(
      frame: .zero,
      primaryAction: UIAction { [weak self] action in
        self?.model?.read()
        (action.sender as? UIRefreshControl)?.endRefreshing()
      })
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    model?.read()
  }

  private var canOpen: Bool { row.isLive && !starting }

  override func updateProperties() {
    super.updateProperties()
    if let current = AppModel.shared.sharedAgents.row(shareId: row.id, on: row.pairedHostId) {
      row = current
      gone = false
    } else {
      gone = true
    }
    // A new key makes a new line to the host.
    if let session = row.session, model?.session !== session { model = BotChatsModel(session: session, botId: row.listing.botId) }
    bar.show(row, title: row.name, line: SharedAgentText.sharedBy(row.listing.ownerName))
    let live = row.isLive
    if live, !wasLive { model?.read() }
    wasLive = live
    drawn = model?.drawn() ?? .init()
    // What its workers do happens in the owner's workspaces.
    lines = gone ? [] : drawn.lines.filter { if case .worker = $0 { false } else { true } }
    tableView.reloadData()
    contentUnavailableConfiguration = gone
      ? SharedAgentText.removed(row) { [weak self] in self?.navigationController?.popToRootViewController(animated: true) } : nil
  }

  // MARK: Table

  override func numberOfSections(in tableView: UITableView) -> Int { gone ? 0 : lines.isEmpty ? 1 : 2 }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { section == 0 ? 1 : lines.count }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    cell.accessibilityTraits = .button
    if indexPath.section == 0 {
      var content = UIListContentConfiguration.cell()
      content.image = Lucide.squarePen.image(size: 18, strokeWidth: 2)
      content.imageProperties.tintColor = Palette.accentBlue
      content.text = String(localized: "bots.shared.newChat", defaultValue: "New chat")
      content.textProperties.color = Palette.accentBlue
      cell.contentConfiguration = content
      if starting {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        cell.accessoryView = spinner
      } else {
        cell.accessoryView = nil
      }
      dim(cell, !row.isLive)
      return cell
    }
    cell.accessoryView = nil
    guard let model else { return cell }
    let line = lines[indexPath.row]
    var content = BotChatLineConfiguration.make(line, in: drawn, model: model)
    content?.fold = nil
    cell.contentConfiguration = content
    dim(cell, isUnmadeHome(line) && !row.isLive)
    return cell
  }

  private func dim(_ cell: UITableViewCell, _ off: Bool) {
    cell.contentView.alpha = off ? 0.4 : 1
    if off { cell.accessibilityTraits.insert(.notEnabled) }
  }

  /// Your Home row before its first open: its host makes the chat.
  private func isUnmadeHome(_ line: BotChatLine) -> Bool {
    if case .chat(let id, _) = line { id.isEmpty } else { false }
  }

  override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    section == 1 ? SettingsList.header(String(localized: "bots.shared.yourChats", defaultValue: "Your chats"), first: false) : awayLine
  }

  private var awayLine: UIView? {
    guard !row.isLive else { return nil }
    let view = UITableViewHeaderFooterView()
    var content = UIListContentConfiguration.footer()
    content.image = Lucide.cloudOff.image(size: 15, strokeWidth: 2)
    content.imageProperties.tintColor = Palette.textMuted
    content.text = SharedAgentText.reconnecting(row.listing.ownerName)
    content.textProperties.color = Palette.textSecondary
    view.contentConfiguration = content
    return view
  }

  override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
    indexPath.section == 0 ? canOpen : !isUnmadeHome(lines[indexPath.row]) || canOpen
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard let session = row.session, let model else { return }
    let botId = row.listing.botId
    if indexPath.section == 0 {
      return make(title: nil) { try await session.api.startBotChat(botId: botId, newChatId: UUID().uuidString.lowercased()) }
    }
    let line = lines[indexPath.row]
    guard case .chat(let id, _) = line, let chat = drawn.chats[id] else {
      UISelectionFeedbackGenerator().selectionChanged()
      if case .runs(let id) = line { model.toggleRuns(id) } else { model.step(line) }
      return
    }
    let title = BotChatText.title(chat)
    if isUnmadeHome(line) {
      make(title: title) { try await session.api.openBotHomeChat(botId: botId) }
    } else if chat.run == nil {
      open(chat.liveSessionId ?? chat.id, title: title)
    }
  }

  private func make(title: String?, _ start: @escaping () async throws -> String) {
    guard canOpen else { return }
    Haptics.select()
    starting = true
    setNeedsUpdateProperties()
    Task {
      defer {
        starting = false
        setNeedsUpdateProperties()
      }
      do {
        open(try await start(), title: title)
      } catch {
        Toast.shared.show(String(localized: "bots.sharedAgents.notSent", defaultValue: "Not sent; try again."), kind: .error)
      }
    }
  }

  private func open(_ sessionId: String, title: String?) {
    navigationController?.pushViewController(
      SharedAgentChatViewController(row: row, sessionId: sessionId, chatTitle: title), animated: true)
  }
}
