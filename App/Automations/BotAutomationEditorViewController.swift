import OrcaCore
import UIKit

/// A bot's automation (automations/BotAutomationEditor.tsx): its name and prompt, When, its events, where it runs
/// and where its results go.
final class BotAutomationEditorViewController: SettingsPageViewController {
  private let session: HostSession
  private let automation: Automation
  private let onSaved: () -> Void
  /// Drafts a message in the owning bot's Home Chat, once this sheet is gone.
  private let onAsk: (Bot, String) -> Void
  private var saved: Automation?
  private var draft: BotAutomationDraft?
  private var error: String?
  private var saving = false
  private var agents: [String]?
  private var models: [ChatOptions.Model] = []
  private var modelsOf: String?
  private let name = BotFieldCell(placeholder: String(localized: "automations.mobile.name", defaultValue: "Name"))
  private let prompt = GrowingTextCell(
    placeholder: "", label: String(localized: "automations.botTarget.prompt", defaultValue: "What should it do?"), code: false, lines: 4)
  private var place: BotFieldCell?

  init(session: HostSession, automation: Automation, onAsk: @escaping (Bot, String) -> Void, onSaved: @escaping () -> Void) {
    self.session = session
    self.automation = automation
    self.onAsk = onAsk
    self.onSaved = onSaved
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  static func sheet(session: HostSession, automation: Automation, from page: UIViewController, onSaved: @escaping () -> Void) -> UIViewController {
    let navigation = page.navigationController
    let editor = BotAutomationEditorViewController(
      session: session, automation: automation,
      onAsk: { [weak navigation] bot, draft in BotRoute(session: session, botId: bot.id).ask(draft, from: navigation) }, onSaved: onSaved)
    return UINavigationController(rootViewController: editor)
  }

  private var online: Bool { session.connectionState == .connected }
  private var enabled: Bool { online && !saving && draft != nil }
  private var bot: Bot? { draft?.target.flatMap { session.bot(id: $0.botId) } }
  private var changed: Bool { saved.flatMap { saved in draft.map { $0.changed(from: saved) } } ?? false }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "automations.mobile.editAutomation", defaultValue: "Edit automation")
    name.onChange = { [weak self] text in self?.edit { $0.name = text } }
    prompt.onChange = { [weak self] in self.map { page in page.edit { $0.prompt = page.prompt.text } } }
    prompt.onResize = { [weak self] in self?.tableView.performBatchUpdates(nil) }
    load()
  }

  override func updateProperties() {
    super.updateProperties()
    _ = session.connectionState
    if online, saved == nil, error == nil { load() }
    draw()
  }

  private func load() {
    guard online else { return }
    error = nil
    Task {
      do {
        let read = try await session.api.savedAutomation(automation)
        // Edits, and the record they are measured from, outlive a second read.
        guard saved == nil else { return }
        saved = read
        draft = BotAutomationDraft(read)
        name.text = read.name
        prompt.text = read.prompt
      } catch {
        self.error = AutomationEditorViewController.message(error)
      }
      draw()
    }
    if agents == nil {
      Task {
        agents = await session.api.botAgentChoices().agents
        draw()
      }
    }
  }

  private func readModels(_ bot: Bot) {
    guard online, bot.launchModel != nil, modelsOf != bot.agent else { return }
    modelsOf = bot.agent
    Task {
      models = (try? await session.api.modelCatalog(agent: bot.agent, worktree: "id:\(bot.homeWorktreeId)"))?.models ?? []
      draw()
    }
  }

  /// A typed edit keeps the page, and its keyboard, as they are.
  private func edit(_ change: (inout BotAutomationDraft) -> Void) {
    if draft != nil { change(&draft!) }
    let hadError = error != nil
    error = nil
    if hadError { redraw() } else { drawBar() }
  }

  private func set(_ change: (inout BotAutomationDraft) -> Void) {
    if draft != nil { change(&draft!) }
    error = nil
    redraw()
  }

  /// Draws the rows again, giving the keyboard back to the field being typed in.
  private func redraw() {
    let typing: UIView? = [name.field, prompt.field, place?.field].compactMap { $0 }.first { $0.isFirstResponder }
    draw()
    if let typing {
      tableView.layoutIfNeeded()
      if typing.window != nil { typing.becomeFirstResponder() }
    }
  }

  private func drawBar() {
    navigationItem.subtitle = bot?.name
    navigationController?.isModalInPresentation = changed || saving
    let cancel = UIBarButtonItem(
      systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.leave { self?.dismiss(animated: true) } })
    cancel.isEnabled = !saving
    navigationItem.leftBarButtonItem = cancel
    guard !saving else {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      navigationItem.rightBarButtonItem = UIBarButtonItem(customView: spinner)
      return
    }
    let save = UIBarButtonItem(
      title: String(localized: "common.save", defaultValue: "Save"), primaryAction: UIAction { [weak self] _ in self?.save() })
    save.style = .prominent
    save.isEnabled = enabled && changed && draft?.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    navigationItem.rightBarButtonItem = save
  }

  // MARK: Rows

  private func draw() {
    guard isViewLoaded else { return }
    drawBar()
    guard let saved, let draft else {
      if let error {
        sections = [
          Section(footer: error, rows: [
            .button(title: String(localized: "automations.mobile.refresh", defaultValue: "Refresh"), enabled: online) { [weak self] in
              self?.load()
            }
          ])
        ]
      } else {
        sections = [Section(rows: [.spinner(String(localized: "automations.mobile.loading", defaultValue: "Loading…"))])]
      }
      return
    }
    name.field.isEnabled = enabled
    prompt.field.isEditable = enabled
    let bot = bot
    let chatBot = saved.bot.flatMap { session.bot(id: $0.botId) }
    var next: [Section] = []
    if let error {
      next.append(Section(rows: [.status(icon: .circleAlert, color: Palette.statusRed, title: error, detail: nil)]))
    }
    next += [
      Section(header: String(localized: "automations.mobile.name", defaultValue: "Name"), rows: [.custom(name)]),
      Section(header: String(localized: "automations.botTarget.prompt", defaultValue: "What should it do?"), rows: [.custom(prompt)]),
      Section(header: String(localized: "automations.botTarget.when", defaultValue: "When"), rows: whenRows(saved, draft, chatBot)),
    ]
    if !saved.on.isEmpty {
      var rows: [Row] = saved.on.map {
        .status(icon: .zap, color: Palette.statusAmber, title: BotAutomationText.event(source: $0.source, event: $0.event), detail: nil)
      }
      if let chatBot {
        rows.append(
          .button(title: String(localized: "automations.botEvents.editInChat", defaultValue: "Edit in chat")) { [weak self] in
            self?.ask(
              chatBot, String(localized: "automations.botEvents.editDraft", defaultValue: "Change the automation “\(saved.name)”: "))
          })
      }
      next.append(Section(header: String(localized: "automations.botEvents.label", defaultValue: "Events"), rows: rows))
    }
    var runs = [botRow(draft, bot)]
    if let bot, let target = draft.target {
      readModels(bot)
      runs += [runsInRow(target, bot), agentRow(target, bot)]
    }
    next.append(Section(header: String(localized: "automations.botTarget.runs", defaultValue: "Runs"), rows: runs))
    if let bot, let target = draft.target { next.append(resultsSection(target, bot, saved, draft)) }
    sections = next
  }

  private func whenRows(_ saved: Automation, _ draft: BotAutomationDraft, _ chatBot: Bot?) -> [Row] {
    let schedule = AutomationSchedule(parsing: draft.rrule)
    var options: [Option] = []
    if !saved.once {
      options += [AutomationSchedule.Cadence.hourly, .daily, .weekdays, .weekly].map { cadence in
        Option(title: AutomationWhenRows.name(cadence), selected: !draft.eventsOnly && schedule.cadence == cadence) { [weak self] in
          var next = schedule
          next.cadence = cadence
          self?.set {
            $0.eventsOnly = false
            $0.rrule = next.cron ?? $0.rrule
          }
        }
      }
    }
    // A rule the presets can't draw is kept as it is.
    if schedule.cadence == .custom {
      options.append(
        Option(title: AutomationWhenRows.name(.custom), subtitle: draft.rrule, selected: !draft.eventsOnly) { [weak self] in
          self?.set { $0.eventsOnly = false }
        })
    }
    if !saved.on.isEmpty || draft.eventsOnly {
      let title =
        saved.once
        ? String(localized: "automations.mobile.once", defaultValue: "Once")
        : saved.on.isEmpty
          ? String(localized: "automations.botTarget.never", defaultValue: "Never")
          : String(localized: "automations.botTarget.noSchedule", defaultValue: "Only on events")
      options.append(Option(title: title, selected: draft.eventsOnly) { [weak self] in self?.set { $0.eventsOnly = true } })
    }
    let value = options.first(where: \.selected)?.title ?? ""
    if let chatBot {
      options.append(
        Option(title: String(localized: "automations.botTarget.onEvents", defaultValue: "When something happens…"), selected: false) {
          [weak self] in
          self?.ask(
            chatBot,
            String(
              localized: "automations.botEvents.addDraft", defaultValue: "Change the automation “\(saved.name)” so it also runs when "))
        })
    }
    let cadence = Row.menu(
      title: String(localized: "automations.mobile.cadence", defaultValue: "Cadence"), value: value, options: options, enabled: enabled)
    guard !draft.eventsOnly else { return [cadence] }
    return [cadence]
      + AutomationWhenRows.details(schedule, enabled: enabled) { [weak self] next in self?.set { $0.rrule = next.cron ?? $0.rrule } }
  }

  private func botRow(_ draft: BotAutomationDraft, _ bot: Bot?) -> Row {
    let title = String(localized: "automations.botTarget.fieldLabel", defaultValue: "Bot or project")
    guard let bot else {
      return .value(title: title, value: String(localized: "automations.botTarget.deletedBot", defaultValue: "Deleted bot"))
    }
    let bots = session.bots.bots
    // A saved automation moves only to another bot, never to a project.
    guard bots.count > 1 else { return .value(title: title, value: bot.name) }
    return .menu(
      title: title, value: bot.name,
      options: bots.map { entry in
        Option(
          title: String(localized: "automations.botTarget.option", defaultValue: "Bot · \(entry.name)"), selected: entry.id == bot.id
        ) { [weak self] in
          guard entry.id != bot.id else { return }
          self?.set { $0.target = $0.target?.moved(to: entry.id) }
        }
      }, enabled: enabled)
  }

  private func chatName(_ bot: Bot) -> String {
    String(localized: "automations.botTarget.chat", defaultValue: "\(bot.name)’s Chat")
  }

  private func runsInRow(_ target: AutomationBotTarget, _ bot: Bot) -> Row {
    var options = [
      Option(
        title: String(localized: "automations.botTarget.runsInNew", defaultValue: "A new conversation each time"), selected: !target.inChat
      ) { [weak self] in self?.set { $0.target?.run(inChat: false) } },
      Option(title: chatName(bot), selected: target.inChat && target.chat == nil) { [weak self] in
        self?.set { $0.target?.run(inChat: true) }
      },
    ]
    if let chat = target.chat {
      let title = chat.title.flatMap { $0.isEmpty ? nil : $0 }
      options.append(
        Option(
          title: title ?? String(localized: "automations.botTarget.runsInUntitledChat", defaultValue: "An untitled chat"), selected: true
        ) {})
      options[0].selected = false
    }
    return .menu(
      title: String(localized: "automations.botTarget.runsIn", defaultValue: "Runs in"), value: options.first(where: \.selected)?.title ?? "",
      options: options, enabled: enabled)
  }

  private func agentRow(_ target: AutomationBotTarget, _ bot: Bot) -> Row {
    let title = String(localized: "automations.botTarget.agent", defaultValue: "Agent")
    guard !target.inChat else {
      return .value(title: title, value: String(localized: "automations.botTarget.agentInChat", defaultValue: "This chat’s agent"))
    }
    // "Claude Code · Sonnet 5.5": the bot's agent and the model its launch picks.
    let line = [
      BotRowText.agentName(bot.agent), bot.launchModel.map { id in models.first { $0.id == id }?.label ?? id },
    ].compactMap { $0 }.joined(separator: " · ")
    var listed = agents ?? []
    if let own = target.agent, !listed.contains(own) { listed.append(own) }
    let options =
      [
        Option(
          title: String(localized: "automations.botTarget.agentSameAsBot", defaultValue: "Same as \(bot.name)"), subtitle: line,
          selected: target.agent == nil
        ) { [weak self] in self?.set { $0.target?.set(agent: nil) } }
      ]
      + listed.map { agent in
        Option(title: BotRowText.agentName(agent), selected: agent == target.agent) { [weak self] in
          self?.set { $0.target?.set(agent: agent) }
        }
      }
    return .menu(title: title, value: target.agent.map(BotRowText.agentName) ?? line, options: options, enabled: enabled)
  }

  private func resultsSection(_ target: AutomationBotTarget, _ bot: Bot, _ saved: Automation, _ draft: BotAutomationDraft) -> Section {
    let to = target.resultsTo
    func option(_ title: String, _ image: UIImage?, _ value: AutomationBotTarget.ResultsTo, _ selected: Bool) -> Option {
      Option(title: title, image: image, selected: selected) { [weak self] in
        guard !selected else { return }
        self?.place = nil
        self?.set { $0.target?.resultsTo = value }
      }
    }
    var toChannel = false
    var toLinear = false
    if case .channel = to { toChannel = true }
    if case .linear = to { toLinear = true }
    var options = [option(chatName(bot), Lucide.messageSquare.image(size: 18), .chat, to == .chat)]
    // Places this bot can't send to stay out, unless it already sends there.
    if to == .thread || (session.bots.threadReplies && !target.inChat && saved.eventsHaveThreads(eventsOnly: draft.eventsOnly)) {
      options.append(
        option(
          String(localized: "automations.botTarget.resultsToThread", defaultValue: "The event’s thread"), Lucide.messageCircle.image(size: 18), .thread,
          to == .thread))
    }
    if toChannel || !bot.slackApps.isEmpty {
      options.append(
        option(String(localized: "automations.botTarget.resultsToChannel", defaultValue: "A channel"), Lucide.hash.image(size: 18), .channel(""), toChannel))
    }
    if toLinear || !bot.linearWorkspaces.isEmpty {
      options.append(
        option(
          String(localized: "automations.botTarget.resultsToLinear", defaultValue: "A Linear issue"), ConnectorMark.logo("linear", size: 18), .linear(""), toLinear))
    }
    if to == .owner { options.append(option("your DM", Lucide.messageSquare.image(size: 18), .owner, true)) }
    options.append(
      option(String(localized: "automations.botTarget.resultsToNone", defaultValue: "Nowhere"), Lucide.circleOff.image(size: 18), .nowhere, to == .nowhere))
    let title = String(localized: "automations.botTarget.resultsTo", defaultValue: "Send results to")
    var rows: [Row] = [.menu(title: title, value: options.first(where: \.selected)?.title ?? "", options: options, enabled: enabled)]
    if toChannel || toLinear {
      let cell = place ?? placeCell(channel: toChannel)
      if place == nil { cell.text = to.place ?? "" }
      place = cell
      cell.field.isEnabled = enabled
      rows.append(.custom(cell))
    } else {
      place = nil
    }
    // A run in the Chat itself already left its result there.
    if to == .chat, !target.inChat {
      rows.append(
        .toggle(
          title: String(localized: "automations.botTarget.letBotReact", defaultValue: "Let \(bot.name) react"),
          subtitle: String(
            localized: "automations.botTarget.letBotReactHelp", defaultValue: "Each result starts a turn so \(bot.name) can act on it."),
          isOn: target.letBotReact, enabled: enabled
        ) { [weak self] on in self?.set { $0.target?.letBotReact = on } })
    }
    return Section(header: title, rows: rows)
  }

  private func placeCell(channel: Bool) -> BotFieldCell {
    let cell = BotFieldCell(
      placeholder: channel
        ? String(localized: "automations.botTarget.channelPlaceholder", defaultValue: "#channel or a Slack link")
        : String(
          localized: "automations.botTarget.linearIssuePlaceholder", defaultValue: "Issue key (e.g. ENG-123) or a Linear link"),
      label: channel
        ? String(localized: "automations.botTarget.channelLabel", defaultValue: "Channel")
        : String(localized: "automations.botTarget.linearIssueLabel", defaultValue: "Linear issue"))
    cell.field.autocapitalizationType = .none
    cell.field.autocorrectionType = .no
    cell.onChange = { [weak self] text in
      self?.edit { draft in draft.target.map { draft.target?.resultsTo = $0.resultsTo.at(text) } }
    }
    return cell
  }

  // MARK: Leaving

  private func leave(_ then: @escaping () -> Void) {
    guard changed else { return then() }
    let sheet = UIAlertController(
      title: String(localized: "automations.mobile.discardChangesTitle", defaultValue: "Discard changes?"),
      message: String(
        localized: "automations.mobile.discardChangesMessage", defaultValue: "Unsaved edits to this automation will be lost."),
      preferredStyle: .actionSheet)
    sheet.addAction(
      UIAlertAction(title: String(localized: "automations.mobile.discard", defaultValue: "Discard"), style: .destructive) { _ in then() })
    sheet.addAction(
      UIAlertAction(title: String(localized: "automations.mobile.keepEditing", defaultValue: "Keep editing"), style: .cancel))
    sheet.popoverPresentationController?.barButtonItem = navigationItem.leftBarButtonItem
    present(sheet, animated: true)
  }

  private func ask(_ bot: Bot, _ text: String) {
    leave { [weak self] in
      guard let self else { return }
      let onAsk = self.onAsk
      self.dismiss(animated: true) { onAsk(bot, text) }
    }
  }

  private func save() {
    guard let saved, let draft, enabled else { return }
    if let missing = draft.missing {
      error =
        switch missing {
        case .prompt: String(localized: "automations.botTarget.promptMissing", defaultValue: "Enter what it should do.")
        case .channel: String(localized: "automations.botTarget.channelMissing", defaultValue: "Enter the channel to send results to.")
        case .linearIssue:
          String(
            localized: "automations.botTarget.linearIssueInvalid", defaultValue: "Enter the Linear issue to send results to, like ENG-123.")
        }
      return showError()
    }
    saving = true
    draw()
    Task {
      do {
        try await session.api.updateAutomation(saved, draft: draft)
        onSaved()
        dismiss(animated: true)
      } catch {
        saving = false
        self.error = AutomationEditorViewController.message(error)
        showError()
      }
    }
  }

  private func showError() {
    draw()
    tableView.setContentOffset(CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: true)
    UIAccessibility.post(notification: .announcement, argument: error)
  }
}
