import UIKit

/// Settings › Browser (settings/browser-settings-screen.tsx): where links tapped in terminal output and chat
/// open. Kept on this phone.
final class BrowserSettingsViewController: SettingsPageViewController {
  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "settings.browserSettingsScreen.title", defaultValue: "Browser")
    rebuild()
  }

  private func rebuild() {
    let current = PhoneSettings.linkOpenMode
    sections = [
      Section(
        header: String(localized: "settings.browserSettingsScreen.openLinks", defaultValue: "Open links"),
        rows: PhoneSettings.LinkOpenMode.allCases.map { mode in
          .check(title: Self.title(mode), subtitle: Self.hint(mode), checked: mode == current) { [weak self] in
            PhoneSettings.linkOpenMode = mode
            self?.rebuild()
          }
        })
    ]
  }

  static func title(_ mode: PhoneSettings.LinkOpenMode) -> String {
    switch mode {
    case .ask: String(localized: "settings.browserSettingsScreen.askEachTime", defaultValue: "Ask each time")
    case .orcaBrowser: String(localized: "settings.browserSettingsScreen.desktopBrowser", defaultValue: "Orca browser on desktop")
    case .phoneBrowser: String(localized: "settings.browserSettingsScreen.phoneBrowser", defaultValue: "Phone browser")
    }
  }

  private static func hint(_ mode: PhoneSettings.LinkOpenMode) -> String {
    switch mode {
    case .ask: String(localized: "settings.browserSettingsScreen.askHint", defaultValue: "Pick a browser or copy the link")
    case .orcaBrowser: String(localized: "settings.browserSettingsScreen.desktopHint", defaultValue: "Streamed from your computer")
    case .phoneBrowser: String(localized: "settings.browserSettingsScreen.phoneHint", defaultValue: "Safari, Chrome or another app")
    }
  }
}
