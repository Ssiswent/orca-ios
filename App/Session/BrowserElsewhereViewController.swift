import OrcaCore
import UIKit

/// A page a paired computer draws in its own browser, which can't be streamed here
/// (MobileBrowserClientHostState.tsx): where it is, and its address to open or copy.
final class BrowserElsewhereViewController: UIViewController {
  private var page: BrowserTabState

  init(_ page: BrowserTabState) {
    self.page = page
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func apply(_ page: BrowserTabState) {
    guard page != self.page else { return }
    self.page = page
    setNeedsUpdateContentUnavailableConfiguration()
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
  }

  private var heading: String {
    let device = page.elsewhere?.device ?? ""
    switch (page.elsewhere?.isOffline ?? false, device.isEmpty) {
    case (true, false): return String(localized: "browser.clientHost.offlineNamed", defaultValue: "\(device) is offline")
    case (true, true):
      return String(localized: "browser.clientHost.offline", defaultValue: "The computer showing this page is offline")
    case (false, false): return String(localized: "browser.clientHost.openOnNamed", defaultValue: "Showing on \(device)")
    case (false, true): return String(localized: "browser.clientHost.openOn", defaultValue: "Showing on another computer")
    }
  }

  override func updateContentUnavailableConfiguration(using _: UIContentUnavailableConfigurationState) {
    var configuration = UIContentUnavailableConfiguration.empty()
    configuration.image = Lucide.laptop.image(size: 34, strokeWidth: 1.6)
    configuration.imageProperties.tintColor = Palette.textMuted
    configuration.text = heading
    configuration.textProperties.font = .systemFont(ofSize: 17, weight: .semibold)
    configuration.textProperties.color = Palette.textPrimary
    configuration.secondaryTextProperties.color = Palette.textSecondary
    let url = page.url
    if !BrowserURL.isBlank(url) {
      configuration.secondaryText = url
      let copy = UIAction(title: String(localized: "session.linkActionSheet.copyLink", defaultValue: "Copy link")) { _ in
        UIPasteboard.general.string = url
        Toast.shared.show(String(localized: "common.copied", defaultValue: "Copied"))
      }
      if BrowserURL.opensOnPhone(url), let address = URL(string: url) {
        var open = UIButton.Configuration.prominentGlass()
        open.baseBackgroundColor = Palette.accentBlue
        configuration.button = open
        configuration.buttonProperties.primaryAction = UIAction(
          title: String(localized: "session.linkActionSheet.openInBrowser", defaultValue: "Open in system browser")
        ) { _ in UIApplication.shared.open(address) }
        configuration.secondaryButton = .plain()
        configuration.secondaryButtonProperties.primaryAction = copy
      } else {
        configuration.button = .glass()
        configuration.buttonProperties.primaryAction = copy
      }
    }
    contentUnavailableConfiguration = configuration
  }
}
