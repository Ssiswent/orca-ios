import OrcaCore
import UIKit

/// The cards a bot shows to propose something: another bot, a connector, an import, a tool, a webhook.
extension ChatViewController {
  private typealias Look = ChatCardLook

  /// A bot someone else shares with this person: they can put its cards away, not act on them.
  private func isShared(_ bot: Bot) -> Bool { bot.viewer != nil }

  private func answered(_ item: TranscriptItem, _ bot: Bot) -> BotOfferAnswer? { BotOfferAnswer.find(item.id, in: bot.raw) }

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
    guard let proposer = cards.bot(offer.botId) else { return hostSentence(item) }
    var look = Look(
      mark: .icon(.bot), isCard: true, heading: String(localized: "chat.botCards.offer.heading", defaultValue: "New bot"), title: offer.name,
      text: offer.purpose, opens: true)
    look.problem = cards.problems[item.id]
    let count = offer.worktrees.count
    let shared = isShared(proposer)
    if let computer = offer.destination, !shared {
      let runs = offer.agent.map { agent in
        let name = Self.agentName(agent)
        return String(localized: "chat.botCards.offer.runsOn", defaultValue: "Runs on \(name)")
      }
      look.note = [
        [computer, runs].compactMap { $0 }.joined(separator: " · "),
        cards.host?.status?.supports("bots.remote-offer-accept.v1") == false
          ? String(
            localized: "chat.botCards.offer.updateAndRespondOnDesktop",
            defaultValue: "Update the proposing server and open this chat on desktop.")
          : String(localized: "chat.botCards.offer.respondOnDesktop", defaultValue: "Open this chat on desktop to respond."),
      ].joined(separator: "\n")
      return look
    }
    switch shared ? .open : offerState(offer, proposer) {
    case .created(let id):
      look.mark = .icon(.check)
      let name = offer.name
      let taken = takenOver(offer, by: id)
      look.note = switch count {
      case 0: String(localized: "chat.botCards.offer.created", defaultValue: "Created")
      case 1 where taken == 1: String(localized: "chat.botCards.offer.createdTookOverOne", defaultValue: "Created · took over 1 workspace")
      case _ where taken == count:
        String(localized: "chat.botCards.offer.createdTookOverMany", defaultValue: "Created · took over \(count) workspaces")
      case _ where taken > 0:
        String(localized: "chat.botCards.offer.createdTookOverSome", defaultValue: "Created · took over \(String(taken)) of \(count) workspaces")
      case 1: String(localized: "chat.botCards.offer.createdAskedOne", defaultValue: "Created · asked to take over 1 workspace")
      default: String(localized: "chat.botCards.offer.createdAskedMany", defaultValue: "Created · asked to take over \(count) workspaces")
      }
      if onOpenBot != nil {
        look.buttons = [.init(id: "bot:\(id)", title: String(localized: "chat.botCards.offer.openBot", defaultValue: "Open \(name)"), style: .filled)]
      }
    case .deleted: look.note = String(localized: "chat.botCards.offer.deleted", defaultValue: "Created, then deleted")
    case .nameTaken, .open:
      let runs = Self.agentName(offer.agent ?? proposer.agent)
      let proposerName = proposer.name
      look.note = [
        offer.agent == nil
          ? String(localized: "chat.botCards.offer.runsOnLike", defaultValue: "Runs on \(runs), like \(proposerName)")
          : String(localized: "chat.botCards.offer.runsOn", defaultValue: "Runs on \(runs)"), takesOver(count),
      ].compactMap { $0 }.joined(separator: " · ")
      if shared {
        if answered(item, proposer)?.dismissed != true { look.buttons = [.init(id: "later", title: Self.notNow, busy: cards.isBusy(item.id))] }
        return look
      }
      let busy = cards.isBusy(item.id)
      if offerState(offer, proposer) == .nameTaken {
        let name = offer.name
        look.problem = look.problem ?? String(localized: "chat.botCards.offer.nameTaken", defaultValue: "You already have a bot named \(name).")
        look.problemIsAmber = cards.problems[item.id] == nil
        look.buttons = [.init(id: "rename", title: String(localized: "chat.botCards.offer.rename", defaultValue: "Rename"), style: .filled, busy: busy)]
        return look
      }
      if NewWorkspaceViewController.agentNames[offer.agent ?? proposer.agent] == nil {
        look.note = [
          String(
            localized: "chat.botCards.offer.unknownAgent", defaultValue: "\(proposerName) runs an agent this app doesn’t know. Edit to pick one."),
          takesOver(count),
        ].compactMap { $0 }.joined(separator: " · ")
      }
      let reason = agentProblem(offer.agent)
      if let reason, look.problem == nil {
        look.problem = String(localized: "chat.botCards.offer.agentUnavailable", defaultValue: "Asks for \(runs) · \(reason). Edit to pick an agent.")
        look.problemIsAmber = true
      }
      look.buttons = [
        .init(
          id: "create", title: String(localized: "chat.botCards.offer.create", defaultValue: "Create bot"), style: .filled,
          enabled: reason == nil && (offer.agent == nil || cards.agents != nil), busy: busy)
      ]
      look.buttons.append(.init(id: "edit", title: String(localized: "chat.botCards.offer.edit", defaultValue: "Edit"), enabled: !busy))
    }
    return look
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
    switch action {
    case "later": answerOffer(item, offer.botId, "later")
    case "edit": editOffer(offer, proposer)
    case "create": createBot(item, offer, proposer, name: offer.name)
    case "rename":
      let sheet = ChatCardFieldSheet(
        .init(
          title: String(localized: "chat.botCards.offer.rename", defaultValue: "Rename"), placeholder: offer.name,
          button: String(localized: "chat.botCards.offer.create", defaultValue: "Create bot"))
      ) { [weak self] name in
        guard let self else { return nil }
        if self.cards.host?.bots.bots.contains(where: { $0.name.lowercased() == name.lowercased() }) == true {
          return String(localized: "chat.botCards.offer.nameTaken", defaultValue: "You already have a bot named \(name).")
        }
        self.createBot(item, offer, proposer, name: name)
        return nil
      }
      present(sheet.inSheet(), animated: true)
    case let action where action.hasPrefix("bot:"): onOpenBot?(String(action.dropFirst(4)))
    default:
      openSheet(offer.name, subtitle: origin(offer, proposer), at: nil) { [weak self] in self?.offerGroups(offer) ?? [] }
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
      .init(offer.purpose.isEmpty ? [] : [.text(offer.purpose)]),
      list(String(localized: "chat.botCards.offer.watches", defaultValue: "Watches"), offer.watches),
      list(String(localized: "chat.botCards.offer.does", defaultValue: "Does"), offer.does),
      list(String(localized: "chat.botCards.offer.reports", defaultValue: "Reports"), offer.reports.map { [$0] } ?? []),
      list(String(localized: "chat.botCards.offer.willPropose", defaultValue: "Will propose"), offer.automations),
      list(String(localized: "chat.botCards.offer.takesOver", defaultValue: "Takes over"), offer.worktrees.map(\.name)),
      list(String(localized: "chat.botCards.offer.template", defaultValue: "Template"), template(offer).map { [$0] } ?? []),
    ]
  }

  private func createBot(_ item: TranscriptItem, _ offer: BotCreateOffer, _ proposer: Bot, name: String) {
    let store = cards
    let agent = offer.agent ?? proposer.agent
    let skills = store.supports("bots.templates.v2") ? offer.templateId.flatMap(BotTemplate.named)?.skills : nil
    store.press(item.id, "create", words: { error in
      guard let error = error as? RPCError, store.host?.connectionState == .connected else { return store.words(error) }
      return error.message.contains("bot_name_taken")
        ? String(localized: "chat.botCards.offer.nameTaken", defaultValue: "You already have a bot named \(name).") : store.words(error)
    }) {
      _ = try await store.api.createBot(
        name: name, agent: agent, mascotId: offer.mascot, extra: offer.seed(agent: agent, templateSkills: skills))
    }
  }

  // MARK: A connector

  func connectorLook(_ item: TranscriptItem, _ offer: BotConnectorOffer) -> ChatCardLook {
    guard let bot = cards.bot(offer.botId) else { return hostSentence(item) }
    let service = offer.name
    let connected = offer.isConnected(bot.raw)
    // A connected one can still take in more places.
    let adds = connected && offer.addsAccess && offer.source != "google"
    // Google events don't go through Orca Cloud.
    let paused = connected && offer.source != "google" && cards.host?.bots.connectorStatus == "signed-out"
    if connected, !adds, !paused {
      return Look(
        mark: .source(offer.source), title: service, preview: String(localized: "bots.connectorOffer.connected", defaultValue: "Connected"))
    }
    let title: String
    switch (adds, offer.source) {
    case (true, "github"): title = String(localized: "bots.connectors.addGitHubAccess", defaultValue: "Add repositories or organizations")
    case (true, _): title = String(localized: "bots.connectors.addAnotherWorkspace", defaultValue: "Add another workspace")
    default: title = service
    }
    let dismissed = !adds && answered(item, bot)?.dismissed == true
    var look = Look(
      mark: .source(offer.source), isCard: true,
      heading: String(localized: "bots.connectorOffer.heading", defaultValue: "Connect a service"), title: title)
    look.text =
      switch offer.source {
      case "slack": String(localized: "bots.connectorOffer.slack", defaultValue: "Chat with the bot from Slack channels and direct messages.")
      case "google":
        String(
          localized: "bots.connectorOffer.google",
          defaultValue: "Let the bot work in your Gmail, Calendar and Drive, and start automations on new mail.")
      case "linear":
        String(
          localized: "bots.connectorOffer.linear",
          defaultValue: "Hand the bot issues by @mentioning or assigning it, and start automations on Linear events.")
      default:
        String(
          localized: "bots.connectorOffer.github",
          defaultValue: "Hand the bot work by @mentioning it, and start automations on GitHub events.")
      }
    look.problem = cards.problems[item.id]
    let busy = cards.isBusy(item.id)
    let host = cards.host?.name ?? "Orca"
    if paused {
      look.problem = look.problem ?? String(localized: "bots.connectorOffer.paused", defaultValue: "Paused until \(host) signs in to Orca.")
      look.problemIsAmber = cards.problems[item.id] == nil
    } else if onOpenBotPage != nil, !isShared(bot) {
      if dismissed { return look }
      look.buttons = [
        .init(
          id: "connect", title: adds ? title : String(localized: "bots.connectorOffer.connect", defaultValue: "Connect \(service)"), style: .filled,
          enabled: !busy)
      ]
    } else {
      look.note =
        switch (adds, offer.source) {
        case (true, "github"):
          String(
            localized: "bots.connectorOffer.addGitHubAccess",
            defaultValue: "Add repositories or organizations in Orca on your computer, from the card in this chat.")
        case (true, _):
          String(
            localized: "bots.connectorOffer.addWorkspace",
            defaultValue: "Add another workspace in Orca on your computer, from the card in this chat.")
        default:
          String(
            localized: "bots.connectorOffer.onComputer", defaultValue: "Connect it in Orca on your computer, from the card in this chat.")
        }
    }
    if !connected, !dismissed { look.buttons.append(.init(id: "later", title: Self.notNow, enabled: !readOnly, busy: cards.isBusy(item.id, "later"))) }
    return look
  }

  func savedForLater(_ what: String) -> String { String(localized: "chat.card.savedForLater", defaultValue: "\(what) saved for later") }

  func pressConnector(_ item: TranscriptItem, _ offer: BotConnectorOffer, _ action: String) {
    switch action {
    case "connect": onOpenBotPage?(offer.botId, .connector(source: offer.source))
    case "later": answerOffer(item, offer.botId, "later")
    default: openSheet(offer.name, at: item.observedAt) { [.init([.text(Self.hostText(item))])] }
    }
  }

  // MARK: An import

  private func group(_ group: BotImportPlan.Item.Group, _ app: String) -> String {
    switch group {
    case .comes: String(localized: "chat.botCards.importPlan.comes", defaultValue: "Comes over")
    case .changed: String(localized: "chat.botCards.importPlan.changed", defaultValue: "Comes over with changes")
    case .already: String(localized: "chat.botCards.importPlan.already", defaultValue: "Already here")
    case .stays: String(localized: "chat.botCards.importPlan.stays", defaultValue: "Stays in \(app)")
    }
  }

  /// What is ticked: the answer once sent, else what the person left on.
  private func chosen(_ item: TranscriptItem, _ plan: BotImportPlan, _ sent: [String]?) -> Set<Int> {
    if let sent { return Set(sent.compactMap(Int.init)) }
    let off = cards.picks[item.id] ?? []
    return Set(plan.offered.filter { !off.contains(String($0)) })
  }

  func importLook(_ item: TranscriptItem, _ plan: BotImportPlan) -> ChatCardLook {
    guard let bot = cards.bot(plan.botId) else { return hostSentence(item) }
    let answer = answered(item, bot)
    let sent = answer?.chosen
    let chosen = chosen(item, plan, sent)
    let app = plan.app
    var look = Look(
      mark: .icon(.download), isCard: true,
      heading: plan.again
        ? String(localized: "chat.botCards.importPlan.fromAgain", defaultValue: "From \(app), again")
        : String(localized: "chat.botCards.importPlan.from", defaultValue: "From \(app)"), title: plan.name)
    let open = sent == nil && !readOnly && !isShared(bot)
    for kind in BotImportPlan.Item.Group.allCases {
      let members = plan.items.enumerated().filter { $0.element.group == kind }
      guard !members.isEmpty else { continue }
      look.entries.append(.init(mark: .icon(.minus), title: group(kind, app), isHeader: true))
      look.entries += members.map { index, entry in
        .init(
          id: entry.takesAnswer && open ? "tick:\(index)" : nil, mark: .icon(.minus), title: entry.what + (entry.to.map { " → \($0)" } ?? ""),
          detail: entry.why, isOn: entry.takesAnswer ? chosen.contains(index) : nil)
      }
    }
    let count = chosen.count
    if sent != nil {
      look.note = count == 1
        ? String(localized: "chat.botCards.importPlan.askedOne", defaultValue: "Asked to import 1 item")
        : String(localized: "chat.botCards.importPlan.askedMany", defaultValue: "Asked to import \(count) items")
      return look
    }
    let picked = "\(count)", total = "\(plan.offered.count)"
    look.note = String(
      localized: "chat.botCards.importPlan.selected", defaultValue: "\(picked) of \(total) selected · keys and logins are never copied")
    look.problem = cards.problems[item.id]
    guard open else { return look }
    let busy = cards.isBusy(item.id)
    look.buttons = [
      .init(
        id: "import",
        title: count == 1
          ? String(localized: "chat.botCards.importPlan.importOne", defaultValue: "Import 1 item")
          : String(localized: "chat.botCards.importPlan.importMany", defaultValue: "Import \(count) items"), style: .filled, enabled: count > 0 && !busy,
        busy: cards.isBusy(item.id, "import"))
    ]
    if answer?.dismissed != true { look.buttons.append(.init(id: "later", title: Self.notNow, enabled: !busy, busy: cards.isBusy(item.id, "later"))) }
    return look
  }

  func pressImport(_ item: TranscriptItem, _ plan: BotImportPlan, _ action: String) {
    switch action {
    case "import":
      let chosen = chosen(item, plan, nil)
      answerOffer(item, plan.botId, "import", text: plan.answer(chosen), chosen: chosen.sorted().map(String.init))
    case "later": answerOffer(item, plan.botId, "later")
    case let action where action.hasPrefix("tick:"):
      UISelectionFeedbackGenerator().selectionChanged()
      cards.picks[item.id, default: []].formSymmetricDifference([String(action.dropFirst(5))])
    default: openSheet(plan.name, at: item.observedAt) { [.init([.text(Self.hostText(item))])] }
    }
  }

  func importedLook(_ done: BotImportDone) -> ChatCardLook {
    let app = done.app, name = done.name
    var look = Look(
      mark: .icon(.check), isCard: true, heading: String(localized: "chat.botCards.importDone.heading", defaultValue: "Import finished"),
      title: String(localized: "chat.botCards.importDone.title", defaultValue: "\(name) came over from \(app)"))
    let pages = onOpenBotPage != nil && cards.bot(done.botId) != nil
    look.entries = done.created.enumerated().map { index, entry in
      let icon: Lucide =
        switch entry.kind {
        case "soul": .sparkles
        case "memory": .brain
        case "abilities": .zap
        case "automations": .clock
        case "tools": .wrench
        default: .fileText
        }
      let opens = entry.kind == "automations" ? onOpenBotAutomations != nil : pages && ["soul", "memory", "tools"].contains(entry.kind)
      return .init(
        mark: .icon(icon), title: entry.what, detail: entry.detail,
        trailing: opens ? .init(id: "made:\(index)", title: String(localized: "chat.botCards.importDone.open", defaultValue: "Open"), style: .plain) : nil)
    }
    let things = done.stayed.joined(separator: String(localized: "components.native-chat.memoryUpdated.summarySeparator", defaultValue: ", "))
    look.note = [
      things.isEmpty
        ? String(localized: "chat.botCards.importDone.unchanged", defaultValue: "Nothing in \(app) was changed.")
        : String(localized: "chat.botCards.importDone.stayed", defaultValue: "Stayed in \(app): \(things). Nothing in \(app) was changed."),
      done.paused
        ? String(
          localized: "chat.botCards.importDone.paused",
          defaultValue: "Automations are paused so nothing runs twice. Turn them on once the old bot is switched off in \(app).") : nil,
      !pages && done.created.contains { ["soul", "memory"].contains($0.kind) }
        ? String(localized: "chat.botCards.importDone.soulOnComputer", defaultValue: "Open the soul and memory in Orca on your computer.") : nil,
    ].compactMap { $0 }.joined(separator: "\n")
    return look
  }

  func pressImported(_ done: BotImportDone, _ action: String) {
    guard action.hasPrefix("made:"), let index = Int(action.dropFirst(5)), done.created.indices.contains(index) else { return }
    switch done.created[index].kind {
    case "automations": onOpenBotAutomations?()
    case "soul": onOpenBotPage?(done.botId, .soul)
    case "tools": onOpenBotPage?(done.botId, .tools)
    default: onOpenBotPage?(done.botId, .memory)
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

  private func copyButton(_ hookId: String, _ key: String, enabled: Bool = true, filled: Bool = true) -> ChatCardLook.Button {
    let title = cards.copiedHooks.contains(hookId)
      ? String(localized: "chat.botCards.webhook.copied", defaultValue: "Copied")
      : String(localized: "chat.botCards.webhook.copyUrl", defaultValue: "Copy URL")
    return .init(id: "url", title: title, style: filled ? .filled : .quiet, enabled: enabled && !cards.isBusy(key), busy: cards.isBusy(key, "url"))
  }

  /// A webhook automation as it was saved: its address is what its owner needs next.
  func webhookSetupLook(_ key: String, _ hookId: String, _ automation: AutomationFacts) -> ChatCardLook {
    var look = Look(
      mark: .icon(.webhook), isCard: true, heading: String(localized: "chat.botCards.webhookSetup.heading", defaultValue: "Set up a webhook"),
      title: automation.name, text: String(localized: "chat.botCards.webhookSetup.hint", defaultValue: "Point your service at this URL"))
    look.problem = cards.problems[key]
    look.note = cards.notes[key]
    let reading = cards.hook(hookId)
    let hook: BotWebhook? = if case .here(let hook) = reading { hook } else { nil }
    guard reading != nil, hook?.state != "pending" else {
      look.buttons = [
        .init(id: "url", title: String(localized: "chat.botCards.webhookSetup.gettingUrl", defaultValue: "Getting the URL…"), style: .filled, enabled: false)
      ]
      return look
    }
    let called = hook?.state == "live" && hook?.lastCallAt != nil
    if let hook, called || hook.state != "live" { look.text = hookStatus(hook) }
    look.buttons = [copyButton(hookId, key, filled: !called)]
    guard let hook else { return look }
    let busy = cards.isBusy(key)
    look.buttons.append(
      .init(id: "more", title: String(localized: "chat.botCards.webhookSetup.keyAndSecret", defaultValue: "Key and signing secret")))
    guard cards.opened.contains(key) else { return look }
    look.entries = [
      .init(
        mark: .icon(.keyRound), title: String(localized: "chat.botCards.webhookSetup.headerKey", defaultValue: "Header key"),
        detail: "Bearer ••••••••",
        trailing: .init(id: "key", title: String(localized: "chat.botCards.webhookSetup.copy", defaultValue: "Copy"), enabled: !busy)),
      .init(
        mark: .icon(.shield), title: String(localized: "chat.botCards.webhookSetup.signingSecret", defaultValue: "Signing secret"),
        detail: hook.adapter.map { Self.adapterNames[$0] ?? $0 }
          ?? String(localized: "chat.botCards.webhookSetup.noSecret", defaultValue: "None")),
      .init(
        mark: .icon(.play), title: String(localized: "chat.botCards.webhookSetup.sampleCall", defaultValue: "Sample call"),
        detail: String(localized: "chat.botCards.webhookSetup.sampleNote", defaultValue: "Starts a real run"),
        trailing: .init(
          id: "sample", title: String(localized: "chat.botCards.webhookSetup.send", defaultValue: "Send"), enabled: !busy && hook.state == "live")),
    ]
    return look
  }

  func pressWebhook(_ key: String, _ hookId: String, _ action: String) {
    let store = cards
    switch action {
    case "url", "key":
      let wantsKey = action == "key"
      store.press(key, action, words: store.hookWords) {
        let secret = try await store.api.revealWebhook(hookId: hookId)
        guard let text = wantsKey ? secret.key : secret.url else {
          throw ChatCardRefusal(words: String(localized: "bots.webhooks.copyFailed", defaultValue: "Couldn’t copy. Try again."))
        }
        UIPasteboard.general.string = text
        if wantsKey {
          store.notes[key] = String(localized: "bots.webhooks.copiedKey", defaultValue: "Key copied")
        } else {
          store.copiedHooks.insert(hookId)
        }
      }
    case "sample":
      store.press(key, action, words: store.hookWords) {
        try await store.api.sampleWebhook(hookId: hookId)
        store.notes[key] = String(localized: "bots.webhooks.sample.sent", defaultValue: "Sample call sent")
      }
    case "more": store.opened.formSymmetricDifference([key])
    default: break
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
    let reading = cards.hook(hookId)
    guard let reading else { return Look(mark: .icon(.webhook), isCard: true, title: title) }
    guard case .here(let hook) = reading, hook.botId == botId else {
      // Its address shows only in its own bot's chats.
      var words = String(
        localized: "orcaios.card.webhookElsewhere",
        defaultValue: "This webhook is live. Copy its URL from Orca on a computer, in its bot's chat or settings.")
      if case .here(let hook) = reading, let bot = cards.bot(hook.botId)?.name {
        let automation = hook.automationName
        words = String(
          localized: "orcaios.card.webhookElsewhereNamed",
          defaultValue: "The webhook for “\(automation)” is live. Copy its URL in \(bot)'s chat or settings.")
      }
      return Look(mark: .icon(.webhook), title: title, text: words)
    }
    let automation = hook.automationName
    var look = Look(
      mark: .icon(.webhook), isCard: true,
      heading: String(localized: "chat.botCards.webhook.starts", defaultValue: "Webhook · starts “\(automation)”"), title: hookStatus(hook),
      text: "\(hook.url)/••••••••")
    look.problem = cards.problems[key]
    look.buttons = [copyButton(hookId, key, enabled: hook.state != "pending")]
    return look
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
