import OrcaCore
import UIKit

/// The session's body before it has a tab to show: connecting, offline, loading, stalled or empty
/// (MobileSessionContentState.tsx), and a tab whose terminal hasn't started.
final class SessionStateViewController: UIViewController {
  enum State: Equatable {
    case offline(host: String)
    case connecting(host: String)
    case loadingTabs
    case tabsStalled
    case creating
    /// `failure`: why the last try to open one didn't.
    case noTabs(failure: String?)
    case loadingTerminal(title: String)
    case terminalStalled
    case unsupported
  }

  var state: State {
    didSet { if state != oldValue { setNeedsUpdateContentUnavailableConfiguration() } }
  }
  /// The state's one button: reconnect, retry or a new tab. It names itself, for a sheet to point at.
  private let onAction: (UIView) -> Void

  init(_ state: State, onAction: @escaping (UIView) -> Void) {
    self.state = state
    self.onAction = onAction
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
  }

  override func updateContentUnavailableConfiguration(using _: UIContentUnavailableConfigurationState) {
    let retry = String(localized: "common.retry", defaultValue: "Retry")
    switch state {
    case .connecting(let host):
      loading(
        host.isEmpty
          ? String(localized: "session.contentState.connecting", defaultValue: "Connecting…")
          : String(
            format: String(localized: "session.contentState.connectingTo", defaultValue: "Connecting to %1$@…"), host))
    case .loadingTabs: loading(String(localized: "session.presentation.loadingTabs", defaultValue: "Loading tabs"))
    case .creating: loading(String(localized: "session.activeContent.creatingTab", defaultValue: "Creating..."))
    case .loadingTerminal(let title):
      loading(
        title.isEmpty ? String(localized: "session.activeContent.loadingTerminal", defaultValue: "Loading terminal") : title)
    case .offline(let host):
      say(
        .wifiOff,
        host.isEmpty
          ? String(localized: "common.offline.waiting", defaultValue: "Waiting for host")
          : String(format: String(localized: "common.offline.waitingFor", defaultValue: "Waiting for %1$@"), host),
        String(localized: "common.offline.message", defaultValue: "Check that the host is awake and Orca is running."),
        action: String(localized: "common.offline.reconnect", defaultValue: "Reconnect"))
    case .tabsStalled:
      say(
        .circleAlert, String(localized: "session.contentState.tabsStalled", defaultValue: "Tabs are taking longer than expected"),
        nil, action: retry)
    case .terminalStalled:
      say(
        .circleAlert,
        String(localized: "session.activeContent.terminalTakingLonger", defaultValue: "Terminal is taking longer than expected"),
        nil, action: retry)
    case .noTabs(let failure):
      say(
        .squareTerminal, String(localized: "session.activeContent.noTabs", defaultValue: "No tabs open"),
        failure ?? String(localized: "session.activeContent.noTabsStart", defaultValue: "Start an agent or a terminal."),
        action: String(localized: "session.sheets.newTab", defaultValue: "New tab"))
    case .unsupported:
      say(
        .circleAlert, String(localized: "orcaios.session.tabUnsupported", defaultValue: "This tab can't be opened on the phone yet"),
        nil, action: nil)
    }
  }

  private func loading(_ text: String) {
    var configuration = UIContentUnavailableConfiguration.loading()
    configuration.text = text
    configuration.textProperties.font = .systemFont(ofSize: 15)
    configuration.textProperties.color = Palette.textMuted
    contentUnavailableConfiguration = configuration
  }

  private func say(_ icon: Lucide, _ title: String, _ message: String?, action: String?) {
    var configuration = UIContentUnavailableConfiguration.empty()
    configuration.image = icon.image(size: 34, strokeWidth: 1.6)
    configuration.imageProperties.tintColor = Palette.textMuted
    configuration.text = title
    configuration.textProperties.font = .systemFont(ofSize: 17, weight: .semibold)
    configuration.textProperties.color = Palette.textPrimary
    configuration.secondaryText = message
    configuration.secondaryTextProperties.color = Palette.textSecondary
    if let action {
      var button = UIButton.Configuration.prominentGlass()
      button.title = action
      button.baseBackgroundColor = Palette.accentBlue
      configuration.button = button
      configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in
        guard let self else { return }
        self.onAction(self.view)
      }
    }
    contentUnavailableConfiguration = configuration
  }
}
