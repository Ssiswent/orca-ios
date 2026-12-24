import OrcaCore
import UIKit

/// The desktop's share words on the phone (bots/sharing/bot-share-copy.ts, mobile-share-pages.ts).
@MainActor
enum BotShareText {
  static let sharing = String(localized: "bots.settingsView.sharing", defaultValue: "Sharing")
  /// Where teammates can share the bot itself, a link sends a copy.
  @MainActor static func share(on session: HostSession) -> String {
    AppModel.shared.sharedAgents.offersSharing(session.host.id)
      ? String(localized: "bots.share.shareCopy", defaultValue: "Send a copy…")
      : String(localized: "bots.share.shareBot", defaultValue: "Share bot…")
  }

  static let someone = String(localized: "bots.share.review.someone", defaultValue: "Someone")
  static let retry = String(localized: "settings.bots.retry", defaultValue: "Retry")
  static let none = String(localized: "bots.share.none", defaultValue: "None")
  static let soul = String(localized: "bots.share.soul", defaultValue: "Soul")
  static let skills = String(localized: "bots.share.skills", defaultValue: "Skills")
  static let automations = String(localized: "bots.share.automations", defaultValue: "Automations")
  static let tools = String(localized: "bots.share.tools", defaultValue: "Tools")
  static let memory = String(localized: "bots.share.memory", defaultValue: "Memory")
  static let setupNote = String(localized: "bots.share.setupNote", defaultValue: "Setup note")
  static let safetyCheck = String(localized: "bots.share.safetyCheck", defaultValue: "Safety check")
  static let notIncluded = String(localized: "bots.share.notIncluded", defaultValue: "Not included")
  static let anyoneWithLink = String(localized: "bots.share.description", defaultValue: "Anyone with the link can make a copy.")

  static func error(_ error: Error) -> String {
    switch BotShareError.code(of: error) {
    case .blocked?:
      return String(
        localized: "bots.share.error.blocked", defaultValue: "A secret was found in what would be shared. Remove it, then try again.")
    case .noteSecret?:
      return String(
        localized: "bots.share.error.noteSecret",
        defaultValue: "The setup note looks like it holds a secret. Remove it, then try again.")
    case .expired?:
      return String(localized: "bots.share.error.expired", defaultValue: "This share preview expired. Open Share bot again.")
    case .prepareAgain?:
      return String(
        localized: "bots.share.error.prepareAgain",
        defaultValue: "This bot was shared from another window meanwhile. Open Share bot again.")
    case .stopped?:
      return String(localized: "bots.share.error.stopped", defaultValue: "This link was stopped. Publish to make a new link.")
    case .moved?:
      return String(
        localized: "bots.share.error.moved", defaultValue: "This link was updated somewhere else. Open Share bot again to see it.")
    case .unavailable?:
      return String(localized: "bots.share.error.unavailable", defaultValue: "Orca Cloud doesn’t accept bot shares yet.")
    case .avatarRefused?:
      return String(
        localized: "bots.share.error.avatarRefused",
        defaultValue: "Orca Cloud refused the bot’s picture. Pick another picture, then try again.")
    case .tooLarge?:
      return String(
        localized: "bots.share.error.tooLarge",
        defaultValue: "This bot is too large to share. Leave out some memory or skills, then try again.")
    case .signIn?:
      return String(localized: "bots.share.signIn", defaultValue: "Sign in to Orca to share.")
    case .reconnect?:
      return String(localized: "bots.share.reconnect", defaultValue: "Sign in to Orca again to share.")
    case .unreachable?:
      return String(
        localized: "bots.share.error.unreachable", defaultValue: "Couldn't reach Orca Cloud. Check your connection and try again.")
    case .newerSchema?:
      return String(localized: "bots.share.error.newerSchema", defaultValue: "Update Orca to open this shared bot.")
    case .packageInvalid?:
      return String(
        localized: "bots.share.error.packageInvalid",
        defaultValue: "This shared bot couldn't be opened. Ask the person who shared it for a new link.")
    case nil:
      guard let error = error as? RPCError, !error.message.isEmpty else {
        return String(localized: "bots.errors.generic", defaultValue: "Something went wrong. Try again.")
      }
      if error.message == "bot_name_taken" {
        return String(localized: "bots.settings.nameTaken", defaultValue: "Another bot already has that name.")
      }
      // Unlike the desktop, the phone has no log to read: the desktop's own reason is shown.
      return error.message
    }
  }

  static func flag(_ kind: BotShareFlag.Kind) -> String {
    switch kind {
    case .secret: String(localized: "bots.share.flag.secret", defaultValue: "Secret")
    case .pipeToShell: String(localized: "bots.share.flag.pipeToShell", defaultValue: "Runs a downloaded script")
    case .sudo: String(localized: "bots.share.flag.sudo", defaultValue: "Runs as administrator")
    case .sendsFile: String(localized: "bots.share.flag.sendsFile", defaultValue: "Sends a file")
    case .hiddenUnicode: String(localized: "bots.share.flag.hiddenUnicode", defaultValue: "Hidden characters")
    case .runnable: String(localized: "bots.share.flag.runnable", defaultValue: "Runnable file")
    }
  }

  static func color(_ kind: BotShareFlag.Kind) -> UIColor { kind == .secret ? Palette.statusRed : Palette.statusAmber }
  static func icon(_ kind: BotShareFlag.Kind) -> Lucide { kind == .secret ? .shieldAlert : .triangleAlert }

  /// The safety check's one-line value: a secret first, then warnings, else nothing.
  static func check(_ spots: [BotShareFlagSpot]) -> String {
    let secrets = spots.filter { $0.flag.kind == .secret }.count
    if secrets == 1 { return String(localized: "bots.share.secretFound", defaultValue: "1 secret found") }
    if secrets > 1 { return String(localized: "bots.share.secretsFound", defaultValue: "\(secrets) secrets found") }
    if spots.count == 1 { return String(localized: "bots.share.oneWarning", defaultValue: "1 warning") }
    if spots.count > 1 { return String(localized: "bots.share.warnings", defaultValue: "\(spots.count) warnings") }
    return String(localized: "bots.share.nothingFound", defaultValue: "Nothing found")
  }

  /// "release-process, line 6".
  static func place(_ spot: BotShareFlagSpot) -> String {
    guard let line = spot.flag.line else { return spot.place }
    return String(localized: "bots.share.whereLine", defaultValue: "\(spot.place), line \(String(line))")
  }

  static func lines(_ count: Int) -> String {
    count == 1
      ? String(localized: "bots.share.oneLine", defaultValue: "1 line")
      : String(localized: "bots.share.lines", defaultValue: "\(count) lines")
  }

  static func count(_ picked: Int, of all: Int) -> String {
    String(localized: "bots.share.countOf", defaultValue: "\(String(picked)) of \(String(all))")
  }

  /// "Nov 9", or with `time` "Nov 9, 3:12 PM".
  static func date(_ date: Date?, time: Bool = false) -> String {
    guard let date else { return "" }
    let day = Date.FormatStyle.dateTime.month(.abbreviated).day()
    return date.formatted(time ? day.hour().minute() : day)
  }

  static func updated(_ link: BotShareLink) -> String {
    String(localized: "bots.share.updatedAt", defaultValue: "Updated \(date(link.updatedAt, time: true))")
  }

  /// Why an item stays out of the link, as its row says.
  static func notShared(_ why: String) -> String {
    switch why {
    case "webhook": String(localized: "bots.share.webhookNotShared", defaultValue: "Webhook · not shared")
    case "command": String(localized: "bots.share.commandNotShared", defaultValue: "Command · not shared")
    case "link": String(localized: "bots.share.fileLinkNotShared", defaultValue: "Has a symlink or hard link · not shared")
    case "size": String(localized: "bots.share.tooLargeNotShared", defaultValue: "Too large · not shared")
    case "unreadable": String(localized: "bots.share.unreadableNotShared", defaultValue: "Can’t be read · not shared")
    case "limit": String(localized: "bots.share.overLimitNotShared", defaultValue: "Over the skill limit · not shared")
    default: String(localized: "bots.share.notShared", defaultValue: "Not shared")
    }
  }

  static func copy(_ link: String) {
    UIPasteboard.general.string = link
    Toast.shared.show(String(localized: "bots.share.linkCopied", defaultValue: "Link copied"))
  }
}

/// A page of one part's exact text: which part, and how its bar reads.
struct BotSharePartPage {
  var part: String
  var title: String
  var detail: String?
  var showsNames = false

  init(part: String, title: String, detail: String? = nil, showsNames: Bool = false) {
    self.part = part
    self.title = title
    self.detail = detail
    self.showsNames = showsNames
  }

  /// The page that shows a flag's text; nil when nothing shows it.
  @MainActor
  init?(_ spot: BotShareFlagSpot) {
    guard let part = spot.part else { return nil }
    let memory = part.hasPrefix("memory:")
    self.init(part: part, title: spot.place, detail: memory ? BotShareText.memory : nil, showsNames: part.hasPrefix("skill:"))
  }

  @MainActor
  static func soul(lines: Int) -> BotSharePartPage {
    .init(part: "soul", title: BotShareText.soul, detail: "SOUL.md · \(BotShareText.lines(lines))")
  }
}
