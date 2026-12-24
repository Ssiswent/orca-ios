import OrcaCore
import UIKit

/// A page of a bot's Settings that something outside opens straight away.
enum BotSettingsPage {
  case root, identity, agent, permissions, computer, lookAround, tidyUp, stale, connectors, whoCanAsk, soul, memory, skills, tools, sharing, original

  @MainActor func controller(_ route: BotRoute) -> UIViewController {
    switch self {
    case .root: BotSettingsViewController(route: route)
    case .identity: BotIdentityViewController(route: route)
    case .agent: BotAgentViewController(route: route)
    case .permissions: BotPermissionsViewController(route: route)
    case .computer: BotComputerViewController(route: route)
    case .lookAround: BotLookAroundViewController(route: route)
    case .tidyUp: BotTidyUpViewController(route: route)
    case .stale: BotStaleViewController(route: route)
    case .connectors: BotConnectorsViewController(route: route)
    case .whoCanAsk: BotWhoCanAskViewController(route: route)
    case .soul: BotSoulViewController(route: route)
    case .memory: BotMemoryViewController(route: route)
    case .skills: BotSkillsViewController(route: route)
    case .tools: BotToolsViewController(route: route)
    case .sharing: BotSharingViewController(route: route)
    case .original: BotOriginalViewController(route: route)
    }
  }
}

/// A Settings page of one bot: it follows the bot as saves and its desktop change it, says when the desktop is
/// away, and locks while a save runs.
class BotSettingsPageController: SettingsActionPageController {
  let route: BotRoute

  init(route: BotRoute) {
    self.route = route
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  var session: HostSession { route.session }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.backButtonDisplayMode = .minimal
  }

  override func updateProperties() {
    super.updateProperties()
    refresh()
  }

  /// Draws the page again from what it reads now.
  func refresh() {
    guard isViewLoaded, let bot = route.bot else { return }
    decor = [:]
    let typing = sections.flatMap(\.rows).lazy.compactMap { row -> BotFieldCell? in
      if case .custom(let cell) = row { cell as? BotFieldCell } else { nil }
    }.first { $0.field.isFirstResponder }
    sections = (route.online ? [] : [offlineSection]) + build(bot)
    // A reload takes the keyboard from the field being typed in.
    if let typing {
      tableView.layoutIfNeeded()
      if typing.window != nil { typing.field.becomeFirstResponder() }
    }
  }

  func build(_ bot: Bot) -> [Section] { [] }

  override var firstSection: Int { route.online ? 0 : 1 }

  private var offlineSection: Section {
    Section(rows: [
      .value(
        icon: .wifiOff, title: route.offlineText, value: String(localized: "common.retry", defaultValue: "Retry"),
        action: { [weak self] in
          guard let self else { return }
          Task { await self.session.refresh() }
        })
    ])
  }

  /// Saves and stays; the page redraws with what the desktop answered, or as it was.
  func save(_ updates: JSONValue) {
    Task {
      await route.save(updates)
      refresh()
    }
  }

  /// Saves a choice, then goes back to the page it was picked from.
  func saveAndReturn(_ updates: JSONValue) {
    Task { if await route.save(updates) { navigationController?.popViewController(animated: true) } else { refresh() } }
  }
}

/// The one-line states under Settings rows (shared/bots/bot-settings-row-lines.ts).
enum BotSettingsText {
  static let off = String(localized: "bots.settingsPage.off", defaultValue: "Off")

  static func every(_ value: String) -> String {
    switch value {
    case "every-2h": String(localized: "bots.lookAroundEvery.every2h", defaultValue: "Every 2 hours, 8 AM to 8 PM")
    case "twice-daily": String(localized: "bots.lookAroundEvery.twiceDaily", defaultValue: "Twice a day, 8 AM and 1 PM")
    case "mornings": String(localized: "bots.lookAroundEvery.mornings", defaultValue: "Each morning at 8 AM")
    default: String(localized: "bots.lookAroundEvery.every4h", defaultValue: "Every 4 hours, 8 AM to 8 PM")
    }
  }

  static func lookAround(_ setting: BotLookAround, lastLookedAt: Double?) -> String {
    guard setting.on else { return off }
    guard let lastLookedAt, lastLookedAt > 0 else { return every(setting.every) }
    return every(setting.every) + " · "
      + String(localized: "bots.settingsPage.lastLooked", defaultValue: "last looked \(when(lastLookedAt))")
  }

  static func tidyUp(_ setting: BotTidyUp, lastTidiedAt: Double?) -> String {
    guard setting.on else { return off }
    let time = time(setting.at)
    let every = setting.every == "night"
      ? String(localized: "bots.settings.tidyEveryDayLine", defaultValue: "Every day after \(time)")
      : String(localized: "bots.settings.tidyEveryWeekLine", defaultValue: "Every 7 days after \(time)")
    guard let lastTidiedAt else { return every }
    return every + " · " + String(localized: "bots.settingsPage.lastTidied", defaultValue: "last tidied \(day(lastTidiedAt))")
  }

  static func time(_ at: String) -> String { BotTidyUp.date(at).formatted(date: .omitted, time: .shortened) }

  /// "12:04 PM" today, "yesterday 4:12 PM", then "Oct 29".
  static func when(_ milliseconds: Double) -> String {
    let date = Date(timeIntervalSince1970: milliseconds / 1000)
    let time = date.formatted(date: .omitted, time: .shortened)
    if Calendar.current.isDateInToday(date) { return time }
    if Calendar.current.isDateInYesterday(date) {
      return String(localized: "bots.settingsPage.yesterdayAt", defaultValue: "yesterday \(time)")
    }
    return date.formatted(.dateTime.month(.abbreviated).day())
  }

  private static func day(_ milliseconds: Double) -> String {
    let date = Date(timeIntervalSince1970: milliseconds / 1000)
    if Calendar.current.isDateInToday(date) { return String(localized: "bots.settingsPage.today", defaultValue: "today") }
    if Calendar.current.isDateInYesterday(date) { return String(localized: "bots.settingsPage.yesterday", defaultValue: "yesterday") }
    return date.formatted(.dateTime.month(.abbreviated).day())
  }

  static func stale(_ stale: BotItemsStale) -> String {
    guard let days = stale.days else { return String(localized: "bots.settings.staleNever", defaultValue: "Never") }
    return String(localized: "bots.settings.staleDays", defaultValue: "\(Int(days)) days")
  }

  /// "Slack 2 with access · 1 request"; "Only you" with nobody added.
  static func whoCanAsk(_ members: [BotMember], requests: Int) -> String {
    var parts = ["github", "slack", "linear", "discord", "imessage", "telegram", "lark"].compactMap { source -> String? in
      let people = members.filter { $0.source == source }.count
      guard people > 0 else { return nil }
      return String(localized: "bots.settings.withAccess", defaultValue: "\(BotConnectorName.of(source)) \(String(people)) with access")
    }
    if requests > 0 { parts.append(String(localized: "bots.settings.requests", defaultValue: "\(requests) requests")) }
    return parts.isEmpty ? String(localized: "bots.settings.onlyYou", defaultValue: "Only you") : parts.joined(separator: " · ")
  }

  static func permission(_ mode: BotPermissionMode) -> String {
    switch mode {
    case .ask: String(localized: "components.native-chat.composer.permissionAsk", defaultValue: "Ask for approval")
    case .acceptEdits: String(localized: "components.native-chat.composer.permissionAcceptEdits", defaultValue: "Accept edits")
    case .auto: String(localized: "components.native-chat.composer.permissionAuto", defaultValue: "Approve for me")
    case .fullAccess: String(localized: "components.native-chat.composer.permissionFullAccess", defaultValue: "Full access")
    }
  }

  static func permissionDetail(_ mode: BotPermissionMode, agent: String) -> String {
    switch mode {
    case .ask:
      agent == "claude"
        ? String(
          localized: "components.native-chat.composer.permissionAskDescription",
          defaultValue: "Asks before edits and commands your settings don't allow")
        : String(
          localized: "components.native-chat.composer.permissionAskSharedDescription",
          defaultValue: "Asks before edits or commands it isn't already allowed to make")
    case .acceptEdits:
      agent == "antigravity"
        ? String(
          localized: "components.native-chat.composer.permissionAcceptEditsAntigravityDescription",
          defaultValue: "Approves file edits; asks for the rest")
        : String(
          localized: "components.native-chat.composer.permissionAcceptEditsDescription",
          defaultValue: "Approves file edits and file commands; asks for the rest")
    case .auto:
      String(
        localized: "components.native-chat.composer.permissionAutoDescription", defaultValue: "Reviews approval requests for you")
    case .fullAccess:
      agent == "codex"
        ? String(
          localized: "components.native-chat.composer.permissionFullAccessCodexDescription",
          defaultValue: "Never asks; can edit any file and use the network")
        : agent == "claude"
          ? String(
            localized: "components.native-chat.composer.permissionFullAccessDescription",
            defaultValue: "Never asks; in chats, not even for your ask rules and hooks")
          : String(
            localized: "components.native-chat.composer.permissionFullAccessSharedDescription",
            defaultValue: "Never asks before edits or commands")
    }
  }
}

/// A bot's Settings (bots/MobileBotSettingsRoot.tsx).
final class BotSettingsViewController: BotSettingsPageController {
  private let avatar = BotAvatarView(size: 40)
  private lazy var identityCell = makeIdentityCell()
  private let nameLabel = TextLabel(size: 15, weight: .medium)
  private let identityLine = TextLabel(size: 13, color: Palette.textSecondary, lines: 2)
  private var tidied: BotTidyUp.Status?
  private weak var deleteCell: UITableViewCell?

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.sheet.settings", defaultValue: "Settings")
    route.home.open()
    route.tools.read()
    route.connectors.readHooks()
    Task {
      tidied = try? await session.api.botTidyUp(botId: route.botId)
      refresh()
    }
  }

  override func build(_ bot: Bot) -> [Section] {
    avatar.show(bot, session: session)
    nameLabel.text = bot.name
    let state = bot.paused
      ? String(localized: "bots.settings.paused", defaultValue: "Paused") : String(localized: "bots.settings.active", defaultValue: "Active")
    identityLine.text = "\(BotRowText.agentName(bot.agent)) · \(state) · \(session.name)"
    identityCell.accessibilityLabel = String(
      localized: "bots.settings.editIdentity", defaultValue: "Edit \(bot.name)’s name and picture")

    let modes = BotPermissionMode.modes(of: bot.agent)
    let mode = bot.permissionMode.flatMap(BotPermissionMode.init)
    let model = bot.launchModel ?? String(localized: "bots.settings.chatDefault", defaultValue: "your chat default")
    var agentRows: [Row] = [
      .value(
        title: String(localized: "bots.settings.agentAndModel", defaultValue: "Agent and model"),
        subtitle: "\(BotRowText.agentName(bot.agent)) · \(model)", navigates: true
      ) { [weak self] in self?.open(.agent) },
      modes.isEmpty
        ? .value(
          title: String(localized: "bots.settings.permissions", defaultValue: "Permissions"),
          subtitle: BotSettingsText.permission(.fullAccess) + " · " + BotSettingsText.permissionDetail(.fullAccess, agent: bot.agent))
        : .value(
          title: String(localized: "bots.settings.permissions", defaultValue: "Permissions"),
          value: mode.map(BotSettingsText.permission) ?? String(localized: "bots.settings.sameAsChats", defaultValue: "Same as chats"),
          navigates: true
        ) { [weak self] in self?.open(.permissions) },
      .value(
        title: String(localized: "bots.settings.computer", defaultValue: "Computer"), value: session.name, navigates: true
      ) { [weak self] in self?.open(.computer) },
    ]
    agentRows.append(
      .toggle(
        title: String(localized: "bots.settings.active", defaultValue: "Active"),
        subtitle: String(localized: "bots.settings.activeDetail", defaultValue: "Answers messages and runs automations."),
        isOn: !bot.paused, enabled: !route.locked
      ) { [weak self] in self?.save(["paused": .bool(!$0)]) })

    var schedule: [Row] = []
    if bot.looksAround {
      schedule.append(
        .value(
          title: String(localized: "bots.lookAround.title", defaultValue: "Look around"),
          subtitle: BotSettingsText.lookAround(bot.lookAround, lastLookedAt: route.activity?.upNext?.lastLookedAt), navigates: true
        ) { [weak self] in self?.open(.lookAround) })
    }
    if bot.tidiesMemory {
      schedule.append(
        .value(
          title: String(localized: "bots.tidyUp.title", defaultValue: "Memory upkeep"),
          subtitle: BotSettingsText.tidyUp(bot.tidyUp, lastTidiedAt: tidied?.last?.at), navigates: true
        ) { [weak self] in self?.open(.tidyUp) })
    }

    let requests = session.botReads.access.filter { $0.botId == bot.id }.count
    var access: [Row] = accessRows(bot)
    access.insert(
      .value(
        title: String(localized: "bots.settings.whoCanAsk", defaultValue: "Who can ask"),
        subtitle: BotSettingsText.whoCanAsk(bot.members, requests: requests), navigates: true
      ) { [weak self] in self?.open(.whoCanAsk) }, at: 0)
    let connectors = bot.connectorServices + (route.connectors.hooks?.isEmpty == false ? [ConnectorText.webhooks] : [])
    access.insert(
      .value(
        title: String(localized: "settings.bots.connectors", defaultValue: "Connectors"),
        subtitle: connectors.isEmpty ? nil : connectors.joined(separator: ", "), navigates: true
      ) { [weak self] in self?.open(.connectors) }, at: 0)

    var sections = [Section(rows: [.custom(identityCell)] + originalRows(bot))]
    sections.append(Section(header: String(localized: "bots.settings.agent", defaultValue: "Agent"), rows: agentRows))
    if !schedule.isEmpty {
      sections.append(Section(header: String(localized: "bots.settings.schedule", defaultValue: "Schedule"), rows: schedule))
    }
    sections.append(
      Section(
        header: String(localized: "bots.settings.items", defaultValue: "Items"),
        rows: [
          .value(
            title: String(localized: "bots.settings.staleTitle", defaultValue: "Mark items stale after"),
            value: BotSettingsText.stale(bot.itemsStale), navigates: true
          ) { [weak self] in self?.open(.stale) }
        ]))
    sections += knowledgeSections(bot)
    sections.append(Section(header: String(localized: "bots.settings.access", defaultValue: "Access"), rows: access))
    sections += sharingSections(bot)
    sections.append(notifications(bot))
    sections.append(
      Section(rows: [
        .button(
          title: String(localized: "bots.settings.deleteBot", defaultValue: "Delete bot…"), destructive: true, enabled: !route.locked
        ) { [weak self] in self?.confirmDelete() }
      ]))
    return sections
  }

  private func notifications(_ bot: Bot) -> Section {
    func row(_ title: String, _ detail: String, _ key: WritableKeyPath<BotNotifications, Bool>) -> Row {
      .toggle(title: title, subtitle: detail, isOn: bot.notifications[keyPath: key], enabled: !route.locked) { [weak self] isOn in
        var next = bot.notifications
        next[keyPath: key] = isOn
        self?.save(["notifications": next.json])
      }
    }
    return Section(
      header: String(localized: "bots.settings.notifications", defaultValue: "Notifications"),
      rows: [
        row(
          String(localized: "bots.settings.needsPermission", defaultValue: "Needs permission"),
          String(localized: "bots.settings.needsPermissionDetail", defaultValue: "When it or a worker needs your approval."),
          \.needsPermission),
        row(
          String(localized: "bots.settings.taskComplete", defaultValue: "Task complete"),
          String(localized: "bots.settings.taskCompleteDetail", defaultValue: "A thread, automation or worker finishes."),
          \.taskComplete),
        row(
          String(localized: "bots.settings.couldNotFinish", defaultValue: "Couldn’t finish"),
          String(localized: "bots.settings.couldNotFinishDetail", defaultValue: "An automation run or worker fails."),
          \.couldNotFinish),
      ])
  }

  private func makeIdentityCell() -> UITableViewCell {
    let cell = UITableViewCell()
    cell.backgroundColor = Palette.bgRaised
    cell.accessoryType = .disclosureIndicator
    let text = UIStackView(arrangedSubviews: [nameLabel, identityLine])
    text.axis = .vertical
    text.spacing = 2
    let row = UIStackView(arrangedSubviews: [avatar, text])
    row.spacing = Spacing.md
    row.alignment = .center
    cell.contentView.addSubview(row)
    row.pin(to: cell.contentView, insets: UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 0))
    cell.isAccessibilityElement = true
    cell.accessibilityTraits = .button
    return cell
  }

  func open(_ page: BotSettingsPage) { push(page.controller(route)) }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    if tableView.cellForRow(at: indexPath) === identityCell {
      tableView.deselectRow(at: indexPath, animated: true)
      return present(BotIdentityViewController.sheet(route: route), animated: true)
    }
    super.tableView(tableView, didSelectRowAt: indexPath)
  }

  override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
    if case .custom = sections[indexPath.section].rows[indexPath.row] { return true }
    return super.tableView(tableView, shouldHighlightRowAt: indexPath)
  }

  // MARK: Delete

  private func confirmDelete() {
    guard let bot = route.bot else { return }
    let path = session.worktree(id: bot.homeWorktreeId)?.path ?? bot.folder
    confirm(
      title: String(localized: "bots.settings.deleteTitle", defaultValue: "Delete \(bot.name)?"),
      message: path.isEmpty
        ? String(
          localized: "bots.settings.deleteDetailNoPath", defaultValue: "Its folder stays on \(session.name), with its soul and memory.")
        : String(localized: "bots.settings.deleteDetail", defaultValue: "Its folder stays at \(path), with its soul and memory."),
      action: String(localized: "bots.settings.deleteConfirm", defaultValue: "Delete bot"), at: tapped
    ) { [weak self] in self?.delete(bot) }
  }

  private func delete(_ bot: Bot) {
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    Task {
      do {
        try await session.api.deleteBot(botId: bot.id)
        // The panel sees its bot gone and leaves for the list.
        navigationController?.popToViewController(
          navigationController?.viewControllers.last { $0 is BotPanelViewController } ?? self, animated: false)
        session.removeBot(id: bot.id)
      } catch {
        let refusal = (error as? RPCError)?.message ?? ""
        let text = !route.online
          ? route.offlineText
          : refusal.localizedCaseInsensitiveContains("unsaved")
            ? String(
              localized: "bots.settings.deleteUnsavedDrafts",
              defaultValue: "Its folder has unsaved editor changes. Save or close them on \(session.name), then delete again.")
            : String(localized: "bots.settings.deleteFailed", defaultValue: "Something went wrong. Try again.")
        Toast.shared.show(text, kind: .error)
      }
    }
  }
}

/// How long an untouched item waits before Stale.
final class BotStaleViewController: BotSettingsPageController {
  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.settings.staleTitle", defaultValue: "Mark items stale after")
  }

  override func build(_ bot: Bot) -> [Section] {
    [
      Section(
        footer: String(
          localized: "bots.settings.staleDetail",
          defaultValue: "No activity for this long. Planned items get 3 times as long."),
        rows: BotItemsStale.allCases.map { choice in
          .check(title: BotSettingsText.stale(choice), checked: bot.itemsStale == choice, enabled: !route.locked) { [weak self] in
            self?.saveAndReturn(["itemsStale": choice.json])
          }
        })
    ]
  }
}

/// What new sessions may do before asking.
final class BotPermissionsViewController: BotSettingsPageController {
  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.settings.permissions", defaultValue: "Permissions")
  }

  override func build(_ bot: Bot) -> [Section] {
    let current = bot.permissionMode.flatMap(BotPermissionMode.init)
    let chats = Row.check(
      title: String(localized: "bots.settings.sameAsChats", defaultValue: "Same as chats"),
      subtitle: String(localized: "bots.settings.sameAsChatsDetail", defaultValue: "Uses your chat permission setting."),
      checked: current == nil, enabled: !route.locked
    ) { [weak self] in self?.saveAndReturn(["permissionMode": .null]) }
    return [
      Section(
        footer: String(
          localized: "bots.settings.permissionsDetail",
          defaultValue: "The starting permission for new sessions. Anything beyond it asks in the session."),
        rows: [chats]
          + BotPermissionMode.modes(of: bot.agent).map { mode in
            .check(
              title: BotSettingsText.permission(mode), subtitle: BotSettingsText.permissionDetail(mode, agent: bot.agent),
              checked: current == mode, enabled: !route.locked
            ) { [weak self] in self?.saveAndReturn(["permissionMode": .string(mode.rawValue)]) }
          })
    ]
  }
}

/// The computer a bot lives on, its Orca account and folder.
final class BotComputerViewController: BotSettingsPageController {
  private enum Account {
    case checking
    case answered(state: String?, email: String?)
  }

  private var account = Account.checking
  private var copied = false

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.settings.computer", defaultValue: "Computer")
    Task {
      let answer = await session.api.orcaAccount()
      account = .answered(state: answer?.state, email: answer?.email)
      refresh()
    }
  }

  override func build(_ bot: Bot) -> [Section] {
    var rows: [Row] = [
      .value(
        icon: .laptop, title: session.name,
        subtitle: String(localized: "bots.settings.computerDetail", defaultValue: "Runs this bot’s chats, tools and automations"))
    ]
    let value: String? = switch account {
    case .checking: String(localized: "bots.settings.accountChecking", defaultValue: "Checking…")
    case .answered("signed-in", let email?): email
    case .answered("signed-in", nil): String(localized: "bots.settings.signInChanged", defaultValue: "Orca sign-in changed")
    case .answered("signed-out", _): String(localized: "bots.settings.signedOut", defaultValue: "Signed out of Orca")
    case .answered: nil
    }
    if let value {
      rows.append(.value(title: String(localized: "bots.settings.orcaAccount", defaultValue: "Orca account"), value: value))
    }
    let path = session.worktree(id: bot.homeWorktreeId)?.path ?? bot.folder
    if !path.isEmpty {
      rows.append(
        .value(
          title: String(localized: "bots.settings.folder", defaultValue: "Folder"),
          value: copied
            ? String(localized: "common.copied", defaultValue: "Copied")
            : String(localized: "bots.settings.copyPath", defaultValue: "Copy path"), subtitle: path
        ) { [weak self] in
          UIPasteboard.general.string = path
          UINotificationFeedbackGenerator().notificationOccurred(.success)
          self?.copied = true
          self?.refresh()
        })
    }
    return [
      Section(
        footer: String(
          localized: "bots.settings.computerFoot", defaultValue: "Its connectors, tools and files live on \(session.name)."), rows: rows)
    ]
  }
}
