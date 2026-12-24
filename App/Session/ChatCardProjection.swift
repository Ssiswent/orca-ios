import OrcaCore

/// What one `.card` line draws.
enum ChatCardRow: Equatable {
  case item(String)
  /// A turn's item notes, joined into its first.
  case notes([String])
  /// Updates of a bot's chat that came together, as the lines they would have been.
  case updates([ChatLine], source: String?)
  /// What a turn changed, under its last words.
  case effects([String])
  /// A new bot's first turn, until it says something.
  case firstScreen(String)
}

/// What the chat around the cards knows.
struct ChatCardScope: Equatable {
  var isBotChat = false
  /// Mail an answered request's card says instead.
  var answeredMail: Set<String> = []
  /// Dispatches of workers that wait on the person, whose rows stay in sight.
  var attention: Set<String> = []
  /// When each worker's receipt was asked for: the row it sits under stays out of a group.
  var receipts: [Double] = []
}

extension ChatProjection {
  /// A row the person's side starts a turn with.
  private func startsTurn(_ line: ChatLine) -> Bool {
    switch line {
    case .user, .pending, .notice, .older: true
    case .card(let key): if case .automationRun? = items[key]?.card { true } else { false }
    default: false
    }
  }

  private func card(_ line: ChatLine) -> ChatCard? {
    guard case .card(let key) = line else { return nil }
    return items[key]?.card
  }

  /// A note that a worker was linked to an item joins that worker's Started row ("Started X for item") in its own turn
  /// or right beside it (bot-item-note-runs.ts), and notes nobody needs go. Matched by dispatch, never by name.
  mutating func joinLinks() {
    func unkept(_ line: ChatLine) -> BotItemNote? {
      if case .itemNote(let note)? = card(line), !note.isKept { note } else { nil }
    }
    guard lines.contains(where: { unkept($0) != nil }) else { return }
    var starts: [String: [Int]] = [:]
    var turns: [Int] = []
    for (index, line) in lines.enumerated() {
      turns.append((turns.last ?? 0) + (startsTurn(line) ? 1 : 0))
      if case .agentStarted(let id) = line, let dispatch = items[id]?.mail?.dispatchId { starts[dispatch, default: []].append(index) }
    }
    for (index, line) in lines.enumerated() {
      guard let note = unkept(line), let dispatches = note.linkedDispatches else { continue }
      let rows = dispatches.map { dispatch in
        starts[dispatch]?.first { start in
          turns[start] == turns[index] || lines[(min(start, index) + 1)..<max(start, index)].allSatisfy { unkept($0) != nil }
        }
      }
      guard !rows.contains(nil) else { continue }
      for (dispatch, row) in zip(dispatches, rows) {
        guard let row, case .agentStarted(let id) = lines[row] else { continue }
        for entry in note.entries where entry.refs.contains("dispatch:\(dispatch)") {
          startItems[id, default: []].removeAll { $0.uid == entry.uid }
          startItems[id, default: []].append((entry.uid, entry.title))
        }
      }
    }
    lines = lines.filter { unkept($0) == nil }
  }

  /// Drops cards another row says, joins what belongs together and folds a bot's background updates.
  mutating func arrangeCards(_ scope: ChatCardScope) {
    guard scope.isBotChat || lines.contains(where: { card($0) != nil }) else { return }
    dropRepeats(scope)
    joinNotes()
    gatherEffects()
    if scope.isBotChat {
      foldUpdates(scope)
      showFirstScreen()
    }
    for case .card(let key) in lines where cards[key] == nil { cards[key] = .item(key) }
  }

  private mutating func dropRepeats(_ scope: ChatCardScope) {
    let runs = lines.compactMap { line -> AutomationRunMessage? in
      switch card(line) {
      case .automationRun(let run): run
      case .runNotStarted(let failure): failure.run
      default: nil
      }
    }
    // A Google setup draws as one card, its newest row.
    var newest: [String: ChatLine] = [:]
    for line in lines { if case .googleSetup(let setup)? = card(line) { newest[setup.key] = line } }
    lines = lines.filter { line in
      switch card(line) {
      case .waitEnded(let automation, let ending): return !runs.contains { $0.covers(automation.id, ending) }
      case .googleSetup(let setup): return newest[setup.key] == line
      default: break
      }
      guard case .agentMail(let id) = line, let mail = items[id]?.mailIds, !mail.isEmpty else { return true }
      return !mail.allSatisfy(scope.answeredMail.contains)
    }
  }

  private mutating func joinNotes() {
    var first: [String: String] = [:]
    var joined: Set<ChatLine> = []
    for line in lines {
      if startsTurn(line) { first.removeAll() }
      guard case .card(let key) = line, case .itemNote(let note)? = items[key]?.card, note.by == .bot else { continue }
      let owner = note.ownerBotId ?? ""
      if let head = first[owner] {
        if case .notes(let ids)? = cards[head] { cards[head] = .notes(ids + [key]) }
        joined.insert(line)
      } else {
        first[owner] = key
        cards[key] = .notes([key])
      }
    }
    lines.removeAll(where: joined.contains)
  }

  /// The item notes a line stands for, as one.
  func note(_ key: String) -> BotItemNote? {
    guard case .notes(let ids)? = cards[key] else {
      if case .itemNote(let note)? = items[key]?.card { return note }
      return nil
    }
    let notes = ids.compactMap { id -> BotItemNote? in if case .itemNote(let note)? = items[id]?.card { note } else { nil } }
    return notes.first?.joined(with: Array(notes.dropFirst()))
  }

  /// Changes that read as one line beside a reply rather than rows of their own.
  private func isEffect(_ line: ChatLine) -> Bool {
    guard case .card(let key) = line else { return false }
    switch items[key]?.card {
    case .itemNote: return note(key)?.rows.allSatisfy { $0.act != .ask } ?? false
    case .automationSaved(let saved): return !saved.automation.isWait && saved.hookId == nil
    case .memoryUpdated: return true
    default: return false
    }
  }

  private mutating func gatherEffects() {
    var result: [ChatLine] = []
    var turn: [ChatLine] = []
    func settled(_ turn: [ChatLine]) -> [ChatLine] {
      guard let answer = turn.lastIndex(where: { if case .answer = $0 { true } else { false } }), case .answer(let id) = turn[answer],
        finalAnswers.contains(id)
      else { return turn }
      let rest = turn[(answer + 1)...].filter { !isEffect($0) }
      guard rest.allSatisfy({ if case .files = $0 { true } else { false } }) else { return turn }
      let effects = turn.compactMap { line -> String? in
        guard isEffect(line), case .card(let key) = line else { return nil }
        return key
      }
      guard !effects.isEmpty else { return turn }
      return turn.filter { !isEffect($0) } + [.card(key: "\(id)#effects")]
    }
    for line in lines + [] {
      if startsTurn(line) {
        result += settled(turn)
        turn = []
      }
      turn.append(line)
    }
    result += settled(turn)
    for case .card(let key) in result where key.hasSuffix("#effects") {
      let id = String(key.dropLast("#effects".count))
      cards[key] = .effects(effectKeys(before: .answer(id: id)))
    }
    lines = result
  }

  /// The effects of the turn that ends with `answer`, read before its lines were rearranged.
  private func effectKeys(before answer: ChatLine) -> [String] {
    guard let end = lines.firstIndex(of: answer) else { return [] }
    let start = lines[...end].lastIndex(where: startsTurn) ?? 0
    let stop = lines[(end + 1)...].firstIndex(where: startsTurn) ?? lines.endIndex
    return lines[start..<stop].compactMap { line in
      guard isEffect(line), case .card(let key) = line else { return nil }
      return key
    }
  }

  // MARK: A bot's background updates

  /// A gap with more sources than this folds them all into one row.
  private static let sourceRows = 3

  /// Who sent an update; nil when the line isn't one.
  private func updateSource(_ line: ChatLine) -> String? {
    switch line {
    case .agentMail(let id):
      guard case .message(let message)? = items[id]?.body else { return nil }
      return "agent:\(message.agentSenders?.first ?? id)"
    case .agentStarted(let id): return "row:\(id)"
    case .card(let key):
      switch items[key]?.card {
      case .automationRun(let run): return "automation:\(run.automation.id)"
      case .automationResult(let result): return "automation:\(result.automationId)"
      case .automationSaved(let saved): return saved.hookId == nil ? "row:\(key)" : nil
      case .waitEnded, .contextChanged, .tidyUp: return "row:\(key)"
      case .itemNote:
        guard let note = note(key), note.by == .bot, note.rows.allSatisfy({ $0.act != .ask }) else { return nil }
        return "row:\(key)"
      default: return nil
      }
    default: return nil
    }
  }

  /// Rows of workers that wait on the person; a sender nobody can place counts, so its words aren't hidden.
  private func attentionRows(_ attention: Set<String>) -> Set<String> {
    guard !attention.isEmpty else { return [] }
    var dispatches: [String: String] = [:]
    var found: Set<String> = []
    func learn(_ id: String) {
      guard let mail = items[id]?.mail, [.started, .reopened, .followedUp].contains(mail.heading), let dispatch = mail.dispatchId else { return }
      for sender in mail.senders { for identity in sender.identities { dispatches[identity] = dispatch } }
    }
    for line in lines {
      switch line {
      case .agentStarted(let id):
        learn(id)
        if let dispatch = items[id]?.mail?.dispatchId, attention.contains(dispatch) { found.insert(id) }
      case .agentMail(let id):
        (mergedMail[id] ?? []).forEach(learn)
        guard let mail = items[id]?.mail else { continue }
        let waits = mail.senders.contains { sender in
          let owner = mail.dispatchId ?? sender.dispatchId ?? sender.identities.lazy.compactMap { dispatches[$0] }.first
          return owner.map(attention.contains) ?? true
        }
        if waits { found.insert(id) }
      default: break
      }
    }
    return found
  }

  private mutating func foldUpdates(_ scope: ChatCardScope) {
    var alone = attentionRows(scope.attention)
    for asked in scope.receipts { if let row = row(before: asked).flatMap({ lines[$0].itemId }) { alone.insert(row) } }
    var result: [ChatLine] = []
    var run: [(line: ChatLine, source: String)] = []
    var groups: [String: ChatCardRow] = [:]
    func flush() {
      defer { run = [] }
      var order: [String] = []
      var bySource: [String: [ChatLine]] = [:]
      for (line, source) in run {
        if bySource[source] == nil { order.append(source) }
        bySource[source, default: []].append(line)
      }
      func group(_ members: [ChatLine], _ source: String?) -> ChatLine {
        let key = "updates:\(members[0])"
        groups[key] = .updates(members, source: source)
        return .card(key: key)
      }
      if order.count > Self.sourceRows {
        result.append(group(run.map(\.line), nil))
      } else {
        for source in order {
          let members = bySource[source] ?? []
          result += members.count > 1 ? [group(members, source)] : members
        }
      }
    }
    for line in lines {
      if let source = updateSource(line), !(line.itemId.map(alone.contains) ?? false) {
        run.append((line, source))
      } else {
        flush()
        result.append(line)
      }
    }
    flush()
    cards.merge(groups) { $1 }
    lines = result
  }

  /// Until a new bot says something, one card says how its first turn goes.
  private mutating func showFirstScreen() {
    guard let head = lines.lastIndex(where: { line in
      switch line {
      case .user, .pending: return true
      case .notice(let id):
        guard case .message(let message)? = items[id]?.body else { return false }
        return message.origin == "bot-created"
      default: return false
      }
    }), case .notice(let id) = lines[head] else { return }
    let rest = lines[(head + 1)...]
    let spoke = rest.contains { line in
      if case .answer = line { return true }
      return card(line) != nil
    }
    guard !spoke else { return }
    lines.removeSubrange((head + 1)...)
    let key = "\(id)#first"
    cards[key] = .firstScreen(id)
    // The card says what it reads as it looks around; what the provider reported stays under it.
    lines += [.card(key: key)] + rest.filter { line in
      switch line {
      case .work, .working, .run, .thoughts: false
      default: true
      }
    }
  }
}
