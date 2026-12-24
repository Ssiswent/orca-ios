import OrcaCore
import UIKit

/// A page of a bot's Settings that lists its people and the ones asking for access, each with its picture and
/// its ways out (bots/MobileWhoCanAskRows.tsx).
class BotPeoplePageController: BotSettingsPageController {
  private(set) var deciding = false
  private var people: [IndexPath: BotMember] = [:]
  private var requests: [IndexPath: BotAccessRequest] = [:]

  override func refresh() {
    people = [:]
    requests = [:]
    super.refresh()
  }

  /// "Asking for access", when anyone is.
  func addRequests(_ waiting: [BotAccessRequest], to sections: inout [Section]) {
    guard !waiting.isEmpty else { return }
    for (row, request) in waiting.enumerated() { requests[IndexPath(row: row, section: firstSection + sections.count)] = request }
    sections.append(
      Section(
        header: String(localized: "bots.access.heading", defaultValue: "Asking for access"),
        rows: waiting.map { request in
          .value(title: request.person, subtitle: BotAccessGrant.line(request), enabled: route.online && !deciding) { [weak self] in
            self?.review(request)
          }
        }))
  }

  /// One row per person; `section` is where `build` puts them and `row` the first one's place in it.
  func personRows(_ members: [BotMember], in section: Int, from row: Int = 0) -> [Row] {
    for (index, member) in members.enumerated() { people[IndexPath(row: row + index, section: firstSection + section)] = member }
    return members.map { member in
      .value(title: member.shownName, enabled: !route.locked) { [weak self] in self?.confirmRemove(member) }
    }
  }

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

  func review(_ request: BotAccessRequest) {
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
}
