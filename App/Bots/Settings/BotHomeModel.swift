import Observation
import OrcaCore
import UIKit

/// What Settings counts on its rows out of the bot's home: topic files, skills and tools (use-bot-soul-memory-skills.tsx).
@MainActor
@Observable
final class BotHomeModel {
  @ObservationIgnored private unowned let route: BotRoute
  private(set) var topics: BotMemoryTopics?
  private(set) var skills: BotSkillScan?
  @ObservationIgnored private var scanned: [String]?
  @ObservationIgnored private var used = false

  init(route: BotRoute) { self.route = route }

  func open() {
    used = true
    read()
  }

  func refresh() {
    guard used else { return }
    read()
  }

  private func read() {
    guard let bot = route.bot, route.online else { return }
    let api = route.session.api
    Task { if let topics = try? await api.botMemoryTopics(bot) { self.topics = topics } }
    readSkills(bot)
  }

  /// A scan walks folders, so a good one is read again only when the projects change.
  private func readSkills(_ bot: Bot) {
    let projects = bot.skillProjects
    guard scanned != projects else { return }
    scanned = projects
    Task {
      do {
        let scan = try await route.session.api.botSkills(botId: bot.id, repoIds: projects)
        if scanned == projects { skills = scan }
      } catch {
        // Nothing listed, as on the desktop; the next read tries again.
        guard scanned == projects else { return }
        scanned = nil
        if skills == nil { skills = .empty }
      }
    }
  }
}

/// A file in a bot's home, read on its desktop; a failed re-read keeps what was showing (use-bot-home-files.ts).
@MainActor
@Observable
final class BotHomeFile {
  enum State: Equatable {
    case loading, offline
    case ready(String)
    case failed(String?)
  }

  private(set) var state = State.loading
  @ObservationIgnored private let route: BotRoute
  @ObservationIgnored private let path: String
  @ObservationIgnored private var sent = 0

  init(route: BotRoute, path: String) {
    self.route = route
    self.path = path
  }

  var text: String? { if case .ready(let text) = state { text } else { nil } }

  func read() {
    guard let bot = route.bot else { return }
    sent += 1
    let mine = sent
    Task {
      do {
        let text = try await route.session.api.botHomeFile(bot, path: path)
        if mine == sent { state = .ready(text) }
      } catch {
        guard mine == sent, text == nil else { return }
        state = route.online ? .failed((error as? RPCError)?.message) : .offline
      }
    }
  }
}

/// Settings' page of one home file: its loading, offline and failed states (HomeFileBody).
class BotHomeFilePageController: BotSettingsPageController {
  let file: BotHomeFile
  private let name: String
  private var readAt = -1

  init(route: BotRoute, path: String) {
    name = path
    file = BotHomeFile(route: route, path: path)
    super.init(route: route)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func updateProperties() {
    // The route's reads read the file again.
    if readAt != route.reads {
      readAt = route.reads
      file.read()
    }
    super.updateProperties()
  }

  override func build(_ bot: Bot) -> [Section] {
    switch file.state {
    case .loading:
      return [Section(rows: [.spinner(String(localized: "bots.homeFile.reading", defaultValue: "Reading \(name)…"))])]
    case .offline:
      return [
        Section(rows: [
          .custom(noteCell(String(localized: "bots.homeFile.offline", defaultValue: "\(name) opens once \(session.name) is back.")))
        ])
      ]
    case .failed(let detail):
      return [
        failedSection(String(localized: "bots.homeFile.readFailed", defaultValue: "Couldn’t read \(title ?? name)"), detail: detail) {
          [weak self] in self?.file.read()
        }
      ]
    case .ready(let text): return build(bot, text: text)
    }
  }

  func build(_ bot: Bot, text: String) -> [Section] { [] }
}
