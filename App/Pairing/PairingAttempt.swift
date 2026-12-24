import OrcaCore
import UIKit

/// One try at pairing: the connection log it leaves and how it ended. Cancelling closes its sockets and saves nothing.
@MainActor
final class PairingAttempt {
  private(set) var entries: [ConnectionLogEntry] = []
  var onEntries: (() -> Void)?
  private var task: Task<Void, Never>?

  func start(_ offer: PairingOffer, failureFormat: String, completion: @escaping (Result<PairedHost, Failure>) -> Void) {
    cancel()
    entries = []
    // The first-run choices ask about alerts; a new desktop must not raise the system's question first.
    PushCenter.shared.holdsPermissionPrompt = true
    task = Task {
      do {
        let host = try await AppModel.shared.pair(offer) { [weak self] entry in
          DispatchQueue.main.async {
            self?.entries.append(entry)
            self?.onEntries?()
          }
        }
        guard !Task.isCancelled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        completion(.success(host))
      } catch {
        PushCenter.shared.holdsPermissionPrompt = false
        guard !Task.isCancelled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        completion(.failure(Failure(message: Self.message(error, format: failureFormat))))
      }
    }
  }

  func cancel() {
    task?.cancel()
    task = nil
    PushCenter.shared.holdsPermissionPrompt = false
  }

  struct Failure: Error {
    let message: String
  }

  private static func message(_ error: Error, format: String) -> String {
    switch error {
    case PairingError.rejected:
      String(
        localized: "app.pairing.codeExpired",
        defaultValue: "This code expired or was already used. Show a new one on your computer.")
    case PairingError.timedOut(let seconds):
      String(
        format: String(localized: "app.pairing.connectTimedOut", defaultValue: "Your computer didn’t answer in %1$@ seconds."),
        String(seconds))
    case PairingError.runtimeLink:
      String(
        localized: "app.pairScan.runtimeAccessLink",
        defaultValue:
          "This link is for another Orca app. Scan the code in Settings → Mobile on your computer, or run orca pair --mobile on your server."
      )
    case PairingError.unreachable:
      String(localized: "connection.connectionHealth.desktopUnreachable", defaultValue: "Can't reach desktop")
    case PairingError.relaySetupFailed:
      String(localized: "connection.connectionHealth.relayConnectFailed", defaultValue: "Can't connect via Relay")
    default:
      String(format: format, error.localizedDescription)
    }
  }
}

/// The connection log of the pairing attempt on screen, growing while it runs.
final class PairingLogViewController: UIViewController {
  private let attempt: PairingAttempt
  private let column = UIStackView()

  init(attempt: PairingAttempt) {
    self.attempt = attempt
    super.init(nibName: nil, bundle: nil)
    title = String(localized: "diagnostics.troubleshootView.connectionLog", defaultValue: "Connection log")
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    let copy = UIBarButtonItem(
      image: Lucide.copy.image(size: 20, strokeWidth: 2),
      primaryAction: UIAction { [weak self] _ in
        guard let entries = self?.attempt.entries, let base = entries.first?.date else { return }
        UIPasteboard.general.string = entries.map { entry in
          "\(entry.elapsedText(since: base)) \(entry.glyph) \(entry.message)" + (entry.detail.map { " — \($0)" } ?? "")
        }.joined(separator: "\n")
        UINotificationFeedbackGenerator().notificationOccurred(.success)
      })
    copy.accessibilityLabel = String(localized: "common.copy", defaultValue: "Copy")
    navigationItem.rightBarButtonItem = copy

    let scroll = UIScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.alwaysBounceVertical = true
    view.addSubview(scroll)
    scroll.pin(to: view)
    column.axis = .vertical
    column.spacing = Spacing.sm
    column.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(column)
    let content = scroll.contentLayoutGuide
    let frame = scroll.frameLayoutGuide
    NSLayoutConstraint.activate([
      column.topAnchor.constraint(equalTo: content.topAnchor, constant: Spacing.lg),
      column.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Spacing.lg),
      column.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Spacing.lg),
      column.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Spacing.lg),
      column.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -Spacing.lg * 2),
    ])
    show()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if navigationController?.isBeingDismissed ?? false { attempt.cancel() }
  }

  func show() {
    guard isViewLoaded, let base = attempt.entries.first?.date else { return }
    for entry in attempt.entries.dropFirst(column.arrangedSubviews.count) {
      column.addArrangedSubview(ConnectionLogRow(entry: entry, base: base))
    }
  }
}

extension UIViewController {
  /// Success holds for a moment, then the first-run choices still open, then the new desktop's page.
  func finishPairing(with host: PairedHost) {
    Task {
      async let hold: Void? = try? Task.sleep(for: .milliseconds(450))
      let steps = await FirstRunChoicesViewController.openSteps()
      await hold
      guard navigationController?.viewIfLoaded?.window != nil else {
        PushCenter.shared.holdsPermissionPrompt = false
        return
      }
      if steps.isEmpty {
        landOnHost(host.id)
      } else {
        let choices = FirstRunChoicesViewController(steps: steps)
        choices.onFinish = { $0.landOnHost(host.id) }
        navigationController?.setViewControllers([choices], animated: true)
      }
    }
  }

  fileprivate func landOnHost(_ id: PairedHost.ID) {
    PushCenter.shared.holdsPermissionPrompt = false
    let tabs = navigationController?.view.window?.rootViewController as? HomeTabController
    dismiss(animated: true) {
      guard let tabs, let session = AppModel.shared.session(for: id) else { return }
      tabs.open(.feed)
      tabs.selectedList?.pushViewController(HostViewController(session: session), animated: true)
    }
  }
}
