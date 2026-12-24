import OrcaCore
import UIKit

/// The rows of a desktop's Bots section in its workspace list.
enum BotHostRow: Hashable {
  case bot(String)
  /// A line of an unfolded bot's chats.
  case line(botId: String, BotChatLine)
  /// Lines that found a worker by name, under its bot.
  case worker(botId: String, String)
  case group(String)
  case showMore
  case paused
  case note(String)
}

/// The Bots section of one desktop's workspace list (mobile/src/bots/host-bot-sections.ts): bots and rooms in the
/// desktop's own order, each unfolding to its chats, then what stops the rest from showing.
@MainActor
final class BotHostSection {
  private let session: HostSession
  private weak var host: UIViewController?
  /// Something here changed that no observed read tells of.
  private let onChange: () -> Void
  /// Kept per desktop while the app runs; every bot starts folded.
  private static var unfolded: [UUID: Set<String>] = [:]
  private static var folded: Set<UUID> = []
  private var models: [String: BotChatsModel] = [:]
  private var drawn: [String: BotChatsModel.Drawn] = [:]
  private var showsAll = false
  private var pausedOpen = false
  /// A search also shows the paused bots the desktop's options hide.
  private var searchesPaused = false
  private var purposes: [String: String]?
  private var purposeLines: [String: String] = [:]
  private var hidden = 0
  private var pausedBots: [Bot] = []
  private(set) var count = 0
  private var needles = ""

  init(session: HostSession, host: UIViewController, onChange: @escaping () -> Void) {
    self.session = session
    self.host = host
    self.onChange = onChange
  }

  var isFolded: Bool { Self.folded.contains(session.host.id) }
  private var unfolded: Set<String> { Self.unfolded[session.host.id] ?? [] }

  /// The desktop's rows its projects leave out: the homes of bots and rooms, and what bots made when it says so.
  func listedElsewhere() -> Set<String> {
    var ids = Set(session.bots.bots.map(\.homeWorktreeId))
    ids.formUnion(session.botGroups.compactMap { $0.folderWorkspaceId.map { "folder:\($0)" } })
    if session.bots.hidesBotWorkspaces {
      for bot in session.bots.bots { ids.formUnion(BotRowFacts.workers(of: bot, in: session.worktrees).map(\.id)) }
    }
    return ids
  }

  func stop() {
    for model in models.values { model.stop() }
    models = [:]
  }

  // MARK: Rows

  private func entries(now: Double) -> [BotSidebarView.Entry] {
    session.bots.bots.map { bot in
      let facts = session.rowFacts(of: bot, now: now)
      var entry = BotSidebarView.Entry(
        id: bot.id, name: bot.name, isBot: true, order: bot.sidebarOrder, createdAt: bot.createdAt ?? 0,
        activityAt: facts.activityAt)
      entry.paused = bot.paused
      entry.shared = bot.sharedFromId != nil
      let working = facts.face == .working || { if case .workingElsewhere = facts.line { true } else { false } }()
      entry.priority = facts.needsYou > 0 ? 0 : facts.face == .unread ? 1 : working ? 2 : 3
      entry.asleep = entry.priority == 3
      return entry
    }
      + session.botGroups.map { group in
        var entry = BotSidebarView.Entry(
          id: "group:\(group.id)", name: group.name, isBot: false, order: group.sidebarOrder, createdAt: group.createdAt,
          activityAt: group.latest?.at ?? 0)
        switch BotGroupRowConfiguration(group: group, session: session).face {
        case .ask: entry.priority = 0
        case .working: entry.priority = 2
        default: break
        }
        return entry
      }
  }

  private func row(_ entry: BotSidebarView.Entry) -> BotHostRow {
    entry.isBot ? .bot(entry.id) : .group(String(entry.id.dropFirst("group:".count)))
  }

  /// Everything under a bot's own row while it is unfolded; nothing until its first read lands.
  private func lines(_ botId: String) -> [BotHostRow] {
    guard unfolded.contains(botId), session.connectionState == .connected else { return [] }
    let model = models[botId] ?? {
      let model = BotChatsModel(session: session, botId: botId)
      models[botId] = model
      return model
    }()
    model.start()
    guard model.tree != nil else { return [] }
    let next = model.drawn()
    drawn[botId] = next
    return next.lines.map { .line(botId: botId, $0) }
  }

  /// The section's rows; nil draws no section at all.
  func rows(search: String) -> [BotHostRow]? {
    let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if needle != needles { searchesPaused = false }
    needles = needle
    for (id, model) in models where !unfolded.contains(id) {
      model.stop()
      models[id] = nil
      drawn[id] = nil
    }
    let now = Date().timeIntervalSince1970 * 1000
    let all = entries(now: now)
    var view = session.bots.view
    purposeLines = [:]
    if !needle.isEmpty { return found(needle, all, view: &view) }
    let arranged = view.arranged(all)
    count = arranged.count
    let paused = arranged.filter(\.paused)
    pausedBots = paused.compactMap { session.bot(id: $0.id) }
    let active = arranged.filter { !$0.paused }
    var rows: [BotHostRow] = []
    if !isFolded {
      let shown = showsAll ? active : BotSidebarView.capped(active)
      hidden = active.count - shown.count
      for entry in shown {
        rows.append(row(entry))
        if entry.isBot { rows += lines(entry.id) }
      }
      if hidden > 0 { rows.append(.showMore) }
      if !paused.isEmpty {
        rows.append(.paused)
        if pausedOpen {
          for entry in paused {
            rows.append(row(entry))
            rows += lines(entry.id)
          }
        }
      }
    }
    if let note { rows.append(.note(note)) }
    return rows.isEmpty && !isFolded && session.botsAvailability != .loading && !canCreate ? nil : rows
  }

  private func found(_ needle: String, _ all: [BotSidebarView.Entry], view: inout BotSidebarView) -> [BotHostRow]? {
    if purposes == nil {
      purposes = [:]
      Task {
        purposes = await session.api.botPurposes()
        onChange()
      }
    }
    if searchesPaused { view.hidePaused = false }
    let search = ListSearch(needle)
    var matches: [String: [BotHostRow]] = [:]
    for entry in all {
      let workers = entry.isBot
        ? session.bot(id: entry.id).map { BotRowFacts.workers(of: $0, in: session.worktrees) } ?? [] : []
      let lines = workers.filter { $0.displayName.lowercased().contains(needle) || $0.branch.lowercased().contains(needle) }
      if search?.ranges(in: entry.name) != nil {
        matches[entry.id] = [row(entry)]
      } else if let purpose = purposes?[entry.id], search?.ranges(in: purpose) != nil {
        purposeLines[entry.id] = purpose
        matches[entry.id] = [row(entry)]
      } else if !lines.isEmpty {
        matches[entry.id] = [row(entry)]
      } else {
        continue
      }
      matches[entry.id]? += lines.map { .worker(botId: entry.id, $0.id) }
    }
    let hit = all.filter { matches[$0.id] != nil }
    let arranged = view.arranged(hit)
    count = arranged.count
    let paused = view.hidePaused ? hit.filter(\.paused).count : 0
    guard !arranged.isEmpty else {
      pausedMatches = paused
      return nil
    }
    pausedMatches = 0
    return arranged.flatMap { matches[$0.id] ?? [] }
      + (paused > 0 ? [.note(String(localized: "bots.search.pausedMatches", defaultValue: "\(paused) paused matches"))] : [])
  }

  /// Paused bots a search found that the desktop's options hide, when nothing else matched.
  private(set) var pausedMatches = 0

  func showPausedMatches() {
    searchesPaused = true
    onChange()
  }

  private var canCreate: Bool { BotDirectory.refusal(session) == nil }

  /// The one line after the last row: why there is no bot, or no more.
  private var note: String? {
    let name = session.name
    if session.connectionState != .connected {
      return session.bots.bots.isEmpty
        ? String(localized: "bots.list.cantReach", defaultValue: "Can’t reach \(name). Its bots show when it’s back.") : nil
    }
    switch session.botsAvailability {
    case .loading: return nil
    case .ready:
      return count == 0 && session.bots.bots.isEmpty
        ? String(localized: "bots.list.noBotsYet", defaultValue: "No bots yet.") : nil
    case .off: return String(localized: "bots.list.offEnd", defaultValue: "Bots are off on \(name).")
    case .unsupported: return String(localized: "bots.list.updateToSee", defaultValue: "Update Orca on \(name) to see its bots.")
    case .failed: return String(localized: "bots.list.readFailed", defaultValue: "Couldn’t load bots on \(name). Pull to retry.")
    }
  }

  // MARK: Cells

  func configure(_ cell: UICollectionViewListCell, _ row: BotHostRow) {
    switch row {
    case .bot(let id):
      guard let bot = session.bot(id: id) else { return }
      var content = BotRowConfiguration.make(bot: bot, session: session)
      if let purpose = purposeLines[id] {
        content = BotRowConfiguration(
          bot: bot, session: session, facts: content.facts, online: content.online, line: purpose, inset: content.inset)
      }
      if needles.isEmpty {
        content.unfolded = unfolded.contains(id)
        content.onToggle = { [weak self] in self?.toggle(id) }
      }
      cell.contentConfiguration = content
    case .group(let id):
      guard let group = session.botGroups.first(where: { $0.id == id }) else { return }
      cell.contentConfiguration = BotGroupRowConfiguration(group: group, session: session)
    case .line(let botId, let line):
      guard let model = models[botId], let drawn = drawn[botId],
        var content = BotChatLineConfiguration.make(line, in: drawn, model: model)
      else { return }
      content.indent += Self.lineIndent
      cell.contentConfiguration = content
    case .worker(_, let id):
      guard let worktree = session.worktree(id: id) else { return }
      var content = BotChatLineConfiguration(mark: .dot(worktree.displayStatus), title: worktree.displayName)
      content.titleLines = 1
      content.line = worktree.branch.replacingOccurrences(of: "refs/heads/", with: "")
      content.indent = Self.lineIndent
      cell.contentConfiguration = content
    case .showMore:
      var content = BotChatLineConfiguration(mark: .none, title: String(localized: "bots.list.showMore", defaultValue: "Show \(hidden) more"))
      content.quiet = true
      cell.contentConfiguration = content
      cell.accessibilityLabel = String(localized: "bots.list.showMoreBots", defaultValue: "Show \(hidden) more bots")
    case .paused:
      let title = String(localized: "bots.list.paused", defaultValue: "Paused")
      cell.contentConfiguration = BotPausedRowConfiguration(
        title: title, bots: pausedBots, session: session, open: pausedOpen,
        needsYou: pausedBots.filter { (session.bots.needsYou[$0.id] ?? 0) > 0 }.count)
    case .note(let text):
      cell.contentConfiguration = NoteRowConfiguration(
        text: text, insets: NSDirectionalEdgeInsets(top: 2, leading: Spacing.lg, bottom: Spacing.sm, trailing: Spacing.lg))
    }
  }

  /// A bot's chats start under its name.
  private static let lineIndent: CGFloat = 20

  private func toggle(_ id: String) {
    UISelectionFeedbackGenerator().selectionChanged()
    if Self.unfolded[session.host.id, default: []].remove(id) == nil { Self.unfolded[session.host.id, default: []].insert(id) }
    onChange()
  }

  func toggleSection() {
    UISelectionFeedbackGenerator().selectionChanged()
    if Self.folded.remove(session.host.id) == nil {
      Self.folded.insert(session.host.id)
      showsAll = false
    }
    onChange()
  }

  // MARK: Header

  struct Summary {
    var title: String
    var count: Int
    var needsYou: Int
    var working: Bool
    var loading: Bool
    var folded: Bool
    /// Nothing to fold away.
    var foldable: Bool
    var accessibilityLabel: String
  }

  var summary: Summary {
    let all = entries(now: Date().timeIntervalSince1970 * 1000)
    let title = String(localized: "bots.section.title", defaultValue: "Bots")
    let attention = all.filter { $0.priority == 0 }.count
    let unread = all.filter { $0.priority == 1 }.count
    let working = all.filter { $0.priority == 2 }.count
    return Summary(
      title: title, count: count, needsYou: attention, working: working > 0,
      loading: session.connectionState == .connected && session.botsAvailability == .loading, folded: isFolded, foldable: !all.isEmpty,
      accessibilityLabel: String(
        localized: "bots.section.summary",
        defaultValue:
          "\(title), \(String(all.count)) bots, \(String(attention)) need you, \(String(unread)) unread, \(String(working)) working"))
  }

  /// "+": a new bot, or a group where there are bots enough; nil hides it.
  func addMenu() -> (tap: UIAction?, menu: UIMenu?)? {
    let bot = canCreate
      ? UIAction(title: String(localized: "bots.section.newBot", defaultValue: "New bot"), image: Lucide.bot.image(size: 18)) {
        [weak self] _ in self?.newBot()
      } : nil
    let group = session.connectionState == .connected && session.status?.supports(HostCapability.botGroups) == true
      && session.bots.bots.count >= 2
      ? UIAction(title: String(localized: "bots.groups.newGroup", defaultValue: "New group"), image: Lucide.users.image(size: 18)) {
        [weak self] _ in self?.newGroup()
      } : nil
    let reorder = BotsReorderViewController.offered(by: session)
      ? UIAction(title: String(localized: "bots.section.reorder", defaultValue: "Reorder…"), image: Lucide.arrowUpDown.image(size: 18)) {
        [weak self] _ in self?.reorder()
      } : nil
    let actions = [bot, group, reorder].compactMap { $0 }
    if actions.isEmpty { return nil }
    if let bot, actions.count == 1 { return (bot, nil) }
    return (nil, UIMenu(children: actions))
  }

  private func newBot() {
    host?.present(
      NewBotViewController.sheet(session: session, sessions: [session]) { [weak self] bot, session, draft in
        BotDirectory.open(bot, in: session, from: self?.host?.navigationController, draft: draft)
      }, animated: true)
  }

  private func reorder() {
    let sheet = UINavigationController(rootViewController: BotsReorderViewController(session: session))
    sheet.sheetPresentationController?.prefersGrabberVisible = true
    host?.present(sheet, animated: true)
  }

  private func newGroup() {
    let session = session
    host?.present(
      BotGroupMembersViewController.sheet(session: session, group: nil) { [weak self] group in
        self?.host?.navigationController?.pushViewController(BotGroupViewController(session: session, group: group), animated: true)
      }, animated: true)
  }

  // MARK: Taps

  func takesTap(_ row: BotHostRow) -> Bool {
    if case .note = row { return false }
    return true
  }

  func tap(_ row: BotHostRow) {
    let navigation = host?.navigationController
    switch row {
    case .bot(let id):
      if let bot = session.bot(id: id) { BotDirectory.openRow(bot, in: session, from: navigation) }
    case .group(let id):
      guard let group = session.botGroups.first(where: { $0.id == id }) else { return }
      navigation?.pushViewController(BotGroupViewController(session: session, group: group), animated: true)
    case .line(let botId, let line):
      guard let model = models[botId], let drawn = drawn[botId], let bot = session.bot(id: botId) else { return }
      BotChatOpener.tap(line, drawn: drawn, model: model, from: navigation) { [session] sessionId in
        BotDirectory.open(bot, in: session, from: navigation, paneKey: sessionId == bot.chatSessionId ? nil : ChatPane.key(sessionId))
      }
    case .worker(_, let id):
      navigation?.pushViewController(SessionViewController(session: session, worktreeId: id), animated: true)
    case .showMore:
      UISelectionFeedbackGenerator().selectionChanged()
      showsAll = true
      onChange()
    case .paused:
      UISelectionFeedbackGenerator().selectionChanged()
      pausedOpen.toggle()
      onChange()
    case .note: break
    }
  }

  /// The workspace a worker's row stands for, which has the workspace actions.
  func worktreeId(_ row: BotHostRow) -> String? {
    switch row {
    case .worker(_, let id): return id
    case .line(let botId, .worker(let chat, let key)): return drawn[botId]?.worker(chat, key)?.worktreeId
    default: return nil
    }
  }

  func menu(_ row: BotHostRow) -> UIMenu? {
    guard case .group(let id) = row, let host, let group = session.botGroups.first(where: { $0.id == id }) else { return nil }
    let actions = BotGroupActions.menu(for: group, session: session, from: host)
    return actions.isEmpty ? nil : UIMenu(title: group.name, children: actions)
  }
}

/// "Paused 4" with the first faces, over the paused bots it folds away.
private struct BotPausedRowConfiguration: UIContentConfiguration {
  let title: String
  let bots: [Bot]
  let session: HostSession
  let open: Bool
  let needsYou: Int

  func makeContentView() -> UIView & UIContentView { BotPausedRowView(configuration: self) }
  func updated(for state: UIConfigurationState) -> Self { self }
}

private final class BotPausedRowView: RowContentView, UIContentView {
  private let title = TextLabel(size: 13, weight: .medium, color: Palette.textSecondary)
  private let count = TextLabel(size: 13, color: Palette.textMuted, tabular: true)
  private let badge = TextLabel(size: 12, weight: .semibold, color: Palette.agentQuestionText, tabular: true)
  private let faces = UIStackView()
  private let chevron = UIImageView()
  var configuration: UIContentConfiguration { didSet { apply() } }

  init(configuration: BotPausedRowConfiguration) {
    self.configuration = configuration
    super.init(frame: .zero)
    faces.spacing = -5
    chevron.tintColor = Palette.textMuted
    let spacer = UIView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let row = UIStackView(arrangedSubviews: [title, count, spacer, badge, faces, chevron])
    row.spacing = Spacing.sm
    row.alignment = .center
    addSubview(row)
    row.pin(to: self, insets: UIEdgeInsets(top: 10, left: Spacing.lg, bottom: 10, right: Spacing.lg))
    row.heightAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
    apply()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func apply() {
    guard let row = configuration as? BotPausedRowConfiguration else { return }
    title.text = row.title
    count.text = "\(row.bots.count)"
    badge.text = "\(row.needsYou)"
    badge.isHidden = row.open || row.needsYou == 0
    faces.arrangedSubviews.forEach { $0.removeFromSuperview() }
    faces.isHidden = row.open
    if !row.open {
      for bot in row.bots.prefix(3) {
        let face = BotAvatarView(size: 18, circular: true)
        face.show(bot, session: row.session)
        faces.addArrangedSubview(face)
      }
    }
    chevron.image = (row.open ? Lucide.chevronDown : Lucide.chevronRight).image(size: 14)
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityLabel = String(
      localized: "bots.list.pausedSummary", defaultValue: "\(row.title), \(row.bots.count) bots, \(String(row.needsYou)) need you")
    accessibilityExpandedStatus = row.open ? .expanded : .collapsed
  }
}
