import OrcaCore
import UIKit

/// A bot's Settings › Sharing (MobileBotSharing.tsx): its live link, and the ways to publish, update or stop it.
final class BotSharingViewController: BotSettingsPageController {
  private var stopping = false

  override func viewDidLoad() {
    super.viewDidLoad()
    title = BotShareText.sharing
  }

  override func build(_ bot: Bot) -> [Section] {
    let sharing = route.sharing
    sharing.follow(online: route.online)
    var sections: [Section] = []
    guard case .read(let link?) = sharing.read else {
      add(unshared(sharing), header: sharing.read == .read(nil) ? String(localized: "bots.share.notShared", defaultValue: "Not shared") : nil,
        footer: { if case .offline = sharing.read { nil } else { BotShareText.anyoneWithLink } }(), to: &sections)
      return sections
    }
    add(
      [
        linkRow(link, subtitle: BotShareText.updated(link)),
        (
          .value(
            icon: .refreshCw, title: String(localized: "bots.share.updateLink", defaultValue: "Update link"),
            subtitle: String(localized: "bots.share.sameLinkShort", defaultValue: "Copies already made stay as they are."), navigates: true,
            enabled: route.online && !stopping) { [weak self] in self?.share() }, nil
        ),
        manageLinks,
      ], header: String(localized: "bots.share.isShared", defaultValue: "\(bot.name) is shared"), to: &sections)
    sections.append(
      Section(rows: [
        .button(
          title: stopping
            ? String(localized: "bots.share.stopping", defaultValue: "Stopping…")
            : String(localized: "bots.share.stopSharing", defaultValue: "Stop sharing"),
          destructive: true, enabled: route.online && !stopping
        ) { [weak self] in self?.confirmStop(link, name: bot.name) }
      ]))
    return sections
  }

  private var manageLinks: Styled {
    (
      .value(
        icon: .link, title: String(localized: "bots.share.manageLinks", defaultValue: "Manage links"), navigates: true, enabled: route.online
      ) { [weak self] in
        guard let self else { return }
        push(HostSharedLinksViewController(session: session, onLeave: { [route] in route.sharing.reread() }))
      }, nil
    )
  }

  private func unshared(_ sharing: BotShareLinkModel) -> [Styled] {
    if case .offline(let reason) = sharing.read {
      return [
        (
          .value(
            icon: .share2, title: BotShareText.sharing, value: String(localized: "bots.settings.readFailed", defaultValue: "Couldn’t load"),
            subtitle: reason), Decor(lines: 0)
        ),
        (.value(icon: .rotateCw, title: BotShareText.retry) { sharing.reread() }, Decor(titleColor: Palette.accentBlue)),
      ]
    }
    let loading = sharing.read == .loading
    let spinner = UIActivityIndicatorView(style: .medium)
    spinner.startAnimating()
    let ready = route.online && !loading
    let share: Styled = (
      .value(
        icon: .share2, title: String(localized: "bots.share.shareBot", defaultValue: "Share bot…"), enabled: ready
      ) { [weak self] in self?.share() }, Decor(titleColor: Palette.accentBlue, accessory: loading && route.online ? spinner : nil)
    )
    return sharing.read == .read(nil) ? [share, manageLinks] : [share]
  }

  private func share() { push(BotShareFlowViewController(route: route, links: route.sharing)) }

  private func confirmStop(_ link: BotShareLink, name: String) {
    confirm(
      title: String(localized: "bots.share.stopTitle", defaultValue: "Stop sharing \(name)?"),
      message: String(localized: "bots.share.stopDescription", defaultValue: "The link stops working."),
      action: String(localized: "bots.share.stopSharing", defaultValue: "Stop sharing"), at: tapped
    ) { [weak self] in self?.stop(link, name: name) }
  }

  private func stop(_ link: BotShareLink, name: String) {
    stopping = true
    refresh()
    Task {
      defer {
        stopping = false
        refresh()
      }
      do {
        try await session.api.stopBotShare(link.shareId, botId: route.botId)
        Toast.shared.show(String(localized: "bots.share.stopped", defaultValue: "Stopped sharing \(name)"))
        route.sharing.set(nil)
      } catch {
        Toast.shared.show(BotShareText.error(error), kind: .error)
      }
    }
  }
}

extension SettingsActionPageController {
  /// A live link with its copy button.
  func linkRow(_ link: BotShareLink, subtitle: String) -> Styled {
    var look = UIButton.Configuration.plain()
    look.image = Lucide.copy.image(size: 17)
    look.baseForegroundColor = Palette.textSecondary
    look.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 0)
    let copy = UIButton(configuration: look, primaryAction: UIAction { _ in BotShareText.copy(link.url) })
    copy.accessibilityLabel = String(localized: "bots.share.copyLink", defaultValue: "Copy link")
    copy.sizeToFit()
    return (.value(icon: .link2, title: link.urlText, subtitle: subtitle), Decor(lines: 2, accessory: copy))
  }
}
