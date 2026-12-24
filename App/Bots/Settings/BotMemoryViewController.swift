import OrcaCore
import UIKit

/// MEMORY.md: what the bot knows, with Quick add, Edit and Forget, and its history with Undo
/// (soul-memory/MobileBotMemory.tsx, MobileBotMemoryHistory.tsx).
final class BotMemoryViewController: BotHomeFilePageController {
  private enum Tab: Int { case facts, history }

  private var shownTab = Tab.facts
  private var busy = false
  private let tabs = UISegmentedControl(items: ["", ""])
  private let quickAdd = BotFieldCell(
    placeholder: String(localized: "bots.memory.addPlaceholder", defaultValue: "Remember something new…"),
    label: String(localized: "bots.memory.add", defaultValue: "Add memory"), icon: .plus)
  private var facts: [IndexPath: BotMemoryFact] = [:]
  private var history: [BotMemoryChange]?
  private var historyFailed = false
  private var historyOf: String?
  private var opened: String?
  private var topicLines: [String: Int] = [:]

  init(route: BotRoute) { super.init(route: route, path: "MEMORY.md") }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.memory.title", defaultValue: "Memory")
    tabs.selectedSegmentIndex = 0
    tabs.addAction(
      UIAction { [weak self] _ in
        guard let self else { return }
        self.shownTab = Tab(rawValue: self.tabs.selectedSegmentIndex) ?? .facts
        Haptics.select()
        self.refresh()
      }, for: .valueChanged)
    quickAdd.onChange = { [weak self] _ in self?.showSave() }
    quickAdd.onReturn = { [weak self] in self?.add() }
    tableView.keyboardDismissMode = .onDrag
    readTopicLines()
  }

  private var locked: Bool { busy || !route.online }

  /// Each topic file's line count, once per listing.
  private func readTopicLines() {
    guard let bot = route.bot, let names = route.home.topics?.names else { return }
    for name in names where topicLines[name] == nil {
      Task {
        guard let text = try? await session.api.botHomeFile(bot, path: "memory/\(name)") else { return }
        topicLines[name] = text.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }.count
        refresh()
      }
    }
  }

  override func build(_ bot: Bot, text: String) -> [Section] {
    let memory = BotMemoryFile(text)
    let known = String(localized: "bots.memory.tabFacts", defaultValue: "What it knows")
    tabs.setTitle(memory.facts.isEmpty ? known : "\(known) \(memory.facts.count)", forSegmentAt: 0)
    tabs.setTitle(String(localized: "bots.memory.tabHistory", defaultValue: "History"), forSegmentAt: 1)
    facts = [:]
    if tabs.superview == nil { installTabs() }
    return shownTab == .facts ? factSections(bot, memory) : historySections(text)
  }

  private func installTabs() {
    let header = UIView(frame: CGRect(x: 0, y: 0, width: tableView.bounds.width, height: 48))
    tabs.translatesAutoresizingMaskIntoConstraints = false
    header.addSubview(tabs)
    NSLayoutConstraint.activate([
      tabs.leadingAnchor.constraint(equalTo: header.layoutMarginsGuide.leadingAnchor),
      tabs.trailingAnchor.constraint(equalTo: header.layoutMarginsGuide.trailingAnchor),
      tabs.centerYAnchor.constraint(equalTo: header.centerYAnchor),
    ])
    tableView.tableHeaderView = header
  }

  // MARK: What it knows

  private func factSections(_ bot: Bot, _ memory: BotMemoryFile) -> [Section] {
    showSave()
    quickAdd.field.isEnabled = route.online
    let base = route.online ? 0 : 1
    let rows: [Row] = memory.facts.enumerated().map { index, fact in
      facts[IndexPath(row: index, section: base + 1)] = fact
      return .value(title: fact.text, subtitle: factLine(fact), enabled: route.online && !busy) { [weak self] in self?.edit(fact) }
    }
    var sections = [
      Section(rows: [.custom(quickAdd)]),
      Section(
        header: "MEMORY.md · "
          + String(
            localized: "bots.memory.lines", defaultValue: "\(memory.lineCount) / \(String(BotMemoryFile.lineCap)) lines"),
        rows: rows.isEmpty
          ? [.custom(noteCell(String(localized: "bots.memory.empty", defaultValue: "No facts saved yet.")))] : rows),
    ]
    if let topics = route.home.topics, !topics.names.isEmpty {
      func row(_ name: String, _ icon: Lucide) -> Row {
        .value(
          icon: icon, title: "memory/\(name)",
          subtitle: topicLines[name].map { String(localized: "bots.memory.topicLines", defaultValue: "\($0) lines") }, navigates: true
        ) { [weak self] in
          guard let self else { return }
          self.push(FilePreviewViewController(session: self.session, worktreeId: bot.homeWorktreeId, path: "memory/\(name)"))
        }
      }
      sections.append(
        Section(
          header: String(localized: "bots.memory.topicFiles", defaultValue: "Topic files"),
          rows: topics.topics.map { row($0, .fileText) } + (topics.hasArchive ? [row(BotMemoryTopics.archiveName, .history)] : [])))
    }
    return sections
  }

  private func factLine(_ fact: BotMemoryFact) -> String? {
    let date = fact.date.flatMap { try? Date($0, strategy: .iso8601.year().month().day()) }
    let parts = [
      date.map { $0.formatted(Date.FormatStyle(timeZone: .gmt).month(.abbreviated).day()) },
      fact.sourceText.map { String(localized: "bots.memory.source", defaultValue: "From \($0)") },
    ].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  private func showSave() {
    let show = BotMemoryFile.hasWords(quickAdd.text)
    quickAdd.setButton(show ? String(localized: "bots.memory.save", defaultValue: "Save") : nil, enabled: !locked) {
      [weak self] in self?.add()
    }
  }

  private func add() {
    let submitted = quickAdd.text
    guard !locked, BotMemoryFile.hasWords(submitted) else { return }
    Task {
      if await write(quickAdd.trimmed), quickAdd.text == submitted {
        quickAdd.text = ""
        showSave()
      }
    }
  }

  /// One change on the desktop at a time; the file is read again after each.
  private func run(_ change: @escaping () async throws -> Void) async -> Bool {
    guard !busy else { return false }
    busy = true
    refresh()
    defer {
      busy = false
      file.read()
      refresh()
    }
    do {
      try await change()
      return true
    } catch {
      let message = (error as? RPCError)?.message ?? ""
      Toast.shared.show(
        !route.online
          ? route.offlineText
          : message == "bot_memory_no_fact"
            ? String(localized: "settings.bots.memoryNoFact", defaultValue: "Add some words first.")
            : message.isEmpty ? String(localized: "bots.errors.generic", defaultValue: "Something went wrong. Try again.") : message,
        kind: .error)
      return false
    }
  }

  private func write(_ text: String, over fact: String? = nil) async -> Bool {
    await run { [self] in
      if try await session.api.editBotMemory(botId: route.botId, text: text, fact: fact) {
        Toast.shared.show(String(localized: "settings.bots.memoryAlreadySaved", defaultValue: "That fact is already in memory."))
      }
    }
  }

  private func edit(_ fact: BotMemoryFact) {
    push(
      BotTextViewController(
        title: String(localized: "bots.memory.title", defaultValue: "Memory"), text: fact.text, placeholder: "", required: true,
        route: route
      ) { [weak self] text in
        guard let self else { return false }
        // A fact the bot removed meanwhile is saved as a new one.
        let now = self.file.text.flatMap { BotMemoryFile($0).find(fact) }
        return await self.write(text, over: now?.text)
      })
  }

  private func forget(_ fact: BotMemoryFact) {
    guard let text = file.text else { return }
    let line = BotMemoryFile(text).line(of: fact)
    Task { _ = await run { [self] in try await session.api.forgetBotMemory(botId: route.botId, line: line) } }
  }

  override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
    -> UISwipeActionsConfiguration?
  {
    guard shownTab == .facts, let fact = facts[indexPath], !locked else { return nil }
    let forget = UIContextualAction(style: .destructive, title: String(localized: "bots.memory.forget", defaultValue: "Forget")) {
      [weak self] _, _, done in
      done(true)
      self?.forget(fact)
    }
    forget.image = Lucide.trash2.image(size: 20)
    let edit = UIContextualAction(style: .normal, title: String(localized: "bots.memory.edit", defaultValue: "Edit")) {
      [weak self] _, _, done in
      done(true)
      self?.edit(fact)
    }
    edit.image = Lucide.pencil.image(size: 20)
    let actions = UISwipeActionsConfiguration(actions: [forget, edit])
    actions.performsFirstActionWithFullSwipe = false
    return actions
  }

  // MARK: History

  private func readHistory(of text: String?) {
    historyOf = text
    Task {
      do {
        history = try await session.api.botMemoryHistory(botId: route.botId)
        historyFailed = false
      } catch {
        historyFailed = true
      }
      refresh()
    }
  }

  private func historySections(_ text: String) -> [Section] {
    if historyOf != text { readHistory(of: text) }
    guard let history else {
      return historyFailed
        ? [Section(rows: [.custom(noteCell(String(localized: "bots.errors.generic", defaultValue: "Something went wrong. Try again.")))])]
        : [Section(rows: [.spinner(String(localized: "common.loading", defaultValue: "Loading…"))])]
    }
    guard !history.isEmpty else {
      return [Section(rows: [.custom(noteCell(String(localized: "settings.bots.memoryHistory.empty", defaultValue: "No changes yet.")))])]
    }
    var sections: [Section] = []
    for change in history {
      let day = Self.day(change.at)
      if sections.last?.header != day { sections.append(Section(header: day, rows: [])) }
      let at = sections.count - 1
      let open = opened == change.id
      let time = Date(timeIntervalSince1970: change.at / 1000).formatted(date: .omitted, time: .shortened)
      sections[at].rows.append(
        .value(
          icon: Self.icon(change.kind), title: BotMemoryText.summary(change), value: nil,
          subtitle: BotMemoryText.author(change) + " · " + time
        ) { [weak self] in
          self?.opened = open ? nil : change.id
          self?.refresh()
        })
      guard open else { continue }
      sections[at].rows.append(.custom(diffCell(change)))
      if change.undoable {
        sections[at].rows.append(
          .button(title: String(localized: "settings.bots.memoryHistory.undoAction", defaultValue: "Undo"), enabled: !locked) {
            [weak self] in self?.undo(change)
          })
      }
    }
    return sections
  }

  private func diffCell(_ change: BotMemoryChange) -> UITableViewCell {
    let cell = UITableViewCell()
    cell.backgroundColor = Palette.bgRaised
    cell.selectionStyle = .none
    let column = UIStackView(
      arrangedSubviews: change.removed.map { Self.diffLine("− " + BotMemoryChange.plain($0), Palette.diffDeletedBg) }
        + change.added.map { Self.diffLine("+ " + BotMemoryChange.plain($0), Palette.diffAddedBg) })
    column.axis = .vertical
    column.clipsToBounds = true
    column.layer.cornerRadius = Radius.mark
    cell.contentView.addSubview(column)
    column.pin(to: cell.contentView, insets: UIEdgeInsets(top: 10, left: 16, bottom: 10, right: 16))
    return cell
  }

  private static func diffLine(_ text: String, _ fill: UIColor) -> UIView {
    let label = UILabel()
    label.text = text
    label.numberOfLines = 0
    label.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    label.textColor = Palette.textPrimary
    let box = UIView()
    box.backgroundColor = fill
    box.addSubview(label)
    label.pin(to: box, insets: UIEdgeInsets(top: 3, left: 8, bottom: 3, right: 8))
    return box
  }

  private func undo(_ change: BotMemoryChange) {
    Task {
      _ = await run { [self] in
        if try await !session.api.undoBotMemory(botId: route.botId, id: change.id) {
          Toast.shared.show(
            String(
              localized: "settings.bots.memoryHistory.nothingToUndo", defaultValue: "Nothing left to undo: those lines changed since."))
        }
      }
      // An Undo writes a row even when the file reads back the same.
      readHistory(of: file.text)
    }
  }

  private static func icon(_ kind: BotMemoryChange.Kind) -> Lucide {
    switch kind {
    case .tidyUp: .sparkles
    case .undo: .rotateCcw
    case .edit: .pencil
    case .forget: .minus
    case .add: .plus
    }
  }

  private static func day(_ milliseconds: Double) -> String {
    let date = Date(timeIntervalSince1970: milliseconds / 1000)
    if Calendar.current.isDateInToday(date) { return String(localized: "settings.bots.memoryHistory.today", defaultValue: "Today") }
    if Calendar.current.isDateInYesterday(date) {
      return String(localized: "settings.bots.memoryHistory.yesterday", defaultValue: "Yesterday")
    }
    return date.formatted(.dateTime.month(.abbreviated).day())
  }
}

/// How a memory change reads (shared/bots/bot-memory-history-copy.ts).
enum BotMemoryText {
  static func summary(_ change: BotMemoryChange) -> String {
    let added = change.added, removed = change.removed
    let count = added.count + removed.count
    if change.by == .tidyUp {
      return String(localized: "settings.bots.memoryHistory.tidied", defaultValue: "Tidied \(count) lines")
    }
    if change.by == .kept {
      return added.count == 1
        ? String(localized: "settings.bots.memoryHistory.keptOne", defaultValue: "Kept a line another chat wrote over")
        : String(localized: "settings.bots.memoryHistory.keptMany", defaultValue: "Kept \(added.count) lines other chats wrote over")
    }
    if added.count == 1, removed.count <= 1 {
      let fact = BotMemoryChange.words(added[0])
      return removed.isEmpty
        ? String(localized: "settings.bots.memoryHistory.added", defaultValue: "Added: \(fact)")
        : String(localized: "settings.bots.memoryHistory.edited", defaultValue: "Edited: \(fact)")
    }
    if added.isEmpty, removed.count == 1 {
      return String(localized: "settings.bots.memoryHistory.forgot", defaultValue: "Forgot: \(BotMemoryChange.words(removed[0]))")
    }
    if removed.isEmpty { return String(localized: "settings.bots.memoryHistory.addedMany", defaultValue: "Added \(count) lines") }
    return added.isEmpty
      ? String(localized: "settings.bots.memoryHistory.forgotMany", defaultValue: "Forgot \(count) lines")
      : String(localized: "settings.bots.memoryHistory.changedMany", defaultValue: "Changed \(count) lines")
  }

  static func author(_ change: BotMemoryChange) -> String {
    let author = name(change)
    return change.undoable
      ? author
      : String(localized: "settings.bots.memoryHistory.secret", defaultValue: "\(author) · Can’t be undone: it held a secret")
  }

  private static func name(_ change: BotMemoryChange) -> String {
    let chat = change.chat.map { String(localized: "settings.bots.memoryHistory.chat", defaultValue: "Chat “\($0)”") }
      ?? String(localized: "settings.bots.memoryHistory.aChat", defaultValue: "A chat")
    switch change.by {
    case .chat(let source):
      return source.map { String(localized: "settings.bots.memoryHistory.chatFrom", defaultValue: "\(chat) · from \($0)") } ?? chat
    case .kept: return String(localized: "settings.bots.memoryHistory.kept", defaultValue: "Orca · \(chat) wrote over it")
    case .owner: return String(localized: "settings.bots.memoryHistory.owner", defaultValue: "You, in Settings")
    case .cli: return String(localized: "settings.bots.memoryHistory.cli", defaultValue: "From the Orca CLI")
    case .bot: return String(localized: "settings.bots.memoryHistory.bot", defaultValue: "Forget, from \(chat)")
    case .undo: return String(localized: "settings.bots.memoryHistory.undo", defaultValue: "Undo")
    case .tidyUp: return String(localized: "bots.memoryHistory.tidyUp", defaultValue: "Tidy-up")
    }
  }
}
