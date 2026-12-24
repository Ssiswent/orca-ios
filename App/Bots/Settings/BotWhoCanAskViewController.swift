import OrcaCore
import UIKit

/// Who can ask (bots/MobileBotWhoCanAskPage.tsx): the people waiting for access, each connector place's people,
/// and keeping the bot to its owner. `only` is one place's list, from its connector's page.
final class BotWhoCanAskViewController: BotSettingsPageController {
  private let only: String?
  /// A request to open once the list is read, from its push or its link.
  private var review: String?
  private var deciding = false
  private var people: [IndexPath: BotMember] = [:]
  private var requests: [IndexPath: BotAccessRequest] = [:]

  init(route: BotRoute, review: String? = nil, only: String? = nil) {
    self.review = review
    self.only = only
    super.init(route: route)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.settings.whoCanAsk", defaultValue: "Who can ask")
    route.connectors.open()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    openReview()
  }

  private func openReview() {
    guard let id = review, view.window != nil else { return }
    guard let request = session.botReads.access.first(where: { $0.id == id }) else {
      // It may be newer than the last read.
      Task {
        let fresh = try? await session.api.botAccessRequests()
        guard review != nil else { return }
        review = nil
        if let request = fresh?.first(where: { $0.id == id }) {
          self.review(request)
        } else {
          Toast.shared.show(
            String(localized: "bots.accessDecide.expired", defaultValue: "This request was already answered or has expired."), kind: .info)
        }
      }
      return
    }
    review = nil
    self.review(request)
  }

  override func build(_ bot: Bot) -> [Section] {
    people = [:]
    requests = [:]
    var sections: [Section] = []
    // The base page puts its offline row first.
    let first = route.online ? 0 : 1
    let waiting = only == nil ? session.botReads.access.filter { $0.botId == bot.id } : []
    if !waiting.isEmpty {
      for (row, request) in waiting.enumerated() { requests[IndexPath(row: row, section: first + sections.count)] = request }
      sections.append(
        Section(
          header: String(localized: "bots.access.heading", defaultValue: "Asking for access"),
          rows: waiting.map { request in
            .value(
              title: request.person, subtitle: BotAccessGrant.line(request), enabled: route.online && !deciding
            ) { [weak self] in self?.review(request) }
          }))
    }
    let places = BotAskPlace.all(of: bot, route: route).filter { only == nil || $0.key == only }
    for place in places where !place.needsUpdate || !place.listed.isEmpty {
      let full = bot.members.count >= BotMembersFull.botLimit || place.listed.count >= place.limit
      for (row, member) in place.listed.enumerated() { people[IndexPath(row: row, section: first + sections.count)] = member }
      var rows: [Row] = place.listed.map { member in
        .value(title: member.shownName, enabled: !route.locked) { [weak self] in self?.confirmRemove(member) }
      }
      // A list kept only so its people can be removed offers no Add.
      if place.canSearch || !place.notYet.isEmpty {
        rows.append(
          .value(
            icon: .plus, title: String(localized: "bots.whoCanAsk.addPeople", defaultValue: "Add people"),
            enabled: place.canSearch && !full && !route.locked
          ) { [weak self] in self?.pick(place) })
      }
      let cap = min(place.limit, BotMembersFull.botLimit)
      let note = place.canSearch
        ? full ? String(localized: "bots.whoCanAsk.cap", defaultValue: "\(cap) people is the most here.") : nil
        : place.checking || place.notYet.isEmpty ? nil : place.notYet
      sections.append(Section(header: place.title, footer: note, rows: rows))
    }
    let outdated = places.filter(\.needsUpdate).map(\.service)
    if !outdated.isEmpty {
      var seen = Set<String>()
      let services = ConnectorText.names(outdated.filter { seen.insert($0).inserted })
      sections.append(
        Section(rows: [
          .status(
            icon: .info, color: Palette.textSecondary,
            title: String(localized: "bots.whoCanAsk.needsUpdate", defaultValue: "To add people from \(services)"),
            detail: String(localized: "bots.list.updateOrcaOn", defaultValue: "Update Orca on \(session.name)"))
        ]))
    }
    if only == nil { sections.append(end(bot)) }
    return sections
  }

  /// What anyone added can do, and undoing it all.
  private func end(_ bot: Bot) -> Section {
    guard !bot.members.isEmpty else {
      return Section(
        footer: String(
          localized: "bots.access.controlBriefIfAddedOnHost", defaultValue: "Anyone you add can act as you on \(session.name)."), rows: [])
    }
    let mode = bot.permissionMode.flatMap(BotPermissionMode.init)
    let fixed = BotPermissionMode.modes(of: bot.agent).isEmpty
    let open = mode == .fullAccess || fixed || bot.google
    var rows: [Row] = []
    if open, !fixed, mode == nil || mode == .fullAccess || mode == .auto {
      rows.append(
        .value(
          title: String(localized: "bots.access.fixAsk", defaultValue: "Start new conversations in Ask for approval"), enabled: !route.locked
        ) { [weak self] in
          guard let self else { return }
          self.confirm(
            title: String(localized: "bots.access.fixAskConfirm", defaultValue: "Start new conversations in Ask for approval?"),
            message: bot.agent == "codex"
              ? String(
                localized: "bots.access.fixAskDetailCodex",
                defaultValue:
                  "Codex then works read-only until a request is approved. Whoever asked can still approve. Conversations already open keep their permission.")
              : String(
                localized: "bots.access.fixAskDetail",
                defaultValue:
                  "\(bot.name) asks before more of its work. Whoever asked can still approve. Conversations already open keep their permission."),
            action: String(localized: "bots.access.fixAskAction", defaultValue: "Switch"), destructive: false, at: self.tapped
          ) { self.save(["permissionMode": "ask"]) }
        })
    }
    rows.append(
      .button(
        title: String(localized: "bots.access.fixOnlyMeAction", defaultValue: "Keep only me"), destructive: true, enabled: !route.locked
      ) { [weak self] in self?.confirmOnlyMe() })
    return Section(
      footer: String(localized: "bots.access.controlBriefOnHost", defaultValue: "They can act as you on \(session.name)."), rows: rows)
  }

  // MARK: Cells

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = super.tableView(tableView, cellForRowAt: indexPath)
    if let member = people[indexPath] {
      BotPersonFace.fill(cell, name: member.shownName, kind: member.kind, url: member.avatarUrl)
    } else if let request = requests[indexPath] {
      BotPersonFace.fill(cell, name: request.person, kind: nil, url: request.avatarUrl)
    }
    return cell
  }

  override func tableView(
    _ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
  ) -> UISwipeActionsConfiguration? {
    if let member = people[indexPath], !route.locked {
      let remove = UIContextualAction(
        style: .destructive, title: String(localized: "bots.settings.remove", defaultValue: "Remove")
      ) { [weak self] _, view, done in
        self?.confirmRemove(member, at: view)
        done(false)
      }
      return UISwipeActionsConfiguration(actions: [remove])
    }
    if let request = requests[indexPath], route.online, !deciding {
      let decline = UIContextualAction(
        style: .destructive, title: String(localized: "bots.access.decline", defaultValue: "Decline")
      ) { [weak self] _, _, done in
        self?.decide(request, granted: false)
        done(true)
      }
      return UISwipeActionsConfiguration(actions: [decline])
    }
    return nil
  }

  // MARK: Requests

  private func review(_ request: BotAccessRequest) {
    guard let bot = route.bot, presentedViewController == nil else { return }
    present(
      BotAccessConfirmViewController.sheet(
        grant: BotAccessGrant(request), bot: bot, session: session, onDecline: { [weak self] in self?.decide(request, granted: false) }
      ) { [weak self] in self?.decide(request, granted: true) }, animated: true)
  }

  private func decide(_ request: BotAccessRequest, granted: Bool) {
    guard !deciding else { return }
    deciding = true
    refresh()
    Task {
      let code: String?
      do { code = try await session.api.decideBotAccess(requestId: request.id, granted: granted) } catch { code = "failed" }
      deciding = false
      if let code {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        Toast.shared.show(BotAccessGrant.decideFailure(request, code), kind: .error)
      } else {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
      }
      await session.refresh()
      refresh()
    }
  }

  // MARK: People

  private func confirmRemove(_ member: BotMember, at view: UIView? = nil) {
    guard let bot = route.bot else { return }
    let name = member.shownName
    confirm(
      title: String(localized: "bots.settings.removeConfirmTitle", defaultValue: "Remove \(name)?"),
      message: String(localized: "bots.settings.removeConfirmMessage", defaultValue: "\(name) can no longer ask \(bot.name)."),
      action: String(localized: "bots.settings.remove", defaultValue: "Remove"), at: view ?? tapped
    ) { [weak self] in self?.save(member.removalUpdate) }
  }

  private func confirmOnlyMe() {
    guard let bot = route.bot else { return }
    confirm(
      title: String(localized: "bots.access.fixOnlyMeConfirm", defaultValue: "Keep \(bot.name) to yourself?"),
      message: String(
        localized: "bots.access.fixOnlyMeConfirmDetail",
        defaultValue:
          "\(ConnectorText.names(bot.members.map(\.shownName))) can no longer ask \(bot.name). Giving them access again asks you first."),
      action: String(localized: "bots.access.fixOnlyMeAction", defaultValue: "Keep only me"), at: tapped
    ) { [weak self] in
      guard let self else { return }
      Task {
        let failed = await self.route.removeEveryone()
        if !failed.isEmpty {
          Toast.shared.show(
            String(localized: "bots.access.fixOnlyMeFailed", defaultValue: "Couldn’t remove \(ConnectorText.names(failed)). Try again."),
            kind: .error)
        }
        self.refresh()
      }
    }
  }

  private func pick(_ place: BotAskPlace) {
    guard let bot = route.bot else { return }
    let picker = BotPeoplePickerViewController(place: place, bot: bot, session: session) { [weak self] picked in self?.add(picked, to: place) }
    let navigation = UINavigationController(rootViewController: picker)
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    present(navigation, animated: true)
  }

  private func add(_ picked: [BotMember], to place: BotAskPlace) {
    Task {
      do {
        let known = Set(place.listed.map(\.userId))
        try await route.edit(["addMembers": .array(picked.filter { !known.contains($0.userId) }.map(\.json))])
        UINotificationFeedbackGenerator().notificationOccurred(.success)
      } catch {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        Toast.shared.show(Self.addFailure(error, picked), kind: .error)
      }
      refresh()
    }
  }

  private static func addFailure(_ error: Error, _ picked: [BotMember]) -> String {
    guard let full = BotMembersFull(error) else {
      return String(localized: "bots.whoCanAsk.addFailed", defaultValue: "Couldn’t add \(ConnectorText.names(picked.map(\.shownName))).")
    }
    let names = ConnectorText.names(full.names)
    return full.scope == "bot"
      ? String(
        localized: "bots.whoCanAsk.fullBot", defaultValue: "Nobody was added: \(names) would go past the \(full.limit) people a bot can have.")
      : String(
        localized: "bots.whoCanAsk.fullWorkspace",
        defaultValue: "Nobody was added: \(names) would go past the \(full.limit) people this workspace can have.")
  }
}

/// Add people to one place (bots/MobileBotWhoCanAskPicker.tsx). Adding anyone lets them drive the agent, so it
/// asks before it does; the picks survive backing out of that.
final class BotPeoplePickerViewController: UITableViewController, UISearchResultsUpdating {
  private enum State {
    case loading
    case failed(String)
    case ready(BotPeopleFound)
  }

  private let place: BotAskPlace
  private let bot: Bot
  private let session: HostSession
  private let onAdd: ([BotMember]) -> Void
  private var picked: [BotMember] = []
  private var handles: [String: String] = [:]
  private var state = State.loading
  private var query = ""
  private var reading: Task<Void, Never>?
  private var groups: [(heading: String, people: [BotMember])] = []
  private var note: String?

  init(place: BotAskPlace, bot: Bot, session: HostSession, onAdd: @escaping ([BotMember]) -> Void) {
    self.place = place
    self.bot = bot
    self.session = session
    self.onAdd = onAdd
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.whoCanAsk.addPeople", defaultValue: "Add people")
    navigationItem.subtitle = place.title
    SettingsList.style(tableView)
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    tableView.keyboardDismissMode = .onDrag
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      title: String(localized: "bots.whoCanAsk.add", defaultValue: "Add"), style: .prominent, target: self, action: #selector(add))
    let search = UISearchController(searchResultsController: nil)
    search.searchResultsUpdater = self
    search.obscuresBackgroundDuringPresentation = false
    search.hidesNavigationBarDuringPresentation = false
    search.searchBar.placeholder = place.searchPrompt
    search.searchBar.autocapitalizationType = .none
    navigationItem.searchController = search
    navigationItem.hidesSearchBarWhenScrolling = false
    read()
  }

  func updateSearchResults(for searchController: UISearchController) {
    let text = searchController.searchBar.text ?? ""
    guard text != query else { return }
    query = text
    read()
  }

  private var needle: String { query.trimmingCharacters(in: .whitespacesAndNewlines).trimmingPrefix("@").description }

  private func read() {
    reading?.cancel()
    if needle.isEmpty, place.idle != nil { return rebuild() }
    state = .loading
    rebuild()
    reading = Task { [needle, place, session, bot] in
      try? await Task.sleep(for: .milliseconds(250))
      guard !Task.isCancelled, let workspaceId = place.workspaceId else { return }
      let next: State
      do {
        next = .ready(try await session.api.botPeople(botId: bot.id, source: place.source, workspaceId: workspaceId, query: needle))
      } catch {
        next = .failed(ConnectorText.failure(error, service: place.service, session: session))
      }
      guard !Task.isCancelled else { return }
      state = next
      rebuild()
    }
  }

  private var limit: Int { min(place.limit - place.listed.count, BotMembersFull.botLimit - bot.members.count) }
  private var full: Bool { picked.count >= limit }

  private func rebuild() {
    let idle = needle.isEmpty ? place.idle : nil
    let added = Set(place.listed.map(\.userId))
    var found: [BotPeopleFound.Person] = []
    if idle == nil, case .ready(let people) = state { found = people.people }
    let addable = found.filter { !added.contains($0.id) && !place.ownerIds.contains($0.id) }
    for person in addable { if let handle = person.handle, handle != person.name { handles[person.id] = handle } }
    func members(_ kind: (String?) -> Bool) -> [BotMember] {
      addable.filter { kind($0.kind) }.map { $0.member(source: place.source, workspaceId: place.workspaceId) }
    }
    let shown = Set(addable.map(\.id))
    groups = [
      (String(localized: "bots.whoCanAsk.selectedHeading", defaultValue: "Selected"), picked.filter { !shown.contains($0.userId) }),
      (place.rolesHeading ?? "", members { $0 == "role" }),
      (place.groupsHeading ?? "", members { $0 == "group" }),
      (place.peopleHeading, members { $0 != "role" && $0 != "group" }),
    ].filter { !$0.1.isEmpty }
    note = nil
    if full {
      let most = min(place.limit, BotMembersFull.botLimit - bot.members.count + place.listed.count)
      note = String(localized: "bots.whoCanAsk.cap", defaultValue: "\(most) people is the most here.")
    } else if idle == nil, case .ready(let people) = state, !people.complete {
      note = String(localized: "bots.whoCanAsk.incomplete", defaultValue: "Not everyone is listed. Search by name to find someone.")
    }
    navigationItem.rightBarButtonItem?.isEnabled = !picked.isEmpty
    tableView.reloadData()

    var config: UIContentUnavailableConfiguration?
    func say(_ note: BotAskPlace.Note) {
      config = .empty()
      config?.text = note.title
      config?.secondaryText = note.detail.isEmpty ? nil : note.detail
    }
    if let idle {
      say(idle)
    } else {
      switch state {
      case .loading:
        config = .loading()
        config?.text = String(localized: "bots.whoCanAsk.searching", defaultValue: "Searching…")
      case .failed(let message):
        say(BotAskPlace.Note(title: message, detail: ""))
        var retry = UIButton.Configuration.glass()
        retry.title = String(localized: "bots.whoCanAsk.retry", defaultValue: "Try again")
        config?.button = retry
        config?.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.read() }
      case .ready:
        if !addable.isEmpty { break }
        if needle.isEmpty, let empty = place.empty {
          say(empty)
        } else if !found.isEmpty {
          say(BotAskPlace.Note(title: String(localized: "bots.whoCanAsk.allAdded", defaultValue: "They can already ask"), detail: ""))
        } else if !needle.isEmpty {
          say(place.noMatch(needle))
        }
      }
    }
    // Picks stay on screen over an empty search.
    contentUnavailableConfiguration = groups.isEmpty ? config : nil
  }

  override func numberOfSections(in tableView: UITableView) -> Int { groups.count }
  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { groups[section].people.count }

  override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    SettingsList.header(groups[section].heading, first: section == 0)
  }

  override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
    section == groups.count - 1 ? note.map(SettingsList.footer) : nil
  }

  override func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
    section == groups.count - 1 && note != nil ? UITableView.automaticDimension : .leastNonzeroMagnitude
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    let member = groups[indexPath.section].people[indexPath.row]
    let on = picked.contains { $0.userId == member.userId }
    var content = UIListContentConfiguration.subtitleCell()
    content.text = member.shownName
    content.secondaryText = handles[member.userId]
    content.textProperties.color = Palette.textPrimary
    content.secondaryTextProperties.color = Palette.textSecondary
    SettingsList.size(&content)
    cell.contentConfiguration = content
    BotPersonFace.fill(cell, name: member.shownName, kind: member.kind, url: member.avatarUrl)
    cell.backgroundColor = Palette.bgRaised
    cell.accessoryType = on ? .checkmark : .none
    cell.contentView.alpha = full && !on ? 0.45 : 1
    cell.accessibilityTraits = on ? [.button, .selected] : .button
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    let member = groups[indexPath.section].people[indexPath.row]
    if let index = picked.firstIndex(where: { $0.userId == member.userId }) {
      picked.remove(at: index)
    } else if !full {
      picked.append(member)
    } else {
      return
    }
    UISelectionFeedbackGenerator().selectionChanged()
    rebuild()
  }

  @objc private func add() {
    let grant = BotAccessGrant(
      people: picked.map { BotAccessGrant.Person(name: $0.shownName, kind: $0.kind) }, source: place.source, service: place.service,
      workspace: place.workspace, invited: place.listed.contains { $0.kind == nil })
    navigationItem.searchController?.searchBar.resignFirstResponder()
    present(
      BotAccessConfirmViewController.sheet(grant: grant, bot: bot, session: session) { [weak self] in
        guard let self else { return }
        self.dismiss(animated: true) { self.onAdd(self.picked) }
      }, animated: true)
  }
}
