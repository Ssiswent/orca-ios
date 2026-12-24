import OrcaCore
import UIKit

/// One part of what would be shared (MobileBotShareParts.tsx): its items, ticked by default, each with its exact text.
final class BotShareListViewController: SettingsActionPageController {
  enum List { case skills, automations, tools, memory, check, notIncluded }

  private let list: List
  private let builder: BotShareBuilder
  private let api: HostAPI
  private let botId: String

  init(list: List, builder: BotShareBuilder, api: HostAPI, botId: String) {
    self.list = list
    self.builder = builder
    self.api = api
    self.botId = botId
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.backButtonDisplayMode = .minimal
    title =
      switch list {
      case .skills: BotShareText.skills
      case .automations: BotShareText.automations
      case .tools: BotShareText.tools
      case .memory: BotShareText.memory
      case .check: BotShareText.safetyCheck
      case .notIncluded: BotShareText.notIncluded
      }
  }

  override func updateProperties() {
    super.updateProperties()
    // A rebuild in flight keeps the rows it started from.
    guard let candidate = builder.candidate else { return }
    decor = [:]
    var sections: [Section] = []
    let rows: [Styled] =
      switch list {
      case .skills: skills(candidate)
      case .automations: automations(candidate)
      case .tools: tools(candidate)
      case .memory: memory(candidate)
      case .check: candidate.spots.map { spot in flagRow(spot, open: BotSharePartPage(spot).map { page in { [weak self] in self?.open(page) } }) }
      case .notIncluded: candidate.notIncluded.map { (.value(title: $0, subtitle: BotShareText.notIncluded), nil) }
      }
    add(rows, to: &sections)
    if let error = builder.error {
      sections.append(
        Section(rows: [
          .status(icon: .triangleAlert, color: Palette.statusRed, title: error, detail: nil),
          .button(title: BotShareText.retry) { [weak self] in self?.builder.rebuild() },
        ]))
    }
    self.sections = sections
  }

  private func open(_ page: BotSharePartPage) {
    guard let candidate = builder.candidate else { return }
    push(BotShareFilesViewController(page: page, api: api, botId: botId, candidateId: candidate.id))
  }

  private func change(_ edit: (inout BotShareSelection) -> Void) {
    var next = builder.selection
    edit(&next)
    builder.select(next)
  }

  private func left(_ entries: [BotShareCandidate.LeftOut]) -> [Styled] {
    entries.map { tickRow($0.name, subtitle: BotShareText.notShared($0.why), on: false) }
  }

  private func skills(_ candidate: BotShareCandidate) -> [Styled] {
    let picked = candidate.pickedSkills(builder.selection)
    let rows = candidate.skills.map { skill -> Styled in
      var line = skill.description
      if let project = skill.optInFrom {
        line = skill.description.isEmpty
          ? String(localized: "bots.share.outsideSkill", defaultValue: "From outside \(project)")
          : String(localized: "bots.share.outsideSkillWith", defaultValue: "From outside \(project) · \(skill.description)")
      }
      return tickRow(
        skill.name, subtitle: line.isEmpty ? nil : line, on: picked.contains(skill.name),
        toggle: { [weak self] on in self?.change { $0 = candidate.toggling(skill, on: on, in: $0) } },
        preview: { [weak self] in self?.open(.init(part: "skill:\(skill.name)", title: skill.name, showsNames: true)) })
    }
    let twins = candidate.duplicateSkills.map { entry in
      let folder = entry.from ?? ""
      return tickRow(
        entry.name, subtitle: String(localized: "bots.share.duplicateSkill", defaultValue: "Same name, in \(folder) · not shared"), on: false)
    }
    return rows + twins + left(candidate.unpackableSkills)
  }

  private func automations(_ candidate: BotShareCandidate) -> [Styled] {
    let schedules = BotShareSelection.picked(builder.selection.schedules, of: candidate.schedules.map(\.id))
    let events = BotShareSelection.picked(builder.selection.events, of: candidate.events.map(\.id))
    return candidate.schedules.map { schedule in
      let when = AutomationWhenRows.label(schedule.rrule)
      return tickRow(
        schedule.name, subtitle: when, on: schedules.contains(schedule.id),
        toggle: { [weak self] on in self?.change { $0.schedules = BotShareSelection.toggled(schedules, schedule.id, on: on) } },
        preview: { [weak self] in self?.open(.init(part: "schedule:\(schedule.id)", title: schedule.name, detail: when)) })
    }
      + candidate.events.map { event in
        let when = BotAutomationText.event(source: event.source, event: event.event)
        return tickRow(
          event.name, subtitle: when, on: events.contains(event.id),
          toggle: { [weak self] on in self?.change { $0.events = BotShareSelection.toggled(events, event.id, on: on) } },
          preview: { [weak self] in self?.open(.init(part: "event:\(event.id)", title: event.name, detail: when)) })
      } + left(candidate.webhooks)
  }

  private func tools(_ candidate: BotShareCandidate) -> [Styled] {
    let picked = BotShareSelection.picked(builder.selection.tools, of: candidate.tools.map(\.name))
    return candidate.tools.map { tool in
      tickRow(
        tool.name, subtitle: tool.url, code: true, on: picked.contains(tool.name),
        toggle: { [weak self] on in self?.change { $0.tools = BotShareSelection.toggled(picked, tool.name, on: on) } },
        preview: { [weak self] in self?.open(.init(part: "tool:\(tool.name)", title: tool.name)) })
    } + left(candidate.commandTools)
  }

  private func memory(_ candidate: BotShareCandidate) -> [Styled] {
    let notes = candidate.memory
    let picked = builder.selection.memory ?? []
    let most = candidate.allMemory
    let max = BotShareSelection.maxPicks
    let full = picked.count >= max
    navigationItem.subtitle = BotShareText.count(picked.count, of: notes.count)
    let all = tickRow(
      String(localized: "bots.share.all", defaultValue: "All"),
      subtitle: notes.count > max
        ? String(localized: "bots.share.memoryLimit", defaultValue: "Up to \(max) files")
        : BotShareText.lines(notes.reduce(0) { $0 + $1.lines }),
      on: !most.isEmpty && most.allSatisfy(picked.contains),
      toggle: { [weak self] on in self?.change { $0.memory = on ? most : [] } })
    return [all]
      + notes.map { note in
        let spots = candidate.spots.filter { $0.part == "memory:\(note.topic)" }
        let secret = spots.contains { $0.flag.kind == .secret }
        let on = picked.contains(note.topic)
        var line = BotShareText.lines(note.lines)
        if let first = spots.first?.flag {
          line = String(
            localized: "bots.share.flagOnLine", defaultValue: "\(BotShareText.flag(first.kind)) on line \(String(first.line ?? 1))")
        }
        return tickRow(
          note.topic, subtitle: line, subtitleColor: spots.isEmpty ? nil : secret ? Palette.statusRed : Palette.statusAmber, on: on,
          enabled: on || !full,
          toggle: { [weak self] next in self?.change { $0.memory = BotShareSelection.toggled(picked, note.topic, on: next) } },
          preview: { [weak self] in
            self?.open(.init(part: "memory:\(note.topic)", title: note.topic, detail: BotShareText.memory))
          })
      }
  }
}

/// What whoever makes a copy should set up first.
final class BotShareNoteViewController: SettingsPageViewController {
  private let builder: BotShareBuilder
  private let cell = GrowingTextCell(placeholder: BotShareText.setupNote, label: BotShareText.setupNote, code: false, lines: 6)

  init(builder: BotShareBuilder) {
    self.builder = builder
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = BotShareText.setupNote
    cell.text = builder.note
    cell.onResize = { [weak self] in self?.tableView.performBatchUpdates(nil) }
    cell.onChange = { [weak self] in
      guard let self else { return }
      if cell.text.utf16.count > 2000 { cell.text = String(cell.text.prefix(2000)) }
      builder.setNote(cell.text)
    }
    sections = [Section(rows: [.custom(cell)])]
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    cell.field.becomeFirstResponder()
  }
}
