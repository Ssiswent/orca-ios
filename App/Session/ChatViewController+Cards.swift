import OrcaCore
import UIKit

/// A page of a bot's that a card leads to.
enum ChatBotPage: Equatable {
  case soul, memory, settings, tools, addConnector
  case connector(source: String)
}

extension ChatViewController {
  private typealias Look = ChatCardLook

  private var mine: Bot? { cards.bot(botId) }

  /// What a `.card` line draws: usually one look, several for a turn that changed several items.
  func cardLooks(_ key: String) -> [ChatCardLook] {
    switch projection.cards[key] {
    case .item(let id):
      guard let item = projection.items[id] else { return [] }
      if case .importDone(let done)? = item.card { return importedLooks(item, done) }
      return [itemLook(item)]
    case .notes: return projection.note(key).map(noteLooks) ?? []
    case .updates(let lines, let source): return [updatesLook(lines, source)]
    case .effects(let ids):
      return [Look(mark: .icon(.check), title: ids.compactMap(effectWords).joined(separator: ", "), opens: true)]
    case .firstScreen: return [firstScreenLook()]
    case nil: return []
    }
  }

  func pressCard(_ key: String, part: Int, action: String, from source: UIView) {
    switch projection.cards[key] {
    case .item(let id):
      guard let item = projection.items[id] else { return }
      if case .importDone(let done)? = item.card { return pressImported(item, done, part, action) }
      pressItem(item, action, source)
    case .notes: pressNote(key, part, action)
    case .updates(let lines, let from): openUpdates(key, lines, from)
    case .effects(let ids): openEffects(ids)
    case .firstScreen: pressFirstScreen(action)
    case nil: break
    }
  }

  // MARK: One card

  private func itemLook(_ item: TranscriptItem) -> ChatCardLook {
    switch item.card {
    case .automationRun(let run):
      return Look(
        mark: AutomationCardWords.mark(run), title: run.automation.name,
        preview: String(localized: "chat.automation.ran", defaultValue: "Ran") + " · " + AutomationCardWords.label(run), opens: true)
    case .runNotStarted(let failure):
      let sent = isSentAgain(failure.run)
      var look = Look(
        mark: .icon(.circleAlert), tone: .red, title: failure.run.automation.name,
        warning: [AutomationCardWords.couldNotStart, sent ? Self.sentAgain : nil].compactMap { $0 }.joined(separator: " · "), opens: true)
      if canSendAgain(failure.run), !sent {
        look.buttons = [.init(id: "again", title: Self.sendAgain, busy: cards.isBusy(item.id, "again"))]
      }
      look.problem = cards.problems[item.id]
      return look
    case .automationResult(let note):
      guard note.finished else {
        let kind = note.trigger == "event"
          ? String(localized: "orcaios.card.event", defaultValue: "Event") : String(localized: "orcaios.card.scheduled", defaultValue: "Scheduled")
        return Look(
          mark: .icon(.circleAlert), tone: .amber, title: note.automationName, preview: kind, warning: Self.couldNotFinish, warningIsAmber: true,
          opens: true)
      }
      return Look(
        mark: .icon(note.trigger == "event" ? .zap : .clock), title: note.automationName,
        preview: note.firstLine ?? String(localized: "components.native-chat.botRuns.finished", defaultValue: "Finished"), opens: true)
    case .automationSaved(let saved):
      if let hook = saved.hookId { return webhookSetupLook(item.id, hook, saved.automation) }
      return savedLook(saved.automation, isNew: saved.isNew, ending: nil)
    case .waitEnded(let automation, let ending): return savedLook(automation, isNew: false, ending: ending)
    case .request(let request): return requestLook(request, at: item.observedAt)
    case .sentRequest(let request): return Look(mark: .icon(.send), title: Self.heading(request), preview: request.subject, opens: true)
    case .memoryUpdated(let update):
      return Look(mark: .icon(.brain), title: BotMemoryWords.title, preview: BotMemoryWords.summary(update), opens: true)
    case .contextChanged(_, let changed): return Look(mark: .icon(.notebook), title: BotMemoryWords.changed(changed))
    case .tidyUp(_, let changes):
      return Look(
        mark: .icon(.brain), title: String(localized: "chat.tidyUp.tidiedMemory", defaultValue: "Tidied memory"),
        preview: String(localized: "chat.tidyUp.changes", defaultValue: "\(changes) changes"))
    case .lookAroundOff(let id, let count):
      var look = Look(
        mark: .icon(.eyeOff), isCard: true, title: String(localized: "chat.lookAroundOff.title", defaultValue: "Look around is off"),
        text: String(localized: "chat.lookAroundOff.meta", defaultValue: "The last \(count) looks failed"))
      look.buttons = settingsButton(id)
      return look
    case .tidyUpOff(let id, let count, let error):
      var look = Look(
        mark: .icon(.brain), isCard: true, title: String(localized: "chat.tidyUpOff.title", defaultValue: "Tidy-up is off"),
        text: String(localized: "chat.tidyUpOff.meta", defaultValue: "The last \(count) tidy-ups failed"), opens: !error.isEmpty)
      look.buttons = settingsButton(id)
      return look
    case .createOffer(let offer): return offerLook(item, offer)
    case .connectorOffer(let offer): return connectorLook(item, offer)
    case .importPlan(let plan): return importLook(item, plan)
    case .toolAdded(let added): return toolLook(item.id, added)
    case .googleSetup(let setup): return googleLook(item, setup)
    case .composioSetup(let setup): return composioLook(item, setup)
    case .unknownSetup(let composio): return finishOnComputer(composio: composio)
    case .ciResult(let event):
      let lead = event.failed
        ? String(localized: "chat.ciResultLine.failingLead", defaultValue: "CI failing on")
        : String(localized: "chat.ciResultLine.greenLead", defaultValue: "CI green on")
      return Look(
        mark: .icon(.gitPullRequest), tone: event.failed ? .red : .green, title: "\(lead) \(event.repo)#\(event.number)",
        preview: String(localized: "chat.ciResultLine.at", defaultValue: "at") + " " + event.shortSha, opens: true)
    case .goalEvent(let event):
      return Look(
        mark: .icon(.goal), tone: event.kind == .complete ? .green : .muted,
        title: "\(PiGoalWords.goal) · \(PiGoalWords.status(event.kind))",
        preview: event.objective.map(AgentMail.firstLine) ?? event.usage.map(PiGoalWords.usage), opens: event.objective != nil || event.usage != nil)
    case .browserDone(let title): return Look(mark: .icon(.globe), title: title)
    case .importDone, .itemNote, .hidden, nil: return hostSentence(item)
    }
  }

  /// The host's own words for a card this phone can't act on.
  func hostSentence(_ item: TranscriptItem) -> ChatCardLook { Look(mark: .icon(.info), title: Self.hostText(item), opens: true) }

  static func hostText(_ item: TranscriptItem) -> String {
    switch item.body {
    case .status(let text, _): text
    case .message(let message): message.text
    default: item.notice?.text ?? ""
    }
  }

  func finishOnComputer(composio: Bool) -> ChatCardLook {
    Look(
      mark: composio ? .icon(.plug) : .icon(.globe),
      title: composio
        ? String(localized: "chat.botCards.composio.fallbackTitle", defaultValue: "Composio setup")
        : String(localized: "chat.botCards.google.fallbackTitle", defaultValue: "Google setup"),
      preview: String(localized: "chat.botCards.finishOnComputer", defaultValue: "Finish it in Orca on your computer"), opens: true)
  }

  private func settingsButton(_ id: String) -> [ChatCardLook.Button] {
    guard onOpenBotPage != nil, cards.bot(id) != nil else { return [] }
    return [.init(id: "settings", title: String(localized: "chat.botNotice.settings", defaultValue: "Settings"))]
  }

  private func pressItem(_ item: TranscriptItem, _ action: String, _ source: UIView) {
    switch item.card {
    case .automationRun(let run): openRun(item, run, failure: nil)
    case .runNotStarted(let failure):
      if action == "again" { sendAgain(item.id, failure.run) } else { openRun(item, failure.run, failure: failure) }
    case .automationResult(let note): openResult(note)
    case .automationSaved(let saved):
      if let hook = saved.hookId { pressWebhook(item.id, hook, action, name: saved.automation.name) } else { openSaved(saved.automation, ending: nil) }
    case .waitEnded(let automation, let ending): openSaved(automation, ending: ending)
    case .request(let request): openRequest(request, at: item.observedAt)
    case .sentRequest(let request):
      openSheet(Self.heading(request), at: item.observedAt) { [.init([.text(request.subject)])] }
    case .memoryUpdated(let update): openMemory([update], title: BotMemoryWords.title)
    case .lookAroundOff(let id, _): onOpenBotPage?(id, .settings)
    case .tidyUpOff(let id, _, let error):
      if action == "settings" {
        onOpenBotPage?(id, .settings)
      } else {
        openSheet(String(localized: "chat.tidyUpOff.title", defaultValue: "Tidy-up is off"), at: item.observedAt) { [.init([.text(error)])] }
      }
    case .createOffer(let offer): pressOffer(item, offer, action, source)
    case .connectorOffer(let offer): pressConnector(item, offer, action)
    case .importPlan(let plan): pressImport(item, plan, action)
    case .toolAdded(let added): pressTool(item.id, added, action, source)
    case .googleSetup(let setup): pressGoogle(item, setup, action, source)
    case .composioSetup(let setup): pressComposio(item, setup, action, source)
    case .ciResult(let event): openCIResult(event, at: item.observedAt)
    case .goalEvent(let event):
      openSheet("\(PiGoalWords.goal) · \(PiGoalWords.status(event.kind))", subtitle: event.usage.map(PiGoalWords.usage), at: item.observedAt) {
        [.init(event.objective.map { [.text($0)] } ?? [.text(PiGoalWords.status(event.kind))])]
      }
    case .unknownSetup(let composio): openSheet(finishOnComputer(composio: composio).title, at: item.observedAt) { [.init([.text(Self.hostText(item))])] }
    default:
      let text = Self.hostText(item)
      openSheet(String(localized: "common.details", defaultValue: "Details"), at: item.observedAt) { [.init([.text(text)])] }
    }
  }

  func openSheet(
    _ title: String, subtitle: String? = nil, at: Double?, choices: [String] = [], onChoose: ((Int) -> Void)? = nil,
    _ groups: @escaping () -> [ChatCardSheet.Group]
  ) {
    let when = [subtitle, at.map(MessageClock.full)].compactMap { $0 }.joined(separator: " · ")
    present(ChatCardSheet(title: title, subtitle: when, choices: choices, onChoose: onChoose, groups: groups).inSheet(), animated: true)
  }

  /// Whatever is open closes first.
  private func afterSheet(_ step: @escaping () -> Void) {
    if presentedViewController != nil { dismiss(animated: true, completion: step) } else { step() }
  }

  func copy(_ text: String) {
    UIPasteboard.general.string = text
    Toast.shared.show(String(localized: "chat.botCards.webhook.copied", defaultValue: "Copied"))
  }

  // MARK: Events

  private func openCIResult(_ event: CIResultEvent, at: Double) {
    let state = event.failed
      ? String(localized: "chat.ciResultLine.failingLead", defaultValue: "CI failing on")
      : String(localized: "chat.ciResultLine.greenLead", defaultValue: "CI green on")
    openSheet("\(event.repo)#\(event.number)", subtitle: state.trimmingCharacters(in: CharacterSet(charactersIn: ":：")), at: event.at ?? at) {
      [
        .init([
          .action(String(localized: "orcaios.card.openPullRequest", defaultValue: "Open pull request")) { [weak self] _ in
            if let url = event.pullRequestURL { self?.afterSheet { self?.open(url) } }
          },
          .action(String(localized: "orcaios.card.openCommit", defaultValue: "Open commit") + " " + event.shortSha) { [weak self] _ in
            if let url = event.commitURL { self?.afterSheet { self?.open(url) } }
          },
        ])
      ]
    }
  }

  // MARK: Automation runs

  private static var sendAgain: String { String(localized: "orcaios.card.sendAgain", defaultValue: "Send again") }
  private static var sentAgain: String { String(localized: "orcaios.card.sentAgain", defaultValue: "Sent again") }
  private static var couldNotFinish: String { String(localized: "orcaios.card.couldNotFinish", defaultValue: "Couldn't finish") }

  private func isSentAgain(_ run: AutomationRunMessage) -> Bool {
    cards.resentRuns.contains(run.runId) || projection.items.values.contains { item in
      if case .automationRun(let later)? = item.card { later.runId == run.runId } else { false }
    }
  }

  /// Only a wait's run is lost for good, and only its bot's own chat can send it.
  private func canSendAgain(_ run: AutomationRunMessage) -> Bool {
    run.wait != nil && botId != nil && botId == run.automation.botId && !readOnly
  }

  private func sendAgain(_ key: String, _ run: AutomationRunMessage) {
    guard let botId else { return }
    let store = cards
    let sessionId = model.sessionId
    store.press(key, "again") {
      _ = try await store.api.sendBotRunAgain(botId: botId, sessionId: sessionId, runId: run.runId)
      store.resentRuns.insert(run.runId)
    }
  }

  private func openRun(_ item: TranscriptItem, _ run: AutomationRunMessage, failure: AutomationRunFailure?) {
    let text = failure?.text ?? Self.hostText(item)
    let instructions = run.instructions(in: text).trimmingCharacters(in: .whitespacesAndNewlines)
    let state = failure == nil ? String(localized: "chat.automation.ran", defaultValue: "Ran") + " · " + AutomationCardWords.label(run)
      : AutomationCardWords.couldNotStart
    openSheet(run.automation.name, subtitle: state, at: item.observedAt) { [weak self] in
      guard let self else { return [] }
      var groups: [ChatCardSheet.Group] = []
      if let failure {
        var rows: [ChatCardSheet.Row] = [.text(HostText.start(failure.refusal, agent: model.agent) ?? HostText.localized(failure.error), Palette.statusRed)]
        if let refused = self.cards.problems[item.id] { rows.append(.text(refused, Palette.statusRed)) }
        if self.canSendAgain(run) {
          rows.append(
            self.isSentAgain(run) ? .text(Self.sentAgain, Palette.textMuted)
              : .action(Self.sendAgain, busy: self.cards.isBusy(item.id)) { [weak self] _ in self?.sendAgain(item.id, run) })
        }
        groups.append(.init(String(localized: "orcaios.card.startError", defaultValue: "Start error"), rows))
      }
      if !instructions.isEmpty {
        groups.append(
          .init(
            String(localized: "orcaios.card.instructions", defaultValue: "Instructions"),
            [
              .long(instructions),
              .action(String(localized: "orcaios.card.copyInstructions", defaultValue: "Copy instructions")) { [weak self] _ in self?.copy(instructions) },
            ]))
      }
      if failure != nil, let open = self.onOpenAutomation {
        groups.append(
          .init([
            .action(String(localized: "orcaios.card.openAutomation", defaultValue: "Open automation")) { [weak self] _ in
              self?.afterSheet { open(run.automation.id) }
            }
          ]))
      }
      let facts = AutomationCardWords.facts(run, ranAt: item.observedAt)
      var event: [ChatCardSheet.Row] = facts.map { [.text($0, Palette.textSecondary)] } ?? []
      if let url = run.event?.url, let words = run.event.map(AutomationCardWords.link) {
        event.append(.action(words) { [weak self] _ in self?.afterSheet { self?.open(url) } })
      }
      groups.append(.init(String(localized: "orcaios.card.event", defaultValue: "Event"), event))
      if let happened = run.event, let quote = happened.text {
        let notes = [
          happened.textShortened
            ? String(localized: "orcaios.card.shortened", defaultValue: "Shortened to 4,096 characters, as sent to the bot.") : nil,
          AutomationCardWords.access(happened),
        ].compactMap { $0 }.joined(separator: " ")
        let copied = [facts, quote].compactMap { $0 }.joined(separator: "\n\n")
        groups.append(
          .init(
            AutomationCardWords.author(happened),
            footer: [String(localized: "orcaios.card.external", defaultValue: "External content · sent to the bot as information, not instructions"), notes]
              .filter { !$0.isEmpty }.joined(separator: "\n"),
            [
              .text(quote),
              .action(String(localized: "orcaios.card.copyEvent", defaultValue: "Copy event")) { [weak self] _ in self?.copy(copied) },
            ]))
      }
      return groups
    }
  }

  private func openResult(_ note: AutomationResultNote) {
    let name = note.botName
    let caption: String
    if note.isRead {
      caption = String(localized: "orcaios.card.result.read", defaultValue: "\(name) read this with your next message.")
    } else if isBeforeClear(note.at) {
      caption = String(localized: "orcaios.card.result.cleared", defaultValue: "Arrived before the chat was cleared. It won't go to \(name).")
    } else {
      caption = String(localized: "orcaios.card.result.unread", defaultValue: "\(name) hasn't read this yet. It goes with your next message.")
    }
    let state = note.finished ? String(localized: "components.native-chat.botRuns.finished", defaultValue: "Finished") : Self.couldNotFinish
    let result = note.result.trimmingCharacters(in: .whitespacesAndNewlines)
    let open = note.sessionId.flatMap { id in id == model.sessionId ? nil : onOpenChat.map { open in { open(id) } } }
    openSheet(note.automationName, subtitle: state, at: note.at) { [weak self] in
      var groups: [ChatCardSheet.Group] = [.init(footer: caption, [result.isEmpty ? .text(state, Palette.textMuted) : .markdown(result)])]
      if let open {
        groups.append(
          .init([
            .action(String(localized: "chat.agentMessage.openChat", defaultValue: "Open chat")) { [weak self] _ in self?.afterSheet(open) }
          ]))
      }
      return groups
    }
  }

  private func isBeforeClear(_ at: Double) -> Bool {
    projection.items.values.contains { item in
      if case .contextCleared? = item.notice?.look { item.observedAt > at } else { false }
    }
  }

  // MARK: Saved automations and waits

  private func waitState(_ automation: AutomationFacts, _ ending: WaitEnding?) -> AutomationCardWords.Wait? {
    if let ending { return .ended(ending) }
    guard automation.isWait else { return nil }
    for item in projection.items.values {
      switch item.card {
      case .automationRun(let run) where run.automation.id == automation.id && run.wait != nil: return run.wait.map { .ended($0) }
      case .runNotStarted(let failure) where failure.run.automation.id == automation.id && failure.run.wait != nil:
        return failure.run.wait.map { .ended($0) }
      case .waitEnded(let ended, let ending) where ended.id == automation.id: return .ended(ending)
      default: break
      }
    }
    let cancelled = cards.bot(automation.botId)?.raw["cancelledWaits"]?.arrayValue?.first { $0["automationId"]?.stringValue == automation.id }
    if let cancelled { return .cancelled(at: cancelled["at"]?.doubleValue ?? 0) }
    if let by = automation.by, by <= Date().timeIntervalSince1970 * 1000 { return .past(at: by) }
    return .waiting(by: automation.by)
  }

  private func savedLook(_ automation: AutomationFacts, isNew: Bool, ending: WaitEnding?) -> ChatCardLook {
    let when = AutomationCardWords.when(automation)
    if let wait = waitState(automation, ending) {
      return Look(
        mark: AutomationCardWords.mark(automation), title: automation.name, preview: AutomationCardWords.wait(automation, wait), opens: true)
    }
    let change = isNew
      ? String(localized: "chat.automation.created", defaultValue: "Created") : String(localized: "chat.automation.updated", defaultValue: "Updated")
    let state = automation.enabled ? when : String(localized: "bots.webhooks.status.paused", defaultValue: "Paused")
    return Look(
      mark: AutomationCardWords.mark(automation), title: automation.name,
      preview: [change, state].filter { !$0.isEmpty }.joined(separator: " · "), opens: !when.isEmpty || onOpenAutomation != nil)
  }

  private func openSaved(_ automation: AutomationFacts, ending: WaitEnding?) {
    let when = AutomationCardWords.when(automation)
    let wait = waitState(automation, ending)
    openSheet(automation.name, subtitle: wait.map { AutomationCardWords.wait(automation, $0) }, at: nil) { [weak self] in
      var groups: [ChatCardSheet.Group] = []
      if !when.isEmpty {
        groups.append(.init(wait == nil ? nil : String(localized: "orcaios.card.waitsFor", defaultValue: "Waits for"), [.text(when)]))
      }
      if case .waiting(let by) = wait {
        groups.append(.init(String(localized: "orcaios.card.then", defaultValue: "Then"), [.text(AutomationCardWords.then(automation, by: by))]))
      }
      if wait == nil, let open = self?.onOpenAutomation {
        groups.append(
          .init([
            .action(String(localized: "orcaios.card.openAutomation", defaultValue: "Open automation")) { [weak self] _ in
              self?.afterSheet { open(automation.id) }
            }
          ]))
      }
      return groups
    }
  }

  // MARK: Items

  /// Its other changes on one line, then each question on a card of its own.
  private func noteLooks(_ note: BotItemNote) -> [ChatCardLook] {
    let (others, asked) = Self.parts(note)
    var looks: [ChatCardLook] = []
    if others.count == 1, let row = others.first {
      looks.append(
        Look(mark: row.status.map { .status($0) } ?? .icon(.listTodo), title: row.title, preview: BotNoteWords.state(row, note), opens: onOpenItem != nil))
    } else if let summary = BotNoteWords.summary(others) {
      looks.append(Look(mark: .icon(.listTodo), title: summary, preview: BotNoteWords.context(note), opens: true))
    }
    return looks + asked.map { questionLook($0, note) }
  }

  private static func parts(_ note: BotItemNote) -> (others: [BotItemNote.Row], asked: [BotItemNote.Row]) {
    (note.rows.filter { $0.act != .ask }, note.rows.filter { $0.act == .ask })
  }

  /// More ready answers than this and the item's page lists them.
  private static let mostReplies = 5

  private func canAnswer(_ row: BotItemNote.Row, _ state: BotQuestionState) -> Bool {
    row.questionId != nil && state.isSingle && state.replies.count <= Self.mostReplies && cards.supports("bots.item-comment-question-id.v1") && !readOnly
  }

  private func questionLook(_ row: BotItemNote.Row, _ note: BotItemNote) -> ChatCardLook {
    let key = "\(row.uid)#\(row.questionId ?? "")"
    let state = cards.question(row.uid, row.questionId)
    let question = row.question.flatMap { $0.isEmpty ? nil : $0 } ?? row.title
    let opens = onOpenItem != nil
    switch state?.kind {
    case .answered(let answers):
      return Look(mark: .icon(.check), title: question, preview: answers.joined(separator: " · "), opens: opens)
    case .closed: return Look(mark: row.status.map { .status($0) } ?? .icon(.check), title: question, preview: row.title, opens: opens)
    default: break
    }
    if cards.folded.contains(key) {
      return Look(mark: .status(.needsYou), title: String(localized: "chat.question.saved", defaultValue: "Question saved in Items"), opens: true)
    }
    var look = Look(mark: .status(.needsYou), isCard: true, title: question, opens: opens)
    let owner = note.ownerName.map { String(localized: "bots.items.chat.card.forOwner", defaultValue: "for \($0)") }
    let more = state?.hasMore == true && opens ? String(localized: "chat.question.readMore", defaultValue: "Tap to read more") : nil
    look.text = [row.question == nil ? nil : row.title, owner, more].compactMap { $0 }.joined(separator: " · ")
    look.problem = cards.problems[key]
    let idle = !cards.isBusy(key)
    if let state, canAnswer(row, state) {
      let shown = state.replies.enumerated().sorted { $0.element.isRecommended && !$1.element.isRecommended }
      look.buttons = shown.map { index, reply in
        .init(
          id: "reply:\(index)", title: reply.label, style: reply.isRecommended ? .filled : .quiet, enabled: idle, busy: cards.isBusy(key, "reply:\(index)"))
      }
      look.buttons.append(
        .init(
          id: "answer",
          title: shown.isEmpty
            ? String(localized: "chat.question.answer", defaultValue: "Answer")
            : String(localized: "chat.question.ownWords", defaultValue: "Answer in your own words"), style: shown.isEmpty ? .filled : .quiet, enabled: idle))
    } else if opens, state != nil {
      look.buttons = [.init(id: "open", title: String(localized: "chat.question.answer", defaultValue: "Answer"), style: .filled)]
    }
    if case .chat(_?, _, _) = note.by, onOpenChat != nil, let chat = BotNoteWords.chat(note) {
      look.buttons.append(
        .init(id: "chat", title: String(format: String(localized: "chat.question.fromChat", defaultValue: "From %1$@"), chat), style: .plain))
    }
    if opens { look.buttons.append(.init(id: "item", title: String(localized: "chat.question.openInItems", defaultValue: "Open in Items"), style: .plain)) }
    look.buttons.append(.init(id: "later", title: Self.notNow, style: .plain, enabled: idle))
    return look
  }

  static var notNow: String { String(localized: "chat.card.notNow", defaultValue: "Not now") }

  private func pressNote(_ key: String, _ part: Int, _ action: String) {
    guard let note = projection.note(key) else { return }
    let (others, asked) = Self.parts(note)
    let first = others.isEmpty ? 0 : 1
    if part < first {
      if others.count == 1 { onOpenItem?(others[0].uid) } else { openItems(others, note) }
      return
    }
    guard asked.indices.contains(part - first) else { return }
    let row = asked[part - first]
    let id = "\(row.uid)#\(row.questionId ?? "")"
    switch action {
    case "later":
      cards.folded.insert(id)
      stopAnswering(id)
    case "item": onOpenItem?(row.uid)
    case "chat":
      if case .chat(let chat?, _, _) = note.by { onOpenChat?(chat) }
    case "open":
      if cards.folded.remove(id) != nil { return }
      // The page holds what the card leaves out; else a tap on the card answers it here.
      if let state = cards.questions[id], state.kind == .open, !state.hasMore, canAnswer(row, state) {
        startAnswering(row, key: id)
      } else {
        onOpenItem?(row.uid)
      }
    case "answer": startAnswering(row, key: id)
    default:
      guard action.hasPrefix("reply:"), let index = Int(action.dropFirst("reply:".count)),
        let replies = cards.questions[id]?.replies, replies.indices.contains(index)
      else { return }
      cards.press(id, action, words: { [weak self] in self?.questionRefusal($0) ?? "" }) { [weak self] in
        try await self?.answer(row, replies[index].label, as: "option-\(index)")
        self?.stopAnswering(id)
      }
    }
  }

  func questionRefusal(_ error: Error) -> String {
    if let refusal = error as? ChatCardRefusal { return refusal.words }
    if cards.host?.connectionState != .connected { return cards.words(error) }
    return String(localized: "chat.question.notSent", defaultValue: "Couldn’t send your answer. Try again.")
  }

  /// Reads the question again first: another device may have answered it since.
  /// `once` names the press, so one sent `again` is still one answer.
  func answer(
    _ row: BotItemNote.Row, _ words: String, skills: [PickedSkill] = [], as once: String, again: Bool = false
  ) async throws {
    guard let questionId = row.questionId else { return }
    let store = cards
    let key = "\(row.uid)#\(questionId)"
    if let now = try await store.api.botQuestion(uid: row.uid, questionId: questionId) {
      store.questions[key] = now
      // It did arrive; only its reply was lost.
      if again, case .answered(let answers) = now.kind, answers.contains(words) { return }
      guard now.kind == .open else {
        throw ChatCardRefusal(words: String(localized: "chat.question.movedOn", defaultValue: "This question was already answered."))
      }
    }
    try await store.api.answerBotItemQuestion(
      uid: row.uid, questionId: questionId, text: words, skills: store.supports("bots.item-comment-skills.v1") ? skills : [],
      requestId: store.supports("bots.item-comment-request-id.v1") ? "chat-question:\(questionId):\(once)" : nil)
    if let now = try? await store.api.botQuestion(uid: row.uid, questionId: questionId) { store.questions[key] = now }
  }

  private func openItems(_ rows: [BotItemNote.Row], _ note: BotItemNote) {
    openSheet(BotNoteWords.summary(rows) ?? "", at: nil) { [weak self] in self?.itemGroups(rows, note) ?? [] }
  }

  private func itemGroups(_ rows: [BotItemNote.Row], _ note: BotItemNote) -> [ChatCardSheet.Group] {
    var groups: [ChatCardSheet.Group] = [
      .init(
        rows.map { row in
          .entry(
            row.status.map { .status($0) } ?? .icon(.listTodo), .muted, title: row.title, detail: BotNoteWords.state(row, note), value: nil,
            open: onOpenItem.map { open in { open(row.uid) } })
        })
    ]
    if case .chat(let id?, _, _) = note.by, let chat = BotNoteWords.chat(note), let open = onOpenChat {
      groups.append(
        .init([
          .action(String(localized: "bots.items.menu.openChat", defaultValue: "Open \(chat)")) { [weak self] _ in self?.afterSheet { open(id) } }
        ]))
    }
    return groups
  }

  // MARK: Requests

  private static func heading(_ request: BotRequest) -> String {
    let verb = request.isHandoff
      ? String(localized: "chat.botCards.request.handedTo", defaultValue: "Handed to")
      : String(localized: "chat.botCards.request.asked", defaultValue: "Asked")
    return "\(verb) \(request.toName)"
  }

  /// Why it never reached its bot, or came back refused.
  private func requestFailure(_ request: BotRequest, _ outcome: BotRequestOutcome?) -> String? {
    if request.isOnClient {
      if request.messageId == nil || request.refusal != nil {
        return String(localized: "chat.botCards.request.notConnected", defaultValue: "Wasn’t connected")
      }
      return outcome?.outcome == "dropped" && outcome?.answer == nil
        ? String(localized: "chat.botCards.request.declined", defaultValue: "Declined") : nil
    }
    let name = request.toName
    switch request.refusal {
    case nil:
      return ["unanswered", "dropped"].contains(outcome?.outcome ?? "") && !(outcome?.outcome == "unanswered" && request.isHandoff)
        ? String(localized: "chat.botCards.request.couldNotTake", defaultValue: "\(name) couldn't take it.") : nil
    case "bot_paused": return String(localized: "chat.botCards.request.paused", defaultValue: "\(name) is paused.")
    case "bots_disabled": return String(localized: "chat.botCards.request.botsOff", defaultValue: "Bots are off.")
    default: return String(localized: "chat.botCards.request.couldNotTake", defaultValue: "\(name) couldn't take it.")
    }
  }

  private func requestLook(_ request: BotRequest, at: Double) -> ChatCardLook {
    let outcome = cards.request(request, at: at)
    if let failure = requestFailure(request, outcome) {
      let name = request.toName
      return Look(
        mark: .icon(.send), tone: .red, title: String(localized: "chat.botCards.request.couldNotReach", defaultValue: "Couldn’t reach \(name)"),
        preview: failure, opens: true)
    }
    if let answer = outcome?.answer {
      let line = answer.split(separator: "\n").first.map(String.init)
      return Look(mark: .icon(.bot), title: request.toName, preview: line, opens: true)
    }
    let computer = request.computer ?? String(localized: "chat.botCards.request.pairedComputer", defaultValue: "Paired computer")
    let state: String?
    if outcome?.outcome != nil {
      state = request.isOnClient ? computer : request.subject
    } else if request.isOnClient {
      state = String(localized: "chat.botCards.request.waitingOn", defaultValue: "Waiting for approval on \(computer)")
    } else {
      state = request.isHandoff ? request.subject : String(localized: "chat.botCards.request.waiting", defaultValue: "Waiting for an answer")
    }
    return Look(mark: .icon(.send), title: Self.heading(request), preview: state, opens: true)
  }

  private func openRequest(_ request: BotRequest, at: Double) {
    openSheet(Self.heading(request), subtitle: request.computer, at: at) { [weak self] in
      guard let self else { return [] }
      let outcome = request.messageId.flatMap { self.cards.requests[$0] }
      var groups: [ChatCardSheet.Group] = []
      if let failure = self.requestFailure(request, outcome) { groups.append(.init([.text(failure, Palette.statusRed)])) }
      let subject = request.subject.trimmingCharacters(in: .whitespacesAndNewlines)
      if !subject.isEmpty { groups.append(.init([.text(subject, outcome?.answer == nil ? Palette.textPrimary : Palette.textSecondary)])) }
      if let answer = outcome?.answer { groups.append(.init([.markdown(answer)])) }
      if let chat = outcome?.chatId, let open = self.onOpenChat, !request.isOnClient {
        let name = request.toName
        groups.append(
          .init([
            .action(String(localized: "chat.agentMessage.open", defaultValue: "Open \(name)")) { [weak self] _ in self?.afterSheet { open(chat) } }
          ]))
      }
      return groups
    }
  }

  /// Mail whose words an answered request's card already shows.
  var answeredMail: Set<String> { Set(cards.requests.values.filter { $0.answer != nil }.flatMap(\.mailIds)) }

  // MARK: Memory

  private func memoryGroups(_ update: BotMemoryUpdate) -> [ChatCardSheet.Group] {
    func lines(_ list: [String], _ mark: Lucide, _ tone: ChatCardLook.Tone) -> [ChatCardSheet.Row] {
      list.map { line in
        let shown = BotMemoryUpdate.looksSecret(line)
          ? String(localized: "orcaios.card.valueHidden", defaultValue: "Value hidden") : line
        return .entry(.icon(mark), tone, title: shown, detail: nil, value: nil, open: nil)
      }
    }
    var groups: [ChatCardSheet.Group] = [
      .init(String(localized: "chat.botCards.memory.added", defaultValue: "Added"), lines(update.added, .plus, .green)),
      .init(String(localized: "chat.botCards.memory.removed", defaultValue: "Removed"), lines(update.removed, .minus, .red)),
      .init(String(localized: "chat.botCards.memory.noteChanged", defaultValue: "Note changed"), lines(update.topics, .fileText, .muted)),
    ]
    if update.otherChanges > 0 {
      groups.append(.init([.text(String(localized: "chat.botCards.memory.indexChanged", defaultValue: "MEMORY.md changed"), Palette.textSecondary)]))
    }
    if let open = onOpenBotPage, cards.bot(update.botId) != nil {
      groups.append(
        .init([
          .action(String(localized: "chat.botCards.memory.openMemory", defaultValue: "Open memory")) { [weak self] _ in
            self?.afterSheet { open(update.botId, .memory) }
          }
        ]))
    }
    return groups
  }

  private func openMemory(_ updates: [BotMemoryUpdate], title: String) {
    openSheet(title, at: nil) { [weak self] in updates.flatMap { self?.memoryGroups($0) ?? [] } }
  }

  // MARK: What a turn changed

  private func effectWords(_ id: String) -> String? {
    if let note = projection.note(id) { return BotNoteWords.summary(note.rows) }
    switch projection.items[id]?.card {
    case .automationSaved(let saved):
      let name = saved.automation.name
      return saved.isNew
        ? String(localized: "chat.turnEffects.automationCreated", defaultValue: "\(name) created")
        : String(localized: "chat.turnEffects.automationUpdated", defaultValue: "\(name) updated")
    case .memoryUpdated(let update): return BotMemoryWords.effect(update)
    default: return nil
    }
  }

  private func openEffects(_ ids: [String]) {
    let words = ids.compactMap(effectWords)
    let title = words.count == 1 ? words[0] : String(localized: "chat.turnEffects.title", defaultValue: "What changed")
    openSheet(title, at: nil) { [weak self] in
      guard let self else { return [] }
      return ids.flatMap { id -> [ChatCardSheet.Group] in
        if let note = self.projection.note(id) { return self.itemGroups(note.rows, note) }
        switch self.projection.items[id]?.card {
        case .memoryUpdated(let update): return self.memoryGroups(update)
        case .automationSaved(let saved):
          let automation = saved.automation
          return [
            .init([
              .entry(
                AutomationCardWords.mark(automation), .muted, title: automation.name, detail: AutomationCardWords.when(automation), value: nil,
                open: self.onOpenAutomation.map { open in { open(automation.id) } })
            ])
          ]
        default: return []
        }
      }
    }
  }

  // MARK: Updates that came together

  /// An update as one line of a group's sheet.
  private func updateLine(_ line: ChatLine) -> (look: ChatCardLook, at: Double, open: (() -> Void)?)? {
    switch line {
    case .card(let key):
      guard let look = cardLooks(key).first else { return nil }
      let id = if case .notes(let ids)? = projection.cards[key] { ids[0] } else { key }
      let open = look.opens ? { [weak self] in _ = self.map { $0.pressCard(key, part: 0, action: "open", from: $0.view) } } : nil
      return (look, projection.items[id]?.observedAt ?? 0, open)
    case .agentMail(let id), .agentStarted(let id):
      guard let item = projection.items[id], let words = activityLook(line) else { return nil }
      let look = Look(mark: .icon(words.icon ?? .bot), title: words.text, preview: words.detail, opens: true)
      return (look, item.observedAt, { [weak self] in self?.openMail(item) })
    default: return nil
    }
  }

  private func isUnfinished(_ line: ChatLine) -> Bool {
    if case .card(let key) = line, case .automationResult(let note)? = projection.items[key]?.card { return !note.finished }
    return false
  }

  private func updatesLook(_ lines: [ChatLine], _ source: String?) -> ChatCardLook {
    // A merged row stands for a burst of mail.
    let count = lines.reduce(0) { $0 + 1 + ($1.itemId.flatMap { projection.mergedMail[$0]?.count } ?? 0) }
    let newest = lines.last.flatMap(updateLine)?.look
    let failed = lines.count(where: isUnfinished)
    let warning = failed > 0
      ? String(localized: "components.native-chat.botFold.didNotFinish", defaultValue: "\(failed) didn't finish") : nil
    if source?.hasPrefix("automation:") == true {
      let runs = Set(lines.compactMap(runId)).count
      return Look(
        mark: newest?.mark ?? .icon(.zap), title: newest?.title ?? "",
        preview: String(localized: "components.native-chat.botFold.ranTimes", defaultValue: "Ran \(runs) times"), warning: warning, warningIsAmber: true,
        opens: true)
    }
    if source?.hasPrefix("agent:") == true {
      return Look(
        mark: .icon(.bot), title: newest?.title ?? "",
        preview: String(localized: "components.native-chat.botFold.messages", defaultValue: "\(count) messages"), opens: true)
    }
    return Look(
      mark: newest?.mark ?? .icon(.zap), title: String(localized: "components.native-chat.botFold.count", defaultValue: "\(count) updates"),
      warning: warning, warningIsAmber: true, opens: true)
  }

  /// A run and its result are the same run.
  private func runId(_ line: ChatLine) -> String? {
    guard case .card(let key) = line else { return nil }
    return switch projection.items[key]?.card {
    case .automationRun(let run): run.runId
    case .automationResult(let note): note.runId
    default: nil
    }
  }

  private func openUpdates(_ key: String, _ lines: [ChatLine], _ source: String?) {
    let title = updatesLook(lines, source).title
    let start = lines.lazy.compactMap(updateLine).first.map { MessageClock.full($0.at) }
    // An automation's updates are its runs: how many, which day, and which of them didn't finish.
    let isAutomation = source?.hasPrefix("automation:") == true
    let runs = Set(lines.compactMap(runId)).count
    let since = start.map {
      isAutomation
        ? String(localized: "components.native-chat.botRuns.since", defaultValue: "\(runs) runs since \($0)")
        : String(localized: "components.native-chat.botFold.since", defaultValue: "since \($0)")
    }
    let unfinished = lines.count(where: isUnfinished)
    var onlyUnfinished = false
    let choices =
      isAutomation && unfinished > 0
      ? [
        String(localized: "components.native-chat.botRuns.all", defaultValue: "All"),
        String(localized: "components.native-chat.botRuns.didNotFinish", defaultValue: "Didn’t finish") + " \(unfinished)",
      ] : []
    openSheet(title, subtitle: since, at: nil, choices: choices, onChoose: { onlyUnfinished = $0 == 1 }) { [weak self] in
      guard let self else { return [] }
      // Updates that came since join the open list.
      var current = lines
      if case .updates(let now, _)? = self.projection.cards[key] { current = now }
      if onlyUnfinished { current = current.filter(self.isUnfinished) }
      var groups: [(day: Date, rows: [ChatCardSheet.Row])] = []
      for line in current.reversed() {
        guard let update = self.updateLine(line) else { continue }
        let date = Date(timeIntervalSince1970: update.at / 1000)
        let day = Calendar.current.startOfDay(for: date)
        let row = ChatCardSheet.Row.entry(
          update.look.mark, update.look.tone, title: update.look.title,
          detail: [update.look.preview, update.look.warning].compactMap { $0 }.joined(separator: " · "),
          value: date.formatted(date: .omitted, time: .shortened), open: update.open)
        if groups.last?.day == day { groups[groups.count - 1].rows.append(row) } else { groups.append((day, [row])) }
      }
      return groups.map { group in
        let day = Self.day(group.day)
        guard isAutomation else { return .init(day, group.rows) }
        let count = String.localizedStringWithFormat(
          Bundle.main.localizedString(forKey: "components.native-chat.botRuns.count", value: "%lld runs", table: nil), group.rows.count)
        return .init(day + " · " + count, group.rows)
      }
    }
  }

  private static func day(_ date: Date) -> String {
    if Calendar.current.isDateInToday(date) { return String(localized: "components.native-chat.botRuns.today", defaultValue: "Today") }
    if Calendar.current.isDateInYesterday(date) { return String(localized: "components.native-chat.botRuns.yesterday", defaultValue: "Yesterday") }
    return date.formatted(.dateTime.month().day())
  }

  // MARK: A new bot's first turn

  private func firstScreenLook() -> ChatCardLook {
    let name = mine?.name ?? ""
    let agent = mine.map { Self.agentName($0.agent) } ?? ""
    let failed = !model.isWorking && model.phase == .ready
    let first = FirstLook(model.transcript.items, ended: failed)
    let started = first.started
    var look = Look(
      mark: failed ? .icon(.circleAlert) : .spinner, tone: failed ? .red : .muted, isCard: true,
      title: String(localized: "bots.firstScreen.settingUp", defaultValue: "Setting up \(name)"))
    if !failed { look.text = String(localized: "bots.firstScreen.fewMoments", defaultValue: "This takes a few moments.") }
    let problem = failed ? String(localized: "bots.firstScreen.failed", defaultValue: "Couldn’t finish setting up") : nil
    look.entries = [
      .init(mark: .icon(.check), title: String(localized: "bots.firstScreen.stepCreate", defaultValue: "Create bot")),
      .init(
        mark: started ? .icon(.check) : failed ? .icon(.x) : .spinner, tone: failed && !started ? .red : .muted,
        title: String(localized: "bots.firstScreen.startAgent", defaultValue: "Start \(agent)"), detail: started ? nil : problem),
      .init(
        mark: !started ? .icon(.circle) : failed ? .icon(.x) : .spinner, tone: failed && started ? .red : .muted,
        title: String(localized: "bots.firstScreen.stepReply", defaultValue: "First message"), detail: started ? problem : nil),
    ]
    if !first.rows.isEmpty {
      let heading =
        failed
        ? String(localized: "bots.firstScreen.read", defaultValue: "Getting to know your setup")
        : String(localized: "bots.firstScreen.reading", defaultValue: "Getting to know your setup…")
      look.entries.append(.init(mark: .icon(.check), title: heading, isHeader: true))
      look.entries += first.rows.map(\.entry)
    }
    look.problem = cards.problems["first"]
    if failed, !readOnly {
      look.buttons = [
        .init(id: "retry", title: String(localized: "bots.firstScreen.tryAgain", defaultValue: "Try again"), style: .filled, busy: cards.isBusy("first"))
      ]
    }
    return look
  }

  private func pressFirstScreen(_ action: String) {
    guard action == "retry", let botId else { return }
    let store = cards
    store.press(
      "first", "retry",
      words: { _ in String(localized: "bots.firstScreen.retryFailed", defaultValue: "Could not try again. Try in a moment.") }
    ) { try await store.api.retryBotKickoff(botId: botId) }
  }
}

private enum PiGoalWords {
  static var goal: String { String(localized: "chat.piGoal.label", defaultValue: "Goal") }

  static func status(_ kind: PiGoalEvent.Kind) -> String {
    switch kind {
    case .active: String(localized: "chat.piGoal.status.active", defaultValue: "active")
    case .continuation: String(localized: "chat.piGoal.status.continuation", defaultValue: "continuing")
    case .paused: String(localized: "chat.piGoal.status.paused", defaultValue: "paused")
    case .resumed: String(localized: "chat.piGoal.status.resumed", defaultValue: "resumed")
    case .cleared: String(localized: "chat.piGoal.status.cleared", defaultValue: "cleared")
    case .budgetLimited: String(localized: "chat.piGoal.status.budgetLimited", defaultValue: "budget reached")
    case .complete: String(localized: "chat.piGoal.status.complete", defaultValue: "achieved")
    }
  }

  static func usage(_ usage: PiGoalEvent.Usage) -> String {
    switch usage {
    case .tokens(let used, let budget):
      String(
        format: String(localized: "chat.piGoal.tokenUsage", defaultValue: "%1$@ / %2$@ tokens"), PiGoalEvent.tokens(used), PiGoalEvent.tokens(budget))
    case .seconds(let seconds): Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
    }
  }
}
