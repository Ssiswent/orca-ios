import Observation
import OrcaCore
import UIKit

/// New bot › From a link: the link's review as the chosen desktop reads it, and what the owner picked for their copy
/// (MobileBotShareReceiveSheet.tsx).
@MainActor
@Observable
final class BotShareReceive {
  enum Permission: String, CaseIterable {
    case ask, full = "full-access", chats

    var title: String {
      switch self {
      case .ask: String(localized: "bots.share.receive.ask", defaultValue: "Ask for approval")
      case .full: String(localized: "bots.share.receive.full", defaultValue: "Full access")
      case .chats: String(localized: "bots.settings.sameAsChats", defaultValue: "Same as chats")
      }
    }

    var detail: String {
      switch self {
      case .ask: String(localized: "bots.share.receive.askDetail", defaultValue: "Picked for bots made from a link")
      case .full: String(localized: "bots.share.receive.fullDetail", defaultValue: "Runs commands without asking")
      case .chats: String(localized: "bots.share.receive.chatsDetail", defaultValue: "Starts from your chat permission setting")
      }
    }
  }

  enum Outcome { case review, stopped, failed(String), replaced }

  private(set) var session: HostSession
  /// The desktops Runs on offers.
  @ObservationIgnored let sessions: [HostSession]
  @ObservationIgnored let onCreated: (Bot, HostSession) -> Void
  private(set) var choices: BotAgentChoices?
  private(set) var review: BotShareReview?
  private(set) var reading = false
  /// The sharer moved the link since this review: Create would write a version not shown.
  var updated = false
  /// The tools the owner lets the bot contact; unticked until they say so.
  var ticked: Set<String> = []
  private var agentPick: String?
  var name: String?
  /// A shuffled mascot; nil keeps the shared picture.
  var mascot: String?
  /// Shown and sent while the link has no picture to keep, so the desktop never picks one unseen.
  private(set) var blankMascot = BotAvatarView.mascotIds.randomElement()
  var permission = Permission.ask
  @ObservationIgnored private var generation = 0

  init(
    session: HostSession, sessions: [HostSession], agent: String, choices: BotAgentChoices?, onCreated: @escaping (Bot, HostSession) -> Void
  ) {
    self.session = session
    self.sessions = sessions
    self.choices = choices
    self.onCreated = onCreated
    agentPick = agent
  }

  /// The bot here that was made from the link.
  func made(from shareId: String) -> Bot? { session.bots.bots.first { $0.sharedFromId == shareId } }

  /// Reads what the link serves now; `again` keeps what the owner chose, and a tick while its tool is unchanged.
  func read(_ shareId: String, again: Bool) async -> Outcome {
    generation += 1
    let mine = generation
    reading = true
    do {
      let next = try await session.api.botShareReview(shareId: shareId)
      guard mine == generation else { return .replaced }
      reading = false
      guard let next else { return .stopped }
      ticked = again ? next.keptTicks(ticked, shownOn: review) : []
      if !again {
        name = nil
        mascot = nil
        blankMascot = BotAvatarView.mascotIds.randomElement()
        permission = .ask
      }
      review = next
      updated = false
      return .review
    } catch {
      guard mine == generation else { return .replaced }
      reading = false
      return .failed(BotShareText.error(error))
    }
  }

  /// The review is read on the desktop that makes the bot, so a move reads the link there.
  func move(to host: HostSession) async -> Outcome {
    guard host !== session, let review else { return .replaced }
    session = host
    choices = nil
    Task { [weak self] in
      let choices = await host.api.botAgentChoices()
      if let self, self.session === host { self.choices = choices }
    }
    return await read(review.shareId, again: true)
  }

  /// The kept agent moves to the desktop's default when it lacks it.
  var agent: String {
    guard let choices else { return agentPick ?? "claude" }
    if let agentPick, choices.agents.contains(agentPick) { return agentPick }
    return choices.preferred ?? choices.agents.first ?? "claude"
  }

  func pick(agent: String) { agentPick = agent }

  var ready: Bool { BotDirectory.refusal(session) == nil && choices?.agents.isEmpty == false && !reading }

  var shownName: String { name ?? BotDraft.freeName(review?.name ?? "", among: session.bots.bots.map(\.name)) }

  /// The mascot the link shares, if this app has it.
  var sharedMascot: String? { review?.mascot.flatMap { BotAvatarView.allMascotIds.contains($0) ? $0 : nil } }

  /// The mascot in place of the shared picture; nil while that is kept.
  var chosenMascot: String? {
    guard let chosen = mascot ?? (review?.picture != nil || sharedMascot != nil ? nil : blankMascot), chosen != sharedMascot else { return nil }
    return chosen
  }

  func create() async throws -> Bot {
    guard let review else { throw HostAPI.invalidBotReply }
    var extra: [String: JSONValue] = [
      "fromShare": ["reviewId": .string(review.reviewId), "toolIds": .array(ticked.sorted().map { .string($0) })]
    ]
    if permission != .chats { extra["permissionMode"] = .string(permission.rawValue) }
    // The desktop writes a shared image itself, and gives the shared mascot its shared look.
    let picture = chosenMascot ?? (review.picture == nil ? sharedMascot : nil)
    let bot = try await session.api.createBot(
      name: shownName.trimmingCharacters(in: .whitespacesAndNewlines), agent: agent, mascotId: picture, extra: extra)
    guard let bot else { throw HostAPI.invalidBotReply }
    return bot
  }
}

extension BotAvatarView {
  /// A shared bot's picture as a copy that keeps it will look: its image, its mascot in its shared look, or its letter.
  func show(_ review: BotShareReview) {
    if let picture = review.picture.flatMap(UIImage.init(data:)) {
      show(picture: picture)
    } else if let mascot = review.mascot, Self.allMascotIds.contains(mascot) {
      show(mascot: mascot, color: review.avatarColor, outfit: review.avatarOutfit)
    } else {
      show(initialOf: review.name)
    }
  }
}

/// A link that no longer works, or the bot already made from it.
final class BotShareNoticeViewController: UIViewController {
  private let configuration: UIContentUnavailableConfiguration

  /// This link no longer works.
  init() {
    var gone = UIContentUnavailableConfiguration.empty()
    gone.image = Lucide.link2Off.image(size: 40)
    gone.text = String(localized: "bots.share.receive.stopped", defaultValue: "This link no longer works")
    gone.secondaryText = String(localized: "bots.share.receive.stoppedDetail", defaultValue: "Ask whoever shared it for a new one.")
    configuration = gone
    super.init(nibName: nil, bundle: nil)
  }

  /// You already have this bot.
  init(have bot: Bot, session: HostSession, open: @escaping () -> Void, again: @escaping () -> Void) {
    var have = UIContentUnavailableConfiguration.empty()
    have.image = BotAvatarView.picture(of: bot, size: 56, session: session)
    have.text = String(localized: "bots.share.receive.have", defaultValue: "You already have this bot")
    let date = BotShareText.date(bot.createdAt.map { Date(timeIntervalSince1970: $0 / 1000) })
    have.secondaryText = String(localized: "bots.share.receive.haveDetail", defaultValue: "\(bot.name) · made \(date)")
    have.button = .prominentGlass()
    have.button.title = String(localized: "bots.share.receive.open", defaultValue: "Open")
    have.buttonProperties.primaryAction = UIAction { _ in open() }
    have.secondaryButton = .plain()
    have.secondaryButton.title = String(localized: "bots.share.review.reviewAgain", defaultValue: "Review again")
    have.secondaryButtonProperties.primaryAction = UIAction { _ in again() }
    configuration = have
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    navigationItem.largeTitleDisplayMode = .never
    contentUnavailableConfiguration = configuration
  }
}
