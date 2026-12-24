import OrcaCore
import UIKit

/// A part of a shared bot as its review lists it.
enum BotShareReviewList { case skills, automations, tools, accounts, memory, check, leftOut }

@MainActor
extension BotShareReviewList {
  var title: String {
    switch self {
    case .skills: BotShareText.skills
    case .automations: BotShareText.automations
    case .tools: BotShareText.tools
    case .accounts: String(localized: "bots.share.review.accounts", defaultValue: "Accounts to connect")
    case .memory: BotShareText.memory
    case .check: BotShareText.safetyCheck
    case .leftOut: String(localized: "bots.share.review.leftOut", defaultValue: "Left out")
    }
  }
}

extension BotShareReview {
  var accounts: [String] { connectors.map { BotTemplate.connectorNames[$0] ?? $0 } }

  /// The worst flag on the pages under `prefix`.
  func flag(under prefix: String) -> BotShareFlag.Kind? {
    let kinds = spots.filter { $0.part?.hasPrefix(prefix) == true }.map(\.flag.kind)
    return kinds.contains(.secret) ? .secret : kinds.first
  }
}

/// A shared bot's review, read by the owner of the copy to be made, or by one who has made it (MobileBotShareReview.tsx).
extension SettingsActionPageController {
  func byline(_ review: BotShareReview) -> String {
    let who = review.publisher ?? BotShareText.someone
    let date = review.publishedAt?.formatted(.dateTime.month(.abbreviated).day().year()) ?? ""
    return String(localized: "bots.share.review.byline", defaultValue: "\(who) · \(date) · Not reviewed")
  }

  func open(_ list: BotShareReviewList, of review: BotShareReview, receive: BotShareReceive?) {
    push(BotShareReviewListViewController(list: list, review: review, receive: receive))
  }

  func open(_ page: BotSharePartPage, of review: BotShareReview) {
    push(BotShareFilesViewController(page: page) { review.files(of: page.part) })
  }

  /// The page that shows a flag; a setup-note flag shows in Accounts to connect.
  func flagAction(_ spot: BotShareFlagSpot, of review: BotShareReview, receive: BotShareReceive?) -> (() -> Void)? {
    if spot.flag.place == "bot.json#setupNote" { return { [weak self] in self?.open(.accounts, of: review, receive: receive) } }
    guard var page = BotSharePartPage(spot), !page.part.hasPrefix("tool:") else { return nil }
    // A skill's page is the skill, as its row in Skills opens it.
    if page.part.hasPrefix("skill:") { page.title = String(page.part.dropFirst("skill:".count)) }
    return { [weak self] in self?.open(page, of: review) }
  }

  /// One row per part of the review, each opening the exact text Create writes.
  func overview(_ review: BotShareReview, receive: BotShareReceive?) -> [Styled] {
    func row(_ title: String, _ value: String, _ flag: BotShareFlag.Kind?, _ action: (() -> Void)?) -> Styled {
      var mark: UIImageView?
      if let flag {
        mark = UIImageView(image: BotShareText.icon(flag).tinted(BotShareText.color(flag)))
        mark?.isAccessibilityElement = true
        mark?.accessibilityLabel = BotShareText.flag(flag)
      }
      // The mark takes the chevron's place, so its value goes under the title.
      return mark == nil && value.count <= 16
        ? (.value(title: title, value: value, navigates: action != nil, action: action), nil)
        : (.value(title: title, subtitle: value, navigates: action != nil, action: action), Decor(accessory: mark))
    }
    func list(_ list: BotShareReviewList, _ shows: Bool) -> (() -> Void)? {
      shows ? { [weak self] in self?.open(list, of: review, receive: receive) } : nil
    }
    func count(_ value: Int) -> String {
      value > 0 ? String(value) : String(localized: "bots.share.review.none", defaultValue: "None")
    }
    let spots = review.spots
    var rows: [Styled] = []
    if let first = spots.first {
      let secret = spots.contains { $0.flag.kind == .secret }
      let place = first.part.flatMap { $0.hasPrefix("skill:") ? String($0.dropFirst("skill:".count)) : nil } ?? first.place
      let kind = BotShareText.flag(first.flag.kind)
      rows.append(
        (
          .value(
            icon: .shieldAlert, title: BotShareText.safetyCheck,
            subtitle: spots.count == 1
              ? String(localized: "bots.share.review.flagIn", defaultValue: "\(kind) in \(place)") : BotShareText.check(spots),
            navigates: true,
            action: (spots.count == 1 ? flagAction(first, of: review, receive: receive) : nil) ?? list(.check, true)),
          Decor(image: (secret ? Lucide.shieldAlert : .triangleAlert).tinted(secret ? Palette.statusRed : Palette.statusAmber))
        ))
    }
    let soul = review.files(of: "soul").first.map { $0.text?.isEmpty == false ? $0.lines.count : 0 } ?? 0
    rows.append(
      row(BotShareText.soul, BotShareText.lines(soul), review.flag(under: "soul")) { [weak self] in
        self?.open(.soul(lines: soul), of: review)
      })
    rows.append(row(BotShareText.skills, count(review.skills.count), review.flag(under: "skill:"), list(.skills, !review.skills.isEmpty)))
    let automations = review.schedules.count + review.events.count
    rows.append(
      row(
        BotShareText.automations, count(automations), review.flag(under: "schedule:") ?? review.flag(under: "event:"),
        list(.automations, automations > 0)))
    rows.append(row(BotShareText.tools, count(review.tools.count), nil, list(.tools, !review.tools.isEmpty)))
    let accounts = review.accounts
    let hasNote = review.setupNote?.isEmpty == false
    rows.append(
      row(
        BotShareReviewList.accounts.title, accounts.isEmpty ? count(0) : accounts.joined(separator: ", "),
        review.spots.first { $0.flag.place == "bot.json#setupNote" }?.flag.kind, list(.accounts, !accounts.isEmpty || hasNote)))
    let notes = review.memory.count
    rows.append(
      row(
        BotShareText.memory,
        notes == 0
          ? count(0)
          : notes == 1
            ? String(localized: "bots.share.review.oneNote", defaultValue: "1 note")
            : String(localized: "bots.share.review.notes", defaultValue: "\(notes) notes"), review.flag(under: "memory:"),
        list(.memory, notes > 0)))
    if !review.leftOut.isEmpty { rows.append(row(BotShareReviewList.leftOut.title, count(review.leftOut.count), nil, list(.leftOut, true))) }
    return rows
  }

  /// The tools a bot from the link may contact, each the owner's own yes.
  func toolTicks(_ review: BotShareReview, _ receive: BotShareReceive) -> [Styled] {
    review.tools.map { tool in
      tickRow(
        String(localized: "bots.share.review.contact", defaultValue: "Let it contact \(tool.host)"), subtitle: tool.name,
        on: receive.ticked.contains(tool.id),
        toggle: { on in if on { receive.ticked.insert(tool.id) } else { receive.ticked.remove(tool.id) } })
    }
  }
}

/// A received link's review: who shared it, the safety check and one row per part, then Create bot….
final class BotShareReviewViewController: SettingsActionPageController {
  private let receive: BotShareReceive
  /// Back at the paste field, with why.
  private let onFailed: (String) -> Void
  private let avatar = BotAvatarView(size: 72)
  private lazy var hero = BotShareHeroView(avatar: avatar, purposeLines: 3)
  private let foot = BotShareFootView()

  init(receive: BotShareReceive, onFailed: @escaping (String) -> Void) {
    self.receive = receive
    self.onFailed = onFailed
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.share.receive.sharedBot", defaultValue: "Shared bot")
    navigationItem.largeTitleDisplayMode = .never
    navigationItem.backButtonDisplayMode = .minimal
  }

  override func updateProperties() {
    super.updateProperties()
    guard let review = receive.review else { return }
    decor = [:]
    avatar.show(review)
    hero.show(name: review.name, purpose: review.purpose, byline: byline(review))
    var sections = [Section(footerView: hero, rows: [])]
    add(overview(review, receive: receive), to: &sections)
    if receive.updated || receive.reading {
      let who = review.publisher ?? String(localized: "bots.share.review.theSharer", defaultValue: "The sharer")
      foot.show(
        hint: receive.updated
          ? String(localized: "bots.share.review.updated", defaultValue: "\(who) updated this bot. Review it again.") : nil,
        button: String(localized: "bots.share.review.reviewAgain", defaultValue: "Review again"), busy: receive.reading
      ) { [weak self] in self?.readAgain() }
    } else {
      foot.show(hint: nil, button: String(localized: "bots.share.review.createBot", defaultValue: "Create bot…")) { [weak self] in
        guard let self else { return }
        push(BotShareCreateViewController(receive: receive, review: self))
      }
    }
    sections.append(Section(footerView: foot, rows: []))
    self.sections = sections
  }

  func readAgain() {
    guard let shareId = receive.review?.shareId else { return }
    Task { settle(await receive.read(shareId, again: true)) }
  }

  /// Shows what reading the link again came to.
  func settle(_ outcome: BotShareReceive.Outcome) {
    switch outcome {
    case .review, .replaced: break
    case .stopped: showStopped()
    case .failed(let reason): onFailed(reason)
    }
  }

  /// The link is gone; back goes to the paste field.
  func showStopped() {
    guard let navigationController, let index = navigationController.viewControllers.firstIndex(of: self) else { return }
    navigationController.setViewControllers(
      Array(navigationController.viewControllers.prefix(index)) + [BotShareNoticeViewController()], animated: true)
  }
}

/// One part of a review: its items, and each item's exact text as Create writes it (MobileBotShareReviewPages.tsx).
final class BotShareReviewListViewController: SettingsActionPageController {
  private let list: BotShareReviewList
  private let review: BotShareReview
  /// Whose ticks the tools take; nil for an original only looked at.
  private let receive: BotShareReceive?

  init(list: BotShareReviewList, review: BotShareReview, receive: BotShareReceive?) {
    self.list = list
    self.review = review
    self.receive = receive
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = list.title
    navigationItem.backButtonDisplayMode = .minimal
  }

  private func item(_ title: String, _ subtitle: String?, value: String? = nil, page: BotSharePartPage) -> Styled {
    (
      .value(title: title, value: value, subtitle: subtitle, navigates: true) { [weak self] in
        guard let self else { return }
        open(page, of: review)
      }, nil
    )
  }

  override func updateProperties() {
    super.updateProperties()
    decor = [:]
    var sections: [Section] = []
    switch list {
    case .skills: add(review.skills.map(skill), to: &sections)
    case .automations:
      add(
        review.schedules.map { schedule in
          let when = AutomationWhenRows.label(schedule.rrule)
          return item(
            schedule.name, when, value: String(localized: "bots.share.review.off", defaultValue: "Off"),
            page: .init(part: "schedule:\(schedule.id)", title: schedule.name, detail: when))
        }
          + review.events.map { event in
            let start = BotAutomationText.event(source: event.source, event: event.event).localizedLowercase
            let when = String(localized: "bots.share.review.suggested", defaultValue: "Suggested · \(start)")
            return item(event.name, when, page: .init(part: "event:\(event.id)", title: event.name, detail: when))
          }, to: &sections)
    case .tools:
      add(receive.map { toolTicks(review, $0) } ?? review.tools.map { (.value(title: $0.name, subtitle: $0.host), nil) }, to: &sections)
    case .accounts:
      if !review.accounts.isEmpty { add(review.accounts.map { (.value(title: $0), nil) }, to: &sections) }
      if let note = review.files(of: "note").first {
        let flags = Dictionary(note.flags.map { ($0.line, $0.kind) }) { a, b in a == .secret ? a : b }
        let kinds = BotShareFlag.Kind.allCases.filter { flags.values.contains($0) }
        sections.append(
          Section(
            header: BotShareText.setupNote, footerView: kinds.isEmpty ? nil : BotShareFlagLines(kinds),
            rows: note.lines.enumerated().map { index, line in
              let cell = BotShareLineCell(style: .default, reuseIdentifier: nil)
              cell.show(line, number: index + 1, flag: flags[index + 1])
              return .custom(cell)
            }))
      }
    case .memory: add(memory, to: &sections)
    case .check: add(review.spots.map { flagRow($0, open: flagAction($0, of: review, receive: receive)) }, to: &sections)
    case .leftOut: add(review.leftOut.map { (.value(title: $0, subtitle: BotShareText.notIncluded), nil) }, to: &sections)
    }
    self.sections = sections
  }

  private func skill(_ name: String) -> Styled {
    let page = BotSharePartPage(part: "skill:\(name)", title: name, showsNames: true)
    let flags = review.spots.filter { $0.part == page.part }.map(\.flag)
    guard let first = flags.first else {
      let count = review.files(of: page.part).count
      return item(name, String(localized: "bots.share.review.files", defaultValue: "\(count) files"), page: page)
    }
    let kind = BotShareText.flag(first.kind)
    let line = first.line.map { String(localized: "bots.share.review.flagLine", defaultValue: "\(kind), line \(String($0))") } ?? kind
    var row = item(name, line, page: page)
    row.decor = Decor(lineColor: flags.contains { $0.kind == .secret } ? Palette.statusRed : Palette.statusAmber)
    return row
  }

  private var memory: [Styled] {
    var rows = review.memory.map { topic -> Styled in
      let page = BotSharePartPage(part: "memory:\(topic)", title: topic, detail: BotShareText.memory)
      let flag = review.flag(under: page.part)
      var row = item(topic, flag.map(BotShareText.flag), page: page)
      if let flag { row.decor = Decor(lineColor: BotShareText.color(flag)) }
      return row
    }
    if !review.files(of: "memory-index").isEmpty {
      let line = String(localized: "bots.share.review.memoryIndex", defaultValue: "Its memory index, with the shared notes")
      rows.append(item("MEMORY.md", line, page: .init(part: "memory-index", title: "MEMORY.md", detail: line)))
    }
    return rows
  }
}

/// New bot from a reviewed link (MobileBotShareCreate.tsx): its picture, name, desktop and agent, how much it may run
/// without asking, and the tools it may contact.
final class BotShareCreateViewController: SettingsActionPageController {
  private let receive: BotShareReceive
  private weak var reviewPage: BotShareReviewViewController?
  private let header = BotPictureHeader()
  private let nameCell = BotFieldCell(
    placeholder: String(localized: "bots.new.namePlaceholder", defaultValue: "Name your bot"),
    label: String(localized: "bots.picture.nameLabel", defaultValue: "Bot name"))
  private var creating = false
  private var error: String?

  init(receive: BotShareReceive, review: BotShareReviewViewController) {
    self.receive = receive
    reviewPage = review
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.new.title", defaultValue: "New bot")
    if let review = receive.review {
      let who = review.publisher ?? ""
      navigationItem.subtitle = review.publisher == nil
        ? String(localized: "bots.share.receive.originAnonymous", defaultValue: "From a shared link")
        : String(localized: "bots.share.receive.origin", defaultValue: "From \(who)’s link")
    }
    let create = String(localized: "bots.new.create", defaultValue: "Create")
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      title: create, image: nil, primaryAction: UIAction(title: create) { [weak self] _ in self?.create() })
    navigationItem.rightBarButtonItem?.style = .prominent
    header.onShuffle = { [weak self] in
      guard let self, !creating else { return }
      let shown = receive.chosenMascot ?? receive.sharedMascot
      receive.mascot = BotAvatarView.mascotIds.filter { $0 != shown }.randomElement()
    }
    tableView.tableHeaderView = header
    tableView.keyboardDismissMode = .interactive
    nameCell.onChange = { [weak self] text in
      guard let self else { return }
      let kept = String(text.prefix(BotDraft.nameLimit))
      if kept != text { nameCell.text = kept }
      receive.name = kept
    }
    nameCell.onReturn = { [weak self] in self?.create() }
  }

  private var hasName: Bool { !receive.shownName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  override func updateProperties() {
    super.updateProperties()
    refresh()
  }

  private func refresh() {
    guard let review = receive.review else { return }
    navigationItem.rightBarButtonItem?.isEnabled = hasName && receive.ready && !creating
    isModalInPresentation = creating
    navigationItem.hidesBackButton = creating
    if let mascot = receive.chosenMascot { header.avatar.show(mascot: mascot) } else { header.avatar.show(review) }
    nameCell.text = receive.shownName
    nameCell.field.isEnabled = !creating
    decor = [:]
    let typing = nameCell.field.isFirstResponder
    var form: [Row] = [.custom(nameCell)]
    if receive.sessions.count > 1 {
      form.append(
        .menu(
          icon: .monitor, title: String(localized: "bots.new.runsOn", defaultValue: "Runs on"), value: receive.session.name,
          options: receive.sessions.map { host in
            let refusal = BotDirectory.refusal(host)
            return Option(title: host.name, subtitle: refusal, selected: host === receive.session, enabled: refusal == nil) { [weak self] in
              self?.move(to: host)
            }
          }, enabled: !creating))
    }
    form.append(agentRow)
    form.append(
      .menu(
        title: String(localized: "bots.settings.permissions", defaultValue: "Permissions"), value: receive.permission.title,
        options: BotShareReceive.Permission.allCases.map { choice in
          Option(title: choice.title, subtitle: choice.detail, selected: choice == receive.permission) { [weak self] in
            self?.receive.permission = choice
          }
        }, enabled: !creating))
    var sections = [Section(footer: BotDirectory.refusal(receive.session), rows: form)]
    if let error {
      sections.append(Section(rows: [.status(icon: .circleAlert, color: Palette.statusRed, title: error, detail: nil)]))
    }
    if !review.tools.isEmpty { add(toolTicks(review, receive), header: BotShareText.tools, to: &sections) }
    self.sections = sections
    if typing {
      tableView.layoutIfNeeded()
      nameCell.field.becomeFirstResponder()
    }
  }

  private var agentRow: Row {
    let title = String(localized: "bots.new.agent", defaultValue: "Agent")
    guard let choices = receive.choices else {
      return BotDirectory.refusal(receive.session) == nil
        ? .spinner(title) : .value(title: title, value: String(localized: "bots.new.noAgent", defaultValue: "None"), enabled: false)
    }
    guard !choices.agents.isEmpty else {
      return .value(title: title, value: String(localized: "bots.new.noAgent", defaultValue: "None"), enabled: false)
    }
    return .menu(
      title: title, value: BotRowText.agentName(receive.agent),
      options: choices.agents.map { id in
        Option(title: BotRowText.agentName(id), image: AgentMark.menuImage(for: id, size: 18), selected: id == receive.agent) {
          [weak self] in self?.receive.pick(agent: id)
        }
      }, enabled: !creating)
  }

  private func move(to host: HostSession) {
    let page = reviewPage
    // What the new desktop reads is reviewed again before anything is made.
    if let page { navigationController?.popToViewController(page, animated: true) }
    Task { page?.settle(await receive.move(to: host)) }
  }

  /// Made from exactly the reviewed version, or not at all.
  private func create() {
    guard hasName, receive.ready, !creating else { return }
    creating = true
    error = nil
    view.endEditing(true)
    refresh()
    let receive = receive
    let session = receive.session
    Task {
      do {
        let bot = try await receive.create()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        await session.refresh()
        navigationController?.dismiss(animated: true) { receive.onCreated(bot, session) }
      } catch {
        creating = false
        guard let moved = BotShareMoved(error), let page = reviewPage else {
          UINotificationFeedbackGenerator().notificationOccurred(.error)
          self.error = BotShareText.error(error)
          return refresh()
        }
        refresh()
        navigationController?.popToViewController(page, animated: true)
        switch moved {
        case .updated: receive.updated = true
        case .stopped: page.showStopped()
        case .expired: page.readAgain()
        }
      }
    }
  }
}

/// View original (MobileBotSharedFrom.tsx): the bot this one was made from, read-only while its link still serves it.
final class BotOriginalViewController: BotSettingsPageController {
  private enum Read { case loading, review(BotShareReview), gone, failed(String) }

  private var read = Read.loading
  private var wasOnline = false
  private let avatar = BotAvatarView(size: 72)
  private lazy var hero = BotShareHeroView(avatar: avatar, purposeLines: 3)

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.share.receive.sharedBot", defaultValue: "Shared bot")
  }

  override func updateProperties() {
    super.updateProperties()
    if route.online, !wasOnline { load() }
    wasOnline = route.online
  }

  private func load() {
    guard let from = route.bot?.sharedFrom else { return }
    let api = session.api
    Task {
      do {
        read = try await api.botShareReview(shareId: from.shareId, versionId: from.versionId).map(Read.review) ?? .gone
      } catch {
        // Lost the desktop meanwhile: the banner says so, and the read runs again once it answers.
        if route.online, case .loading = read { read = .failed(BotShareText.error(error)) }
      }
      refresh()
    }
  }

  override func build(_ bot: Bot) -> [Section] {
    switch read {
    case .loading: return route.online ? [Section(rows: [.spinner(String(localized: "common.loading", defaultValue: "Loading…"))])] : []
    case .gone: return [Section(footer: String(localized: "bots.share.original.originalGone", defaultValue: "No longer available"), rows: [])]
    case .failed(let reason): return [Section(footer: reason, rows: [])]
    case .review(let review):
      avatar.show(review)
      hero.show(name: review.name, purpose: review.purpose, byline: byline(review))
      var sections = [Section(footerView: hero, rows: [])]
      add(overview(review, receive: nil), to: &sections)
      return sections
    }
  }
}
