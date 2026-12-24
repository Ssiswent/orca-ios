import OrcaCore
import UIKit

/// Settings (settings/settings-menu-screen.tsx): the official menu on a system grouped list, with this app's own page.
final class SettingsViewController: SettingsPageViewController {
  /// Pairing keys that removing a computer couldn't confirm gone.
  private var leftovers = SharedAgents.Leftovers()
  private var retriedCleanup = false

  override init() {
    super.init()
    hidesBottomBarWhenPushed = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "common.settings", defaultValue: "Settings")
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    leftovers = AppModel.shared.credentialsUnavailable ? .init() : AppModel.shared.leftoverCredentials
    retriedCleanup = false
    // Back from a page, its value may have changed.
    rebuild()
  }

  override func updateProperties() {
    super.updateProperties()
    _ = AppUpdateChecker.shared.available
    rebuild()
  }

  private func rebuild() {
    let inChat = PhoneSettings.openSessionsInChat
    sections = [
      Section(rows: [
        opens(.monitor, String(localized: "diagnostics.useTroubleshootDiagnostics.hosts", defaultValue: "Hosts")) { HostsSettingsViewController() }
      ]),
      Section(rows: [
        opens(
          .sunMoon, String(localized: "settings.menuItems.appearance", defaultValue: "Appearance"),
          value: AppearanceViewController.Theme.current.title
        ) { AppearanceViewController() },
        opens(.bell, String(localized: "settings.menuItems.notifications", defaultValue: "Notifications")) { NotificationsViewController() },
        opens(.mic, String(localized: "settings.menuItems.voice", defaultValue: "Voice")) { VoiceSettingsViewController() },
        opens(.smartphone, String(localized: "orcaios.settings.title", defaultValue: "Orca iOS")) { OrcaIOSSettingsViewController() },
      ]),
      Section(
        footer: inChat
          ? String(localized: "settings.defaultAgentView.chatDescription", defaultValue: "Read formatted messages and code.")
          : String(localized: "settings.defaultAgentView.tuiDescription", defaultValue: "Control the agent in the terminal."),
        rows: [
          .segmented(
            title: String(localized: "settings.defaultAgentView.title", defaultValue: "Default agent view"),
            items: [
              String(localized: "settings.defaultAgentView.chat", defaultValue: "Chat UI"),
              String(localized: "settings.defaultAgentView.tui", defaultValue: "TUI"),
            ],
            selected: inChat ? 0 : 1,
            onChange: { [weak self] index in
              PhoneSettings.openSessionsInChat = index == 0
              self?.rebuild()
            })
        ]),
      Section(rows: [
        opens(.terminal, String(localized: "settings.menuItems.terminal", defaultValue: "Terminal")) { TerminalSettingsViewController() },
        opens(.messageSquare, String(localized: "settings.menuItems.chat", defaultValue: "Chat")) { ChatUISettingsViewController() },
        opens(
          .globe, String(localized: "settings.menuItems.browser", defaultValue: "Browser"),
          value: BrowserSettingsViewController.title(PhoneSettings.linkOpenMode)
        ) { BrowserSettingsViewController() },
      ]),
    ] + cleanup() + [
      Section(rows: [
        opens(.wrench, String(localized: "settings.menuItems.troubleshooting", defaultValue: "Troubleshooting")) {
          TroubleshootingViewController()
        },
        opens(
          .info, String(localized: "settings.menuItems.about", defaultValue: "About"),
          value: AppUpdateChecker.shared.available == nil
            ? AppUpdateChecker.installedVersion
            : String(localized: "settings.menuItems.updateAvailable", defaultValue: "Update available")
        ) { AboutViewController() },
        leaves(
          .shield, String(localized: "settings.menuScreen.privacyPolicy", defaultValue: "Privacy policy"), "https://orca.dev/privacy"),
        leaves(
          .lifeBuoy, String(localized: "settings.menuScreen.support", defaultValue: "Support"),
          "https://github.com/huami1314/orca-ios/issues"),
      ]),
    ]
  }

  /// Pairing credential cleanup (settings/pending-credential-cleanup-card.tsx).
  private func cleanup() -> [Section] {
    guard !leftovers.isEmpty else { return [] }
    let status =
      retriedCleanup
      ? String(
        localized: "settings.pendingCredentialCleanupCard.retryFailed",
        defaultValue: "Cleanup still couldn't be confirmed. Try again later.")
      : leftovers.count > 0
        ? String(
          localized: "settings.pendingCredentialCleanupCard.cleanupUnconfirmed",
          defaultValue: "Couldn't confirm cleanup for \(leftovers.count) credentials on this device.")
        : String(
          localized: "settings.pendingCredentialCleanupCard.statusCheckFailed",
          defaultValue: "Couldn't check cleanup status on this device. Retry to be safe.")
    return [
      Section(rows: [
        .detail(
          Detail(
            image: Lucide.keyRound.image(size: 18, strokeWidth: 2).withTintColor(Palette.statusAmber, renderingMode: .alwaysOriginal),
            title: String(localized: "settings.pendingCredentialCleanupCard.title", defaultValue: "Pairing credential cleanup"),
            subtitle: status, subtitleLines: 3)),
        .button(title: String(localized: "common.retry", defaultValue: "Retry")) { [weak self] in
          guard let self else { return }
          leftovers = AppModel.shared.clearLeftoverCredentials()
          retriedCleanup = true
          rebuild()
        },
      ])
    ]
  }

  private func opens(_ icon: Lucide, _ title: String, value: String? = nil, _ page: @escaping () -> UIViewController) -> Row {
    .value(icon: icon, title: title, value: value, navigates: true) { [weak self] in
      self?.navigationController?.pushViewController(page(), animated: true)
    }
  }

  /// A row that leaves the app ends in an arrow out instead of a chevron.
  private func leaves(_ icon: Lucide, _ title: String, _ url: String) -> Row {
    .detail(
      Detail(
        image: icon.image(size: 18, strokeWidth: 2), title: title, accessory: .icon(.arrowUpRight, Palette.textMuted),
        action: { UIApplication.shared.open(URL(string: url)!) }))
  }
}
