import OrcaCore
import UIKit

/// What the transcript draws, projected from the host's items:
/// - a turn still running, or one the reader opened, keeps every row in place: the agent's words where it
///   said them, consecutive tool calls as one activity line, consecutive thoughts as one line, changed files
///   as one card, and a question or approval as a line that opens its sheet;
/// - a finished turn that answered folds into "Worked for …" above its final answer.
enum ChatLine: Hashable {
  /// Above the first row while an older page is read, or when it can't be.
  case older
  case user(id: String)
  case pending(id: String)
  /// A quiet divider: a message Orca sent itself, such as a new bot's first turn, or a change of agent or model.
  case notice(id: String)
  /// "Worked for …" (folded or opened) or the running turn's clock.
  case work(turnKey: String)
  /// The agent's words; `final` carries the time and actions row.
  case answer(id: String)
  /// Consecutive tool calls, keyed by the first call; opens in place.
  case run(key: String)
  /// One call of an opened run.
  case call(id: String)
  /// The images a run's reads showed the agent, under its line (native-chat-tool-viewed-images.ts).
  case viewedImages(key: String)
  /// Consecutive thoughts, keyed by the first; opens in place.
  case thoughts(key: String)
  case thoughtText(id: String)
  /// Consecutive file edits as one card.
  case files(key: String)
  /// A question or approval: a line that opens its sheet.
  case prompt(id: String)
  /// A note, in the muted style.
  case workItem(id: String)
  /// What the host or the agent's provider reports: a line, or a card when it waits on the person.
  case status(id: String)
  /// A plan the agent wrote, or a command's output laid out in columns.
  case document(id: String)
  case subagent(itemId: String, agentId: String)
  case agentStarted(id: String)
  case agentMail(id: String)
  /// The running turn's last line.
  case working
}

struct ChatProjection {
  struct Run {
    var items: [TranscriptItem]
    var running: Bool
    var calls: [TranscriptItem.ToolCall] {
      items.compactMap { if case .toolCall(let call) = $0.body { call } else { nil } }
    }
  }

  struct Work {
    var items: [TranscriptItem]
    var seconds: Int?
    var running: Bool
    var verdict: TranscriptItem.Turn.Verdict?
    /// Epoch ms; the running turn's clock counts from it.
    var startedAt: Double?
  }

  var lines: [ChatLine] = []
  /// How many goal checks one row stands for, by the last check's id.
  var goalChecks: [String: Int] = [:]
  var items: [String: TranscriptItem] = [:]
  var pending: [String: PendingSend] = [:]
  /// Each turn's clock: worked seconds, whether it still runs, whether its work is folded away.
  var work: [String: Work] = [:]
  var folded: Set<String> = []
  var runs: [String: Run] = [:]
  /// Each run's viewed images, by run key.
  var viewedImages: [String: [String]] = [:]
  var thoughts: [String: (items: [TranscriptItem], seconds: Int?, live: Bool)] = [:]
  var files: [String: [ChangedFilesView.File]] = [:]
  /// Answers that end their turn: only these show the time and actions.
  var finalAnswers: Set<String> = []
  /// The live turn has nothing from the agent yet.
  var awaitsAgent = false
  /// Questions and approvals still waiting, oldest first.
  var waiting: [String] = []

  init(
    rows: [ChatRow], expanded: Set<String>, openThoughts: Set<String> = [], openRuns: Set<String> = [],
    transcript: ChatTranscript, showsQuestionCalls: Bool = false, speaksUp: Bool = false, older: Bool = false
  ) {
    if older { lines.append(.older) }
    // Split the stream into turns: each starts at the person's message (or a pending send), and a row the host
    // puts in an earlier turn goes there, so a message steered into a running turn doesn't split it.
    struct Turn {
      var key: String
      var head: ChatLine?
      var items: [TranscriptItem] = []
      var seconds: Int?
      var quiet = false
      /// The host's record of it.
      var record: String?
      var running = false
      var verdict: TranscriptItem.Turn.Verdict?
      var startedAt: Double?
    }
    var turns: [Turn] = []
    var checks: (id: String, count: Int)?
    /// The checks a goal went through read as one row, where the goal changed or the context was cleared.
    func settleChecks() {
      guard let done = checks else { return }
      goalChecks[done.id] = done.count
      turns.append(Turn(key: done.id, head: .status(id: done.id)))
      checks = nil
    }
    /// The turn the host says a row belongs to; nil when it isn't one on screen.
    func home(_ item: TranscriptItem) -> Int? {
      item.turnItemId.flatMap { id in turns.lastIndex { $0.record == id } }
    }
    for row in rows {
      switch row {
      case .pending(let send):
        pending[send.id] = send
        turns.append(Turn(key: send.id, head: .pending(id: send.id)))
      case .item(let item):
        items[item.id] = item
        switch item.body {
        case .message(let message) where message.role == "user":
          if message.origin == "took-over" {
            // Orca's words to the bot stay out of the chat: the divider, then the owner's goal if they gave one.
            if message.tookOver != nil { turns.append(Turn(key: "\(item.id):notice", head: .notice(id: item.id))) }
            turns.append(Turn(key: item.id, head: message.tookOver?.goal == nil ? nil : .user(id: item.id)))
            continue
          }
          if let steered = home(item) {
            turns[steered].items.append(item)
            continue
          }
          let botCreated = message.origin == "bot-created"
          let head: ChatLine = message.agentSenders != nil ? .agentMail(id: item.id)
            : botCreated ? .notice(id: item.id) : .user(id: item.id)
          turns.append(Turn(key: item.id, head: head, quiet: botCreated))
        case .status where item.notice != nil && Self.boundary(item, inTurn: home(item) != nil):
          if case .contextCleared? = item.notice?.look { settleChecks() }
          turns.append(Turn(key: item.id, head: .notice(id: item.id)))
        case .status where item.notice?.look == .hidden:
          if item.notice?.presentation == "thread-goal" || item.notice?.frame?.kind.contains("thread/goal") == true { settleChecks() }
        case .status where item.notice?.presentation == "goal-check":
          checks = (item.id, (checks?.count ?? 0) + 1)
        case .turn(let turn):
          let index = turn.userItemId.flatMap { id in turns.lastIndex { $0.key == id } } ?? turns.indices.last
          guard let index else { continue }
          turns[index].record = item.id
          turns[index].running = turn.state == "running"
          turns[index].verdict = turn.verdict
          turns[index].startedAt = turn.startedAt
          if let duration = turn.durationMs { turns[index].seconds = max(1, Int((duration / 1000).rounded(.down))) }
        default:
          if turns.isEmpty { turns.append(Turn(key: item.id)) }
          let index = home(item) ?? turns.count - 1
          // Of a run of retries only the last says anything.
          if item.isProviderRetry, turns[index].items.last?.isProviderRetry == true { turns[index].items.removeLast() }
          turns[index].items.append(item)
        }
      }
    }
    let liveTurn = transcript.isWorking ? turns.lastIndex(where: \.running) ?? turns.indices.last : nil

    for (index, turn) in turns.enumerated() {
      if let head = turn.head { lines.append(head) }
      let live = index == liveTurn
      let items = turn.items.filter(Self.draws).filter { item in
        if case .toolCall(let call) = item.body { return showsQuestionCalls || !ToolCategory.isAsk(call) }
        return true
      }
      func agentLines(_ item: TranscriptItem) -> [ChatLine] {
        switch item.body {
        case .message(let message) where message.agentSenders != nil:
          return [.agentMail(id: item.id)]
        case .message(let message) where message.role == "user":
          return [.user(id: item.id)]
        case .message(let message):
          return message.subagents.map { .subagent(itemId: item.id, agentId: $0.id) }
        case .agentStarted:
          return [.agentStarted(id: item.id)]
        default:
          return []
        }
      }
      // A turn's answer is its last words that say something: a closing bare NO_REPLY (a bot with nothing
      // more to add) yields to what it said before, and only stands when it said nothing else.
      let answerIndex =
        items.lastIndex { Self.prose($0).map { !BotQuietResult.strip($0).words.isEmpty } ?? false }
        ?? items.lastIndex { Self.prose($0) != nil }
      let hasWork = items.indices.contains { $0 != answerIndex && !Self.standsOut(items[$0]) }
      var seconds = turn.seconds
      if seconds == nil, let first = items.first?.observedAt, let last = items.last?.observedAt, last > first {
        seconds = max(1, Int((last - first) / 1000))
      }

      // Orca's own setup turn shows only its answer.
      if turn.quiet, let answerIndex {
        lines.append(contentsOf: items.flatMap(agentLines))
        lines.append(.answer(id: items[answerIndex].id))
        finalAnswers.insert(items[answerIndex].id)
        continue
      }
      // A turn cut short folds too: the line above says how it ended.
      let cut = turn.verdict.map { $0 != .success && $0 != .unconfirmed } ?? false
      let folds = !live && (answerIndex != nil || cut) && hasWork
      if live, turn.startedAt != nil, hasWork || answerIndex != nil {
        work[turn.key] = Work(items: [], running: true, startedAt: turn.startedAt)
        lines.append(.work(turnKey: turn.key))
      }
      if folds {
        work[turn.key] = Work(items: items, seconds: seconds, running: false, verdict: turn.verdict)
        lines.append(.work(turnKey: turn.key))
      }
      if folds && !expanded.contains(turn.key) {
        folded.insert(turn.key)
        // Folded, the images the turn's reads showed the agent still show, as the official folded turn keeps them.
        let calls = items.compactMap { item -> TranscriptItem.ToolCall? in
          if case .toolCall(let call) = item.body { return call }
          return nil
        }
        var shown = Self.viewedImagePaths(calls)
        for item in items {
          guard case .message(let message) = item.body, message.isImageOperation else { continue }
          for path in message.imagePaths where !shown.contains(path) { shown.append(path) }
        }
        if !shown.isEmpty {
          let key = turn.key + "#images"
          viewedImages[key] = shown
          lines.append(.viewedImages(key: key))
        }
        // Folded: what still waits on the person, then the answer.
        for item in items {
          lines.append(contentsOf: agentLines(item))
          if Self.isWaiting(item) {
            lines.append(.prompt(id: item.id))
            waiting.append(item.id)
          }
        }
        if let answerIndex {
          lines.append(.answer(id: items[answerIndex].id))
          finalAnswers.insert(items[answerIndex].id)
        }
        for item in items where Self.standsOut(item) { lines.append(.status(id: item.id)) }
        continue
      }

      // In place: group consecutive calls, thoughts and edits.
      var runKey: String?
      var thoughtKey: String?
      var filesKey: String?
      let lastIndex = items.indices.last
      for (position, item) in items.enumerated() {
        let agentRows = agentLines(item)
        if !agentRows.isEmpty {
          runKey = nil
          thoughtKey = nil
          filesKey = nil
          lines.append(contentsOf: agentRows)
          if case .message(let message) = item.body, !message.isSubagentNotice, message.role != "user",
            message.agentSenders == nil, !message.text.isEmpty {
            if Self.prose(item) != nil {
              lines.append(.answer(id: item.id))
              if !live && position == answerIndex { finalAnswers.insert(item.id) }
            } else {
              lines.append(.workItem(id: item.id))
            }
          }
          continue
        }
        switch item.body {
        case .message(let message) where message.isImageOperation:
          // Codex viewed or made an image: the picture, as a read's shows, not the words "Viewed image".
          runKey = nil
          thoughtKey = nil
          filesKey = nil
          if message.imagePaths.isEmpty {
            if !message.text.isEmpty { lines.append(.workItem(id: item.id)) }
          } else {
            viewedImages[item.id] = message.imagePaths
            lines.append(.viewedImages(key: item.id))
          }
        case .toolCall:
          thoughtKey = nil
          filesKey = nil
          if let key = runKey {
            runs[key]?.items.append(item)
          } else {
            runKey = item.id
            runs[item.id] = Run(items: [item], running: false)
            lines.append(.run(key: item.id))
          }
          if live && position == lastIndex { runs[runKey!]?.running = true }
        case .message(let message) where message.role == "reasoning":
          runKey = nil
          filesKey = nil
          if let key = thoughtKey {
            thoughts[key]?.items.append(item)
          } else {
            thoughtKey = item.id
            thoughts[item.id] = ([item], nil, false)
            lines.append(.thoughts(key: item.id))
            if openThoughts.contains(item.id) { lines.append(.thoughtText(id: item.id)) }
          }
          if live && position == lastIndex { thoughts[thoughtKey!]?.live = true }
        case .diff(let path, let patch, let truncated):
          runKey = nil
          thoughtKey = nil
          let file = ChangedFilesView.File(path: path, patch: patch, truncated: truncated)
          if let key = filesKey {
            files[key]?.append(file)
          } else {
            filesKey = item.id
            files[item.id] = [file]
            lines.append(.files(key: item.id))
          }
        case .approval, .question:
          runKey = nil
          thoughtKey = nil
          filesKey = nil
          lines.append(.prompt(id: item.id))
          if Self.isWaiting(item) { waiting.append(item.id) }
        case .status where item.notice != nil:
          runKey = nil
          thoughtKey = nil
          filesKey = nil
          let documented = item.notice?.look == .plan || item.notice?.look == .commandOutput
          lines.append(Self.isDivider(item) ? .notice(id: item.id) : documented ? .document(id: item.id) : .status(id: item.id))
        default:
          runKey = nil
          thoughtKey = nil
          filesKey = nil
          if let words = Self.prose(item) {
            // A bare NO_REPLY that isn't the turn's answer says nothing; it gets no row.
            if position != answerIndex, BotQuietResult.strip(words).words.isEmpty, BotQuietResult.strip(words).quiet { continue }
            lines.append(.answer(id: item.id))
            if !live && position == answerIndex { finalAnswers.insert(item.id) }
          } else {
            lines.append(.workItem(id: item.id))
          }
        }
      }
      // The running turn's last line spins; a thought or a call already spinning there says the same.
      if live {
        let tailSpins: Bool = {
          guard let last = items.last else { return false }
          switch last.body {
          case .toolCall: return true
          case .message(let message): return message.role == "reasoning"
          default: return false
          }
        }()
        // A retry, a stop or a compaction is worth saying even then.
        if !tailSpins || speaksUp { lines.append(.working) }
        awaitsAgent = items.isEmpty
      }
    }
    // A thought row's open text follows the whole group, not only its first member. Done once, after every
    // turn: inside the turn loop it re-inserted earlier turns' groups on each later turn.
    for (key, group) in thoughts where openThoughts.contains(key) && group.items.count > 1 {
      if let at = lines.firstIndex(of: .thoughtText(id: key)) {
        lines.insert(contentsOf: group.items.dropFirst().map { ChatLine.thoughtText(id: $0.id) }, at: at + 1)
      }
    }
    // What a run's reads showed the agent sits right under its line, without opening it.
    for (key, run) in runs {
      let paths = Self.viewedImagePaths(run.calls)
      guard !paths.isEmpty, let at = lines.firstIndex(of: .run(key: key)) else { continue }
      viewedImages[key] = paths
      lines.insert(.viewedImages(key: key), at: at + 1)
    }
    // An opened run lists its calls under it.
    for (key, run) in runs where openRuns.contains(key) {
      if let at = lines.firstIndex(of: .run(key: key)) {
        lines.insert(contentsOf: run.items.map { ChatLine.call(id: $0.id) }, at: at + 1)
      }
    }
    // The list's identities must be unique, or the data source throws; a line seen twice keeps its first place.
    var seen = Set<ChatLine>()
    var shownAgents = Set<String>()
    lines = lines.filter { line in
      if case .subagent(_, let id) = line { return shownAgents.insert(id).inserted }
      return seen.insert(line).inserted
    }
    // Thought seconds: from a group's first item to whatever follows it.
    for (key, group) in thoughts {
      guard let first = group.items.first, let last = group.items.last else { continue }
      let end = items.values.filter { $0.sequence > last.sequence || ($0.sequence == last.sequence && $0.sequenceIndex > last.sequenceIndex) }
        .map(\.observedAt).min() ?? last.observedAt
      thoughts[key]?.seconds = max(1, Int((end - first.observedAt) / 1000))
    }
  }

  /// The agent's words, when the item is prose.
  /// The raster file a successful read names (absolute path), else the images a call returned.
  static func viewedImagePaths(_ calls: [TranscriptItem.ToolCall]) -> [String] {
    let raster: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "heic", "tiff"]
    var seen = Set<String>()
    var paths: [String] = []
    for call in calls {
      let path = ["file_path", "path"].lazy.compactMap { call.input[$0]?.stringValue }.first
      if ToolCategory.of(call) == .read, call.input["command"] == nil, let path, path.hasPrefix("/"),
        raster.contains((path as NSString).pathExtension.lowercased())
      {
        if call.state != "failed", call.state != "running", seen.insert(path).inserted { paths.append(path) }
      } else {
        for stored in call.outputImagePaths where seen.insert(stored).inserted { paths.append(stored) }
      }
    }
    return paths
  }

  static func prose(_ item: TranscriptItem) -> String? {
    guard case .message(let message) = item.body, message.role == "assistant",
      message.agentSenders == nil, !message.isImageOperation, !message.text.isEmpty else { return nil }
    return message.text
  }

  static func isWaiting(_ item: TranscriptItem) -> Bool {
    switch item.body {
    case .approval(let prompt), .question(let prompt): prompt.isPending
    default: false
    }
  }

  /// A row that starts the chat over in some way, set between turns. A compaction inside a turn stays there.
  static func boundary(_ item: TranscriptItem, inTurn: Bool) -> Bool {
    switch item.notice?.look {
    case .contextCleared, .forkedFrom, .switched, .moved, .newSession: true
    case .compacted, .compactionFailed: !inTurn
    default: false
    }
  }

  static func isDivider(_ item: TranscriptItem) -> Bool { boundary(item, inTurn: false) }

  /// What a folded turn still shows under its answer: why it stopped, or what waits on the person.
  static func standsOut(_ item: TranscriptItem) -> Bool {
    guard let notice = item.notice, !isDivider(item) else { return false }
    if notice.orcaStop != nil || notice.look == .usageLimit { return true }
    return notice.failure != nil && notice.failure?.kind != "providerRetrying" && (notice.tone == .error || notice.failure?.isSetup == true)
  }

  /// Rows that draw nothing are dropped before grouping, so they never split a run.
  private static func draws(_ item: TranscriptItem) -> Bool {
    switch item.body {
    case .message(let message):
      !message.subagents.isEmpty || message.agentSenders != nil || !message.text.isEmpty || !message.imagePaths.isEmpty
    case .other: false
    case .status(let text, _):
      // The live line already said a retry the host marks so.
      !(item.isProviderRetry && item.agentId == nil && item.notice?.liveRetryShown == true) && (!text.isEmpty || item.notice?.failure != nil)
    default: true
    }
  }
}

extension TranscriptItem {
  var isProviderRetry: Bool { notice?.failure?.kind == "providerRetrying" }
}

enum MessageClock {
  static let formatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.timeStyle = .short
    formatter.dateStyle = .none
    return formatter
  }()

  static func time(_ milliseconds: Double) -> String {
    formatter.string(from: Date(timeIntervalSince1970: milliseconds / 1000))
  }
}

/// Small 44 pt icon buttons after a message's time (messages/MobileNativeChatMessageMeta.tsx).
final class MessageMetaView: UIStackView {
  var onCopy: (() -> Void)?
  /// The other actions, by their position after Copy (1 is the first after it).
  var onAction: ((Int) -> Void)?
  private let time = TextLabel(size: Typography.metaSize + 1, color: Palette.textMuted, tabular: true)
  private var copyButton: UIButton!

  init(trailing: Bool, actions: [Lucide]) {
    super.init(frame: .zero)
    axis = .horizontal
    alignment = .center
    spacing = 0
    translatesAutoresizingMaskIntoConstraints = false
    if trailing { addArrangedSubview(UIView()) }
    addArrangedSubview(time)
    setCustomSpacing(4, after: time)
    for (index, icon) in actions.enumerated() {
      let button = UIButton(configuration: .plain())
      button.configuration?.image = icon.image(size: 16, strokeWidth: 2)
      button.configuration?.baseForegroundColor = Palette.textMuted
      button.configuration?.contentInsets = .init(top: 6, leading: 5, bottom: 6, trailing: 5)
      if index == 0 {
        copyButton = button
        button.addAction(UIAction { [weak self] _ in self?.copied() }, for: .primaryActionTriggered)
        button.accessibilityLabel = String(localized: "common.copy", defaultValue: "Copy")
      } else {
        button.addAction(UIAction { [weak self] _ in self?.onAction?(index) }, for: .primaryActionTriggered)
        button.accessibilityLabel = Self.label(icon)
      }
      addArrangedSubview(button)
    }
    if !trailing { addArrangedSubview(UIView()) }
  }

  required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func set(time milliseconds: Double?) {
    time.text = milliseconds.map(MessageClock.time)
    time.isHidden = milliseconds == nil
  }

  private static func label(_ icon: Lucide) -> String {
    switch icon {
    case .reply: String(localized: "chat.messageActionsSheet.rewind", defaultValue: "Rewind to here")
    case .gitFork: String(localized: "chat.message.forkFromResponse", defaultValue: "Fork from this response")
    case .arrowUp: String(localized: "chat.message.scrollMessageToTop", defaultValue: "Scroll this message to top")
    default: ""
    }
  }

  /// Copy feedback is inline; the glyph turns into a check for 1.6 s.
  private func copied() {
    onCopy?()
    let original = copyButton.configuration?.image
    copyButton.configuration?.image = Lucide.check.image(size: 16, strokeWidth: 2.2)
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
      self?.copyButton.configuration?.image = original
    }
  }
}

/// The user's message: a bubble on the right with its time, Copy and Reply under it.
final class UserMessageView: UIView {
  private let bubble = UIView()
  private let text = TextLabel(size: ChatProse.bodySize, lines: 0)
  private let quoted = ChatQuoteBlock()
  private let meta: MessageMetaView
  private let images = ChatImageStack()
  /// "Message not sent", where the time goes once a message is in the journal.
  private let notice = TextLabel(size: Typography.metaSize + 1, color: Palette.statusRed, alignment: .right)
  private var raw = ""
  /// Opens the message's image at that index in the viewer.
  var onOpenImage: ((Int) -> Void)? {
    didSet { images.onOpen = onOpenImage }
  }
  /// Rewind to here: the conversation drops this message and everything after it.
  var onRewind: (() -> Void)? {
    didSet { meta.onAction = { [weak self] _ in self?.onRewind?() } }
  }

  init(allowsRewind: Bool = true) {
    meta = MessageMetaView(trailing: true, actions: allowsRewind ? [.copy, .reply] : [.copy])
    super.init(frame: .zero)
    bubble.translatesAutoresizingMaskIntoConstraints = false
    bubble.backgroundColor = Palette.chatUserSurface
    bubble.layer.cornerRadius = Radius.surface
    bubble.layer.borderWidth = 1
    let column = UIStackView(arrangedSubviews: [quoted, text, images])
    column.axis = .vertical
    column.alignment = .leading
    column.spacing = Spacing.sm
    column.translatesAutoresizingMaskIntoConstraints = false
    bubble.addSubview(column)
    addSubview(bubble)
    addSubview(meta)
    addSubview(notice)
    notice.isHidden = true
    meta.onCopy = { [weak self] in ChatClipboard.copy(self?.raw ?? "") }
    NSLayoutConstraint.activate([
      notice.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      notice.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: Spacing.lg),
      notice.centerYAnchor.constraint(equalTo: meta.centerYAnchor),
      bubble.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.sm),
      bubble.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      bubble.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: Spacing.lg),
      bubble.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.88, constant: -Spacing.lg * 2 * 0.88),
      // The 1 pt border takes room inside the box, as it does in React Native's layout.
      column.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: Spacing.md + 1),
      column.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -Spacing.md - 1),
      column.topAnchor.constraint(equalTo: bubble.topAnchor, constant: Spacing.sm + 1),
      column.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -Spacing.sm - 1),
      meta.topAnchor.constraint(equalTo: bubble.bottomAnchor, constant: 2),
      meta.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      meta.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg + 5),
      meta.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    updateColors()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(
    text value: String, images sources: [ImageViewerController.Source] = [], at time: Double?, sending: Bool,
    notice problem: String? = nil, sendingStatus: String? = nil, scale: CGFloat = 1
  ) {
    notice.text = problem ?? sendingStatus
    notice.textColor = problem == nil ? Palette.textMuted : Palette.statusRed
    notice.isHidden = notice.text == nil
    raw = value
    // A quote it opens with draws as its own block over the words.
    let parts = ChatQuote.split(value)
    quoted.show(parts.quote)
    let base = ChatProse.bodyAttributes(color: Palette.chatForegroundStrong, scale: scale)
    text.styledText = ChatMarkdown.linkingPaths(ChatMarkdown.inline(parts.body, color: Palette.chatForegroundStrong, base: base))
    text.isHidden = parts.body.isEmpty
    images.show(sources)
    if let time { meta.set(time: time) }
    meta.isHidden = time == nil
    // One that didn't go keeps its full colour: it is waiting on the person, not on the host.
    bubble.alpha = sending && problem == nil ? 0.6 : 1
  }

  override func traitCollectionDidChange(_ previous: UITraitCollection?) {
    super.traitCollectionDidChange(previous)
    updateColors()
  }

  private func updateColors() {
    bubble.layer.borderColor = Palette.chatUserBorder.resolvedColor(with: traitCollection).cgColor
  }
}

/// "Worked for 12s ›" (transcript/tool-results): the agent's work folded into one row, a hairline under it.
/// A label across the transcript between two hairlines (MobileNativeChatDivider.tsx).
final class NoticeDividerView: UIView {
  struct Look: Equatable {
    var text: String
    var icon: Lucide?
    /// A second, fainter line.
    var note: String?
    var failed = false
    /// The last part of the words, drawn as something to press.
    var link: String?
  }

  private let label = TextLabel(size: Typography.metaSize, color: Palette.textMuted, alignment: .center, lines: 3)
  private let note = TextLabel(size: Typography.metaSize, color: Palette.textMuted, alignment: .center, lines: 2)
  private let icon = LucideView(.info, size: 12, strokeWidth: 2, color: Palette.textMuted)
  private lazy var row = UIStackView(arrangedSubviews: [icon, label])

  init() {
    super.init(frame: .zero)
    let left = Hairline()
    let right = Hairline()
    row.spacing = Spacing.xs + 2
    row.alignment = .center
    let column = UIStackView(arrangedSubviews: [row, note])
    column.axis = .vertical
    column.alignment = .center
    column.spacing = 2
    column.translatesAutoresizingMaskIntoConstraints = false
    icon.isHidden = true
    note.isHidden = true
    for view in [left, column, right] as [UIView] { addSubview(view) }
    NSLayoutConstraint.activate([
      column.centerXAnchor.constraint(equalTo: centerXAnchor),
      column.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.lg),
      column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.lg),
      left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      left.trailingAnchor.constraint(equalTo: column.leadingAnchor, constant: -Spacing.md),
      left.centerYAnchor.constraint(equalTo: column.centerYAnchor),
      right.leadingAnchor.constraint(equalTo: column.trailingAnchor, constant: Spacing.md),
      right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      right.centerYAnchor.constraint(equalTo: column.centerYAnchor),
      left.widthAnchor.constraint(greaterThanOrEqualToConstant: Spacing.lg),
      right.widthAnchor.constraint(greaterThanOrEqualToConstant: Spacing.lg),
    ])
    label.setContentHuggingPriority(.required, for: .horizontal)
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ look: Look) {
    let color = look.failed ? Palette.statusRed : Palette.textMuted
    // A label that may wrap asks for more width than one line needs, which would set the icon apart from it.
    label.numberOfLines = look.text.count > 44 ? 3 : 1
    label.lineBreakMode = .byTruncatingTail
    if let link = look.link, let range = look.text.range(of: link, options: .backwards) {
      label.runs = [
        (String(look.text[..<range.lowerBound]), color), (link, Palette.textPrimary), (String(look.text[range.upperBound...]), color),
      ].filter { !$0.0.isEmpty }
    } else {
      label.runs = [(look.text, color)]
    }
    icon.isHidden = look.icon == nil
    if let glyph = look.icon { icon.icon = glyph }
    icon.color = color
    note.text = look.note
    note.isHidden = look.note == nil
    accessibilityLabel = [look.text, look.note].compactMap { $0 }.joined(separator: ", ")
    accessibilityTraits = look.link == nil ? .staticText : .button
    isAccessibilityElement = true
  }

  /// "Opus 5.5 → GPT-6 · via CLI · 14:15"; older rows, which say neither where nor when, name the agents.
  func show(_ change: HarnessSwitch) {
    let namesAgents = change.changedAt == nil && change.via == nil && change.fromAgent != change.toAgent
    func name(_ agent: String, _ model: String?) -> String {
      let agentName = NewWorkspaceViewController.agentNames[agent] ?? agent
      return namesAgents ? agentName : model ?? agentName
    }
    icon.isHidden = true
    note.isHidden = true
    label.numberOfLines = 1
    accessibilityTraits = .staticText
    let from = name(change.fromAgent, change.fromModel)
    let to = name(change.toAgent, change.toModel)
    var facts: [String] = []
    if change.via == "cli" { facts.append(String(localized: "chat.harnessSwitch.viaCli", defaultValue: "via CLI")) }
    if let at = change.changedAt { facts.append(MessageClock.time(at)) }
    label.runs = [("\(from) → ", Palette.textMuted), (to, Palette.textPrimary)]
      + (facts.isEmpty ? [] : [(" · " + facts.joined(separator: " · "), Palette.textMuted)])
    label.lineBreakMode = .byTruncatingMiddle
    var spoken = [
      String(
        format: String(localized: "chat.notice.harnessSwitched", defaultValue: "Switched from %1$@ to %2$@"), from, to)
    ]
    if let at = change.changedAt {
      let when = MessageClock.time(at)
      let format =
        switch change.via {
        case "cli": String(localized: "chat.notice.changedFromCli", defaultValue: "Changed from the command line · %@")
        case "composer": String(localized: "chat.notice.changedInChat", defaultValue: "Changed in this chat · %@")
        default: String(localized: "chat.notice.changedAt", defaultValue: "Changed · %@")
        }
      spoken.append(String(format: format, when))
    }
    accessibilityLabel = spoken.joined(separator: ", ")
    isAccessibilityElement = true
  }
}

final class WorkSummaryView: UIView {
  private let label = TextLabel(size: Typography.bodySize, color: Palette.textSecondary)
  private let chevron = LucideView(.chevronRight, size: 14, strokeWidth: 2, color: Palette.textSecondary)

  init() {
    super.init(frame: .zero)
    let line = Hairline()
    for view in [label, chevron, line] as [UIView] { addSubview(view) }
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      label.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.md),
      chevron.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: Spacing.sm),
      chevron.centerYAnchor.constraint(equalTo: label.centerYAnchor),
      line.topAnchor.constraint(equalTo: label.bottomAnchor, constant: Spacing.md),
      line.leadingAnchor.constraint(equalTo: leadingAnchor),
      line.trailingAnchor.constraint(equalTo: trailingAnchor),
      line.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.xs),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ work: ChatProjection.Work, expanded: Bool, waitsOnYou: Bool) {
    if work.running {
      let seconds = work.startedAt.map { max(1, Int(Date().timeIntervalSince1970 - $0 / 1000)) }
      label.text = waitsOnYou
        ? String(localized: "chat.turnStatus.waitingForYou", defaultValue: "Waiting for you")
        : seconds.map { String(format: String(localized: "chat.turnStatus.workingFor", defaultValue: "Working for %1$@"), Self.duration($0)) }
          ?? String(localized: "chat.turnStatus.working", defaultValue: "Working…")
    } else {
      let format =
        switch work.verdict {
        case .cancellation, .superseded, .interruption:
          String(localized: "chat.turnStatus.interruptedAfter", defaultValue: "Interrupted after %1$@")
        case .failure: String(localized: "chat.turnStatus.failedAfter", defaultValue: "Failed after %1$@")
        default: String(localized: "chat.turnStatus.workedFor", defaultValue: "Worked for %1$@")
        }
      label.text = String(format: format, Self.duration(work.seconds ?? 1))
    }
    chevron.transform = expanded ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
    chevron.isHidden = work.running
    // A reused cell can arrive from the other state; lay the chevron out against the new text.
    setNeedsLayout()
  }

  /// formatMobileNativeChatDuration: "12s", "3m 4s", "1h 2m 3s" in the official copy.
  static func duration(_ seconds: Int) -> String {
    if seconds < 60 {
      return String(format: String(localized: "chat.turnStatus.seconds", defaultValue: "%1$lld s"), seconds)
    }
    let minutes = seconds / 60
    if minutes < 60 {
      return String(
        format: String(localized: "chat.turnStatus.minutesSeconds", defaultValue: "%1$@m %2$@s"), "\(minutes)",
        "\(seconds % 60)")
    }
    return String(
      format: String(localized: "chat.turnStatus.hoursMinutesSeconds", defaultValue: "%1$@h %2$@m %3$@s"),
      "\(minutes / 60)", "\(minutes % 60)", "\(seconds % 60)")
  }
}

/// A folded work entry once opened: a tool call, a note, or a passing message, in the muted meta style.
final class WorkItemView: UIView {
  private let icon = LucideView(.squareTerminal, size: 14, strokeWidth: 2, color: Palette.textMuted)
  private let label = TextLabel(size: Typography.bodySize, color: Palette.textSecondary, lineHeight: 20, lines: 3)

  init() {
    super.init(frame: .zero)
    addSubview(icon)
    addSubview(label)
    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      icon.topAnchor.constraint(equalTo: label.topAnchor, constant: 3),
      label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Spacing.sm),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      label.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.xs),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.xs),
    ])
    rails = TimelineRails(in: self, iconSize: 14, centeredOn: icon.centerYAnchor)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var rails: TimelineRails?

  /// Joins this note to the activity above and below it.
  func connect(up: Bool, down: Bool) { rails?.show(up: up, down: down) }

  func show(_ item: TranscriptItem) {
    switch item.body {
    case .toolCall(let call):
      icon.icon = call.name.lowercased().contains("bash") ? .squareTerminal : .wrench
      label.text = [call.name, call.summary].filter { !$0.isEmpty }.joined(separator: "  ")
    case .message(let message) where message.role == "reasoning":
      icon.icon = .brain
      label.text = message.text
    case .message(let message):
      icon.icon = .messageSquareText
      label.text = message.text
    case .diff(let path, _, _):
      icon.icon = .filePen
      label.text = path
    default:
      icon.icon = .circleDot
      label.text = ""
    }
  }
}

/// The agent's answer, rendered by MarkdownView, then its time, Copy, Fork and Scroll-to-top.
final class AnswerView: UIView {
  private let body = ChatAnswerMarkdownView()
  private let meta: MessageMetaView
  /// The time and actions row ends the view once the turn is over; mid-turn the words end it, so a hidden
  /// row leaves no gap before the next activity.
  private lazy var metaAtBottom = meta.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.sm)
  private lazy var bodyAtBottom = body.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.sm)
  private var raw = ""
  /// A tapped link or file path in the answer.
  var onOpenURL: ((URL) -> Void)? {
    didSet { body.onOpenURL = onOpenURL }
  }
  var onOpenPath: ((String) -> Void)? {
    didSet { body.onOpenPath = onOpenPath }
  }
  /// Type out what arrives (see ChatAnswerMarkdownView.reveals).
  var reveals: Bool {
    get { body.reveals }
    set { body.reveals = newValue }
  }
  var onRevealFinished: (() -> Void)? {
    didSet { body.onRevealFinished = onRevealFinished }
  }
  var isRevealing: Bool { body.isRevealing }
  /// Measures rows instead of showing one (see ChatAnswerMarkdownView.measures).
  var measures: Bool {
    get { body.measures }
    set { body.measures = newValue }
  }

  /// Selected words, sent to the composer as a quote.
  var onQuote: ((String) -> Void)? {
    didSet { body.onQuote = onQuote }
  }
  var onFork: (() -> Void)?
  var onScrollToTop: (() -> Void)?
  /// The streamed text grew a line: the row should re-measure.
  var onHeightChange: (() -> Void)? {
    didSet { body.onHeightChange = onHeightChange }
  }

  init(allowsFork: Bool = true) {
    meta = MessageMetaView(trailing: false, actions: allowsFork ? [.copy, .gitFork, .arrowUp] : [.copy, .arrowUp])
    super.init(frame: .zero)
    body.translatesAutoresizingMaskIntoConstraints = false
    addSubview(body)
    addSubview(meta)
    meta.onCopy = { [weak self] in ChatClipboard.copy(self?.raw ?? "") }
    meta.onAction = { [weak self] index in
      if allowsFork && index == 1 { self?.onFork?() } else { self?.onScrollToTop?() }
    }
    NSLayoutConstraint.activate([
      body.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.sm),
      body.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      body.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      meta.topAnchor.constraint(equalTo: body.bottomAnchor, constant: 2),
      meta.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      meta.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      metaAtBottom,
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// `width` is the row's: the text wraps inside its margins, measured before the row is laid out.
  func show(markdown: String, id: String, at time: Double?, streaming: Bool, width: CGFloat, scale: CGFloat = 1) {
    raw = markdown
    body.setWidth(width - Spacing.lg * 2)
    body.show(markdown, streaming: streaming, identity: id, scale: scale)
    meta.set(time: time)
    meta.isHidden = streaming
    // Release one end before taking the other, so the two never hold at once.
    (streaming ? metaAtBottom : bodyAtBottom).isActive = false
    (streaming ? bodyAtBottom : metaAtBottom).isActive = true
  }
}

/// A fenced code block: Menlo 12 × 1.25 on the raised fill, scrolling sideways.
final class CodeBlockView: UIView {
  init(code: String) {
    super.init(frame: .zero)
    backgroundColor = Palette.bgRaised
    layer.cornerRadius = Radius.control
    let scroll = UIScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.showsHorizontalScrollIndicator = false
    let label = TextLabel(size: ChatProse.codeSize, lines: 0)
    label.font = Typography.mono(ChatProse.codeSize)
    label.lineHeight = 17 * ChatProse.scale
    label.text = code
    addSubview(scroll)
    scroll.addSubview(label)
    scroll.pin(to: self)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: Spacing.md),
      label.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -Spacing.md),
      label.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: Spacing.md),
      label.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Spacing.md),
      label.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor, constant: -Spacing.md * 2),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// bot-quiet-result.ts: a bot's answer that ends with NO_REPLY had nothing worth reporting. The marker never
/// shows; an answer that was only the marker reads "Nothing to report".
enum BotQuietResult {
  static let marker = "NO_REPLY"
  private static let ending = try! NSRegularExpression(pattern: "(?:^|\\s)[`*_]*NO_REPLY[`*_.!]*\\s*$")

  /// The words without their trailing marker(s), and whether there was one.
  static func strip(_ text: String) -> (words: String, quiet: Bool) {
    var words = text
    var quiet = false
    while let match = ending.firstMatch(in: words, range: NSRange(words.startIndex..., in: words)),
      let range = Range(match.range, in: words)
    {
      quiet = true
      words = String(words[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return (words, quiet)
  }
}

enum ChatClipboard {
  /// Copy writes plain text and Markdown, so pasting back into the composer keeps formatting.
  static func copy(_ markdown: String) {
    UIPasteboard.general.items = [["public.utf8-plain-text": markdown, "net.daringfireball.markdown": Data(markdown.utf8)]]
  }
}
