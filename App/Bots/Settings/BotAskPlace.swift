import OrcaCore
import UIKit

/// One connector place's list in Who can ask, and how to find more people for it
/// (mobile/src/bots/who-can-ask-connectors.ts, who-can-ask-chat-apps.ts).
struct BotAskPlace {
  struct Note {
    var title: String
    var detail: String
  }

  var key: String
  var source: String
  /// Its name there: Feishu or Lark.
  var service: String
  /// "Slack · Stably".
  var title: String
  /// For the access confirm.
  var workspace: String?
  /// What new people are stamped with; nil for a list kept only so its people can be removed.
  var workspaceId: String?
  var listed: [BotMember]
  var limit = 0
  var canSearch = false
  var checking = false
  /// Why nobody can be added yet.
  var notYet = ""
  var searchPrompt = ""
  var peopleHeading = ""
  var rolesHeading: String?
  var groupsHeading: String?
  var noMatch: (String) -> Note = { _ in Note(title: "", detail: "") }
  /// Said while the search is empty, for a service that can't list people.
  var idle: Note?
  /// Nobody found with an empty search.
  var empty: Note?
  /// The desktop is too old to find people here.
  var needsUpdate = false
  var ownerIds: [String] = []

  @MainActor
  static func all(of bot: Bot, route: BotRoute) -> [BotAskPlace] {
    let reads = route.connectors
    let name = bot.name
    var places: [BotAskPlace] = []
    func inWorkspace(_ place: inout BotAskPlace, _ workspace: String, detail: String) {
      place.searchPrompt = String(localized: "bots.whoCanAsk.searchIn", defaultValue: "Search people in \(workspace)")
      place.peopleHeading = String(localized: "bots.whoCanAsk.peopleIn", defaultValue: "People in \(workspace)")
      place.noMatch = { query in
        Note(title: String(localized: "bots.whoCanAsk.noOneNamed", defaultValue: "No one named “\(query)” in \(workspace)"), detail: detail)
      }
    }

    let needsSlack = String(
      localized: "bots.whoCanAsk.needsSlack", defaultValue: "Add \(name) to Slack first to pick people from your workspace.")
    for app in bot.slackApps {
      let team = reads.slack.value?.team(app.teamId)
      let installed = team?.installed == true ? team : nil
      let workspace = installed.map { $0.teamName ?? app.teamId }
      var place = BotAskPlace(
        key: "slack:\(app.teamId)", source: "slack", service: "Slack", title: ConnectorText.titled("Slack", workspace), workspace: workspace,
        workspaceId: app.teamId, listed: bot.members(from: "slack", in: app.teamId))
      place.limit = BotMembersFull.botLimit
      place.canSearch = installed != nil
      place.checking = reads.slack.checking
      place.notYet = needsSlack
      place.ownerIds = [installed?.installerUserId].compactMap { $0 }
      let shown = workspace ?? "Slack"
      inWorkspace(
        &place, shown,
        detail: String(
          localized: "bots.whoCanAsk.noMatchDetail",
          defaultValue:
            "Members, guests and people from other organizations in \(shown)’s Slack can be added. Anyone else gets a private note to ask you."))
      places.append(place)
    }
    let slackLeft = bot.members.filter { $0.source == "slack" }
    if bot.slackApps.isEmpty, !slackLeft.isEmpty {
      places.append(BotAskPlace(key: "slack", source: "slack", service: "Slack", title: "Slack", listed: slackLeft, notYet: needsSlack))
    }

    for link in bot.linearWorkspaces {
      let owner = reads.linear.value?.workspace(link.workspaceId)
      let workspace = link.urlKey.map { "\(link.name) (linear.app/\($0))" } ?? link.name
      let shown = link.name.isEmpty ? workspace : link.name
      var place = BotAskPlace(
        key: "linear:\(link.workspaceId)", source: "linear", service: "Linear", title: ConnectorText.titled("Linear", link.name),
        workspace: workspace, workspaceId: link.workspaceId, listed: bot.members(from: "linear", in: link.workspaceId))
      place.limit = BotMembersFull.workspaceLimit
      place.canSearch = owner != nil
      place.checking = reads.linear.checking
      place.notYet = String(
        localized: "bots.linear.whoCanAsk.needsSetup",
        defaultValue: "Finish setup to link your Linear account in \(workspace), then pick people here.")
      place.ownerIds = [owner?.userId].compactMap { $0 }
      inWorkspace(
        &place, shown,
        detail: String(
          localized: "bots.linear.whoCanAsk.noMatchDetail",
          defaultValue: "Members and guests of \(shown)’s Linear can be added. Anyone else gets a public reply to ask you."))
      places.append(place)
    }

    for app in bot.chatApps { places.append(chatApp(app, bot: bot, route: route)) }

    if bot.onGitHub {
      let orgs = reads.github.value?.installations(of: bot) ?? []
      let notYet = String(
        localized: "bots.github.whoCanAsk.needsSetup", defaultValue: "Finish setup to link your GitHub account, then pick people here.")
      let exactOnly = String(
        localized: "bots.github.whoCanAsk.exactOnly", defaultValue: "GitHub finds people by their exact username.")
      for org in orgs {
        var place = BotAskPlace(
          key: "github:\(org.installationId)", source: "github", service: "GitHub", title: ConnectorText.titled("GitHub", org.login),
          workspaceId: org.installationId, listed: bot.members(from: "github", in: org.installationId))
        place.limit = BotMembersFull.workspaceLimit
        place.canSearch = true
        place.notYet = notYet
        place.searchPrompt = String(localized: "bots.github.whoCanAsk.search", defaultValue: "Search by GitHub username")
        place.peopleHeading = String(localized: "bots.github.whoCanAsk.found", defaultValue: "People on GitHub")
        place.noMatch = { query in
          Note(
            title: String(localized: "bots.github.whoCanAsk.noUser", defaultValue: "No GitHub user named “\(query)”"), detail: exactOnly)
        }
        place.idle = Note(
          title: String(localized: "bots.github.whoCanAsk.typeUsername", defaultValue: "Type a GitHub username"), detail: exactOnly)
        place.ownerIds = reads.github.value?.accounts.map(\.userId) ?? []
        places.append(place)
      }
      if orgs.isEmpty {
        places.append(
          BotAskPlace(
            key: "github", source: "github", service: "GitHub", title: "GitHub", listed: bot.members.filter { $0.source == "github" },
            checking: reads.github.checking, notYet: notYet))
      }
    }

    // Someone no list shows (their workspace left outside Orca) can still be removed.
    let shown = Set(places.flatMap(\.listed).map(\.id))
    var left: [String: [BotMember]] = [:]
    for member in bot.members where !shown.contains(member.id) { left[member.source, default: []].append(member) }
    for (source, members) in left.sorted(by: { $0.key < $1.key }) {
      let service = BotConnectorName.of(source)
      places.append(BotAskPlace(key: "\(source):other", source: source, service: service, title: service, listed: members))
    }
    return places
  }

  @MainActor
  private static func chatApp(_ app: Bot.ChatApp, bot: Bot, route: BotRoute) -> BotAskPlace {
    let canFind = route.session.status?.supports(HostCapability.botChatAppPeople) == true
    var place = BotAskPlace(
      key: "\(app.source):\(app.workspaceId)", source: app.source, service: app.service, title: ConnectorText.titled(app.service, app.place),
      workspace: app.place, workspaceId: app.workspaceId, listed: bot.members(from: app.source, in: app.workspaceId))
    place.limit = BotMembersFull.workspaceLimit
    place.canSearch = canFind
    place.needsUpdate = !canFind
    place.ownerIds = app.source == "discord" ? route.connectors.discordOwners : [app.ownerId].compactMap { $0 }
    let location = app.place ?? app.service
    let hint: String
    switch app.source {
    case "discord":
      hint = String(localized: "bots.discord.whoCanAsk.emptyHint", defaultValue: "Ask them to mention @Orca in \(location) first.")
      place.searchPrompt = String(localized: "bots.discord.whoCanAsk.search", defaultValue: "Search roles or people")
      place.rolesHeading = String(localized: "bots.discord.whoCanAsk.rolesHeading", defaultValue: "Discord roles")
      place.peopleHeading = String(localized: "bots.discord.whoCanAsk.peopleIn", defaultValue: "Seen in \(location)")
      place.noMatch = {
        Note(title: String(localized: "bots.discord.whoCanAsk.noMatch", defaultValue: "No role or person matching “\($0)”"), detail: hint)
      }
    case "telegram":
      hint = String(localized: "bots.telegram.whoCanAsk.emptyHint", defaultValue: "Ask them to message \(location) first.")
      place.searchPrompt = String(localized: "bots.telegram.whoCanAsk.search", defaultValue: "Search people in Telegram")
      place.peopleHeading = String(localized: "bots.telegram.whoCanAsk.heading", defaultValue: "People in Telegram")
      place.noMatch = {
        Note(title: String(localized: "bots.telegram.whoCanAsk.noMatch", defaultValue: "No person matching “\($0)”"), detail: hint)
      }
    default:
      hint = String(
        localized: "bots.lark.whoCanAsk.emptyHint",
        defaultValue: "Add \(bot.name) to a \(app.service) group, or ask them to message it first.")
      place.searchPrompt = String(
        localized: "bots.lark.whoCanAsk.searchInWithGroups", defaultValue: "Search groups or people in \(location)")
      place.groupsHeading = String(localized: "bots.lark.whoCanAsk.groupsHeading", defaultValue: "\(app.service) groups")
      place.peopleHeading = String(localized: "bots.lark.whoCanAsk.peopleIn", defaultValue: "People in \(location)")
      place.noMatch = {
        Note(
          title: String(localized: "bots.lark.whoCanAsk.noMatchWithGroups", defaultValue: "No group or person matching “\($0)”"),
          detail: hint)
      }
    }
    place.empty = Note(title: String(localized: "bots.whoCanAsk.noneYet", defaultValue: "No one else to add yet"), detail: hint)
    return place
  }
}

extension BotMember {
  /// An app says so in its picture, not its name.
  var shownName: String {
    let name = name.isEmpty ? userId : name
    guard kind == "app", name.lowercased().hasSuffix("(app)") else { return name }
    let short = name.dropLast(5).trimmingCharacters(in: .whitespaces)
    return short.isEmpty ? name : short
  }
}

/// A person's picture, or initials on a grey disc; an app, a role and a group have a mark.
@MainActor
enum BotPersonFace {
  static let size: CGFloat = 32
  private static let pictures = NSCache<NSString, UIImage>()

  static func placeholder(name: String, kind: String?) -> UIImage {
    let format = UIGraphicsImageRendererFormat.preferred()
    return UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { context in
      let bounds = CGRect(x: 0, y: 0, width: size, height: size)
      Palette.translucentFill.setFill()
      UIBezierPath(ovalIn: bounds).fill()
      if kind == "role" {
        UIColor(hex: 0x5865f2).setFill()
        UIBezierPath(ovalIn: bounds.insetBy(dx: 11, dy: 11)).fill()
      } else if let glyph: Lucide = kind == "app" ? .bot : kind == "group" ? .users : kind == "computer" ? .laptop : nil {
        glyph.image(size: 16, strokeWidth: 2.2).withTintColor(Palette.textSecondary, renderingMode: .alwaysOriginal)
          .draw(in: bounds.insetBy(dx: 8, dy: 8))
      } else {
        let words = name.split(whereSeparator: \.isWhitespace)
        let initials = (words.count > 1 ? [words[0], words[words.count - 1]] : Array(words.prefix(1))).compactMap(\.first)
        let text = NSAttributedString(
          string: String(initials).uppercased(),
          attributes: [.font: UIFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: Palette.textSecondary])
        let box = text.size()
        text.draw(at: CGPoint(x: (size - box.width) / 2, y: (size - box.height) / 2))
      }
    }.withRenderingMode(.alwaysOriginal)
  }

  /// Shows the face at once and its picture when it lands.
  static func fill(_ cell: UITableViewCell, name: String, kind: String?, url: String?) {
    guard var content = cell.contentConfiguration as? UIListContentConfiguration else { return }
    content.imageProperties.reservedLayoutSize = CGSize(width: size, height: size)
    content.imageProperties.maximumSize = CGSize(width: size, height: size)
    content.imageProperties.cornerRadius = size / 2
    content.image = url.flatMap { pictures.object(forKey: $0 as NSString) } ?? placeholder(name: name, kind: kind)
    cell.contentConfiguration = content
    guard let url, pictures.object(forKey: url as NSString) == nil, let address = URL(string: url), address.scheme == "https" else { return }
    let shown = content.text
    Task { [weak cell] in
      guard let (data, _) = try? await URLSession.shared.data(from: address), let image = UIImage(data: data) else { return }
      let square = UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { _ in
        image.draw(in: CGRect(x: 0, y: 0, width: size, height: size))
      }
      pictures.setObject(square, forKey: url as NSString)
      guard let cell, var content = cell.contentConfiguration as? UIListContentConfiguration, content.text == shown else { return }
      content.image = square
      cell.contentConfiguration = content
    }
  }
}
