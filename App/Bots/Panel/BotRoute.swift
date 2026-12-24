import Observation
import OrcaCore
import UIKit

/// The bot whose panel is open: its record as its desktop last sent it, and what it is up to (use-route-bot.ts).
@MainActor
@Observable
final class BotRoute {
  let session: HostSession
  let botId: String
  private(set) var activity: BotActivity?
  private(set) var loading = false
  private(set) var error: String?
  /// One save at a time; every switch locks while it runs.
  private(set) var saving = false
  /// What Orca Cloud says of its connectors, read once a Settings page asks.
  @ObservationIgnored private(set) lazy var connectors = BotConnectorsModel(route: self)
  /// What its home holds, read once a Settings page asks.
  @ObservationIgnored private(set) lazy var home = BotHomeModel(route: self)
  @ObservationIgnored private(set) lazy var tools = BotToolsModel(route: self)
  @ObservationIgnored private(set) lazy var sharing = BotShareLinkModel(api: session.api, botId: botId)
  /// How many times the desktop said something here changed, for pages that read more than the record.
  private(set) var reads = 0
  @ObservationIgnored private var queued = false
  @ObservationIgnored private var updates: Task<Void, Never>?

  init(session: HostSession, botId: String) {
    self.session = session
    self.botId = botId
    guard let kept = session.api.kept(page) else { return }
    Task {
      guard let saved = try? await kept.botActivity(botId: botId), activity == nil, reads == 0 else { return }
      activity = saved
    }
  }

  /// The name its activity is kept under on the phone.
  private var page: String { "bot-activity-" + botId }

  var bot: Bot? { session.bot(id: botId) }
  var online: Bool { session.connectionState == .connected }
  /// Settings can't be saved now.
  var locked: Bool { saving || !online }

  func start() {
    guard updates == nil else { return }
    read()
    let stream = session.botUpdates(botId: botId, kinds: BotChangeScope.all)
    updates = Task { [weak self] in
      for await _ in stream {
        self?.reads += 1
        self?.read()
        self?.connectors.refresh()
        self?.home.refresh()
        self?.tools.refresh()
      }
    }
  }

  isolated deinit { updates?.cancel() }

  func stop() {
    updates?.cancel()
    updates = nil
  }

  /// One read at a time; a change during a read queues exactly one more. A failed read keeps what is shown.
  func read() {
    queued = true
    guard !loading else { return }
    loading = true
    Task {
      while queued {
        queued = false
        do {
          activity = try await session.api.keeping(page).botActivity(botId: botId)
          error = nil
        } catch let refusal as RPCError where ["method_not_found", "forbidden"].contains(refusal.code) {
          // An older desktop: no activity.
          activity = nil
          error = nil
        } catch {
          self.error = TasksViewController.message(error)
        }
      }
      loading = false
    }
  }

  /// Saves settings and shows the bot the desktop answers with everywhere at once; false when it wasn't saved.
  @discardableResult
  func save(_ updates: JSONValue) async -> Bool {
    guard !locked else {
      if !online { Toast.shared.show(offlineText, kind: .error) }
      return false
    }
    saving = true
    defer { saving = false }
    do {
      session.apply(try await session.api.updateBot(botId: botId, updates))
      return true
    } catch {
      Toast.shared.show(Self.saveError(error, session: session), kind: .error)
      return false
    }
  }

  /// `save`, for a page that words its own failure.
  func edit(_ updates: JSONValue) async throws {
    saving = true
    defer { saving = false }
    session.apply(try await session.api.updateBot(botId: botId, updates))
  }

  func upload(_ png: Data) async -> Bool {
    saving = true
    defer { saving = false }
    do {
      session.apply(try await session.api.uploadBotAvatar(botId: botId, png: png))
      return true
    } catch {
      Toast.shared.show(Self.saveError(error, session: session), kind: .error)
      return false
    }
  }

  /// Starts a look around; why it couldn't, when it couldn't.
  func lookNow() async -> String? {
    do {
      try await session.api.lookNow(botId: botId)
      read()
      return nil
    } catch {
      guard online else { return offlineText }
      return switch (error as? RPCError)?.message {
      case "look_now_running"?: String(localized: "bots.upNext.lookNowRunning", defaultValue: "Already looking around.")
      case "look_now_paused"?: String(localized: "bots.upNext.lookNowPaused", defaultValue: "Turn the bot on to look around.")
      default: String(localized: "bots.upNext.lookNowFailed", defaultValue: "Couldn’t start a look. Try again.")
      }
    }
  }

  /// Takes everyone added off one at a time; the names of the ones that stayed.
  func removeEveryone() async -> [String] {
    guard let bot, !locked else { return [] }
    saving = true
    defer { saving = false }
    var failed: [String] = []
    for member in bot.members {
      do { session.apply(try await session.api.removeBotMember(botId: botId, member)) } catch { failed.append(member.shownName) }
    }
    return failed
  }

  /// Puts words in the bot's Home Chat, unsent, and shows it.
  func ask(_ draft: String, from navigation: UINavigationController?) {
    guard let bot else { return }
    let home = navigation?.viewControllers.last { ($0 as? SessionViewController)?.worktreeId == bot.homeWorktreeId }
    if let home = home as? SessionViewController {
      navigation?.popToViewController(home, animated: true)
      home.startHomeChat(of: bot, draft: draft)
    } else {
      BotDirectory.open(bot, in: session, from: navigation, draft: draft)
    }
  }

  var offlineText: String { String(localized: "bots.items.write.offline", defaultValue: "\(session.name) is offline.") }

  static func saveError(_ error: Error, session: HostSession) -> String {
    if session.connectionState != .connected {
      return String(localized: "bots.items.write.offline", defaultValue: "\(session.name) is offline.")
    }
    if (error as? RPCError)?.data?["botFailure"] != nil { return BotFailureText.text(error) }
    switch (error as? RPCError)?.message {
    case "bot_name_taken"?: return String(localized: "bots.settings.nameTaken", defaultValue: "Another bot already has that name.")
    case "bot_avatar_invalid"?:
      return String(localized: "bots.picture.invalid", defaultValue: "That picture could not be used. Pick a PNG or JPG image.")
    case let message? where !message.isEmpty: return message
    default: return String(localized: "bots.saveFailed", defaultValue: "Couldn’t save")
    }
  }
}
