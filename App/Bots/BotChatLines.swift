import Observation
import OrcaCore
import UIKit

/// One bot's chats as a list draws them, in its panel and under its row in the workspace list.
enum BotChatLine: Hashable {
  /// `foldedRun`: one of an automation's older runs, listed under the newest.
  case chat(String, foldedRun: Bool)
  case worker(chat: String, key: String)
  /// The older runs of an automation, folded into its newest.
  case runs(String)
  case moreRunning(String)
  case earlier(String)
  case fewer(String)
  case older
  case fewerChats
}

/// Reads one bot's chat tree and keeps what is folded, stepped and fetched of it.
@MainActor
@Observable
final class BotChatsModel {
  let session: HostSession
  let botId: String
  private(set) var tree: BotChatTree?
  private(set) var failed = false
  /// Finished workers fetched past the ones the tree carries.
  private var fetched: [String: [BotChatWorker]] = [:]
  private var running: [String: Int] = [:]
  private var finished: [String: Int] = [:]
  private var unfoldedRuns: Set<String> = []
  private var shownChats = BotChatTree.step
  @ObservationIgnored private var reading = false
  @ObservationIgnored private var queued = false
  @ObservationIgnored private var updates: Task<Void, Never>?

  init(session: HostSession, botId: String) {
    self.session = session
    self.botId = botId
  }

  var bot: Bot? { session.bot(id: botId) }

  /// Reads now and again whenever the desktop says this bot's chats moved, until `stop`.
  func start() {
    guard updates == nil else { return }
    read()
    let stream = session.botUpdates(botId: botId, kinds: BotChangeScope.all)
    updates = Task { [weak self] in
      for await _ in stream { self?.read() }
    }
  }

  func stop() {
    updates?.cancel()
    updates = nil
  }

  func read() {
    queued = true
    guard !reading else { return }
    reading = true
    Task {
      while queued {
        queued = false
        do {
          let next = try await session.api.botChatTree(botId: botId)
          if next != tree { tree = next }
          failed = false
        } catch {
          failed = true
        }
      }
      reading = false
    }
  }

  // MARK: Folds, kept per desktop, bot and chat

  private static let foldsKey = "orca.bots.chatFolds"
  private static let foldsLimit = 500
  /// Newest last: past the limit the oldest drop.
  private static var opens = UserDefaults.standard.stringArray(forKey: foldsKey) ?? []

  private var foldsVersion = 0

  private func foldKey(_ chat: String) -> String { "\(session.host.id)|\(botId)|\(chat)" }

  func isOpen(_ chat: String) -> Bool {
    _ = foldsVersion
    return Self.opens.contains(foldKey(chat))
  }

  func toggle(_ chat: String) {
    let key = foldKey(chat)
    if let index = Self.opens.firstIndex(of: key) {
      Self.opens.remove(at: index)
    } else {
      Self.opens.append(key)
      if Self.opens.count > Self.foldsLimit { Self.opens.removeFirst(Self.opens.count - Self.foldsLimit) }
    }
    UserDefaults.standard.set(Self.opens, forKey: Self.foldsKey)
    foldsVersion += 1
  }

  func toggleRuns(_ chat: String) {
    if unfoldedRuns.remove(chat) == nil { unfoldedRuns.insert(chat) }
  }

  func runsOpen(_ chat: String) -> Bool { unfoldedRuns.contains(chat) }

  // MARK: Lines

  struct Drawn {
    var lines: [BotChatLine] = []
    var chats: [String: BotChat] = [:]
    var workers: [String: BotChatWorker] = [:]
    var runs: [String: [BotChat]] = [:]
    var titles: [BotChatLine: String] = [:]
    /// Chats whose workers show.
    var open: Set<String> = []

    static func workerKey(_ chat: String, _ key: String) -> String { chat + "\u{0}" + key }

    func worker(_ chat: String, _ key: String) -> BotChatWorker? { workers[Self.workerKey(chat, key)] }
  }

  private func merged(_ chat: BotChat) -> BotChat {
    guard let more = fetched[chat.id] else { return chat }
    var chat = chat
    let known = Set(chat.finished.map(\.id))
    chat.finished = (chat.finished + more.filter { !known.contains($0.id) }).sorted { ($0.settledAt ?? $0.startedAt) > ($1.settledAt ?? $1.startedAt) }
    return chat
  }

  /// `paged` cuts the chats after the first eight; a search shows what matched, open.
  func drawn(search: BotChatSearch? = nil, paged: Bool = true) -> Drawn {
    var drawn = Drawn()
    let all = search?.rows ?? BotChatTree.rows(tree?.chats ?? [])
    let limit = paged && search == nil ? BotChatTree.shown(all.count, limit: shownChats) : all.count
    for row in all.prefix(limit) {
      add(row.chat, foldedRun: false, matches: row.matches, searching: search != nil, to: &drawn)
      guard !row.olderRuns.isEmpty else { continue }
      drawn.runs[row.id] = row.olderRuns
      drawn.lines.append(.runs(row.id))
      if runsOpen(row.id) {
        for run in row.olderRuns { add(run, foldedRun: true, matches: nil, searching: false, to: &drawn) }
      }
    }
    if all.count > limit {
      let older = all.count - limit
      drawn.lines.append(.older)
      drawn.titles[.older] = older > BotChatTree.step
        ? String(localized: "bots.chats.olderStep", defaultValue: "Show 8 more · \(older) older")
        : String(localized: "bots.chats.older", defaultValue: "Show \(older) older")
    }
    if paged, search == nil, shownChats > BotChatTree.step, all.count > BotChatTree.step {
      drawn.lines.append(.fewerChats)
      drawn.titles[.fewerChats] = String(localized: "bots.chats.showFewer", defaultValue: "Show fewer")
    }
    return drawn
  }

  private func add(_ chat: BotChat, foldedRun: Bool, matches: Set<String>?, searching: Bool, to drawn: inout Drawn) {
    let chat = merged(chat)
    drawn.chats[chat.id] = chat
    drawn.lines.append(.chat(chat.id, foldedRun: foldedRun))
    guard chat.hasWorkers, searching ? matches != nil : isOpen(chat.id) else { return }
    drawn.open.insert(chat.id)
    let runningLimit = running[chat.id] ?? 5
    let finishedLimit = finished[chat.id] ?? 2
    let workers = BotChatTree.workers(chat, running: runningLimit, finished: finishedLimit, matches: matches)
    func list(_ rows: [BotChatWorker]) {
      for worker in rows {
        drawn.workers[Drawn.workerKey(chat.id, worker.id)] = worker
        drawn.lines.append(.worker(chat: chat.id, key: worker.id))
      }
    }
    list(workers.running)
    if workers.moreRunning > 0 {
      drawn.lines.append(.moreRunning(chat.id))
      drawn.titles[.moreRunning(chat.id)] = workers.moreRunning > BotChatTree.step
        ? String(localized: "bots.chats.moreRunningStep", defaultValue: "Show 8 more · \(workers.moreRunning) more running")
        : String(localized: "bots.chats.moreRunning", defaultValue: "Show \(workers.moreRunning) more running")
    }
    list(workers.finished)
    if workers.earlier > 0 {
      drawn.lines.append(.earlier(chat.id))
      drawn.titles[.earlier(chat.id)] = workers.earlier > BotChatTree.step
        ? String(localized: "bots.chats.earlierStep", defaultValue: "Show 8 more · \(workers.earlier) earlier")
        : String(localized: "bots.chats.earlier", defaultValue: "Show \(workers.earlier) earlier")
    }
    if runningLimit > 5 || finishedLimit > 2 {
      drawn.lines.append(.fewer(chat.id))
      drawn.titles[.fewer(chat.id)] = String(localized: "bots.chats.showFewer", defaultValue: "Show fewer")
    }
  }

  /// A tap on one of the "Show more" lines.
  func step(_ line: BotChatLine) {
    switch line {
    case .older: shownChats += BotChatTree.step
    case .fewerChats: shownChats = BotChatTree.step
    case .moreRunning(let id): running[id] = (running[id] ?? 5) + BotChatTree.step
    case .fewer(let id):
      running[id] = nil
      finished[id] = nil
    case .earlier(let id):
      guard let chat = tree?.chats.first(where: { $0.id == id }).map(merged) else { return }
      let next = (finished[id] ?? 2) + BotChatTree.step
      guard next > chat.finished.count, chat.finished.count < chat.finishedTotal, let last = chat.finished.last else {
        finished[id] = next
        return
      }
      Task {
        guard let more = try? await session.api.moreFinishedWorkers(botId: botId, chatId: id, after: last) else { return }
        fetched[id, default: []] += more
        finished[id] = next
      }
    default: break
    }
  }
}

/// The words of a chat's or worker's row (bots/MobileBotChatTree.tsx useChatLine, MobileBotWorkerRow.tsx).
enum BotChatText {
  static func title(_ chat: BotChat) -> String {
    if chat.isHome { return String(localized: "bots.chats.home", defaultValue: "Home Chat") }
    return chat.title.isEmpty ? String(localized: "bots.chats.untitled", defaultValue: "New chat") : chat.title
  }

  static func workers(_ chat: BotChat) -> String? {
    var parts: [String] = []
    if chat.waitingCount > 0 {
      parts.append(String(localized: "bots.chats.needsYouCount", defaultValue: "\(chat.waitingCount) needs you"))
    }
    if chat.runningCount > 0 {
      parts.append(String(localized: "bots.chats.runningCount", defaultValue: "\(chat.runningCount) running"))
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  static func line(_ chat: BotChat, bot: String, open: Bool) -> String {
    if chat.run != nil, chat.run?.worktreeId == nil {
      return String(localized: "bots.chats.terminalRunDesktopOnly", defaultValue: "Terminal run · open it in Automations on the computer")
    }
    if chat.live == "replying" { return String(localized: "bots.chats.replying", defaultValue: "Replying…") }
    if chat.live == "needs-you" {
      return [chat.place, String(localized: "bots.chats.waiting", defaultValue: "Waiting for you")].compactMap { $0 }.joined(separator: " · ")
    }
    if !open, let workers = workers(chat) { return workers }
    let said = chat.preview.flatMap { $0.isEmpty ? nil : MarkdownPreview.plain($0) }
      ?? (chat.isHome
        ? String(localized: "bots.chats.sayHi", defaultValue: "Say hi to \(bot)")
        : String(localized: "bots.chats.noMessages", defaultValue: "No messages yet"))
    return [
      chat.place, chat.person, chat.closed ? String(localized: "bots.chats.closedShort", defaultValue: "closed") : nil, said,
    ].compactMap { $0 }.joined(separator: " · ")
  }

  static func workerLine(_ worker: BotChatWorker) -> String? {
    let note: String? = switch worker.note {
    case "handed-over": String(localized: "bots.chats.handedOver", defaultValue: "Handed over")
    case "from-closed-chat": String(localized: "bots.chats.fromClosedChat", defaultValue: "From closed chat")
    case "automation-terminal": String(localized: "bots.chats.automationTerminal", defaultValue: "Automation run · terminal")
    default: nil
    }
    let line = [note, worker.branch].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    return line.isEmpty ? nil : line
  }

  static func workerValue(_ worker: BotChatWorker, bot: String, now: Double) -> String? {
    switch worker.state {
    case .needsYou: return String(localized: "bots.chats.needsYou", defaultValue: "Needs you")
    case .unreachable: return String(localized: "bots.chats.statusUnknown", defaultValue: "Status unknown")
    case .askingBot: return String(localized: "bots.chats.askingBot", defaultValue: "Asking \(bot)")
    case .running:
      if worker.idle || worker.waitsOnBackground { return String(localized: "bots.row.idle", defaultValue: "Idle") }
      return ChatViewController.shortDuration(max(0, Int((now - worker.startedAt) / 1000)))
    case .done, .failed:
      guard let settled = worker.settledAt, !worker.settledUndated, worker.startedAt > 0 else { return nil }
      return ChatViewController.shortDuration(max(0, Int((settled - worker.startedAt) / 1000)))
    }
  }
}

/// One line of a bot's chats: a chat by its origin's icon, a worker by its state, or a quiet line that shows more.
struct BotChatLineConfiguration: UIContentConfiguration {
  enum Mark: Equatable {
    /// A chat's origin; `badge` is `replying` or `needs-you`.
    case origin(String, badge: String?)
    /// A worker's state, as AgentStatusDot names it.
    case dot(String)
    case failed
    case none
  }

  struct Fold { let open: Bool; let toggle: () -> Void }

  var mark: Mark
  var title: String
  var strong = false
  var quiet = false
  var line: String?
  var trailing: String?
  var tag: String?
  var indent: CGFloat = 0
  var fold: Fold?
  var titleLines = 2
  /// The list's own margin from the screen's or group's edge.
  var inset: CGFloat = Spacing.lg

  func makeContentView() -> UIView & UIContentView { BotChatLineView(configuration: self) }
  func updated(for state: UIConfigurationState) -> Self { self }

  @MainActor
  static func make(
    _ line: BotChatLine, in drawn: BotChatsModel.Drawn, model: BotChatsModel, now: Double = Date().timeIntervalSince1970 * 1000
  ) -> Self? {
    let bot = model.bot?.name ?? ""
    switch line {
    case .chat(let id, let foldedRun):
      guard let chat = drawn.chats[id] else { return nil }
      let open = drawn.open.contains(id)
      var row = Self(
        mark: foldedRun ? .none : .origin(chat.origin, badge: chat.live == "idle" ? nil : chat.live), title: BotChatText.title(chat))
      row.strong = chat.unseen
      row.quiet = chat.closed
      row.line = BotChatText.line(chat, bot: bot, open: open)
      row.trailing = RelativeTime.short(chat.lastActiveAt > 0 ? chat.lastActiveAt : nil)
      row.tag = chat.unseen ? String(localized: "bots.chats.newTag", defaultValue: "New") : nil
      if chat.hasWorkers { row.fold = Fold(open: open) { model.toggle(id) } }
      return row
    case .worker(let chat, let key):
      guard let worker = drawn.worker(chat, key) else { return nil }
      let mark: Mark = switch worker.state {
      case .running: .dot(worker.idle || worker.waitsOnBackground ? "idle" : "working")
      case .askingBot: .dot("working")
      case .needsYou: .dot("permission")
      case .unreachable: .dot("unverifiable")
      case .done: .dot("done")
      case .failed: .failed
      }
      var row = Self(
        mark: mark, title: worker.title.isEmpty ? String(localized: "bots.chats.untitledWorker", defaultValue: "Worker") : worker.title)
      row.titleLines = 1
      row.line = BotChatText.workerLine(worker)
      row.trailing = BotChatText.workerValue(worker, bot: bot, now: now)
      row.indent = 24
      return row
    case .runs(let id):
      let older = drawn.runs[id] ?? []
      var row = Self(mark: .none, title: String(localized: "bots.chats.moreRuns", defaultValue: "\(older.count) more runs"))
      row.strong = older.contains(where: \.unseen)
      row.quiet = !row.strong
      row.fold = Fold(open: model.runsOpen(id)) { model.toggleRuns(id) }
      return row
    case .moreRunning, .earlier, .fewer, .older, .fewerChats:
      var row = Self(mark: .none, title: drawn.titles[line] ?? "")
      row.quiet = true
      if case .older = line {} else if case .fewerChats = line {} else { row.indent = 24 }
      return row
    }
  }
}

final class BotChatLineView: UIView, UIContentView {
  private let icon = UIImageView()
  private let badge = UIView()
  private let badgeText = TextLabel("?", size: 9, weight: .heavy, color: .white, alignment: .center)
  private let ring = CAShapeLayer()
  private let dot = AgentStatusDot()
  private let title = TextLabel(size: 15)
  private let line = TextLabel(size: 13, color: Palette.textMuted)
  private let trailing = TextLabel(size: 12, color: Palette.textMuted, tabular: true)
  private let tagLabel = TextLabel(size: 11, color: Palette.textSecondary)
  private let tagBox = UIView()
  private let fold = UIButton(type: .system)
  private var leading: NSLayoutConstraint!
  private var end: NSLayoutConstraint!

  var configuration: UIContentConfiguration { didSet { apply() } }

  init(configuration: BotChatLineConfiguration) {
    self.configuration = configuration
    super.init(frame: .zero)
    icon.contentMode = .center
    badge.layer.cornerRadius = 7
    badge.addSubview(badgeText)
    ring.fillColor = nil
    ring.lineWidth = 2
    ring.lineCap = .round
    ring.strokeEnd = 0.72
    ring.frame = CGRect(x: 0, y: 0, width: 14, height: 14)
    ring.path = UIBezierPath(ovalIn: ring.bounds.insetBy(dx: 2, dy: 2)).cgPath
    badge.layer.addSublayer(ring)
    tagBox.layer.cornerRadius = 5
    tagBox.layer.borderWidth = 1
    tagBox.addSubview(tagLabel)
    tagLabel.pin(to: tagBox, insets: UIEdgeInsets(top: 1, left: 5, bottom: 1, right: 5))
    let text = UIStackView(arrangedSubviews: [title, line])
    text.axis = .vertical
    text.spacing = 2
    text.alignment = .leading
    let side = UIStackView(arrangedSubviews: [tagBox, trailing])
    side.spacing = 6
    side.alignment = .center
    side.setContentHuggingPriority(.required, for: .horizontal)
    trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
    fold.tintColor = Palette.textMuted
    fold.addAction(
      UIAction { [weak self] _ in
        UISelectionFeedbackGenerator().selectionChanged()
        (self?.configuration as? BotChatLineConfiguration)?.fold?.toggle()
      }, for: .primaryActionTriggered)
    for view in [icon, badge, dot, text, side, fold] as [UIView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }
    leading = icon.leadingAnchor.constraint(equalTo: leadingAnchor)
    end = side.trailingAnchor.constraint(equalTo: trailingAnchor)
    let hug = heightAnchor.constraint(equalToConstant: 40)
    hug.priority = .defaultLow
    NSLayoutConstraint.activate([
      leading, end, hug,
      heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
      icon.widthAnchor.constraint(equalToConstant: 24), icon.heightAnchor.constraint(equalToConstant: 24),
      icon.topAnchor.constraint(equalTo: text.topAnchor, constant: -1),
      badge.widthAnchor.constraint(equalToConstant: 14), badge.heightAnchor.constraint(equalToConstant: 14),
      badge.trailingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 2),
      badge.bottomAnchor.constraint(equalTo: icon.bottomAnchor, constant: 2),
      dot.centerXAnchor.constraint(equalTo: icon.centerXAnchor), dot.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
      text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
      text.centerYAnchor.constraint(equalTo: centerYAnchor),
      text.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 9),
      text.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -9),
      text.trailingAnchor.constraint(lessThanOrEqualTo: side.leadingAnchor, constant: -Spacing.sm),
      side.centerYAnchor.constraint(equalTo: centerYAnchor),
      fold.widthAnchor.constraint(equalToConstant: 44), fold.heightAnchor.constraint(equalToConstant: 40),
      fold.centerXAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg - 7),
      fold.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: BotChatLineView, _) in view.tint() }
    apply()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func tint() {
    tagBox.layer.borderColor = Palette.borderSubtle.resolvedColor(with: traitCollection).cgColor
    ring.strokeColor = AgentColor.working.resolvedColor(with: traitCollection).cgColor
  }

  private func apply() {
    guard let row = configuration as? BotChatLineConfiguration else { return }
    leading.constant = row.inset + row.indent
    end.constant = row.fold == nil ? -row.inset : -row.inset - 24
    icon.image = nil
    icon.tintColor = Palette.textSecondary
    dot.isHidden = true
    var state: String?
    var ask = false
    switch row.mark {
    case .origin(let origin, let badge):
      icon.image = ConnectorMark.image(origin, size: 18)
      state = badge
    case .dot(let status):
      dot.isHidden = false
      dot.set(status: status)
    case .failed:
      icon.image = Lucide.circleX.image(size: 14, strokeWidth: 2.2)
      icon.tintColor = Palette.statusRed
    case .none: break
    }
    ask = state == "needs-you"
    badge.isHidden = state == nil
    badge.backgroundColor = ask ? Palette.agentQuestion : Palette.bgBase
    badgeText.isHidden = !ask
    ring.isHidden = ask || state == nil
    if !ring.isHidden, window != nil { spin() }
    title.numberOfLines = row.titleLines
    title.text = row.title
    title.font = .systemFont(ofSize: row.line == nil && row.quiet ? 13 : 15, weight: row.strong ? .medium : .regular)
    title.textColor = row.quiet ? Palette.textMuted : Palette.textPrimary
    line.text = row.line
    line.isHidden = row.line == nil
    trailing.text = row.trailing
    trailing.isHidden = row.trailing?.isEmpty != false
    tagLabel.text = row.tag
    tagBox.isHidden = row.tag == nil
    fold.isHidden = row.fold == nil
    fold.setImage((row.fold?.open == true ? Lucide.chevronDown : Lucide.chevronRight).image(size: 14), for: .normal)
    let foldName = row.fold?.open == true
      ? String(localized: "bots.chats.fold", defaultValue: "Fold \(row.title)")
      : String(localized: "bots.chats.unfold", defaultValue: "Unfold \(row.title)")
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityLabel = [
      row.title, row.strong ? String(localized: "bots.chats.unread", defaultValue: "Unread") : nil, row.tag, row.line, row.trailing,
    ].compactMap { $0 }.joined(separator: ", ")
    accessibilityCustomActions = row.fold.map { fold in
      [UIAccessibilityCustomAction(name: foldName) { _ in fold.toggle(); return true }]
    }
    tint()
  }

  private func spin() {
    guard !UIAccessibility.isReduceMotionEnabled, ring.animation(forKey: "spin") == nil else { return }
    let spin = CABasicAnimation(keyPath: "transform.rotation.z")
    spin.byValue = CGFloat.pi * 2
    spin.duration = 1.2
    spin.repeatCount = .infinity
    spin.isRemovedOnCompletion = false
    ring.add(spin, forKey: "spin")
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil, !ring.isHidden { spin() }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    badgeText.frame = badge.bounds
  }
}
