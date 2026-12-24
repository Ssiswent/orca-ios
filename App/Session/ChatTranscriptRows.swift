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
  /// One file an edit of an opened run changed.
  case edit(id: String, file: Int)
  /// A plan update of an opened run.
  case tasks(id: String)
  /// A background task that failed, or that no step on screen started.
  case backgroundRun(id: String)
  /// The images a run's reads showed the agent, under its line (native-chat-tool-viewed-images.ts).
  case viewedImages(key: String)
  /// Consecutive thoughts, keyed by the first; opens in place.
  case thoughts(key: String)
  case thoughtText(id: String)
  /// The files a turn changed, under its reply.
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
  /// Several subagents one turn started, under one line; opens in place.
  case subagents(key: String)
  case subagentOf(itemId: String, agentId: String)
  case agentStarted(id: String)
  case agentMail(id: String)
  /// A row or card of Orca's own: a bot, an automation or a connector.
  case card(key: String)
  /// How a worker's permission request ended.
  case workerReceipt(id: String)
  /// The running turn's last line.
  case working

  /// The transcript item of a row that shows one whole.
  var itemId: String? {
    switch self {
    case .user(let id), .answer(let id), .agentMail(let id), .agentStarted(let id), .notice(let id), .card(let id): id
    default: nil
    }
  }
}

struct ChatProjection {
  /// The last row that was there at a time.
  func row(before time: Double) -> Int? {
    lines.lastIndex { line in
      line.itemId.flatMap { items[$0] }.map { $0.observedAt > 0 && $0.observedAt <= time } ?? false
    }
  }

  /// Puts each closed request after the last row dated before it was asked (native-chat-timed-row-anchors.ts). One
  /// older than every row here waits for the history it belongs to.
  mutating func place(_ receipts: [WorkerReceipt]) {
    guard !receipts.isEmpty else { return }
    for receipt in receipts.sorted(by: { $0.askedAt > $1.askedAt }) {
      guard var next = row(before: receipt.askedAt).map({ $0 + 1 }) else { continue }
      // What belongs to that row stays with it. Newest first, so an earlier one put here ends up above.
      follow: while next < lines.count {
        switch lines[next] {
        case .work, .files, .viewedImages: next += 1
        default: break follow
        }
      }
      lines.insert(.workerReceipt(id: receipt.id), at: next)
    }
  }

  /// The line that shows an item: its own, the run or thoughts it is in, else the folded turn that hides it.
  func line(of itemId: String) -> ChatLine? {
    let own = lines.first { line in
      switch line {
      case .user(let id), .answer(let id), .notice(let id), .prompt(let id), .workItem(let id), .status(let id), .document(let id),
        .agentStarted(let id), .agentMail(let id), .card(let id), .viewedImages(let id), .call(let id), .tasks(let id):
        id == itemId
      case .edit(let id, _), .subagent(let id, _), .subagentOf(let id, _): id == itemId
      case .run(let key): runs[key]?.items.contains { $0.id == itemId } == true
      case .thoughts(let key): thoughts[key]?.items.contains { $0.id == itemId } == true
      default: false
      }
    }
    return own ?? lines.first { line in
      if case .work(let key) = line { folded.contains(key) && work[key]?.items.contains { $0.id == itemId } == true } else { false }
    }
  }

  struct Run {
    var items: [TranscriptItem]
    var running: Bool
    var calls: [TranscriptItem.ToolCall] {
      steps.compactMap(\.step)
    }

    /// An ACP agent's edit can come again as the host's own diff. The pair is one step: the call when it says
    /// what changed, else the diff.
    var steps: [TranscriptItem] {
      let owners = items.map { ChatEdit.companionCallId($0.id) }
      let repeated = Set(owners.compactMap { $0 })
      guard !repeated.isEmpty else { return items }
      let calls = items.filter { item in item.step?.callId.map(repeated.contains) ?? false }
      let plain = Set(calls.filter { ChatEditCache.files($0) == nil }.compactMap { $0.step?.callId })
      let readable = Set(calls.compactMap { $0.step?.callId }).subtracting(plain)
      return zip(items, owners).filter { item, owner in
        if let owner { return !readable.contains(owner) }
        return !(item.step?.callId.map(plain.contains) ?? false)
      }.map(\.0)
    }
  }

  struct Work {
    var items: [TranscriptItem]
    var seconds: Int?
    var running: Bool
    var verdict: TranscriptItem.Turn.Verdict?
    /// Epoch ms; the running turn's clock counts from it.
    var startedAt: Double?
    /// Steps that failed in a turn that still went through; one that didn't says so itself.
    var failed: String?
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
  /// The runs whose steps are listed.
  var opened: Set<String> = []
  /// Each run's viewed images, by run key.
  var viewedImages: [String: [String]] = [:]
  var thoughts: [String: (items: [TranscriptItem], seconds: Int?, live: Bool)] = [:]
  var files: [String: [ChatEdit.TurnFile]] = [:]
  /// Background tasks by the call that started them: a resumed one replaces its older record.
  var launched: [String: ChatBackgroundRun] = [:]
  var backgroundRuns: [String: ChatBackgroundRun] = [:]
  /// The list before a plan update, by the update's id.
  var earlierTasks: [String: ChatTasks] = [:]
  /// Answers that end their turn: only these show the time and actions.
  var finalAnswers: Set<String> = []
  /// The live turn has nothing from the agent yet.
  var awaitsAgent = false
  /// The agents a group line stands for, each with the row it came on.
  var subagentGroups: [String: [(itemId: String, agent: ChatSubagent)]] = [:]
  /// Earlier messages about the same worker, newest first, by the row that stands for them.
  var mergedMail: [String: [String]] = [:]
  /// The bot items each started worker is for.
  var startItems: [String: [(uid: String, title: String)]] = [:]
  /// Questions and approvals still waiting, oldest first.
  var waiting: [String] = []
  /// Agent mail not taken yet.
  var untakenMail: Set<String> = []
  /// What each `.card` line draws.
  var cards: [String: ChatCardRow] = [:]

  /// `openRuns` holds what the reader chose; a run with a failed step is open until they say otherwise.
  init(
    rows: [ChatRow], expanded: Set<String>, openThoughts: Set<String> = [], openRuns: [String: Bool] = [:],
    transcript: ChatTranscript, showsQuestionCalls: Bool = false, speaksUp: Bool = false, older: Bool = false,
    showsChanges: Bool = true, root: String? = nil, workers: [ChatWorker] = [], cards scope: ChatCardScope = ChatCardScope(),
    waitingMail: [TranscriptItem] = []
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
    /// The card of what a settled turn changed. A bot's chat keeps to its words.
    func addChanges(_ key: String, _ items: [TranscriptItem]) {
      guard showsChanges else { return }
      let edits = items.compactMap { item in
        ChatEditCache.files(item).map { (id: item.id, callId: item.step?.callId, files: $0) }
      }
      let changed = ChatEdit.turnFiles(edits, root: root)
      guard !changed.isEmpty else { return }
      files[key] = changed
      lines.append(.files(key: key))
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
          let head: ChatLine? = item.card.map { $0 == .hidden ? nil : .card(key: item.id) }
            ?? (message.agentSenders != nil ? .agentMail(id: item.id) : botCreated ? .notice(id: item.id) : .user(id: item.id))
          turns.append(Turn(key: item.id, head: head, quiet: botCreated))
        case _ where item.card != nil:
          if turns.isEmpty { turns.append(Turn(key: item.id)) }
          turns[home(item) ?? turns.count - 1].items.append(item)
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
    var calls = Set<String>()
    var plans: [String: ChatTasks] = [:]
    for case .item(let item) in rows {
      if let call = item.step {
        if let id = call.callId { calls.insert(id) }
        if let tasks = ChatTasks(call) {
          // Antigravity keeps several plans apart by id; the others rewrite the one they have.
          let key = tasks.planId ?? call.name.lowercased()
          if let earlier = plans[key] { earlierTasks[item.id] = earlier }
          plans[key] = tasks
        }
      }
      guard case .message(let message) = item.body else { continue }
      for run in message.backgroundRuns { if let id = run.callId { launched[id] = run } }
    }
    /// A task's own row, unless its step says it all: a failure is worth its line.
    func ownRuns(_ message: TranscriptItem.Message, _ id: String) -> [ChatLine] {
      message.backgroundRuns.filter { run in run.state == .failed || !(run.callId.map(calls.contains) ?? false) }.map { run in
        let key = "\(id)#\(run.taskId)"
        backgroundRuns[key] = run
        return .backgroundRun(id: key)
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
        if item.card != nil { return [.card(key: item.id)] }
        switch item.body {
        case .message(let message) where message.agentSenders != nil:
          return [.agentMail(id: item.id)]
        case .message(let message) where message.role == "user":
          return [.user(id: item.id)]
        case .message(let message):
          return message.subagents.map { .subagent(itemId: item.id, agentId: $0.id) } + ownRuns(message, item.id)
        case .agentStarted:
          return [.agentStarted(id: item.id)]
        default:
          return []
        }
      }
      let answers = Self.answers(items)
      let hasWork = items.indices.contains {
        !answers.contains($0) && !Self.standsOut(items[$0]) && items[$0].notice?.look != .replyBoundary && agentLines(items[$0]).isEmpty
      }
      var seconds = turn.seconds
      if seconds == nil, let first = items.first?.observedAt, let last = items.last?.observedAt, last > first {
        seconds = max(1, Int((last - first) / 1000))
      }

      // Orca's own setup turn shows only its answer.
      if turn.quiet, let last = answers.max() {
        lines.append(contentsOf: items.flatMap(agentLines))
        lines.append(.answer(id: items[last].id))
        finalAnswers.insert(items[last].id)
        continue
      }
      // A turn cut short folds too: the line above says how it ended.
      let cut = turn.verdict.map { $0 != .success && $0 != .unconfirmed } ?? false
      let folds = !live && (!answers.isEmpty || cut) && hasWork
      if live, turn.startedAt != nil, hasWork || !answers.isEmpty {
        work[turn.key] = Work(items: [], running: true, startedAt: turn.startedAt)
        lines.append(.work(turnKey: turn.key))
      }
      if folds {
        work[turn.key] = Work(
          items: items, seconds: seconds, running: false, verdict: turn.verdict, failed: cut ? nil : TurnSummary(items).failedWords)
        lines.append(.work(turnKey: turn.key))
      }
      if folds && !expanded.contains(turn.key) {
        folded.insert(turn.key)
        // Folded, the images the turn's reads showed the agent still show, as the official folded turn keeps them.
        let calls = items.compactMap(\.step)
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
        // Folded: what was said, what still waits on the person and what cut it short, where each came.
        let last = answers.max() ?? items.lastIndex { !Self.standsOut($0) }
        for (position, item) in items.enumerated() {
          lines.append(contentsOf: agentLines(item))
          if Self.isWaiting(item) {
            lines.append(.prompt(id: item.id))
            waiting.append(item.id)
          }
          if answers.contains(position) {
            lines.append(.answer(id: item.id))
            finalAnswers.insert(item.id)
          }
          if let pictures = Self.pictures(item) {
            viewedImages[item.id] = pictures
            lines.append(.viewedImages(key: item.id))
          }
          if Self.standsOut(item) { lines.append(.status(id: item.id)) }
          if position == last { addChanges(turn.key, items) }
        }
        continue
      }

      // In place: group consecutive calls, thoughts and edits.
      var runKey: String?
      var thoughtKey: String?
      let lastIndex = items.indices.last
      for (position, item) in items.enumerated() {
        let agentRows = agentLines(item)
        if !agentRows.isEmpty {
          runKey = nil
          thoughtKey = nil
          lines.append(contentsOf: agentRows)
          if item.card == nil, case .message(let message) = item.body, !message.isSubagentNotice, message.backgroundRuns.isEmpty, message.role != "user",
            message.agentSenders == nil, !message.text.isEmpty {
            if Self.prose(item) != nil {
              lines.append(.answer(id: item.id))
              if !live && answers.contains(position) { finalAnswers.insert(item.id) }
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
          if message.imagePaths.isEmpty {
            if !message.text.isEmpty { lines.append(.workItem(id: item.id)) }
          } else {
            viewedImages[item.id] = message.imagePaths
            lines.append(.viewedImages(key: item.id))
          }
        case .toolCall(let call) where call.asked != nil:
          runKey = nil
          thoughtKey = nil
          lines.append(.prompt(id: item.id))
          if Self.isWaiting(item) { waiting.append(item.id) }
        case .toolCall, .diff:
          thoughtKey = nil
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
          if let key = thoughtKey {
            thoughts[key]?.items.append(item)
          } else {
            thoughtKey = item.id
            thoughts[item.id] = ([item], nil, false)
            lines.append(.thoughts(key: item.id))
            if openThoughts.contains(item.id) { lines.append(.thoughtText(id: item.id)) }
          }
          if live && position == lastIndex { thoughts[thoughtKey!]?.live = true }
        case .approval, .question:
          runKey = nil
          thoughtKey = nil
          lines.append(.prompt(id: item.id))
          if Self.isWaiting(item) { waiting.append(item.id) }
        case .status where item.notice?.look == .replyBoundary:
          runKey = nil
          thoughtKey = nil
        case .status where item.notice != nil:
          runKey = nil
          thoughtKey = nil
          let documented = item.notice?.look == .plan || item.notice?.look == .commandOutput
          lines.append(Self.isDivider(item) ? .notice(id: item.id) : documented ? .document(id: item.id) : .status(id: item.id))
        default:
          runKey = nil
          thoughtKey = nil
          if let words = Self.prose(item) {
            // A bare NO_REPLY that isn't the turn's answer says nothing; it gets no row.
            if !answers.contains(position), BotQuietResult.strip(words).words.isEmpty, BotQuietResult.strip(words).quiet { continue }
            lines.append(.answer(id: item.id))
            if !live && answers.contains(position) { finalAnswers.insert(item.id) }
          } else if case .message(let message) = item.body, message.text.isEmpty {
            // Pictures with nothing said; those beside words follow them.
          } else {
            lines.append(.workItem(id: item.id))
          }
          if let pictures = Self.pictures(item) {
            viewedImages[item.id] = pictures
            lines.append(.viewedImages(key: item.id))
          }
        }
      }
      if !live { addChanges(turn.key, items) }
      // The running turn's last line spins; a thought or a call already spinning there says the same.
      if live {
        let tailSpins: Bool = {
          guard let last = items.last else { return false }
          switch last.body {
          case .toolCall, .diff: return true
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
    // An opened run lists its steps under it.
    for (key, run) in runs where openRuns[key] ?? run.calls.contains(where: { $0.outcome == .failed }) {
      opened.insert(key)
      if let at = lines.firstIndex(of: .run(key: key)) {
        lines.insert(contentsOf: run.steps.flatMap(Self.steps), at: at + 1)
      }
    }
    // The list's identities must be unique, or the data source throws; a line seen twice keeps its first place.
    var seen = Set<ChatLine>()
    var shownAgents = Set<String>()
    lines = lines.filter { line in
      if case .subagent(_, let id) = line { return shownAgents.insert(id).inserted }
      return seen.insert(line).inserted
    }
    foldSubagents(openRuns)
    joinLinks()
    mergeMail(workers)
    arrangeCards(scope)
    // Below the live line: nothing of the turn's yet.
    for mail in waitingMail where items[mail.id] == nil && mail.mail != nil {
      items[mail.id] = mail
      untakenMail.insert(mail.id)
      lines.append(.agentMail(id: mail.id))
    }
    // Only the host knows how long a thought took; one it didn't time claims nothing.
    for (key, group) in thoughts where !group.live {
      let spans = group.items.compactMap { item in item.reasoning?.completedAt.map { max(0, $0 - item.observedAt) } }
      if spans.count == group.items.count { thoughts[key]?.seconds = max(1, Int(spans.reduce(0, +) / 1000)) }
    }
  }

  /// Agents started together share one line where the first came; one alone is its own row.
  private mutating func foldSubagents(_ openRuns: [String: Bool]) {
    var order: [String] = []
    var groups: [String: [(itemId: String, agent: ChatSubagent)]] = [:]
    var keys: [ChatLine: String] = [:]
    for line in lines {
      guard case .subagent(let itemId, let agentId) = line, case .message(let message)? = items[itemId]?.body,
        let agent = message.subagents.first(where: { $0.id == agentId })
      else { continue }
      let key = "agents:\(agent.groupId ?? itemId)#\(agent.parentId ?? "")"
      if groups[key] == nil { order.append(key) }
      groups[key, default: []].append((itemId, agent))
      keys[line] = key
    }
    subagentGroups = groups.filter { $0.value.count > 1 }
    guard !subagentGroups.isEmpty else { return }
    var placed = Set<String>()
    lines = lines.flatMap { line -> [ChatLine] in
      guard let key = keys[line], let members = subagentGroups[key] else { return [line] }
      guard placed.insert(key).inserted else { return [] }
      guard openRuns[key] == true else { return [.subagents(key: key)] }
      opened.insert(key)
      return [.subagents(key: key)] + members.map { .subagentOf(itemId: $0.itemId, agentId: $0.agent.id) }
    }
  }

  /// Back-to-back rows about one worker draw as the newest, which opens to the rest (native-chat-event-plan.ts).
  private mutating func mergeMail(_ workers: [ChatWorker]) {
    func about(_ line: ChatLine?) -> (id: String, dispatch: String)? {
      switch line {
      case .agentMail(let id), .agentStarted(let id):
        guard let item = items[id], let mail = item.mail else { return nil }
        if [.started, .reopened, .followedUp].contains(mail.heading) { return mail.dispatchId.map { (id, $0) } }
        return ChatWorker.about(mail, at: item.observedAt, in: workers).map { (id, $0.id) }
      default: return nil
      }
    }
    var kept: [ChatLine] = []
    for line in lines {
      if let new = about(line), let old = about(kept.last), new.dispatch == old.dispatch {
        kept.removeLast()
        mergedMail[new.id] = [old.id] + (mergedMail.removeValue(forKey: old.id) ?? [])
      }
      kept.append(line)
    }
    lines = kept
  }

  /// The words of a turn that stay when its work folds (native-chat-turn-fold.ts): its last, and those a message
  /// from you, a question, a wakeup or another reply came right after. A closing bare NO_REPLY (a bot with nothing
  /// more to add) yields to what it said before, and only stands when it said nothing else.
  private static func answers(_ items: [TranscriptItem]) -> Set<Int> {
    var answers = Set<Int>()
    var latest: Int?
    var previous: Int?
    var lastThought = -1
    // One reply that thinking split in two: its pieces show or fold together.
    var splitFrom: [Int: Int] = [:]
    func speaks(_ index: Int) -> Bool { prose(items[index]).map { !BotQuietResult.strip($0).words.isEmpty } ?? false }
    for (index, item) in items.enumerated() {
      if endsAnswer(item), let answer = latest {
        answers.insert(answer)
        latest = nil
      }
      if item.notice?.look == .replyBoundary || item.card != nil { continue }
      var asks = false
      switch item.body {
      case .message(let message) where message.role == "reasoning":
        lastThought = index
        continue
      case .message(let message) where !message.subagents.isEmpty || !message.backgroundRuns.isEmpty:
        // These outlive the turn; they are not work after a reply.
        continue
      case .question: asks = true
      case .toolCall(let call): asks = ToolCategory.isAsk(call)
      default: break
      }
      if speaks(index), let previous, speaks(previous) {
        if lastThought > previous { splitFrom[index] = previous } else { answers.insert(previous) }
      }
      if asks, let latest, latest == previous { answers.insert(latest) }
      previous = index
      if speaks(index) { latest = index }
    }
    if let latest { answers.insert(latest) }
    if answers.isEmpty, let quiet = items.lastIndex(where: { prose($0) != nil }) { answers.insert(quiet) }
    for answer in answers.sorted(by: >) {
      var at = answer
      while let piece = splitFrom[at] {
        answers.insert(piece)
        at = piece
      }
    }
    return answers
  }

  /// What was said before this stays an answer.
  private static func endsAnswer(_ item: TranscriptItem) -> Bool {
    if case .message(let message) = item.body { return message.role == "user" && message.agentSenders == nil }
    return item.notice?.look == .replyBoundary || ["hook-sent-back", "goal-check"].contains(item.notice?.presentation ?? "")
  }

  /// A step's rows: a file each for an edit that landed, the list for a plan, else the step itself.
  private static func steps(_ item: TranscriptItem) -> [ChatLine] {
    if let files = ChatEditCache.files(item) { return files.indices.map { .edit(id: item.id, file: $0) } }
    if let call = item.step, ChatTasks(call) != nil { return [.tasks(id: item.id)] }
    return [.call(id: item.id)]
  }

  /// The agent's words, when the item is prose.
  /// The raster file a successful read names (absolute path), else the images a call returned.
  static func viewedImagePaths(_ calls: [TranscriptItem.ToolCall]) -> [String] {
    var seen = Set<String>()
    var paths: [String] = []
    for call in calls {
      if let path = imageReadPath(call) {
        if call.state != "failed", call.state != "running", seen.insert(path).inserted { paths.append(path) }
      } else {
        for stored in call.outputImagePaths where seen.insert(stored).inserted { paths.append(stored) }
      }
    }
    return paths
  }

  static func isRaster(_ path: String) -> Bool {
    ["png", "jpg", "jpeg", "gif", "webp", "bmp", "heic", "tiff"].contains((path as NSString).pathExtension.lowercased())
  }

  static func imageReadPath(_ call: TranscriptItem.ToolCall) -> String? {
    guard ToolCategory.of(call) == .read, call.input["command"] == nil,
      let path = ["file_path", "path"].lazy.compactMap({ call.input[$0]?.stringValue }).first, path.hasPrefix("/"),
      isRaster(path)
    else { return nil }
    return path
  }

  /// The copy the latest read of an image file returned (native-chat-tool-viewed-images.ts).
  static func savedCopy(of path: String, in items: [TranscriptItem]) -> String? {
    for call in items.reversed().lazy.compactMap(\.step) where call.state != "failed" && call.state != "running" && imageReadPath(call) == path {
      // Rows from before the field hold it among the images the call returned.
      let saved = (call.readImagePaths.isEmpty ? call.outputImagePaths : call.readImagePaths).first { !$0.isEmpty && $0 != path }
      if let saved { return saved }
    }
    return nil
  }

  /// Pictures an agent put in its message, which aren't a record of work.
  private static func pictures(_ item: TranscriptItem) -> [String]? {
    guard case .message(let message) = item.body, message.role == "assistant", !message.isImageOperation, !message.imagePaths.isEmpty
    else { return nil }
    return message.imagePaths
  }

  static func prose(_ item: TranscriptItem) -> String? {
    guard case .message(let message) = item.body, message.role == "assistant",
      message.agentSenders == nil, !message.isImageOperation, !message.text.isEmpty else { return nil }
    return message.text
  }

  static func isWaiting(_ item: TranscriptItem) -> Bool {
    switch item.body {
    case .approval(let prompt), .question(let prompt): prompt.isPending
    case .toolCall(let call): call.isAwaitingAnswer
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
    guard item.card == nil, let notice = item.notice, !isDivider(item) else { return false }
    if notice.orcaStop != nil || notice.look == .usageLimit { return true }
    return notice.failure != nil && notice.failure?.kind != "providerRetrying" && (notice.tone == .error || notice.failure?.isSetup == true)
  }

  /// Rows that draw nothing are dropped before grouping, so they never split a run.
  private static func draws(_ item: TranscriptItem) -> Bool {
    if let card = item.card { return card != .hidden }
    return switch item.body {
    case .message(let message):
      !message.subagents.isEmpty || !message.backgroundRuns.isEmpty || message.agentSenders != nil || !message.text.isEmpty || !message.imagePaths.isEmpty
    case .other: false
    case .status(let text, _):
      // The live line already said a retry the host marks so.
      !(item.isProviderRetry && item.agentId == nil && item.notice?.liveRetryShown == true) && (!text.isEmpty || item.notice?.failure != nil)
    default: true
    }
  }
}

/// What an edit changed, worked out once: comparing two texts on every streamed word would hold the list up.
enum ChatEditCache {
  nonisolated(unsafe) private static var known: [String: (call: TranscriptItem.ToolCall, files: [ChatEdit.File]?)] = [:]
  private static let lock = NSLock()

  static func files(_ item: TranscriptItem) -> [ChatEdit.File]? {
    guard let call = item.step, call.category == .fileChange || call.category == .command else { return nil }
    return lock.withLock {
      if let hit = known[item.id], hit.call == call { return hit.files }
      if known.count > 600 { known.removeAll() }
      let files = ChatEdit.files(of: call)
      known[item.id] = (call, files)
      return files
    }
  }
}

extension TranscriptItem {
  /// The step of work an item is: a call, or a file change the host recorded.
  var step: ToolCall? {
    switch body {
    case .toolCall(let call): call
    case .diff(let diff): diff.call
    default: nil
    }
  }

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

/// The day and time a message was written, as its menu's title says it.
extension MessageClock {
  /// For a narrow column: today's time, else only the day.
  static func short(_ milliseconds: Double) -> String {
    let date = Date(timeIntervalSince1970: milliseconds / 1000)
    if Calendar.current.isDateInToday(date) { return time(milliseconds) }
    if Calendar.current.isDateInYesterday(date) {
      let words = DateFormatter()
      words.dateStyle = .medium
      words.timeStyle = .none
      words.doesRelativeDateFormatting = true
      return words.string(from: date)
    }
    return Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
      ? date.formatted(.dateTime.month(.abbreviated).day()) : date.formatted(.dateTime.year().month(.abbreviated).day())
  }

  static func full(_ milliseconds: Double) -> String {
    let date = Date(timeIntervalSince1970: milliseconds / 1000)
    let clock = time(milliseconds)
    if Calendar.current.isDateInToday(date) {
      return String(format: String(localized: "chat.messageTime.today", defaultValue: "Today %1$@"), clock)
    }
    if Calendar.current.isDateInYesterday(date) {
      return String(format: String(localized: "chat.messageTime.yesterday", defaultValue: "Yesterday %1$@"), clock)
    }
    let thisYear = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
    return thisYear
      ? date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
      : date.formatted(.dateTime.year().month(.abbreviated).day().hour().minute())
  }
}

/// What can be done with one message (MobileNativeChatMessageActionsSheet.tsx).
enum MessageMenu {
  /// `more` goes between Copy and Select Text; `after` ends the menu.
  static func make(text: String, at time: Double?, own: Bool, more: [UIMenuElement] = [], after: [UIMenuElement] = [], from view: UIView) -> UIMenu {
    var children: [UIMenuElement] = []
    if !text.isEmpty {
      children.append(
        UIAction(
          title: own
            ? String(localized: "common.copy", defaultValue: "Copy")
            : String(localized: "chat.messageActionsSheet.copyMessage", defaultValue: "Copy message"),
          image: UIImage(systemName: "doc.on.doc")
        ) { _ in ChatClipboard.copy(text) })
    }
    children += more
    if !text.isEmpty {
      children.append(
        UIAction(
          title: String(localized: "chat.messageActionsSheet.selectText", defaultValue: "Select text"),
          image: UIImage(systemName: "character.cursor.ibeam")
        ) { [weak view] _ in
          guard let owner = view?.owningViewController else { return }
          owner.present(SelectTextController(text: text).inSheet(), animated: true)
        })
    }
    return UIMenu(title: time.map(MessageClock.full) ?? "", children: children + after)
  }
}

private extension UIView {
  var owningViewController: UIViewController? {
    sequence(first: next, next: { $0?.next }).lazy.compactMap { $0 as? UIViewController }.first
  }
}

/// A whole message as plain text, to pick words from.
final class SelectTextController: UIViewController {
  private let text: String

  init(text: String, title: String = String(localized: "chat.messageActionsSheet.selectText", defaultValue: "Select text")) {
    self.text = text
    super.init(nibName: nil, bundle: nil)
    self.title = title
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func inSheet() -> UIViewController { UINavigationController(rootViewController: self) }

  override func loadView() {
    let field = UITextView()
    field.isEditable = false
    field.alwaysBounceVertical = true
    field.backgroundColor = Palette.bgBase
    field.textContainerInset = .init(top: Spacing.md, left: Spacing.lg - 5, bottom: Spacing.lg, right: Spacing.lg - 5)
    field.attributedText = NSAttributedString(string: text, attributes: ChatProse.bodyAttributes(color: Palette.textPrimary, scale: 1))
    view = field
  }
}

/// Copy and More under an answer that has ended.
final class MessageMetaView: UIStackView {
  var onCopy: (() -> Void)?
  /// Built as it opens, so what it offers is current.
  var menu: (() -> UIMenu)?
  private var copyButton: UIButton!

  init() {
    super.init(frame: .zero)
    axis = .horizontal
    alignment = .center
    translatesAutoresizingMaskIntoConstraints = false
    copyButton = button(.copy, String(localized: "common.copy", defaultValue: "Copy"))
    copyButton.addAction(UIAction { [weak self] _ in self?.copied() }, for: .primaryActionTriggered)
    let more = button(.ellipsis, String(localized: "chat.message.moreActions", defaultValue: "More actions"))
    more.showsMenuAsPrimaryAction = true
    more.menu = UIMenu(children: [
      UIDeferredMenuElement.uncached { [weak self] done in done(self?.menu.map { [$0().inlined] } ?? []) }
    ])
    for view in [copyButton, more, UIView()] as [UIView] { addArrangedSubview(view) }
  }

  required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func button(_ icon: Lucide, _ label: String) -> UIButton {
    let button = UIButton(configuration: .plain())
    button.configuration?.image = icon.image(size: 16, strokeWidth: 2)
    button.configuration?.baseForegroundColor = Palette.textMuted
    button.configuration?.contentInsets = .init(top: 6, leading: 5, bottom: 6, trailing: 5)
    button.accessibilityLabel = label
    return button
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

private extension UIMenu {
  /// Shown in place inside another menu, its title kept as a heading.
  var inlined: UIMenu { UIMenu(title: title, options: .displayInline, children: children) }
}

/// The user's message: a bubble on the right. Holding it offers what can be done with it.
final class UserMessageView: UIView {
  /// What reads beside the words: who sent it, how, and what came of it.
  struct Marks: Equatable {
    /// "Sam Lee · Sam's MacBook Pro", "Sam Lee via Slack".
    var sender: String?
    var link: URL?
    /// The sender line in full, for VoiceOver.
    var spokenSender: String?
    /// "2 earlier messages in the thread", which opens what people without access wrote.
    var earlier: String?
    var isGoal = false
    /// Under the bubble: "Not answered", "Message not sent".
    var note: String?
    var noteIcon: Lucide?
    var isProblem = false
    /// Slack didn't take it: the line under it opens what can be done.
    var unposted: SlackMirror.Post?
  }

  /// A long message shows its first lines (native-chat-user-message-fold.ts).
  static let foldedLines = 8

  private let bubble = UIView()
  private let text = TextLabel(size: ChatProse.bodySize, lines: 0)
  private let quoted = ChatQuoteBlock()
  private let images = ChatImageStack()
  private let files = UIStackView()
  private var shownFiles: [String] = []
  private let sender = UIButton(configuration: .plain())
  private let earlier = UIButton(configuration: .plain())
  private let fold = UIButton(configuration: .plain())
  private let goalMark = UIStackView()
  private let notice = TextLabel(size: Typography.metaSize + 1, color: Palette.statusRed, alignment: .right, lines: 0)
  private let noticeIcon = LucideView(.clock, size: 13, strokeWidth: 2, color: Palette.textMuted)
  private lazy var noticeRow = UIStackView(arrangedSubviews: [noticeIcon, notice])
  private var raw = ""
  private var readsApart = false
  private var whole: ChatSessionModel.WholeState?
  private var time: Double?
  private var link: URL?
  /// Opens the message's image at that index in the viewer.
  var onOpenImage: ((Int) -> Void)? {
    didSet { images.onOpen = onOpenImage }
  }
  var onFold: (() -> Void)?
  var onEarlier: (() -> Void)?
  var onOpenURL: ((URL) -> Void)?
  /// An attached file's path.
  var onOpenFile: ((String) -> Void)?
  /// What pressing the line under the bubble offers.
  var noticeActions: (() -> UIMenu?)?
  private let noticeMenu = UIButton()
  /// What the menu offers besides copying: between Copy and Select text.
  var moreActions: (() -> [UIMenuElement])?

  init() {
    super.init(frame: .zero)
    bubble.translatesAutoresizingMaskIntoConstraints = false
    bubble.backgroundColor = Palette.chatUserSurface
    bubble.layer.cornerRadius = Radius.surface
    bubble.layer.borderWidth = 1
    files.axis = .vertical
    files.alignment = .leading
    files.spacing = Spacing.xs
    // Empty until a message names some: shown, it would take a gap's height from the words.
    files.isHidden = true
    let column = UIStackView(arrangedSubviews: [quoted, text, files, images])
    column.axis = .vertical
    column.alignment = .leading
    column.spacing = Spacing.sm
    column.translatesAutoresizingMaskIntoConstraints = false
    bubble.addSubview(column)
    for button in [sender, earlier, fold] {
      button.configuration?.contentInsets = .init(top: 4, leading: 0, bottom: 4, trailing: 0)
      button.configuration?.baseForegroundColor = Palette.textMuted
      button.configuration?.titleTextAttributesTransformer = .init { incoming in
        var outgoing = incoming
        outgoing.font = .systemFont(ofSize: Typography.metaSize + 1)
        return outgoing
      }
    }
    sender.configuration?.titleLineBreakMode = .byTruncatingTail
    sender.addAction(UIAction { [weak self] _ in self?.link.map { self?.onOpenURL?($0) } }, for: .primaryActionTriggered)
    earlier.configuration?.image = Lucide.chevronRight.image(size: 13, strokeWidth: 2)
    earlier.configuration?.imagePlacement = .trailing
    earlier.configuration?.imagePadding = 4
    earlier.addAction(UIAction { [weak self] _ in self?.onEarlier?() }, for: .primaryActionTriggered)
    fold.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      if readsApart, ![.available, .loading, .failed].contains(whole) { read() } else { onFold?() }
    }, for: .primaryActionTriggered)
    goalMark.spacing = Spacing.xs
    goalMark.alignment = .center
    goalMark.addArrangedSubview(LucideView(.target, size: 13, strokeWidth: 2, color: Palette.textMuted))
    goalMark.addArrangedSubview(
      TextLabel(
        String(localized: "components.native-chat.goal.sentAsGoal", defaultValue: "Sent as goal"), size: Typography.metaSize + 1,
        color: Palette.textMuted))
    noticeRow.spacing = Spacing.xs
    noticeRow.alignment = .center
    let stack = UIStackView(arrangedSubviews: [sender, earlier, bubble, fold, goalMark, noticeRow])
    stack.axis = .vertical
    stack.alignment = .trailing
    stack.spacing = Spacing.xs
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.sm),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.sm),
      bubble.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, multiplier: 0.88),
      // The 1 pt border takes room inside the box, as it does in React Native's layout.
      column.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: Spacing.md + 1),
      column.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -Spacing.md - 1),
      column.topAnchor.constraint(equalTo: bubble.topAnchor, constant: Spacing.sm + 1),
      column.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -Spacing.sm - 1),
    ])
    noticeMenu.translatesAutoresizingMaskIntoConstraints = false
    noticeMenu.showsMenuAsPrimaryAction = true
    noticeMenu.menu = UIMenu(children: [
      UIDeferredMenuElement.uncached { [weak self] done in done(self?.noticeActions?().map { [$0.inlined] } ?? []) }
    ])
    addSubview(noticeMenu)
    NSLayoutConstraint.activate([
      noticeMenu.leadingAnchor.constraint(equalTo: noticeRow.leadingAnchor, constant: -Spacing.sm),
      noticeMenu.trailingAnchor.constraint(equalTo: noticeRow.trailingAnchor, constant: Spacing.sm),
      noticeMenu.topAnchor.constraint(equalTo: noticeRow.topAnchor, constant: -Spacing.md),
      noticeMenu.bottomAnchor.constraint(equalTo: noticeRow.bottomAnchor, constant: Spacing.md),
    ])
    bubble.addInteraction(UIContextMenuInteraction(delegate: self))
    updateColors()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Too long to draw in the chat at all, which it would hold up: its first lines show, and the rest is read on a page of its own.
  static func readsApart(_ value: String) -> Bool { value.utf8.count > 12_000 }

  /// Whether a message runs past the lines a folded one shows, at a row's width.
  static func folds(_ value: String, width: CGFloat, scale: CGFloat = 1) -> Bool {
    guard value.utf16.count > 120 || value.contains("\n") else { return false }
    let room = (width - Spacing.lg * 2) * 0.88 - (Spacing.md + 1) * 2
    let attributes = ChatProse.bodyAttributes(color: .label, scale: scale)
    // Past what eight lines can hold the exact height no longer matters.
    let sample = NSAttributedString(string: String(value.prefix(4000)), attributes: attributes)
    let line = NSAttributedString(string: "A", attributes: attributes).size().height
    let height = sample.boundingRect(with: CGSize(width: room, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin, context: nil).height
    return height > line * (CGFloat(foldedLines) + 0.5)
  }

  /// `width` lets a long message fold; without it the whole message shows. `files` names attachments still on this
  /// phone; `drawn` are the paths its pictures already show.
  func show(
    text value: String, images sources: [ImageViewerController.Source] = [], files names: [String] = [], drawn: [String] = [], at time: Double?, sending: Bool,
    notice problem: String? = nil, sendingStatus: String? = nil, scale: CGFloat = 1, marks: Marks = Marks(), width: CGFloat? = nil,
    open: Bool = false, whole: ChatSessionModel.WholeState? = nil
  ) {
    let note = problem ?? sendingStatus ?? marks.note
    self.whole = whole
    notice.text = note
    notice.textColor = problem != nil || marks.isProblem ? Palette.statusRed : Palette.textMuted
    noticeIcon.isHidden = marks.noteIcon == nil || problem != nil
    if let icon = marks.noteIcon { noticeIcon.icon = icon }
    noticeIcon.color = marks.isProblem ? Palette.statusRed : Palette.textMuted
    noticeMenu.isHidden = marks.unposted == nil || problem != nil
    noticeMenu.accessibilityLabel = note
    noticeRow.isHidden = note == nil
    goalMark.isHidden = !marks.isGoal
    sender.isHidden = marks.sender == nil
    sender.configuration?.title = marks.sender
    sender.accessibilityLabel = marks.spokenSender ?? marks.sender
    earlier.isHidden = marks.earlier == nil
    earlier.configuration?.title = marks.earlier
    sender.isUserInteractionEnabled = marks.link != nil
    link = marks.link
    raw = value
    self.time = time
    // A quote it opens with draws as its own block over the words.
    let apart = Self.readsApart(value)
    readsApart = apart
    let parts = ChatQuote.split(apart ? String(value.prefix(1500)) : value)
    quoted.show(parts.quote)
    var attached = ChatAttachmentReferences(parts.body)
    // Files it attaches stand at either end.
    if apart {
      for path in ChatAttachmentReferences(String(value.suffix(1500))).paths where !attached.paths.contains(path) { attached.paths.append(path) }
    }
    let body = attached.text
    show(files: names.isEmpty ? attached.paths.filter { !drawn.contains($0) } : names, opens: names.isEmpty)
    let base = ChatProse.bodyAttributes(color: Palette.chatForegroundStrong, scale: scale)
    text.styledText = ChatMarkdown.linkingPaths(ChatMarkdown.inline(body, color: Palette.chatForegroundStrong, base: base))
    text.isHidden = body.isEmpty
    let long = apart || width.map { Self.folds(body, width: $0, scale: scale) } ?? false
    text.numberOfLines = apart || long && !open ? Self.foldedLines : 0
    fold.isHidden = !long && whole != .available && whole != .loading && whole != .failed
    fold.isEnabled = whole != .loading
    fold.configuration?.title =
      whole == .failed
      ? String(localized: "chat.nativeChatUserMessageFold.loadFailed", defaultValue: "Retry full message")
      : apart && whole != .available
        ? String(
          format: String(localized: "orcaios.chat.readLong", defaultValue: "Show full message (%1$@ characters)"), value.utf16.count.formatted())
      : open && whole != .available
        ? String(localized: "chat.nativeChatUserMessageFold.showLess", defaultValue: "Show less")
        : String(localized: "chat.nativeChatUserMessageFold.showFullMessage", defaultValue: "Show full message")
    images.show(sources)
    // One that didn't go keeps its full colour: it is waiting on the person, not on the host.
    bubble.alpha = sending && problem == nil ? 0.6 : 1
  }

  private func read() {
    if let owner = owningViewController { Self.read(raw, from: owner) }
  }

  static func read(_ text: String, from page: UIViewController) {
    page.present(
      SelectTextController(text: text, title: String(localized: "orcaios.chat.longMessage", defaultValue: "Full message")).inSheet(), animated: true)
  }

  /// The files it attaches, by name; one still uploading has nothing to open yet.
  private func show(files paths: [String], opens: Bool) {
    guard paths != shownFiles else { return }
    shownFiles = paths
    files.isHidden = paths.isEmpty
    files.arrangedSubviews.forEach { $0.removeFromSuperview() }
    for path in paths {
      var configuration = UIButton.Configuration.plain()
      configuration.contentInsets = .init(top: 4, leading: 0, bottom: 4, trailing: 0)
      configuration.image = Lucide.fileText.image(size: 15, strokeWidth: 2)
      configuration.imagePadding = 6
      configuration.baseForegroundColor = Palette.textSecondary
      configuration.titleLineBreakMode = .byTruncatingMiddle
      let name =
        ChatAttachmentReferences.name(path)
        ?? String(localized: "chat.textAttachmentPreview.pastedText", defaultValue: "Pasted text")
      configuration.attributedTitle = AttributedString(
        name, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 14, weight: .medium)]))
      let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.onOpenFile?(path) })
      button.isUserInteractionEnabled = opens
      files.addArrangedSubview(button)
    }
  }

  override func traitCollectionDidChange(_ previous: UITraitCollection?) {
    super.traitCollectionDidChange(previous)
    updateColors()
  }

  private func updateColors() {
    bubble.layer.borderColor = Palette.chatUserBorder.resolvedColor(with: traitCollection).cgColor
  }
}

extension UserMessageView: UIContextMenuInteractionDelegate {
  func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint)
    -> UIContextMenuConfiguration?
  {
    UIContextMenuConfiguration(actionProvider: { [weak self] _ in
      guard let self else { return nil }
      return MessageMenu.make(text: self.raw, at: self.time, own: true, more: self.moreActions?() ?? [], from: self)
    })
  }

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, highlightPreviewForItemWithIdentifier identifier: any NSCopying
  ) -> UITargetedPreview? {
    let parameters = UIPreviewParameters()
    parameters.visiblePath = UIBezierPath(roundedRect: bubble.bounds, cornerRadius: Radius.surface)
    return UITargetedPreview(view: bubble, parameters: parameters)
  }
}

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
  private let failure = TextLabel(size: Typography.bodySize, color: Palette.statusRed)
  private let chevron = LucideView(.chevronRight, size: 14, strokeWidth: 2, color: Palette.textSecondary)

  init() {
    super.init(frame: .zero)
    let line = Hairline()
    for view in [label, failure, chevron, line] as [UIView] { addSubview(view) }
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      label.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.md),
      failure.leadingAnchor.constraint(equalTo: label.trailingAnchor),
      failure.firstBaselineAnchor.constraint(equalTo: label.firstBaselineAnchor),
      chevron.leadingAnchor.constraint(equalTo: failure.trailingAnchor, constant: Spacing.sm),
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
    failure.text = work.failed.map { " · " + $0 }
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
      icon.icon = call.category.icon
      label.text = ToolStepWords.sentence(call.line)
    case .message(let message) where message.role == "reasoning":
      icon.icon = .brain
      label.text = BotMention.plain(message.text)
    case .message(let message):
      icon.icon = .messageSquareText
      label.text = BotMention.plain(message.text)
    case .diff(let diff):
      icon.icon = .filePen
      label.text = diff.path
    default:
      icon.icon = .circleDot
      label.text = ""
    }
  }
}

/// The agent's answer, rendered by MarkdownView, then its time, Copy, Fork and Scroll-to-top.
final class AnswerView: UIView {
  private let body = AnswerBodyView()
  private let meta = MessageMetaView()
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

  var services: AnswerServices? {
    get { body.services }
    set { body.services = newValue }
  }

  /// Selected words, sent to the composer as a quote.
  var onQuote: ((String) -> Void)? {
    didSet { body.onQuote = onQuote }
  }
  /// What More offers besides copying, such as forking.
  var moreActions: (() -> [UIMenuElement])?
  /// Reads the rest of a message the host shortened.
  var onWhole: (() -> Void)?
  /// The streamed text grew a line: the row should re-measure.
  var onHeightChange: (() -> Void)? {
    didSet { body.onHeightChange = onHeightChange }
  }

  private let wholeButton = UIButton(configuration: .plain())
  private var time: Double?

  init() {
    super.init(frame: .zero)
    body.translatesAutoresizingMaskIntoConstraints = false
    addSubview(body)
    addSubview(meta)
    wholeButton.configuration?.contentInsets = .init(top: 4, leading: 0, bottom: 4, trailing: 0)
    wholeButton.configuration?.baseForegroundColor = Palette.textMuted
    wholeButton.addAction(UIAction { [weak self] _ in self?.onWhole?() }, for: .primaryActionTriggered)
    wholeButton.isHidden = true
    meta.insertArrangedSubview(wholeButton, at: 0)
    meta.setCustomSpacing(Spacing.sm, after: wholeButton)
    meta.onCopy = { [weak self] in ChatClipboard.copy(AnswerSegment.plain(self?.raw ?? "")) }
    meta.menu = { [weak self] in
      guard let self else { return UIMenu() }
      return MessageMenu.make(text: AnswerSegment.plain(self.raw), at: self.time, own: false, after: self.moreActions?() ?? [], from: self)
    }
    NSLayoutConstraint.activate([
      body.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.sm),
      body.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      body.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      meta.topAnchor.constraint(equalTo: body.bottomAnchor, constant: 2),
      meta.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg - 5),
      meta.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      metaAtBottom,
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// `width` is the row's: the text wraps inside its margins, measured before the row is laid out.
  func show(markdown: String, id: String, at time: Double?, streaming: Bool, width: CGFloat, scale: CGFloat = 1,
    whole: ChatSessionModel.WholeState? = nil
  ) {
    raw = markdown
    body.setWidth(width - Spacing.lg * 2)
    body.show(markdown, streaming: streaming, identity: id, scale: scale)
    self.time = time
    meta.isHidden = streaming
    wholeButton.isHidden = whole == nil
    wholeButton.isEnabled = whole == .available || whole == .failed
    wholeButton.configuration?.title =
      switch whole {
      case .failed: String(localized: "session.nativeChatFullContent.loadMessageFailed", defaultValue: "Retry full message")
      case .partial: String(localized: "session.nativeChatFullContent.partialMessage", defaultValue: "Showing part of this message.")
      default: String(localized: "session.nativeChatFullContent.showFullMessage", defaultValue: "Show full message")
      }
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

enum ChatClipboard {
  /// Copy writes plain text and Markdown, so pasting back into the composer keeps formatting.
  static func copy(_ markdown: String) {
    UIPasteboard.general.items = [["public.utf8-plain-text": markdown, "net.daringfireball.markdown": Data(markdown.utf8)]]
  }
}
