import OrcaCore
import UIKit

/// The cards a bot shows to propose something: another bot, a connector, an import, a tool, a webhook.
extension ChatViewController {
  private typealias Look = ChatCardLook

  /// A bot someone else shares with this person: they can put its cards away, not act on them.
  private func isShared(_ bot: Bot) -> Bool { bot.viewer != nil }

  private func answered(_ item: TranscriptItem, _ bot: Bot) -> BotOfferAnswer? { BotOfferAnswer.find(item.id, in: bot.raw) }

  /// A card put away, as the one line that brings it back. `closed` is one its bot was told "not now" about.
  private func putAway(_ key: String, _ mark: ChatCardLook.Mark, _ title: String, closed: Bool = false) -> ChatCardLook? {
    guard cards.folded.contains(key) || (closed && !cards.opened.contains(key)) else { return nil }
    return Look(mark: mark, title: title, opens: true)
  }

  /// Whether the press was for a card put away, which it brings back.
  private func bringsBack(_ key: String, closed: Bool = false) -> Bool {
    if cards.folded.remove(key) != nil {
      cards.opened.insert(key)
      return true
    }
    return closed && cards.opened.insert(key).inserted
  }

  private func putAway(_ key: String) {
    cards.opened.remove(key)
    cards.folded.insert(key)
  }

  private func later(_ key: String, enabled: Bool = true) -> ChatCardLook.Button {
    .init(id: "later", title: Self.notNow, style: .plain, enabled: enabled && !cards.isBusy(key), busy: cards.isBusy(key, "later"))
  }

  /// Claims the answer on the bot, then tells it, queued behind its running turn. Without words it is put away.
  private func answerOffer(_ item: TranscriptItem, _ botId: String, _ action: String, text: String? = nil, chosen: [String]? = nil) {
    let dismissWords = String(localized: "chat.botCards.offer.dismiss", defaultValue: "Dismiss")
    let store = cards
    let model = self.model
    store.press(item.id, action) {
      let outcome = await store.api.answerBotOffer(botId: botId, cardId: item.id, chosen: chosen) {
        if await store.supports(HostCapability.botOfferAnswer) {
          return try await store.api.tellBotOfferAnswer(botId: botId, sessionId: model.sessionId, text: text ?? "Dismiss")
        }
        // An older host takes it as a message of the person's.
        await model.send(text: text ?? dismissWords, attachments: [], queue: model.isWorking)
        return true
      }
      if outcome == .refused {
        throw ChatCardRefusal(words: String(localized: "chat.botCards.offer.notSent", defaultValue: "Couldn't send that to the bot. Try again."))
      }
    }
  }

  // MARK: A new bot

  private enum OfferState: Equatable { case open, nameTaken, created(String), deleted }

  private func offerState(_ offer: BotCreateOffer, _ proposer: Bot) -> OfferState {
    let accepted = proposer.raw["acceptedOffers"]?.arrayValue?.first { $0["offerId"]?.stringValue == offer.offerId }
    if let id = accepted?["botId"]?.stringValue { return cards.bot(id) == nil ? .deleted : .created(id) }
    let name = offer.name.lowercased()
    return cards.host?.bots.bots.contains { $0.name.lowercased() == name } == true ? .nameTaken : .open
  }

  /// Why this computer can't run the agent the card asks for; nil while it can or hasn't said.
  private func agentProblem(_ asked: String?) -> String? {
    guard let asked, let choices = cards.agentChoices() else { return nil }
    let computer = cards.host?.name ?? "Orca"
    let said = choices.unavailable[asked]
    if !choices.failed, choices.agents.contains(asked), said == nil { return nil }
    switch said {
    case _ where choices.failed: fallthrough
    case "check-failed": return String(localized: "chat.botCards.offer.checkFailed", defaultValue: "Couldn’t check \(computer)")
    case "off": return String(localized: "chat.botCards.offer.agentOff", defaultValue: "Off in Agent settings on \(computer)")
    case nil, "not-installed", "not-on-host": return String(localized: "chat.botCards.offer.notOnComputer", defaultValue: "Not on \(computer)")
    default: return String(localized: "chat.botCards.offer.cantRunOn", defaultValue: "Can’t run on \(computer)")
    }
  }

  func offerLook(_ item: TranscriptItem, _ offer: BotCreateOffer) -> ChatCardLook {
    guard let proposer = cards.bot(offer.botId) else { return finishOffer }
    let key = item.id
    let face = ChatCardLook.Mark.face(mascot: offer.mascot, name: offer.name)
    let shared = isShared(proposer)
    var look = Look(mark: face, isCard: true, title: offer.name, text: offer.purpose)
    look.problem = cards.problems[key]
    if let computer = offer.destination, !shared {
      if let line = putAway(key, face, savedForLater(offer.name)) { return line }
      look.text = cards.host?.status?.supports("bots.remote-offer-accept.v1") == false
        ? String(
          localized: "chat.botCards.offer.updateAndRespondOnDesktop",
          defaultValue: "Update the proposing server and open this chat on desktop.")
        : String(localized: "chat.botCards.offer.respondOnDesktop", defaultValue: "Open this chat on desktop to respond.")
      look.note = [computer, runs(offer, nil)].compactMap { $0 }.joined(separator: " · ")
      look.buttons = [later(key)]
      return look
    }
    let state = shared ? .open : offerState(offer, proposer)
    switch state {
    case .created(let id):
      guard let bot = cards.bot(id) else { return look }
      let name = bot.name
      return Look(
        mark: .bot(bot), title: String(localized: "chat.botCards.offer.createdCapsule", defaultValue: "Created \(name)"),
        preview: tookOver(takenOver(offer, by: id), of: offer.worktrees.count), opens: onOpenBot != nil)
    case .deleted:
      return Look(
        mark: face, title: offer.name, preview: String(localized: "chat.botCards.offer.deleted", defaultValue: "Created, then deleted"))
    case .nameTaken, .open: break
    }
    let dismissed = shared && answered(item, proposer)?.dismissed == true
    if let line = putAway(key, face, savedForLater(offer.name), closed: dismissed) { return line }
    look.opens = true
    look.buttons = dismissed ? [] : [later(key)]
    if shared { return look }
    let busy = cards.isBusy(key)
    if state == .nameTaken {
      look.text = nameTaken(offer.name)
      look.buttons.insert(
        .init(id: "edit", title: String(localized: "chat.botCards.offer.rename", defaultValue: "Rename"), style: .filled, enabled: !busy), at: 0)
      return look
    }
    let warning = offerWarning(offer, proposer)
    if look.problem == nil, let warning {
      look.problem = warning
      look.problemIsAmber = true
    }
    look.buttons.insert(
      warning != nil
        ? .init(id: "edit", title: String(localized: "chat.botCards.offer.edit", defaultValue: "Edit"), style: .filled, enabled: !busy)
        : .init(
          id: "create", title: String(localized: "chat.botCards.offer.create", defaultValue: "Create bot"), style: .filled,
          enabled: offer.agent == nil || cards.agents != nil, busy: busy), at: 0)
    return look
  }

  private var finishOffer: ChatCardLook {
    Look(
      mark: .icon(.bot), title: String(localized: "chat.botCards.offer.fallbackTitle", defaultValue: "New bot offer"),
      preview: String(localized: "chat.botCards.finishOnComputer", defaultValue: "Finish it in Orca on your computer"), opens: true)
  }

  private func nameTaken(_ name: String) -> String {
    String(localized: "chat.botCards.offer.nameTaken", defaultValue: "You already have a bot named \(name).")
  }

  /// Why the bot can't be made as asked: Edit picks another agent.
  private func offerWarning(_ offer: BotCreateOffer, _ proposer: Bot) -> String? {
    let bot = proposer.name
    if NewWorkspaceViewController.agentNames[offer.agent ?? proposer.agent] == nil {
      return String(localized: "chat.botCards.offer.unknownAgent", defaultValue: "\(bot) runs an agent this app doesn’t know. Edit to pick one.")
    }
    guard let reason = agentProblem(offer.agent) else { return nil }
    let agent = Self.agentName(offer.agent ?? proposer.agent)
    return String(localized: "chat.botCards.offer.agentUnavailable", defaultValue: "Asks for \(agent) · \(reason). Edit to pick an agent.")
  }

  /// "Runs on Claude · Opus 5.6 High", or whose agent it takes after.
  private func runs(_ offer: BotCreateOffer, _ proposer: Bot?) -> String? {
    guard let agent = offer.agent else {
      guard let proposer else { return nil }
      let name = Self.agentName(proposer.agent), bot = proposer.name
      return String(localized: "chat.botCards.offer.runsOnLike", defaultValue: "Runs on \(name), like \(bot)")
    }
    let name = Self.agentName(agent)
    let launch = [
      offer.model.map { TerminalChatOptions.label($0, agent: agent) }, offer.effort.map { Self.effortLabel(id: $0) },
    ].compactMap { $0 }.joined(separator: " ")
    let runs = proposer != nil && agentProblem(agent) != nil
      ? String(localized: "chat.botCards.offer.asksFor", defaultValue: "Asks for \(name)")
      : String(localized: "chat.botCards.offer.runsOn", defaultValue: "Runs on \(name)")
    return launch.isEmpty ? runs : "\(runs) · \(launch)"
  }

  private func tookOver(_ taken: Int, of count: Int) -> String? {
    switch count {
    case 0: nil
    case 1 where taken == 0: String(localized: "chat.botCards.offer.askedOne", defaultValue: "Asked to take over 1 workspace")
    case 1: String(localized: "chat.botCards.offer.tookOverOne", defaultValue: "Took over 1 workspace")
    case _ where taken == 0: String(localized: "chat.botCards.offer.askedMany", defaultValue: "Asked to take over \(count) workspaces")
    case _ where taken < count:
      String(localized: "chat.botCards.offer.tookOverSome", defaultValue: "Took over \(String(taken)) of \(count) workspaces")
    default: String(localized: "chat.botCards.offer.tookOverMany", defaultValue: "Took over \(count) workspaces")
    }
  }

  /// How many of the workspaces asked for are under the new bot now: its first turn takes them over, so the card
  /// never says it did before then.
  private func takenOver(_ offer: BotCreateOffer, by id: String) -> Int {
    guard let host = cards.host, let home = cards.bot(id)?.homeWorktreeId else { return 0 }
    let asked = Set(offer.worktrees.map(\.id))
    return host.worktrees.count { asked.contains($0.id) && $0.parentWorkspaceKey == home }
  }

  private func takesOver(_ count: Int) -> String? {
    switch count {
    case 0: nil
    case 1: String(localized: "chat.botCards.offer.takesOverOne", defaultValue: "Takes over 1 workspace")
    default: String(localized: "chat.botCards.offer.takesOverMany", defaultValue: "Takes over \(count) workspaces")
    }
  }

  func pressOffer(_ item: TranscriptItem, _ offer: BotCreateOffer, _ action: String, _ source: UIView) {
    guard let proposer = cards.bot(offer.botId) else {
      return openSheet(offer.name, at: item.observedAt) { [.init([.text(Self.hostText(item))])] }
    }
    let shared = isShared(proposer)
    if !shared, offer.destination == nil, case .created(let id) = offerState(offer, proposer) {
      onOpenBot?(id)
      return
    }
    switch action {
    // Only a teammate, who can't make it, has their "not now" told to the bot.
    case "later": if shared { answerOffer(item, offer.botId, "later") } else { putAway(item.id) }
    case "edit": editOffer(offer, proposer)
    case "create": createBot(item, offer, proposer)
    default:
      if bringsBack(item.id, closed: shared && answered(item, proposer)?.dismissed == true) { return }
      guard offer.destination == nil || shared else { return }
      // The agent it asks for may be there by now.
      if agentProblem(offer.agent) != nil { cards.reread("agents") }
      let note = offerState(offer, proposer) == .nameTaken && !shared ? offer.purpose : takesOver(offer.worktrees.count)
      openSheet(offer.name, subtitle: note, at: nil) { [weak self] in
        guard let self else { return [] }
        var groups = self.offerGroups(offer)
        groups.append(.init(self.runs(offer, shared ? nil : proposer).map { [.text($0, Palette.textSecondary)] } ?? []))
        if !shared {
          groups.append(
            .init([
              .action(String(localized: "chat.botCards.offer.edit", defaultValue: "Edit")) { [weak self] _ in
                self?.dismiss(animated: true) { self?.editOffer(offer, proposer) }
              }
            ]))
        }
        return groups
      }
    }
  }

  /// New bot filled from the card; the bot it makes answers it.
  private func editOffer(_ offer: BotCreateOffer, _ proposer: Bot) {
    guard let host = cards.host else { return }
    let asked = offer.agent ?? proposer.agent
    let seed = NewBotViewController.Seed(
      name: offer.name, purpose: offer.purpose, agent: BotAgentChoices.known.contains(asked) ? asked : nil,
      origin: origin(offer, proposer), offer: offer, askedBy: offer.agent == nil ? nil : proposer.name)
    present(NewBotViewController.sheet(session: host, seed: seed) { _, _, _ in }, animated: true)
  }

  private func origin(_ offer: BotCreateOffer, _ proposer: Bot) -> String {
    let bot = proposer.name
    guard let template = template(offer) else {
      return String(localized: "chat.botCards.offer.origin", defaultValue: "Proposed by \(bot)")
    }
    return String(localized: "chat.botCards.offer.originTemplate", defaultValue: "From \(template), proposed by \(bot)")
  }

  private func template(_ offer: BotCreateOffer) -> String? {
    offer.templateId.flatMap(BotTemplate.named)?.shownName
  }

  private func offerGroups(_ offer: BotCreateOffer) -> [ChatCardSheet.Group] {
    func list(_ title: String, _ lines: [String]) -> ChatCardSheet.Group { .init(title, lines.map { .text($0) }) }
    return [
      list(String(localized: "chat.botCards.offer.watches", defaultValue: "Watches"), offer.watches),
      list(String(localized: "chat.botCards.offer.does", defaultValue: "Does"), offer.does),
      list(String(localized: "chat.botCards.offer.reports", defaultValue: "Reports"), offer.reports.map { [$0] } ?? []),
      list(String(localized: "chat.botCards.offer.willPropose", defaultValue: "Will propose"), offer.automations),
      list(String(localized: "chat.botCards.offer.takesOver", defaultValue: "Takes over"), offer.worktrees.map(\.name)),
      list(String(localized: "chat.botCards.offer.template", defaultValue: "Template"), template(offer).map { [$0] } ?? []),
    ]
  }

  private func createBot(_ item: TranscriptItem, _ offer: BotCreateOffer, _ proposer: Bot) {
    let store = cards
    let agent = offer.agent ?? proposer.agent
    let skills = store.supports("bots.templates.v2") ? offer.templateId.flatMap(BotTemplate.named)?.skills : nil
    let taken = nameTaken(offer.name)
    store.press(item.id, "create", words: { error in
      guard let error = error as? RPCError, store.host?.connectionState == .connected else { return store.words(error) }
      return error.message.contains("bot_name_taken") ? taken : store.words(error)
    }) {
      _ = try await store.api.createBot(
        name: offer.name, agent: agent, mascotId: offer.mascot, extra: offer.seed(agent: agent, templateSkills: skills))
    }
  }

  // MARK: A connector

  func connectorLook(_ item: TranscriptItem, _ offer: BotConnectorOffer) -> ChatCardLook {
    guard let bot = cards.bot(offer.botId) else { return hostSentence(item) }
    let key = item.id
    let mark = ChatCardLook.Mark.source(offer.source)
    let service = offer.name, name = bot.name
    let named = offer.workspace.map { "\(service) · \($0)" } ?? service
    let host = cards.host?.name ?? "Orca"
    let connected = offer.isConnected(bot.raw)
    // Google events don't go through Orca Cloud.
    if connected, offer.source != "google", cards.host?.bots.connectorStatus == "signed-out" {
      return Look(
        mark: mark, title: named,
        warning: String(localized: "bots.connectorOffer.paused", defaultValue: "Paused until \(host) signs in to Orca."), warningIsAmber: true)
    }
    let adds = connected && offer.addsAccess && offer.source != "google"
    let canOpen = onOpenBotPage != nil && !isShared(bot)
    var look = Look(mark: mark, isCard: true, title: "")
    look.problem = cards.problems[key]
    if connected, offer.source == "github", cards.isGitHubSignedOut() {
      look.title = String(localized: "bots.connectorOffer.ghSignedOut", defaultValue: "GitHub is signed out on \(host)")
      if let line = putAway(key, mark, look.title) { return line }
      look.text = String(localized: "bots.connectorOffer.ghRunLogin", defaultValue: "Run gh auth login there.")
      look.buttons = [
        .init(
          id: "command",
          title: cards.notes[key] ?? String(localized: "bots.connectorOffer.copyCommand", defaultValue: "Copy command"), style: .filled)
      ]
      if adds, canOpen {
        look.buttons.append(.init(id: "connect", title: String(localized: "bots.connectorOffer.addAccess", defaultValue: "Add access")))
      }
      look.buttons.append(later(key))
      return look
    }
    // Orca on the computer connects it where this phone can't.
    let elsewhere = canOpen ? nil : String(localized: "chat.botCards.google.connect.inOrca", defaultValue: "In Orca on your computer")
    let add = String(localized: "bots.tools.addButton", defaultValue: "Add")
    if adds {
      if let line = putAway(key, mark, savedForLater(service)) { return line }
      look.title = String(localized: "bots.connectorOffer.addMore", defaultValue: "Give \(name) more of \(service)")
      look.text = elsewhere
        ?? (offer.source == "github"
          ? String(localized: "bots.connectorOffer.moreGitHub", defaultValue: "More repositories or organizations")
          : String(localized: "bots.connectorOffer.moreWorkspaces", defaultValue: "Another workspace"))
      look.buttons = (canOpen ? [.init(id: "connect", title: add, style: .filled)] : []) + [later(key)]
      return look
    }
    if connected {
      return Look(mark: mark, title: String(localized: "bots.connectorOffer.connectedCapsule", defaultValue: "\(named) connected"))
    }
    let dismissed = answered(item, bot)?.dismissed == true
    if let line = putAway(key, mark, savedForLater(named), closed: dismissed) { return line }
    look.title = String(localized: "bots.connectorOffer.connect", defaultValue: "Connect \(service)") + (offer.workspace.map { " · \($0)" } ?? "")
    look.text = elsewhere
      ?? {
        switch offer.source {
        case "slack": String(localized: "bots.connectorOffer.slackWhy", defaultValue: "Message \(name) from Slack.")
        case "google": String(localized: "bots.connectorOffer.googleWhy", defaultValue: "So \(name) can use your mail, calendar and files.")
        case "linear": String(localized: "bots.connectorOffer.linearWhy", defaultValue: "Give \(name) issues from Linear.")
        default: String(localized: "bots.connectorOffer.githubWhy", defaultValue: "Mention \(name) on issues and pull requests.")
        }
      }()
    if canOpen {
      let title = offer.isLinked(bot.raw) ? add : String(localized: "tasks.tasksCreateDrawers.connect", defaultValue: "Connect")
      look.buttons = [.init(id: "connect", title: title, style: .filled, enabled: !cards.isBusy(key))]
    }
    look.buttons.append(later(key, enabled: !readOnly))
    return look
  }

  func savedForLater(_ what: String) -> String { String(localized: "chat.card.savedForLater", defaultValue: "\(what) saved for later") }

  func pressConnector(_ item: TranscriptItem, _ offer: BotConnectorOffer, _ action: String) {
    let bot = cards.bot(offer.botId)
    let answer = bot.flatMap { answered(item, $0) }
    let connected = bot.map { offer.isConnected($0.raw) } == true
    switch action {
    case "connect": onOpenBotPage?(offer.botId, .connector(source: offer.source))
    case "command":
      UIPasteboard.general.string = "gh auth login"
      cards.notes[item.id] = String(localized: "chat.botCards.webhook.copied", defaultValue: "Copied")
    case "later":
      if connected || answer?.dismissed == true { putAway(item.id) } else { answerOffer(item, offer.botId, "later") }
    default:
      if bringsBack(item.id, closed: answer?.dismissed == true) { return }
      openSheet(offer.name, at: item.observedAt) { [.init([.text(Self.hostText(item))])] }
    }
  }

  // MARK: An import

  /// What is ticked: the answer once sent, else what the person left on.
  private func chosen(_ item: TranscriptItem, _ plan: BotImportPlan, _ sent: [String]?) -> Set<Int> {
    if let sent { return Set(sent.compactMap(Int.init)) }
    let off = cards.picks[item.id] ?? []
    return Set(plan.offered.filter { !off.contains(String($0)) })
  }

  /// More things than this and the card says how many.
  private static let namedThings = 3

  func importLook(_ item: TranscriptItem, _ plan: BotImportPlan) -> ChatCardLook {
    guard let bot = cards.bot(plan.botId) else { return hostSentence(item) }
    let key = item.id
    let answer = answered(item, bot)
    let app = plan.app, name = plan.name
    // A request the bot may not have heard keeps the card, which says so.
    if answer?.chosen != nil, cards.problems[key] == nil { return Look(mark: .icon(.download), title: bringing(plan), opens: true) }
    let dismissed = answer?.dismissed == true
    if let line = putAway(key, .icon(.download), savedForLater(name), closed: dismissed) { return line }
    let names = chosen(item, plan, answer?.chosen).sorted().map { plan.items[$0].what }
    let count = names.count
    var look = Look(
      mark: .icon(.download), isCard: true,
      title: plan.again
        ? String(localized: "chat.botCards.importPlan.bringAgain", defaultValue: "Bring \(name) over from \(app) again")
        : String(localized: "chat.botCards.importPlan.bring", defaultValue: "Bring \(name) over from \(app)"),
      text: count > Self.namedThings
        ? String(localized: "chat.botCards.importPlan.things", defaultValue: "\(count) things come over.")
        : count > 0
        ? names.formatted(.list(type: .and)) + "." : String(localized: "chat.botCards.importPlan.nothingPicked", defaultValue: "Nothing is picked."),
      opens: true)
    look.problem = cards.problems[key]
    let ready = answer?.chosen == nil && !readOnly && !isShared(bot)
    look.buttons = [
      .init(
        id: "import", title: String(localized: "chat.botCards.importPlan.bringOver", defaultValue: "Bring it over"), style: .filled,
        enabled: count > 0 && ready && !cards.isBusy(key), busy: cards.isBusy(key, "import")),
      later(key, enabled: ready),
    ]
    return look
  }

  private func bringing(_ plan: BotImportPlan) -> String {
    let name = plan.name
    return String(localized: "chat.botCards.importPlan.bringing", defaultValue: "Bringing \(name) over")
  }

  func pressImport(_ item: TranscriptItem, _ plan: BotImportPlan, _ action: String) {
    let answer = cards.bot(plan.botId).flatMap { answered(item, $0) }
    switch action {
    case "import":
      let chosen = chosen(item, plan, nil)
      answerOffer(item, plan.botId, "import", text: plan.answer(chosen), chosen: chosen.sorted().map(String.init))
    case "later": if answer?.dismissed == true { putAway(item.id) } else { answerOffer(item, plan.botId, "later") }
    default:
      guard cards.bot(plan.botId) != nil else {
        return openSheet(plan.name, at: item.observedAt) { [.init([.text(Self.hostText(item))])] }
      }
      if answer?.chosen == nil, bringsBack(item.id, closed: answer?.dismissed == true) { return }
      openSheet(
        answer?.chosen == nil ? String(localized: "chat.botCards.importPlan.pick", defaultValue: "Pick what comes over") : bringing(plan), at: nil
      ) { [weak self] in self?.importGroups(item, plan) ?? [] }
    }
  }

  /// What comes over, to tick until it is sent, then what doesn't and why.
  private func importGroups(_ item: TranscriptItem, _ plan: BotImportPlan) -> [ChatCardSheet.Group] {
    guard let bot = cards.bot(plan.botId) else { return [] }
    let sent = answered(item, bot)?.chosen
    let chosen = chosen(item, plan, sent)
    let open = sent == nil && !readOnly && !isShared(bot)
    let items = Array(plan.items.enumerated())
    func row(_ index: Int, _ entry: BotImportPlan.Item, ticks: Bool = false) -> ChatCardSheet.Row {
      let detail = [entry.to.map { "→ \($0)" }, entry.why].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ". ")
      return .choice(entry.what, detail: detail.isEmpty ? nil : detail, isOn: ticks ? chosen.contains(index) : nil, run: ticks && open ? { [weak self] in
        UISelectionFeedbackGenerator().selectionChanged()
        self?.cards.picks[item.id, default: []].formSymmetricDifference([String(index)])
      } : nil)
    }
    let app = plan.app
    var groups: [ChatCardSheet.Group] = [
      .init(items.filter { $0.element.takesAnswer && (sent == nil || chosen.contains($0.offset)) }.map { row($0.offset, $0.element, ticks: sent == nil) }),
      .init(
        String(localized: "chat.botCards.importPlan.leftOutTitle", defaultValue: "Left out"),
        sent == nil ? [] : items.filter { $0.element.takesAnswer && !chosen.contains($0.offset) }.map { row($0.offset, $0.element) }),
      .init(
        String(localized: "chat.botCards.importPlan.alreadyTitle", defaultValue: "Already here"),
        items.filter { $0.element.group == .already }.map { row($0.offset, $0.element) }),
      .init(
        String(localized: "chat.botCards.importPlan.staysTitle", defaultValue: "Stays in \(app)"),
        items.filter { $0.element.group == .stays }.map { row($0.offset, $0.element) }),
    ].filter { !$0.rows.isEmpty }
    if !groups.isEmpty {
      groups[groups.count - 1].footer = String(
        localized: "chat.botCards.importPlan.neverCopied", defaultValue: "Keys and logins are never copied.")
    }
    return groups
  }

  private func cameOver(_ done: BotImportDone) -> String {
    let app = done.app, name = done.name
    return String(localized: "chat.botCards.importDone.title", defaultValue: "\(name) came over from \(app)")
  }

  /// What came over, and a card for the automations waiting to be turned on.
  func importedLooks(_ item: TranscriptItem, _ done: BotImportDone) -> [ChatCardLook] {
    let line = Look(mark: .icon(.check), title: cameOver(done), opens: true)
    guard done.paused > 0 else { return [line] }
    let count = done.paused, name = done.name
    let things = String(localized: "chat.botCards.importDone.automations", defaultValue: "\(count) automations")
    let title = String(localized: "chat.botCards.importDone.pausedTitle", defaultValue: "\(things) paused")
    if let folded = putAway(item.id, .icon(.zap), title) { return [line, folded] }
    var card = Look(
      mark: .icon(.zap), isCard: true, title: title,
      text: String(localized: "chat.botCards.importDone.pausedWhy", defaultValue: "Turn them on once the old \(name) is off."))
    if onOpenBotAutomations != nil {
      card.buttons = [
        .init(
          id: "automations", title: String(localized: "chat.botCards.importDone.openAutomations", defaultValue: "Open automations"), style: .filled)
      ]
    }
    card.buttons.append(later(item.id))
    return [line, card]
  }

  func pressImported(_ item: TranscriptItem, _ done: BotImportDone, _ part: Int, _ action: String) {
    if part > 0 {
      switch action {
      case "automations": onOpenBotAutomations?()
      case "later": putAway(item.id)
      default: _ = bringsBack(item.id)
      }
      return
    }
    let pages = onOpenBotPage != nil && cards.bot(done.botId) != nil
    let app = done.app
    let things = done.stayed.joined(separator: String(localized: "components.native-chat.memoryUpdated.summarySeparator", defaultValue: ", "))
    let footer = [
      things.isEmpty
        ? String(localized: "chat.botCards.importDone.unchanged", defaultValue: "Nothing in \(app) was changed.")
        : String(localized: "chat.botCards.importDone.stayedUnchanged", defaultValue: "\(things) stayed in \(app), unchanged."),
      !pages && done.created.contains { ["soul", "memory"].contains($0.kind) }
        ? String(localized: "chat.botCards.importDone.soulOnComputer", defaultValue: "Open the soul and memory in Orca on your computer.") : nil,
    ].compactMap { $0 }.joined(separator: " ")
    openSheet(cameOver(done), at: nil) { [weak self] in
      [
        .init(
          footer: footer,
          done.created.map { entry in
            var open: (() -> Void)?
            switch entry.kind {
            case "automations" where self?.onOpenBotAutomations != nil: open = { self?.onOpenBotAutomations?() }
            case "soul" where pages: open = { self?.onOpenBotPage?(done.botId, .soul) }
            case "memory" where pages: open = { self?.onOpenBotPage?(done.botId, .memory) }
            default: break
            }
            let icon: Lucide =
              switch entry.kind {
              case "soul": .sparkles
              case "memory": .brain
              case "abilities": .zap
              case "automations": .clock
              case "tools": .wrench
              default: .fileText
              }
            return .entry(.icon(icon), .muted, title: entry.what, detail: entry.detail, value: nil, open: open)
          })
      ]
    }
  }

  // MARK: A tool


  func toolLook(_ key: String, _ added: BotToolAdded) -> ChatCardLook {
    let name = added.title
    var line = Look(mark: .icon(.wrench), title: name, preview: String(localized: "chat.botCards.toolAdded.added", defaultValue: "Added"))
    guard let bot = cards.bot(added.botId), !isShared(bot) else { return line }
    line.problem = cards.problems[key]
    let remove = ChatCardLook.Button(
      id: "remove", title: String(localized: "chat.botCards.toolAdded.remove", defaultValue: "Remove"), enabled: !cards.isBusy(key),
      busy: cards.isBusy(key, "remove"))
    switch cards.tool(added) {
    case nil: return line
    case .gone:
      line.preview = String(localized: "chat.botCards.toolAdded.removed", defaultValue: "Removed")
      return line
    case .here(let tool):
      let attempt = cards.signIns[key]
      let live = attempt != nil
      line.buttons = [remove]
      if !live, tool.signIn == nil || tool.signIn == "signed-in" { return line }
      var look = Look(mark: .icon(.plug), isCard: true, title: "", note: added.subtitle)
      look.problem = cards.problems[key]
      if attempt?.state == .finishing {
        look.title = String(localized: "chat.botCards.tool.finishing", defaultValue: "Finishing \(name) sign-in…")
        look.mark = .spinner
        return look
      }
      if let attempt, live {
        look.title = String(localized: "chat.botCards.tool.finishInBrowser", defaultValue: "Finish signing in to \(name)")
        look.text = String(localized: "bots.tools.signIn.pasteLanded", defaultValue: "After you sign in, paste the address you landed on.")
        look.buttons = [
          .init(id: "paste", title: String(localized: "bots.tools.signIn.pastePlaceholder", defaultValue: "Paste the address"), style: .filled)
        ]
        if attempt.page != nil {
          look.buttons += [
            .init(id: "page", title: String(localized: "bots.tools.signIn.openAgain", defaultValue: "Open page again")),
            .init(id: "link", title: String(localized: "bots.tools.signIn.copyLink", defaultValue: "Copy link")),
          ]
        }
        look.buttons.append(.init(id: "cancel", title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .plain))
        return look
      }
      if tool.problem == "unsupported" {
        look.title = String(localized: "chat.botCards.tool.unsupported", defaultValue: "\(name) isn’t supported yet")
        look.buttons = [remove]
        return look
      }
      if !cards.supports(HostCapability.botToolSignIn) {
        look.title = String(localized: "chat.botCards.tool.updateNeeded", defaultValue: "\(name) needs a newer Orca")
        look.text = ChatCardFailure.updateNeeded(cards.host)
        look.buttons = [remove]
        return look
      }
      if tool.problem == "unreachable" {
        look.title = String(localized: "chat.botCards.tool.cantReach", defaultValue: "Can’t reach \(name)")
      } else {
        look.title = tool.signIn == "lost"
          ? String(localized: "chat.botCards.tool.signInAgain", defaultValue: "Sign in to \(name) again")
          : String(localized: "chat.botCards.tool.needsSignIn", defaultValue: "\(name) needs sign-in")
      }
      look.buttons = [
        .init(
          id: "signIn", title: String(localized: "bots.tools.signIn.action", defaultValue: "Sign in"), style: .filled, enabled: !cards.isBusy(key),
          busy: cards.isBusy(key, "signIn")), remove,
      ]
      return look
    }
  }

  private func toolFailure(_ code: ToolSignInFailure) -> String { ToolText.failure(code, host: cards.host?.name ?? "Orca") }

  /// An attempt's end: the tools say the rest; a failure is said on the card.
  private func settle(_ key: String, _ botId: String, _ attempt: ToolSignInAttempt) {
    switch attempt.state {
    case .waiting, .finishing: cards.signIns[key] = attempt
    case .done:
      cards.signIns[key] = nil
      cards.reread("tools:\(botId)")
    case .failed(let code):
      cards.signIns[key] = nil
      if code != .cancelled, code != .superseded { cards.problems[key] = toolFailure(code) }
      cards.reread("tools:\(botId)")
    }
  }

  /// Follows the sign-in on the host until it ends or runs out.
  private func follow(_ key: String, _ added: BotToolAdded, _ started: ToolSignInAttempt) {
    let store = cards
    Task { [weak self] in
      var attempt = started
      while store.signIns[key]?.flowId == started.flowId, Date().timeIntervalSince1970 * 1000 < attempt.expiresAt {
        if let next = try? await store.api.waitSignIn(added.signInTarget, flowId: attempt.flowId, after: attempt.revision) {
          guard store.signIns[key]?.flowId == started.flowId else { return }
          attempt = next
          self?.settle(key, added.botId, next)
        } else {
          try? await Task.sleep(for: .seconds(2))
        }
      }
      if store.signIns[key]?.flowId == started.flowId {
        store.signIns[key] = nil
        store.problems[key] = self?.toolFailure(.expired)
      }
    }
  }

  func pressTool(_ key: String, _ added: BotToolAdded, _ action: String, _ source: UIView) {
    let store = cards
    switch action {
    case "signIn":
      store.press(key, "signIn") { [weak self] in
        let attempt = try await store.api.startSignIn(added.signInTarget)
        self?.settle(key, added.botId, attempt)
        guard store.signIns[key] != nil else { return }
        self?.follow(key, added, attempt)
        if let url = attempt.page { await UIApplication.shared.open(url) }
      }
    case "page": if let url = store.signIns[key]?.page { UIApplication.shared.open(url) }
    case "link": if let url = store.signIns[key]?.page { copy(url.absoluteString) }
    case "cancel":
      guard let attempt = store.signIns.removeValue(forKey: key) else { return }
      Task { await store.api.cancelSignIn(added.signInTarget, flowId: attempt.flowId) }
    case "paste":
      let app = added.title
      let sheet = ChatCardFieldSheet(
        .init(
          title: String(localized: "bots.tools.signIn.title", defaultValue: "Sign in to \(app)"),
          placeholder: String(localized: "bots.tools.signIn.pastePlaceholder", defaultValue: "Paste the address"),
          note: String(
            localized: "bots.tools.signIn.step2Detail", defaultValue: "The last page won’t load. That’s expected. Copy its address."),
          button: String(localized: "bots.tools.signIn.finish", defaultValue: "Finish"))
      ) { [weak self] pasted in
        guard let self, let attempt = store.signIns[key] else { return nil }
        guard let query = attempt.query(pasted: pasted) else {
          return String(
            localized: "bots.tools.signIn.notThisSignIn",
            defaultValue: "That address isn’t from this sign-in. Paste the address you landed on.")
        }
        do {
          self.settle(key, added.botId, try await store.api.finishSignIn(added.signInTarget, flowId: attempt.flowId, query: query))
          return nil
        } catch { return store.words(error) }
      }
      present(sheet.inSheet(), animated: true)
    case "remove":
      let app = added.title
      let bot = store.bot(added.botId)?.name ?? ""
      let alert = UIAlertController(
        title: String(localized: "bots.tools.removeTitle", defaultValue: "Remove \(app)?"),
        message: String(
          localized: "bots.tools.removeNote", defaultValue: "\(bot) can no longer use \(app). You can add it again any time."),
        preferredStyle: .actionSheet)
      alert.addAction(
        UIAlertAction(title: String(localized: "bots.tools.remove", defaultValue: "Remove"), style: .destructive) { _ in
          store.press(key, "remove") {
            try await store.api.removeBotTool(botId: added.botId, name: added.name)
            store.reread("tools:\(added.botId)")
          }
        })
      alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
      alert.popoverPresentationController?.sourceView = source
      alert.popoverPresentationController?.sourceRect = source.bounds
      present(alert, animated: true)
    default: break
    }
  }

  // MARK: A webhook

  /// A sender's own name, never translated.
  private static let adapterNames = [
    "standard": "Standard Webhooks", "github": "GitHub", "sentry": "Sentry", "linear": "Linear", "pagerduty": "PagerDuty", "stripe": "Stripe",
  ]

  private func hookStatus(_ hook: BotWebhook) -> String {
    switch hook.state {
    case "paused": return String(localized: "chat.botCards.webhook.paused", defaultValue: "Paused")
    case "orphaned": return String(localized: "chat.botCards.webhook.orphaned", defaultValue: "Not connected")
    case "pending": return String(localized: "chat.botCards.webhook.pending", defaultValue: "Setting up")
    default:
      guard let at = hook.lastCallAt else { return String(localized: "chat.botCards.webhook.noCalls", defaultValue: "No calls yet") }
      let ago = Date(timeIntervalSince1970: at / 1000).formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))
      return String(localized: "chat.botCards.webhook.lastCall", defaultValue: "Last call \(ago)")
    }
  }

  /// A webhook to point a service at: a card until the service first calls, then a line. `waiting` has no link to copy yet.
  private func hookLook(_ key: String, _ hookId: String, _ hook: BotWebhook?, name: String, waiting: Bool = false) -> ChatCardLook {
    let said = cards.notes[Self.sheetKey(key)]
    let failed = cards.problems[key] != nil
    let copied = cards.copiedHooks.contains(hookId)
    let copy = ChatCardLook.Button(
      id: "url",
      title: failed
        ? String(localized: "chat.botCards.webhook.copyFailed", defaultValue: "Retry copy")
        : copied
        ? String(localized: "chat.botCards.webhook.copied", defaultValue: "Copied")
        : String(localized: "chat.card.copyLink", defaultValue: "Copy link"), style: copied ? .quiet : .filled,
      enabled: !waiting && !cards.isBusy(key), busy: cards.isBusy(key, "url"))
    let problem = cards.problems[key] ?? cards.problems[Self.sheetKey(key)]
    let pending = hook?.state == "pending"
    if let hook, !pending, hook.state != "live" || hook.lastCallAt != nil {
      var line = Look(mark: .icon(.webhook), title: name, preview: [hookStatus(hook), said].compactMap { $0 }.joined(separator: " · "), opens: true)
      line.problem = problem
      line.buttons = [copy]
      line.buttons[0].style = .quiet
      return line
    }
    if let line = putAway(key, .icon(.webhook), savedForLater(name)) { return line }
    var look = Look(
      mark: .icon(.webhook), isCard: true,
      title: waiting || pending ? name : String(localized: "chat.botCards.webhook.ready", defaultValue: "\(name) is ready"),
      text: waiting
        ? String(localized: "chat.botCards.webhook.gettingLink", defaultValue: "Getting its link…")
        : pending
        ? hook.map(hookStatus)
        : said ?? String(localized: "chat.botCards.webhook.pasteLink", defaultValue: "Paste its link into the service that calls it."),
      opens: hook != nil && !waiting)
    look.problem = problem
    // Folded, a refusal would go unseen.
    look.buttons = [copy, later(key)]
    return look
  }

  /// What the sheet's own presses said, apart from the link's.
  private static func sheetKey(_ key: String) -> String { key + "#sheet" }

  /// A webhook automation as it was saved: its address is what its owner needs next.
  func webhookSetupLook(_ key: String, _ hookId: String, _ automation: AutomationFacts) -> ChatCardLook {
    let reading = cards.hook(hookId)
    let hook: BotWebhook? = if case .here(let hook) = reading { hook } else { nil }
    return hookLook(key, hookId, hook, name: automation.name, waiting: reading == nil || hook?.state == "pending")
  }

  func pressWebhook(_ key: String, _ hookId: String, _ action: String, name: String? = nil) {
    let store = cards
    let sheet = Self.sheetKey(key)
    switch action {
    case "url":
      store.press(key, action, words: store.hookWords) {
        guard let url = try await store.api.revealWebhook(hookId: hookId).url else { throw Self.copyRefused }
        UIPasteboard.general.string = url
        store.copiedHooks.insert(hookId)
      }
    case "key":
      store.press(sheet, action, words: store.hookWords) {
        guard let secret = try await store.api.revealWebhook(hookId: hookId).key else { throw Self.copyRefused }
        UIPasteboard.general.string = secret
        // The clipboard holds the key now, not the link.
        store.copiedHooks.remove(hookId)
        store.notes[sheet] = String(localized: "bots.webhooks.copiedKey", defaultValue: "Key copied")
      }
    case "sample":
      store.press(sheet, action, words: store.hookWords) {
        try await store.api.sampleWebhook(hookId: hookId)
        store.notes[sheet] = String(localized: "bots.webhooks.sample.sent", defaultValue: "Sample call sent")
      }
    case "later": putAway(key)
    default:
      if bringsBack(key) { return }
      if let name { openHookKeys(key, hookId, name) } else { openHookLink(hookId) }
    }
  }

  private static var copyRefused: ChatCardRefusal {
    ChatCardRefusal(words: String(localized: "bots.webhooks.copyFailed", defaultValue: "Couldn’t copy. Try again."))
  }

  private func openHookKeys(_ key: String, _ hookId: String, _ name: String) {
    openSheet(String(localized: "chat.botCards.webhookSetup.keysShort", defaultValue: "Key and secret"), subtitle: name, at: nil) { [weak self] in
      guard let self, case .here(let hook)? = self.cards.hook(hookId) else { return [] }
      let sheet = Self.sheetKey(key)
      let busy = self.cards.isBusy(sheet)
      return [
        .init(
          footer: self.cards.problems[sheet] ?? self.cards.notes[sheet],
          [
            .choice(
              String(localized: "chat.botCards.webhookSetup.headerKey", defaultValue: "Header key"), detail: "Bearer ••••••••",
              value: String(localized: "chat.botCards.webhookSetup.copy", defaultValue: "Copy"),
              run: busy ? nil : { [weak self] in self?.pressWebhook(key, hookId, "key") }),
            .choice(
              String(localized: "chat.botCards.webhookSetup.signingSecret", defaultValue: "Signing secret"), detail: nil,
              value: hook.adapter.map { Self.adapterNames[$0] ?? $0 }
                ?? String(localized: "chat.botCards.webhookSetup.notSet", defaultValue: "None"), run: nil),
            .choice(
              String(localized: "chat.botCards.webhookSetup.sampleCall", defaultValue: "Sample call"),
              detail: String(localized: "chat.botCards.webhookSetup.startsRealRun", defaultValue: "Starts a real run"),
              value: String(localized: "chat.botCards.webhookSetup.send", defaultValue: "Send"),
              run: busy || hook.state != "live" ? nil : { [weak self] in self?.pressWebhook(key, hookId, "sample") }),
          ])
      ]
    }
  }

  private func openHookLink(_ hookId: String) {
    guard case .here(let hook)? = cards.hook(hookId) else { return }
    openSheet(
      String(localized: "chat.botCards.webhook.linkTitle", defaultValue: "Webhook link"), subtitle: hook.automationName, at: nil
    ) {
      [
        .init(
          footer: String(localized: "chat.botCards.webhook.keyHidden", defaultValue: "Its key is hidden here. Copy link includes it."),
          [.text("\(hook.url)/••••••••")])
      ]
    }
  }

  /// The card an answer's `::orca-webhook` line stands for.
  func webhookBlock(_ hookId: String) -> UIView & AnswerBlock {
    let key = "directive:\(hookId)"
    return ChatWebhookBlock(
      look: { [weak self] in self?.directiveLook(hookId, key) ?? Look(mark: .icon(.webhook), title: "") },
      press: { [weak self] action in self?.pressWebhook(key, hookId, action) }, resized: { [weak self] in self?.rowGrew(relayout: true) })
  }

  /// What the webhook cards between an answer's words draw, for its height.
  func webhookLooks(in text: String) -> [ChatCardLook] {
    guard text.contains("::orca-webhook{") else { return [] }
    return text.matches(of: /wh_[A-Za-z0-9]{16}/).map { directiveLook(String($0.output), "directive:\($0.output)") }
  }

  private func directiveLook(_ hookId: String, _ key: String) -> ChatCardLook {
    let title = String(localized: "chat.botCards.webhook.title", defaultValue: "Webhook")
    guard let reading = cards.hook(hookId) else { return Look(mark: .icon(.webhook), title: title) }
    guard case .here(let hook) = reading else {
      return Look(mark: .icon(.webhook), title: title, text: Self.hookOnComputer)
    }
    let name = hook.automationName
    // Its address shows only in its own bot's chats.
    guard hook.botId == botId else {
      return Look(
        mark: .icon(.webhook), title: String(localized: "chat.botCards.webhook.named", defaultValue: "Webhook “\(name)”"),
        text: cards.bot(hook.botId).map { owner in
          let bot = owner.name
          return String(localized: "chat.botCards.webhook.urlInSettings", defaultValue: "In \(bot)’s settings, under Webhooks")
        } ?? Self.hookOnComputer)
    }
    return hookLook(key, hookId, hook, name: name)
  }

  private static var hookOnComputer: String {
    String(localized: "chat.botCards.webhook.urlOnComputer", defaultValue: "Copy its URL from Orca on a computer")
  }
}

/// A webhook's card between an answer's words. It draws itself again as its hook changes.
private final class ChatWebhookBlock: UIView, AnswerBlock {
  private let card = ChatCardView(inset: false)
  private let look: () -> ChatCardLook
  private let resized: () -> Void
  private var shown: ChatCardLook?

  init(look: @escaping () -> ChatCardLook, press: @escaping (String) -> Void, resized: @escaping () -> Void) {
    self.look = look
    self.resized = resized
    super.init(frame: .zero)
    card.onAction = { _, action, _ in press(action) }
    addSubview(card)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func height(width: CGFloat) -> CGFloat {
    let now = look()
    shown = now
    card.show([now])
    return card.height(width: width)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    card.frame = bounds
  }

  override func updateProperties() {
    super.updateProperties()
    let now = look()
    guard now != shown else { return }
    let first = shown == nil
    shown = now
    card.show([now])
    guard !first else { return }
    var parent = superview
    while let view = parent, !(view is UICollectionViewCell) {
      view.invalidateIntrinsicContentSize()
      view.setNeedsLayout()
      parent = view.superview
    }
    resized()
  }
}

extension BotTemplate {
  static func named(_ id: String) -> BotTemplate? { catalog.templates.first { $0.id == id } }
}

extension BotToolAdded {
  fileprivate var signInTarget: ToolSignInTarget { .tool(botId: botId, name: name) }
}

extension ToolSignInAttempt {
  /// The page to sign in on; only a web page may open.
  fileprivate var page: URL? {
    guard case .waiting(let page, _) = state, ToolNaming.isURL(page) else { return nil }
    return URL(string: page)
  }
}
