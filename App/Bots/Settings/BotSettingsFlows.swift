import OrcaCore
import PhotosUI
import UIKit

/// Agent and model (bots/MobileBotAgentPage.tsx): the agents this bot's computer can run, and the model new
/// chats start with. Switching asks first, since it changes the Home Chat and every new chat.
final class BotAgentViewController: BotSettingsPageController {
  private var choices: BotAgentChoices?
  private var catalog: ChatOptions?
  private var catalogAgent: String?

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.settings.agentAndModel", defaultValue: "Agent and model")
    Task {
      choices = await session.api.botAgentChoices()
      refresh()
    }
  }

  private func readModels(_ bot: Bot) {
    guard route.online, catalogAgent != bot.agent else { return }
    catalogAgent = bot.agent
    catalog = nil
    Task {
      let options = try? await session.api.modelCatalog(agent: bot.agent, worktree: "id:\(bot.homeWorktreeId)")
      guard catalogAgent == bot.agent else { return }
      catalog = options
      if options == nil { catalogAgent = nil }
      refresh()
    }
  }

  override func build(_ bot: Bot) -> [Section] {
    readModels(bot)
    // The current agent stays listed while the computer answers, and if it no longer offers it.
    let offered = choices?.agents ?? []
    let agents = offered.contains(bot.agent) ? offered : [bot.agent] + offered
    var sections = [
      Section(
        header: String(localized: "bots.settings.agent", defaultValue: "Agent"),
        rows: agents.map { id in
          .check(title: BotRowText.agentName(id), checked: id == bot.agent, enabled: !route.locked) { [weak self] in
            if id != bot.agent { self?.confirmSwitch(bot, to: id) }
          }
        })
    ]
    if let catalog, !catalog.models.isEmpty {
      let current = model(of: bot, in: catalog)
      let modelId = current?.id ?? bot.launchModel
      var rows: [Row] = [
        .menu(
          title: String(localized: "bots.settings.model", defaultValue: "Model"),
          value: current?.label ?? modelId ?? String(localized: "bots.settings.modelDefault", defaultValue: "Default"),
          options: catalog.models.map { model in
            Option(title: model.label, subtitle: model.description, selected: model.id == modelId) { [weak self] in
              self?.pick("model", model.id, bot, current, catalog)
            }
          }, enabled: !route.locked)
      ]
      if let current, !current.efforts.isEmpty {
        let effort = bot.launchOptions["effort"] ?? (bot.launchModel == nil ? catalog.effort : nil) ?? current.defaultEffort
        rows.append(
          .menu(
            title: String(localized: "bots.settings.effort", defaultValue: "Effort"),
            value: current.efforts.first { $0.id == effort }?.label ?? effort
              ?? String(localized: "bots.settings.modelDefault", defaultValue: "Default"),
            options: current.efforts.map { choice in
              Option(title: choice.label, subtitle: choice.description, selected: choice.id == effort) { [weak self] in
                self?.pick("effort", choice.id, bot, current, catalog)
              }
            }, enabled: !route.locked))
      }
      sections.append(
        Section(
          header: BotRowText.agentName(bot.agent),
          footer: bot.hasLaunch ? nil : String(localized: "bots.settings.usingChatDefault", defaultValue: "Using your chat default."),
          rows: rows))
    }
    if bot.hasLaunch {
      sections.append(
        Section(rows: [
          .value(
            icon: .rotateCcw, title: String(localized: "bots.settings.useChatDefaults", defaultValue: "Use chat defaults"),
            enabled: !route.locked
          ) { [weak self] in self?.save(["launch": .null]) }
        ]))
    }
    return sections
  }

  private func model(of bot: Bot, in catalog: ChatOptions) -> ChatOptions.Model? {
    let id = bot.launchModel ?? catalog.model
    return catalog.models.first { $0.id == id } ?? (bot.launchModel == nil ? catalog.models.first(where: \.isDefault) : nil)
  }

  private func pick(_ option: String, _ value: String, _ bot: Bot, _ current: ChatOptions.Model?, _ catalog: ChatOptions) {
    save(["launch": bot.launch(picking: option, value, model: current, models: catalog.models)])
  }

  private func confirmSwitch(_ bot: Bot, to id: String) {
    let agent = BotRowText.agentName(id)
    let changes = [
      String(localized: "bots.agentSwitch.homeChatContinuesOn", defaultValue: "Home Chat continues on \(agent)"),
      String(localized: "bots.agentSwitch.newChatsUse", defaultValue: "New chats and automations use \(agent)"),
    ]
    let same = [
      String(localized: "bots.agentSwitch.keptItems", defaultValue: "Home Chat history, memory, skills and tools"),
      String(localized: "bots.agentSwitch.otherChatsKeep", defaultValue: "Other chats keep their agent"),
    ]
    let message = [
      String(localized: "bots.agentSwitch.changesHeading", defaultValue: "Changes") + "\n" + changes.map { "• \($0)" }.joined(separator: "\n"),
      String(localized: "bots.agentSwitch.staysSameHeading", defaultValue: "Stays the same") + "\n"
        + same.map { "• \($0)" }.joined(separator: "\n"),
    ].joined(separator: "\n\n")
    confirm(
      title: String(localized: "bots.agentSwitch.title", defaultValue: "Switch \(bot.name) to \(agent)?"), message: message,
      action: String(localized: "bots.agentSwitch.action", defaultValue: "Switch to \(agent)"), destructive: false, at: tapped
    ) { [weak self] in
      guard let self else { return }
      Task {
        // Its model belongs to the old agent, so it goes too; opening the Home Chat moves it over.
        if await self.route.save(["agent": .string(id), "launch": .null]) {
          UINotificationFeedbackGenerator().notificationOccurred(.success)
          _ = try? await self.session.api.openBotHomeChat(botId: bot.id)
        }
        self.refresh()
      }
    }
  }
}

/// Look around (bots/MobileBotLookAround.tsx).
final class BotLookAroundViewController: BotSettingsPageController {
  private var looking = false

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.lookAround.title", defaultValue: "Look around")
  }

  override func build(_ bot: Bot) -> [Section] {
    let setting = bot.lookAround
    let upNext = route.activity?.upNext
    var rows: [Row] = [
      .toggle(
        title: String(localized: "bots.lookAround.on", defaultValue: "Suggest next steps"), isOn: setting.on, enabled: !route.locked
      ) { [weak self] in self?.save(["lookAround": ["on": .bool($0)]]) }
    ]
    if setting.on {
      rows += [
        .menu(
          title: String(localized: "bots.lookAround.every", defaultValue: "How often"), value: BotSettingsText.every(setting.every),
          options: BotLookAround.everyChoices.map { id in
            Option(title: BotSettingsText.every(id), selected: id == setting.every) { [weak self] in
              self?.save(["lookAround": ["every": .string(id)]])
            }
          }, enabled: !route.locked),
        .toggle(
          title: String(localized: "bots.lookAround.weekdaysOnly", defaultValue: "Weekdays only"), isOn: setting.weekdaysOnly,
          enabled: !route.locked
        ) { [weak self] in self?.save(["lookAround": ["weekdaysOnly": .bool($0)]]) },
        .value(
          title: String(localized: "bots.lookAround.focus", defaultValue: "Look for"),
          subtitle: setting.focus.isEmpty
            ? String(localized: "bots.lookAround.anything", defaultValue: "Anything waiting on you") : setting.focus,
          navigates: true, enabled: !route.locked
        ) { [weak self] in
          guard let self else { return }
          self.push(
            BotTextViewController(
              title: String(localized: "bots.lookAround.focus", defaultValue: "Look for"), text: setting.focus,
              placeholder: String(
                localized: "bots.lookAround.focusPlaceholder",
                defaultValue: "PRs waiting on me, questions in #eng, issues due this week"),
              note: String(
                localized: "bots.lookAround.focusDetail",
                defaultValue: "Optional. Leave it empty and it looks for anything waiting on you."),
              limit: BotLookAround.focusLimit, route: self.route
            ) { [weak self] typed in
              // An untouched field never undoes a newer edit.
              if typed != setting.focus { self?.save(["lookAround": ["focus": .string(typed)]]) }
              return true
            })
        },
        .value(
          title: String(localized: "bots.lookAround.lastLooked", defaultValue: "Last looked"),
          value: upNext?.lastLookedAt.map(BotSettingsText.when) ?? String(localized: "bots.lookAround.notYet", defaultValue: "Not yet")),
        .button(
          title: looking || upNext?.running == true
            ? String(localized: "bots.lookAround.looking", defaultValue: "Looking…")
            : String(localized: "bots.lookAround.lookNow", defaultValue: "Look now"),
          enabled: !route.locked && !looking && upNext?.running != true && !bot.paused
        ) { [weak self] in self?.lookNow() },
      ]
    }
    return [
      Section(
        footer: String(localized: "bots.lookAround.footer", defaultValue: "Read-only. Each look uses your agent plan."), rows: rows)
    ]
  }

  private func lookNow() {
    looking = true
    refresh()
    Task {
      if let failure = await route.lookNow() { Toast.shared.show(failure, kind: .error) }
      looking = false
      refresh()
    }
  }
}

/// Memory upkeep (bots/MobileBotTidyUp.tsx).
final class BotTidyUpViewController: BotSettingsPageController {
  private(set) var status: BotTidyUp.Status?
  private var busy = false
  private var reading: Task<Void, Never>?

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.tidyUp.title", defaultValue: "Memory upkeep")
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    let stream = session.botUpdates(botId: route.botId, kinds: ["bot", "settings", "lookAround"])
    reading = Task { [weak self] in
      await self?.read()
      for await _ in stream { await self?.read() }
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    reading?.cancel()
  }

  private func read() async {
    if let next = try? await session.api.botTidyUp(botId: route.botId) { status = next }
    refresh()
  }

  override func build(_ bot: Bot) -> [Section] {
    let setting = bot.tidyUp
    var first: [Row] = [
      .toggle(
        title: String(localized: "bots.tidyUp.onLabel", defaultValue: "Tidy memory"),
        subtitle: status?.turnedOff == true
          ? String(localized: "bots.tidyUp.turnedOff", defaultValue: "Turned off after 10 tidy-ups in a row failed.") : nil,
        isOn: setting.on, enabled: !route.locked
      ) { [weak self] in self?.save(["tidyUp": ["on": .bool($0)]]) }
    ]
    guard setting.on else { return [Section(rows: first)] }
    let everyDay = String(localized: "bots.tidyUp.everyDay", defaultValue: "Every day")
    let everyWeek = String(localized: "bots.tidyUp.everySevenDays", defaultValue: "Every 7 days")
    first += [
      .menu(
        title: String(localized: "bots.tidyUp.repeat", defaultValue: "Repeat"), value: setting.every == "week" ? everyWeek : everyDay,
        options: [("night", everyDay), ("week", everyWeek)].map { id, title in
          Option(title: title, selected: setting.every == id) { [weak self] in self?.save(["tidyUp": ["every": .string(id)]]) }
        }, enabled: !route.locked),
      .menu(
        title: String(localized: "bots.tidyUp.runAfter", defaultValue: "Run after"), value: BotSettingsText.time(setting.at),
        options: setting.timeChoices.map { time in
          Option(title: BotSettingsText.time(time), selected: setting.at == time) { [weak self] in
            self?.save(["tidyUp": ["at": .string(time)]])
          }
        }, enabled: !route.locked && session.status?.supports(HostCapability.botTidyUpTime) == true),
    ]
    let last = status?.last
    let running = busy || status?.running == true
    return [
      Section(
        footer: String(localized: "bots.tidyUp.usesComputerClock", defaultValue: "Uses the computer’s clock."), rows: first),
      Section(rows: [
        .value(
          title: String(localized: "bots.tidyUp.lastTidied", defaultValue: "Last tidied"),
          value: last.map { BotSettingsText.when($0.at) } ?? String(localized: "bots.tidyUp.never", defaultValue: "Not yet"),
          navigates: last != nil,
          action: last.map { run in { [weak self] in self?.open(run) } }),
        .button(
          title: running
            ? String(localized: "bots.tidyUp.tidying", defaultValue: "Tidying…")
            : String(localized: "bots.tidyUp.now", defaultValue: "Tidy now"),
          enabled: !route.locked && !running && !bot.paused
        ) { [weak self] in self?.tidyNow() },
      ]),
    ]
  }

  private func open(_ run: BotTidyUp.Status.Run) {
    push(BotTidyUpRunViewController(route: route, run: run) { [weak self] in self?.status = $0 })
  }

  private func tidyNow() {
    busy = true
    refresh()
    Task {
      do {
        try await session.api.tidyUpNow(botId: route.botId)
      } catch {
        let text = switch (error as? RPCError)?.message {
        case "tidy_now_running"?: String(localized: "bots.tidyUp.nowRunning", defaultValue: "Already tidying.")
        case "tidy_now_busy"?:
          String(localized: "bots.tidyUp.nowBusy", defaultValue: "A chat is still working. Try again when it’s done.")
        default: String(localized: "bots.tidyUp.nowFailed", defaultValue: "Could not start a tidy-up. Try again.")
        }
        Toast.shared.show(route.online ? text : route.offlineText, kind: .error)
      }
      busy = false
      await read()
    }
  }
}

/// What the last tidy-up did, and undoing it.
final class BotTidyUpRunViewController: BotSettingsPageController {
  private var run: BotTidyUp.Status.Run
  private var busy = false
  private let onStatus: (BotTidyUp.Status) -> Void

  init(route: BotRoute, run: BotTidyUp.Status.Run, onStatus: @escaping (BotTidyUp.Status) -> Void) {
    self.run = run
    self.onStatus = onStatus
    super.init(route: route)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.tidyUp.summaryTitle", defaultValue: "Last tidy-up")
  }

  override func build(_ bot: Bot) -> [Section] {
    let minutes = max(1, Int((run.tookMs / 60_000).rounded()))
    let summary = [
      BotSettingsText.when(run.at),
      String(localized: "bots.tidyUp.readChats", defaultValue: "read \(run.chats) chats"),
      String(localized: "bots.tidyUp.took", defaultValue: "took \(String(minutes)) min"),
    ].joined(separator: " · ")
    var tidied: [String] = []
    if run.merged > 0 { tidied.append(String(localized: "bots.tidyUp.merged", defaultValue: "Merged \(run.merged) repeated lines")) }
    tidied += run.replaced.map { String(localized: "bots.tidyUp.replaced", defaultValue: "Marked replaced: \($0)") }
    tidied += run.filed.map {
      String(localized: "bots.tidyUp.filed", defaultValue: "Filed \($0.count) lines into memory/\($0.topic).md")
    }
    if run.moved > 0 { tidied.append(String(localized: "bots.tidyUp.moved", defaultValue: "Moved \(run.moved) old lines to the archive")) }
    var sections = [Section(footer: summary, rows: [])]
    if !run.learned.isEmpty {
      sections.append(
        Section(header: String(localized: "bots.tidyUp.learned", defaultValue: "Learned from chats"), rows: run.learned.map { .value(title: $0) }))
    }
    if !tidied.isEmpty {
      sections.append(Section(header: String(localized: "bots.tidyUp.tidied", defaultValue: "Tidied"), rows: tidied.map { .value(title: $0) }))
    }
    sections.append(
      Section(
        footer: String(
          localized: "bots.tidyUp.undoNoteShort", defaultValue: "Puts MEMORY.md back as it was before this tidy-up."),
        rows: [
          .button(
            title: run.undone
              ? String(localized: "bots.tidyUp.undone", defaultValue: "Undone")
              : String(localized: "bots.tidyUp.undoAll", defaultValue: "Undo this tidy-up"),
            enabled: !run.undone && run.rowId != nil && !busy && !route.locked
          ) { [weak self] in self?.undo() }
        ]))
    return sections
  }

  private func undo() {
    guard let rowId = run.rowId else { return }
    busy = true
    refresh()
    Task {
      do {
        let (undone, status) = try await session.api.undoTidyUp(botId: route.botId, rowId: rowId)
        if let status {
          onStatus(status)
          if let last = status.last { run = last }
        }
        if undone {
          UINotificationFeedbackGenerator().notificationOccurred(.success)
        } else {
          Toast.shared.show(
            String(
              localized: "bots.tidyUp.undoSuperseded", defaultValue: "Memory changed since this tidy-up, so it was left as it is."),
            kind: .info)
        }
      } catch {
        let text = (error as? RPCError)?.message == "tidy_up_stale"
          ? String(localized: "bots.tidyUp.undoStale", defaultValue: "A newer tidy-up ran since. Review it before undoing.")
          : String(localized: "bots.tidyUp.undoFailed", defaultValue: "Could not undo the tidy-up.")
        Toast.shared.show(route.online ? text : route.offlineText, kind: .error)
      }
      busy = false
      refresh()
    }
  }
}

/// One multiline value on its own page, with Save in the bar.
final class BotTextViewController: SettingsPageViewController, UITextViewDelegate {
  private let route: BotRoute
  private let original: String
  private let note: String?
  private let limit: Int
  /// Returns false to stay, having said why.
  private let onSave: (String) async -> Bool
  private let field = UITextView()
  private let placeholderLabel: TextLabel
  private let required: Bool
  private let cell = UITableViewCell()

  init(
    title: String, text: String, placeholder: String, note: String? = nil, limit: Int = 4000, required: Bool = false, route: BotRoute,
    onSave: @escaping (String) async -> Bool
  ) {
    self.route = route
    original = text
    self.note = note
    self.limit = limit
    self.required = required
    self.onSave = onSave
    placeholderLabel = TextLabel(placeholder, size: 16, color: Palette.textMuted, lines: 0)
    super.init()
    self.title = title
    field.text = text
    field.accessibilityLabel = title
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    field.font = .systemFont(ofSize: 16)
    field.textColor = Palette.textPrimary
    field.backgroundColor = .clear
    field.isScrollEnabled = false
    field.textContainerInset = UIEdgeInsets(top: 14, left: 12, bottom: 14, right: 12)
    field.delegate = self
    cell.backgroundColor = Palette.bgRaised
    cell.selectionStyle = .none
    cell.contentView.addSubview(field)
    field.pin(to: cell.contentView)
    placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
    cell.contentView.addSubview(placeholderLabel)
    NSLayoutConstraint.activate([
      field.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
      placeholderLabel.topAnchor.constraint(equalTo: field.topAnchor, constant: 14),
      placeholderLabel.leadingAnchor.constraint(equalTo: field.leadingAnchor, constant: 17),
      placeholderLabel.trailingAnchor.constraint(equalTo: field.trailingAnchor, constant: -17),
    ])
    sections = [Section(footer: note, rows: [.custom(cell)])]
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      title: String(localized: "bots.lookAround.save", defaultValue: "Save"), style: .prominent, target: self, action: #selector(save))
    textViewDidChange(field)
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    field.becomeFirstResponder()
  }

  override func updateProperties() {
    super.updateProperties()
    update()
  }

  private func update() {
    let empty = field.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    navigationItem.rightBarButtonItem?.isEnabled = !route.locked && !(required && empty)
  }

  func textViewDidChange(_ textView: UITextView) {
    if textView.markedTextRange == nil, textView.text.count > limit { textView.text = String(textView.text.prefix(limit)) }
    placeholderLabel.isHidden = !textView.text.isEmpty
    update()
    tableView.performBatchUpdates(nil)
  }

  @objc private func save() {
    let typed = field.text.trimmingCharacters(in: .whitespacesAndNewlines)
    navigationItem.rightBarButtonItem?.isEnabled = false
    Task {
      if await onSave(typed) {
        navigationController?.popViewController(animated: true)
      } else {
        update()
      }
    }
  }
}

/// Bot profile (bots/MobileBotIdentityPage.tsx): its name and picture. Only what changed is sent, so an edit made
/// elsewhere meanwhile stays.
final class BotIdentityViewController: SettingsPageViewController, UITextFieldDelegate, PHPickerViewControllerDelegate {
  private enum Tab: Int { case mascot, color, outfit }

  private let route: BotRoute
  private let bot: Bot
  private let hero = BotAvatarView(size: 96)
  private let field = UITextField()
  private lazy var nameCell = makeNameCell()
  private lazy var gridCell = BotTileGridCell()
  private var shownTab = Tab.mascot
  private var mascot: String?
  private var color: String?
  private var outfit: String?
  private var photo: Data?
  private var busy = false

  init(route: BotRoute) {
    self.route = route
    let bot = route.bot!
    self.bot = bot
    mascot = bot.mascotId
    color = bot.avatarColor
    outfit = bot.avatarOutfit
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  static func sheet(route: BotRoute) -> UIViewController {
    let navigation = UINavigationController(rootViewController: BotIdentityViewController(route: route))
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    return navigation
  }

  private func takes(_ capability: String) -> Bool { route.session.status?.supports(capability) == true }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.picture.profile", defaultValue: "Bot profile")
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.close() })
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.done() })
    let header = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: 120))
    header.addSubview(hero)
    hero.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      hero.centerXAnchor.constraint(equalTo: header.safeAreaLayoutGuide.centerXAnchor), hero.centerYAnchor.constraint(equalTo: header.centerYAnchor),
    ])
    tableView.tableHeaderView = header
    tableView.keyboardDismissMode = .onDrag
    rebuild()
  }

  override func updateProperties() {
    super.updateProperties()
    _ = route.locked
    update()
  }

  private var locked: Bool { busy || route.locked }
  private var name: String { (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

  private func update() {
    navigationItem.rightBarButtonItem?.isEnabled = !locked && !name.isEmpty
    navigationItem.leftBarButtonItem?.isEnabled = !busy
    isModalInPresentation = busy
    field.isEnabled = !locked
    gridCell.isUserInteractionEnabled = !locked
    if let mascot {
      hero.show(mascot: mascot, color: color, outfit: outfit)
    } else if let photo, let picture = UIImage(data: photo) {
      hero.show(picture: picture)
    } else {
      hero.show(bot, session: route.session)
    }
  }

  private func rebuild() {
    var tabs: [(Tab, String)] = [(.mascot, String(localized: "bots.picture.mascot", defaultValue: "Mascot"))]
    // Color and Outfit dress the picked mascot, so a photo shows the mascots alone.
    if mascot != nil, takes(HostCapability.botAvatarColor) {
      tabs.append((.color, String(localized: "bots.picture.color", defaultValue: "Color")))
    }
    if mascot != nil, takes(HostCapability.botAvatarOutfit) {
      tabs.append((.outfit, String(localized: "bots.picture.outfit", defaultValue: "Outfit")))
    }
    if !tabs.contains(where: { $0.0 == shownTab }) { shownTab = .mascot }
    gridCell.show(tiles(), locked: locked)
    var picture: [Row] = [.custom(gridCell)]
    if tabs.count > 1 {
      picture.insert(
        .segmented(
          title: String(localized: "bots.picture.title", defaultValue: "Name and picture"), items: tabs.map(\.1),
          selected: tabs.firstIndex { $0.0 == shownTab } ?? 0
        ) { [weak self] index in
          self?.shownTab = tabs[index].0
          self?.rebuild()
        }, at: 0)
    }
    sections = [
      Section(rows: [.custom(nameCell)]),
      Section(header: tabs.count > 1 ? nil : tabs[0].1, rows: picture),
      Section(
        footer: bot.slackApps.isEmpty
          ? nil : String(localized: "bots.picture.slackToo", defaultValue: "Changes your bot’s picture in Slack too."),
        rows: [
          .value(
            icon: .imageUp, title: String(localized: "bots.picture.choosePhoto", defaultValue: "Choose from Photos"), enabled: !locked
          ) { [weak self] in self?.choosePhoto() }
        ]),
    ]
    update()
  }

  private func tiles() -> [BotTileGridCell.Tile] {
    switch shownTab {
    case .mascot:
      let total = BotAvatarView.mascotIds.count
      return BotAvatarView.mascotIds.enumerated().map { index, id in
        BotTileGridCell.Tile(
          mascot: id, color: color, outfit: nil,
          label: String(localized: "bots.picture.mascotN", defaultValue: "Mascot \(String(index + 1)) of \(String(total))"),
          checked: id == mascot
        ) { [weak self] in
          self?.mascot = id
          self?.rebuild()
        }
      }
    case .color:
      let standard = BotAvatarView.colors[0]
      let current = color ?? standard
      let swatches = BotAvatarView.colors.contains(current) ? BotAvatarView.colors : BotAvatarView.colors + [current]
      return swatches.map { swatch in
        BotTileGridCell.Tile(mascot: mascot ?? "", color: swatch, outfit: outfit, label: Self.colorName(swatch), checked: swatch == current) {
          [weak self] in
          self?.color = swatch == standard ? nil : swatch
          self?.rebuild()
        }
      }
    case .outfit:
      return ([nil] + BotAvatarView.outfits.map(Optional.some)).map { worn in
        BotTileGridCell.Tile(
          mascot: mascot ?? "", color: color, outfit: worn, label: Self.outfitName(worn),
          checked: worn == outfit || (worn == nil && outfit.map(BotAvatarView.outfits.contains) == false)
        ) { [weak self] in
          self?.outfit = worn
          self?.rebuild()
        }
      }
    }
  }

  private static func colorName(_ hex: String) -> String {
    switch hex {
    case "#b3dbf4": String(localized: "bots.picture.colorSky", defaultValue: "Sky")
    case "#ffffff": String(localized: "bots.picture.colorWhite", defaultValue: "White")
    case "#c9b8e8": String(localized: "bots.picture.colorLavender", defaultValue: "Lavender")
    case "#f4c4cf": String(localized: "bots.picture.colorPink", defaultValue: "Pink")
    case "#f8cfa8": String(localized: "bots.picture.colorPeach", defaultValue: "Peach")
    case "#f6e3a1": String(localized: "bots.picture.colorButter", defaultValue: "Butter")
    case "#c5dfb5": String(localized: "bots.picture.colorSage", defaultValue: "Sage")
    case "#b5e3d8": String(localized: "bots.picture.colorMint", defaultValue: "Mint")
    case "#8fa3b8": String(localized: "bots.picture.colorSlate", defaultValue: "Slate")
    case "#3a3f4b": String(localized: "bots.picture.colorGraphite", defaultValue: "Graphite")
    case "#1f2126": String(localized: "bots.picture.colorInk", defaultValue: "Ink")
    default: hex
    }
  }

  private static func outfitName(_ id: String?) -> String {
    switch id {
    case "tie": String(localized: "bots.picture.outfitTie", defaultValue: "Tie")
    case "detective": String(localized: "bots.picture.outfitDetective", defaultValue: "Detective")
    case "hard-hat": String(localized: "bots.picture.outfitHardHat", defaultValue: "Hard hat")
    case "reviewer": String(localized: "bots.picture.outfitReviewer", defaultValue: "Reviewer")
    case "night-shift": String(localized: "bots.picture.outfitNightShift", defaultValue: "Night shift")
    case "artist": String(localized: "bots.picture.outfitArtist", defaultValue: "Artist")
    case "scientist": String(localized: "bots.picture.outfitScientist", defaultValue: "Scientist")
    case "party": String(localized: "bots.picture.outfitParty", defaultValue: "Party")
    case "security": String(localized: "bots.picture.outfitSecurity", defaultValue: "Security")
    default: String(localized: "bots.picture.outfitNone", defaultValue: "No outfit")
    }
  }

  private func makeNameCell() -> UITableViewCell {
    field.text = bot.name
    field.font = .systemFont(ofSize: 17)
    field.textColor = Palette.textPrimary
    field.placeholder = String(localized: "bots.new.namePlaceholder", defaultValue: "Name your bot")
    field.accessibilityLabel = String(localized: "bots.picture.nameLabel", defaultValue: "Bot name")
    field.clearButtonMode = .whileEditing
    field.returnKeyType = .done
    field.delegate = self
    field.addAction(
      UIAction { [weak self] _ in
        guard let self else { return }
        if self.field.markedTextRange == nil, let text = self.field.text, text.count > BotDraft.nameLimit {
          self.field.text = String(text.prefix(BotDraft.nameLimit))
        }
        self.update()
      }, for: .editingChanged)
    let cell = UITableViewCell()
    cell.backgroundColor = Palette.bgRaised
    cell.selectionStyle = .none
    cell.contentView.addSubview(field)
    field.pin(to: cell.contentView, insets: UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 12))
    field.heightAnchor.constraint(equalToConstant: 48).isActive = true
    return cell
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    textField.resignFirstResponder()
    return true
  }

  // MARK: Photo

  private func choosePhoto() {
    var configuration = PHPickerConfiguration()
    configuration.filter = .images
    let picker = PHPickerViewController(configuration: configuration)
    picker.delegate = self
    present(picker, animated: true)
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    guard let provider = results.first?.itemProvider else { return }
    busy = true
    update()
    provider.loadDataRepresentation(forTypeIdentifier: "public.image") { data, _ in
      let result = BotPhoto.square(data)
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.busy = false
        switch result {
        case .success(let png):
          self.photo = png
          self.mascot = nil
        case .failure(let problem): Toast.shared.show(problem.text, kind: .error)
        }
        self.rebuild()
      }
    }
  }

  // MARK: Done

  private func close() { dismiss(animated: true) }

  private func done() {
    guard !locked, !name.isEmpty else { return }
    var updates: [String: JSONValue] = [:]
    if name != bot.name { updates["name"] = .string(name) }
    if let mascot {
      if mascot != bot.mascotId { updates["avatar"] = .string("mascot:\(mascot)") }
      if color != bot.avatarColor, takes(HostCapability.botAvatarColor) { updates["avatarColor"] = color.map(JSONValue.string) ?? .null }
      if outfit != bot.avatarOutfit, takes(HostCapability.botAvatarOutfit) { updates["avatarOutfit"] = outfit.map(JSONValue.string) ?? .null }
    }
    // A mascot picked after the photo replaces it.
    let png = mascot == nil ? photo : nil
    guard !updates.isEmpty || png != nil else { return close() }
    busy = true
    update()
    Task {
      var saved = true
      if !updates.isEmpty { saved = await route.save(.object(updates)) }
      if saved, let png { saved = await route.upload(png) }
      busy = false
      update()
      if saved { close() }
    }
  }
}

/// A picked photo as the square 512 px PNG `bots.avatar.upload` takes (bot-avatar-photo.ts).
enum BotPhoto {
  enum Problem: Error {
    case tooBig, tooSmall, unreadable

    var text: String {
      switch self {
      case .tooBig: String(localized: "bots.picture.tooBig", defaultValue: "That image is over 10 MB.")
      case .tooSmall: String(localized: "bots.picture.tooSmall", defaultValue: "Too small. Use an image at least 128 px.")
      case .unreadable: String(localized: "bots.picture.unreadable", defaultValue: "Orca can't read that image. Try PNG or JPEG.")
      }
    }
  }

  private static let side: CGFloat = 512
  /// One request carries it: the relay's frame less room for the rest of the request, as base64.
  private static let mostBytes = (640 * 1024 - 16 * 1024) / 4 * 3

  static func square(_ data: Data?) -> Result<Data, Problem> {
    guard let data else { return .failure(.unreadable) }
    guard data.count <= 10 * 1024 * 1024 else { return .failure(.tooBig) }
    guard let image = UIImage(data: data) else { return .failure(.unreadable) }
    let short = min(image.size.width, image.size.height) * image.scale
    guard short >= 128 else { return .failure(.tooSmall) }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    func draw(_ side: CGFloat, _ body: @escaping (CGRect) -> Void) -> UIImage {
      UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
        body(CGRect(x: 0, y: 0, width: side, height: side))
      }
    }
    let cropped = draw(side) { box in
      let scale = box.width / min(image.size.width, image.size.height)
      let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
      image.draw(in: CGRect(x: (box.width - size.width) / 2, y: (box.height - size.height) / 2, width: size.width, height: size.height))
    }
    // A busy photo is softened until its PNG fits; the desktop still gets 512 px.
    var detail = side
    var current = cropped
    while detail >= 64 {
      guard let png = current.pngData() else { return .failure(.unreadable) }
      if png.count <= mostBytes { return .success(png) }
      detail = (detail * 0.8).rounded()
      let small = draw(detail) { cropped.draw(in: $0) }
      current = draw(side) { small.draw(in: $0) }
    }
    return .failure(.unreadable)
  }
}

/// Mascots, colours or outfits as tiles, seven across at most.
final class BotTileGridCell: UITableViewCell {
  struct Tile {
    let mascot: String
    let color: String?
    let outfit: String?
    let label: String
    let checked: Bool
    let pick: () -> Void
  }

  private var tiles: [Tile] = []
  private var buttons: [UIButton] = []
  private var faces: [BotAvatarView] = []
  private lazy var height = contentView.heightAnchor.constraint(equalToConstant: 200)
  private static let gap: CGFloat = Spacing.sm
  private static let margin: CGFloat = 16

  init() {
    super.init(style: .default, reuseIdentifier: nil)
    backgroundColor = Palette.bgRaised
    selectionStyle = .none
    height.priority = UILayoutPriority(999)
    height.isActive = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ tiles: [Tile], locked: Bool) {
    self.tiles = tiles
    while buttons.count < tiles.count {
      let index = buttons.count
      let button = UIButton()
      button.layer.cornerRadius = 12
      button.layer.borderColor = Palette.accentBlue.cgColor
      button.addAction(
        UIAction { [weak self] _ in
          guard let self, self.tiles.indices.contains(index) else { return }
          UISelectionFeedbackGenerator().selectionChanged()
          self.tiles[index].pick()
        }, for: .primaryActionTriggered)
      let face = BotAvatarView(size: 44)
      face.isUserInteractionEnabled = false
      face.translatesAutoresizingMaskIntoConstraints = false
      button.addSubview(face)
      NSLayoutConstraint.activate([
        face.centerXAnchor.constraint(equalTo: button.centerXAnchor), face.centerYAnchor.constraint(equalTo: button.centerYAnchor),
      ])
      contentView.addSubview(button)
      buttons.append(button)
      faces.append(face)
    }
    for (index, button) in buttons.enumerated() {
      button.isHidden = index >= tiles.count
      guard index < tiles.count else { continue }
      let tile = tiles[index]
      faces[index].show(mascot: tile.mascot, color: tile.color, outfit: tile.outfit)
      button.layer.borderWidth = tile.checked ? 2 : 0
      button.isEnabled = !locked
      button.accessibilityLabel = tile.label
      button.accessibilityTraits = tile.checked ? [.button, .selected] : .button
    }
    setNeedsLayout()
  }

  override func systemLayoutSizeFitting(
    _ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority, verticalFittingPriority vertical: UILayoutPriority
  ) -> CGSize {
    height.constant = place(width: targetSize.width)
    return CGSize(width: targetSize.width, height: height.constant)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    _ = place(width: contentView.bounds.width)
  }

  /// Six across would leave the last mascot on a row of its own.
  private func place(width: CGFloat) -> CGFloat {
    let room = width - Self.margin * 2
    guard room > 0 else { return 0 }
    let fit = max(1, Int((room + Self.gap) / (52 + Self.gap)))
    let columns = fit >= 7 ? 7 : min(fit, 5)
    let side = (room - Self.gap * CGFloat(columns - 1)) / CGFloat(columns)
    for (index, button) in buttons.enumerated() {
      button.frame = CGRect(
        x: Self.margin + CGFloat(index % columns) * (side + Self.gap), y: Self.margin + CGFloat(index / columns) * (56 + Self.gap),
        width: side, height: 56)
    }
    let rows = CGFloat((tiles.count + columns - 1) / columns)
    return rows * (56 + Self.gap) - Self.gap + Self.margin * 2
  }
}
