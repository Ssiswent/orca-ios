import OrcaCore
import UIKit

/// Share bot (MobileBotShareFlow.tsx, MobileBotShareOverview.tsx): the bot as its link shows it, then either its contents
/// and Publish link, or its live link and what Update link would send.
final class BotShareFlowViewController: BotSettingsPageController {
  private enum Phase: Equatable { case idle, busy, done(updated: Bool) }

  private let links: BotShareLinkModel
  private let builder: BotShareBuilder
  private lazy var signIn = HostOrcaSignIn(api: session.api) { [weak self] in self?.links.reread() }
  private let avatar = BotAvatarView(size: 72)
  private lazy var hero = BotShareHeroView(avatar: avatar, purposeLines: 2)
  private let foot = BotShareFootView()
  private var phase = Phase.idle
  /// Why the last publish didn't happen, and whether the link moved elsewhere.
  private var failure: (text: String, moved: Bool)?

  init(route: BotRoute, links: BotShareLinkModel) {
    self.links = links
    builder = BotShareBuilder(api: route.session.api, botId: route.botId)
    super.init(route: route)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.share.title", defaultValue: "Share bot")
  }

  private var isDone: Bool { if case .done = phase { true } else { false } }

  /// The bot is what the link serves; nil when that can't be told.
  private var upToDate: Bool? {
    guard let link = links.link, let digest = link.digest, let candidate = builder.candidate, builder.committed else { return nil }
    return candidate.digest == digest && builder.note.trimmingCharacters(in: .whitespacesAndNewlines) == candidate.setupNote
  }

  override func build(_ bot: Bot) -> [Section] {
    links.follow(online: route.online)
    builder.follow(links.read, online: route.online)
    avatar.show(bot, session: session)
    let candidate = builder.candidate
    hero.show(
      name: bot.name,
      purpose: candidate.map { $0.purpose.isEmpty ? String(localized: "bots.share.noPurpose", defaultValue: "No purpose yet") : $0.purpose })
    var sections = [Section(footerView: hero, rows: [])]
    let link = links.link
    if case .offline(let reason) = links.read {
      add(
        [
          (
            .value(
              icon: .cloudOff,
              title: reason ?? String(localized: "bots.share.linkStatusUnavailable", defaultValue: "Couldn’t check the share link")),
            Decor(accessory: Self.rowButton(BotShareText.retry, enabled: route.online) { [weak self] in self?.links.reread() })
          )
        ], to: &sections)
    } else if let link {
      add([linkRow(link, subtitle: linkLine(link))], to: &sections)
    }
    if !isDone {
      if let secret = candidate?.spots.first(where: { $0.flag.kind == .secret }) { add([secretRow(secret)], to: &sections) }
      let header = link == nil ? nil : String(localized: "bots.share.nextUpdate", defaultValue: "Next update")
      if let error = builder.error {
        add(
          [
            (
              .value(title: error),
              Decor(accessory: Self.rowButton(BotShareText.retry, enabled: route.online) { [weak self] in self?.builder.rebuild() })
            )
          ], header: header, to: &sections)
      }
      if let candidate {
        add(parts(candidate), header: builder.error == nil ? header : nil, to: &sections)
        add([noteRow, checkRow(candidate.spots)], to: &sections)
      } else if builder.error == nil {
        add(waiting, header: header, to: &sections)
      }
      if link != nil {
        sections[sections.count - 1].footer = String(
          localized: "bots.share.sameLink", defaultValue: "Goes to the same link. Copies already made stay as they are.")
      }
    }
    let signingIn = links.read == .signIn && signIn.state == .waiting && !isDone
    if signingIn {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      add(
        [
          (
            .value(
              icon: .share2,
              title: String(localized: "bots.share.waitingSignIn", defaultValue: "Waiting for sign-in in your browser"),
              subtitle: String(localized: "bots.share.signInFor", defaultValue: "Signs \(session.name) in to Orca.")),
            Decor(accessory: spinner)
          ),
          (
            .button(title: String(localized: "bots.share.cancelSignIn", defaultValue: "Cancel sign-in")) { [weak self] in
              self?.signIn.cancel()
            }, nil
          ),
        ], to: &sections)
    } else {
      showFoot(candidate)
      sections.append(Section(footerView: foot, rows: []))
    }
    return sections
  }

  private func linkLine(_ link: BotShareLink) -> String {
    if case .done(let updated) = phase {
      return updated
        ? String(localized: "bots.share.updatedJustNow", defaultValue: "Updated just now")
        : String(localized: "bots.share.publishedJustNow", defaultValue: "Published just now") + " · " + BotShareText.anyoneWithLink
    }
    let state = upToDate.map {
      $0 ? Self.upToDateText : String(localized: "bots.share.changedSince", defaultValue: "Bot changed since")
    }
    return [BotShareText.updated(link), state].compactMap { $0 }.joined(separator: " · ")
  }

  private static let upToDateText = String(localized: "bots.share.upToDate", defaultValue: "Up to date")

  // MARK: Rows

  private func secretRow(_ spot: BotShareFlagSpot) -> Styled {
    let page = BotSharePartPage(spot)
    let flag = BotShareText.flag(.secret)
    return (
      .value(
        icon: .shieldAlert, title: String(localized: "bots.share.secretFoundTitle", defaultValue: "Secret found"),
        subtitle: String(
          localized: "bots.share.secretWhere", defaultValue: "\(flag) in \(spot.place), line \(String(spot.flag.line ?? 1))")),
      Decor(
        image: Lucide.shieldAlert.tinted(Palette.statusRed), lines: 2,
        accessory: page.map { page in
          Self.rowButton(String(localized: "bots.share.view", defaultValue: "View")) { [weak self] in self?.open(page) }
        })
    )
  }

  private func row(_ icon: Lucide, _ title: String, _ value: String, action: (() -> Void)?) -> Styled {
    // A long list of names goes under the title; a short value beside it.
    value.count > 16
      ? (.value(icon: icon, title: title, subtitle: value, navigates: action != nil, action: action), nil)
      : (.value(icon: icon, title: title, value: value, navigates: action != nil, action: action), nil)
  }

  /// "2 of 3", or every name when all are picked.
  private func value(_ picked: [String], of all: Int) -> String {
    picked.count == all && all > 0 ? picked.joined(separator: ", ") : BotShareText.count(picked.count, of: all)
  }

  /// The same rows, waiting on the desktop.
  private var waiting: [Styled] {
    let spinner = UIActivityIndicatorView(style: .medium)
    if builder.building { spinner.startAnimating() }
    let rows: [(Lucide, String)] = [
      (.smile, BotShareText.soul), (.bookOpen, BotShareText.skills), (.clock, BotShareText.automations), (.wrench, BotShareText.tools),
    ]
    return rows.map { (.value(icon: $0.0, title: $0.1), nil) }
      + [(.value(icon: .brain, title: Self.includeMemory), Decor(accessory: spinner))]
  }

  private static let includeMemory = String(localized: "bots.share.includeMemory", defaultValue: "Include memory")

  private func parts(_ candidate: BotShareCandidate) -> [Styled] {
    let selection = builder.selection
    func list(_ list: BotShareListViewController.List) -> () -> Void { { [weak self] in self?.open(list) } }
    var rows: [Styled] = [
      row(.smile, BotShareText.soul, BotShareText.lines(candidate.soulLines)) { [weak self] in
        self?.open(.soul(lines: candidate.soulLines))
      }
    ]
    let hidden = candidate.unpackableSkills.count
    rows.append(
      row(
        .bookOpen, BotShareText.skills,
        candidate.skills.isEmpty ? BotShareText.none : value(candidate.pickedSkills(selection), of: candidate.skills.count),
        action: candidate.skills.count + hidden == 0 ? nil : list(.skills)))
    let schedules = BotShareSelection.picked(selection.schedules, of: candidate.schedules.map(\.id))
    let events = BotShareSelection.picked(selection.events, of: candidate.events.map(\.id))
    let automations =
      candidate.schedules.filter { schedules.contains($0.id) }.map(\.name) + candidate.events.filter { events.contains($0.id) }.map(\.name)
    let allAutomations = candidate.schedules.count + candidate.events.count + candidate.webhooks.count
    rows.append(
      row(
        .clock, BotShareText.automations, allAutomations == 0 ? BotShareText.none : value(automations, of: allAutomations),
        action: allAutomations == 0 ? nil : list(.automations)))
    let tools = BotShareSelection.picked(selection.tools, of: candidate.tools.map(\.name))
    let allTools = candidate.tools.count + candidate.commandTools.count
    rows.append(
      row(
        .wrench, BotShareText.tools, allTools == 0 ? BotShareText.none : value(tools, of: allTools),
        action: allTools == 0 ? nil : list(.tools)))
    rows.append(memoryRow(candidate, selection))
    if !candidate.notIncluded.isEmpty {
      rows.append(row(.minus, BotShareText.notIncluded, String(candidate.notIncluded.count), action: list(.notIncluded)))
    }
    return rows
  }

  private func memoryRow(_ candidate: BotShareCandidate, _ selection: BotShareSelection) -> Styled {
    let toggle = UISwitch()
    toggle.isOn = selection.memory != nil
    toggle.isEnabled = !candidate.memory.isEmpty && route.online
    toggle.accessibilityLabel = Self.includeMemory
    toggle.addAction(
      UIAction { [weak self, weak toggle] _ in
        guard let self, let toggle else { return }
        var next = builder.selection
        next.memory = toggle.isOn ? candidate.allMemory : nil
        builder.select(next)
        // On sends every file; the list that opens is for leaving some out.
        if toggle.isOn { open(.memory) }
      }, for: .valueChanged)
    let secret = candidate.spots.contains { $0.flag.kind == .secret && $0.part?.hasPrefix("memory:") == true }
    return (
      .value(
        icon: .brain, title: Self.includeMemory,
        subtitle: selection.memory.map { BotShareText.count($0.count, of: candidate.memory.count) },
        action: selection.memory == nil ? nil : { [weak self] in self?.open(.memory) }),
      Decor(lineColor: secret ? Palette.statusRed : nil, accessory: toggle)
    )
  }

  private var noteRow: Styled {
    let words = builder.note.split(whereSeparator: \.isWhitespace)
    let value = words.isEmpty
      ? String(localized: "bots.share.add", defaultValue: "Add") : words.prefix(5).joined(separator: " ") + (words.count > 5 ? "…" : "")
    return row(.notebookPen, BotShareText.setupNote, value) { [weak self] in
      guard let self else { return }
      push(BotShareNoteViewController(builder: builder))
    }
  }

  private func checkRow(_ spots: [BotShareFlagSpot]) -> Styled {
    let secret = spots.contains { $0.flag.kind == .secret }
    let icon: Lucide = secret ? .shieldAlert : spots.isEmpty ? .shieldCheck : .triangleAlert
    let color = secret ? Palette.statusRed : spots.isEmpty ? Palette.statusGreen : Palette.statusAmber
    return (
      .value(
        icon: icon, title: BotShareText.safetyCheck, subtitle: BotShareText.check(spots), navigates: !spots.isEmpty,
        action: spots.isEmpty ? nil : { [weak self] in self?.open(.check) }),
      Decor(image: icon.tinted(color), lineColor: spots.isEmpty ? nil : color)
    )
  }

  private func open(_ list: BotShareListViewController.List) {
    push(BotShareListViewController(list: list, builder: builder, api: session.api, botId: route.botId))
  }

  private func open(_ page: BotSharePartPage) {
    guard let candidate = builder.candidate else { return }
    push(BotShareFilesViewController(page: page, api: session.api, botId: route.botId, candidateId: candidate.id))
  }

  // MARK: The next step

  private func showFoot(_ candidate: BotShareCandidate?) {
    if isDone {
      return foot.show(hint: nil, button: String(localized: "bots.share.done", defaultValue: "Done")) { [weak self] in
        self?.navigationController?.popViewController(animated: true)
      }
    }
    if links.read == .signIn {
      let ask = String(localized: "bots.share.signIn", defaultValue: "Sign in to Orca to share.")
      var failed: String?
      if case .failed(let reason) = signIn.state { failed = reason.isEmpty ? ask : reason }
      return foot.show(
        hint: failed ?? ask, isError: failed != nil,
        button: String(localized: "bots.share.signInToPublish", defaultValue: "Sign in to publish"), icon: .share2, enabled: route.online
      ) { [weak self] in self?.signIn.start() }
    }
    let secret = candidate?.spots.contains { $0.flag.kind == .secret } == true
    let link = links.link
    let loading = links.read == .loading
    let hint: String? =
      secret ? String(localized: "bots.share.removeSecret", defaultValue: "Remove the secret to publish")
      : failure?.text ?? (link != nil || loading ? nil : BotShareText.anyoneWithLink)
    let isError = secret || failure != nil
    var isRead = false
    if case .read = links.read { isRead = true }
    let ready = candidate?.blocked == false && builder.committed && route.online && isRead
    if link == nil {
      foot.show(
        hint: hint, isError: isError, button: String(localized: "bots.share.publishLink", defaultValue: "Publish link"), icon: .share2,
        enabled: ready, busy: phase == .busy || (loading && route.online)
      ) { [weak self] in self?.publish() }
    } else if failure?.moved == true {
      foot.show(
        hint: hint, isError: isError, button: String(localized: "bots.share.reload", defaultValue: "Reload"), icon: .refreshCw,
        enabled: route.online
      ) { [weak self] in
        self?.failure = nil
        self?.links.reread()
      }
    } else {
      let current = upToDate == true
      foot.show(
        hint: hint, isError: isError,
        button: current ? Self.upToDateText : String(localized: "bots.share.updateLink", defaultValue: "Update link"),
        icon: current ? .check : .refreshCw, enabled: ready && !current, busy: phase == .busy || (builder.building && !current)
      ) { [weak self] in self?.publish() }
    }
  }

  private func publish() {
    guard phase != .busy, let shown = builder.candidate else { return }
    phase = .busy
    failure = nil
    refresh()
    Task {
      await publish(shown, retried: false)
      if phase == .busy { phase = .idle }
      refresh()
    }
  }

  /// An expired preview, or a package made meanwhile, builds again from the same picks once; what was shown is what goes out.
  private func publish(_ shown: BotShareCandidate, retried: Bool) async {
    let link = links.link
    do {
      let published = try await session.api.publishBotShare(
        botId: route.botId, candidateId: shown.id, setupNote: builder.note, over: link)
      links.set(published)
      if route.sharing !== links { route.sharing.reread() }
      phase = .done(updated: link != nil)
      UINotificationFeedbackGenerator().notificationOccurred(.success)
      // The first link goes on the clipboard: sending it is the only thing left to do.
      if link == nil { BotShareText.copy(published.url) }
    } catch {
      let code = BotShareError.code(of: error)
      if !retried, code == .expired || code == .prepareAgain, let rebuilt = await builder.again(note: shown.setupNote) {
        guard rebuilt.digest == shown.digest else {
          failure = (
            String(localized: "bots.share.previewChanged", defaultValue: "The preview changed. Review it before publishing."), false
          )
          return
        }
        return await publish(rebuilt, retried: true)
      }
      if code == .signIn || code == .reconnect { return links.reread() }
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      failure =
        code == .moved
        ? (String(localized: "bots.share.movedHere", defaultValue: "This link was updated somewhere else."), true)
        : (BotShareText.error(error), false)
    }
  }
}

extension BotShareFilesViewController {
  /// A part read from what a candidate was built from.
  convenience init(page: BotSharePartPage, api: HostAPI, botId: String, candidateId: String) {
    self.init(page: page) { try await api.botSharePart(botId: botId, candidateId: candidateId, part: page.part) }
  }
}
