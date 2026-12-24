import OrcaCore
import UIKit

/// What covers the terminal's screen while there is none to show, and the button back to the newest output.
final class TerminalOverlay: UIView {
  enum State: Equatable {
    case none
    /// A stream on its way: a spinner in the middle.
    case loading
    /// It ended with a reason, or never answered.
    case failed(String)
  }

  var onRetry: (() -> Void)?
  var onLatest: (() -> Void)?
  /// What the spinner says it is waiting for, such as the tab's name.
  var loadingTitle: String? {
    didSet { if let loadingTitle, !loadingTitle.isEmpty { loading.text = loadingTitle } }
  }

  private let pill = GlassSurface(visible: false)
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let loading = TextLabel(
    String(localized: "session.activeContent.loadingTerminal", defaultValue: "Loading terminal"), size: 15, weight: .medium)
  private let card = GlassSurface()
  private let title = TextLabel(size: 17, weight: .semibold, alignment: .center, lines: 0)
  private let reason = TextLabel(size: 15, color: Palette.textSecondary, alignment: .center, lines: 0)
  private let latest = UIButton(configuration: .glass())

  init() {
    super.init(frame: .zero)
    pill.cornerConfiguration = .capsule()
    spinner.hidesWhenStopped = false
    let row = UIStackView(arrangedSubviews: [spinner, loading])
    row.spacing = Spacing.sm
    row.translatesAutoresizingMaskIntoConstraints = false
    pill.contentView.addSubview(row)
    row.pin(to: pill.contentView, insets: UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 16))

    card.cornerConfiguration = .corners(radius: .fixed(Radius.floating))
    card.isHidden = true
    let retry = UIButton(
      configuration: .orcaProminent(),
      primaryAction: UIAction(title: String(localized: "common.retry", defaultValue: "Retry")) { [weak self] _ in self?.onRetry?() })
    let column = UIStackView(arrangedSubviews: [title, reason, retry])
    column.axis = .vertical
    column.alignment = .center
    column.spacing = Spacing.md
    column.translatesAutoresizingMaskIntoConstraints = false
    card.contentView.addSubview(column)
    column.pin(to: card.contentView, insets: UIEdgeInsets(top: 20, left: 20, bottom: 20, right: 20))

    latest.configuration?.image = Lucide.arrowDown.image(size: 18)
    latest.configuration?.cornerStyle = .capsule
    latest.configuration?.baseForegroundColor = Palette.textPrimary
    latest.accessibilityLabel = String(localized: "session.nativeChatFloatingControls.scrollToLatest", defaultValue: "Scroll to latest")
    latest.addAction(UIAction { [weak self] _ in self?.onLatest?() }, for: .touchUpInside)
    latest.isHidden = true

    for view in [pill, card, latest] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }
    NSLayoutConstraint.activate([
      pill.centerXAnchor.constraint(equalTo: centerXAnchor),
      pill.centerYAnchor.constraint(equalTo: centerYAnchor),
      card.centerXAnchor.constraint(equalTo: centerXAnchor),
      card.centerYAnchor.constraint(equalTo: centerYAnchor),
      card.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: Spacing.xl),
      card.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
      latest.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.md),
      latest.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.md),
      latest.widthAnchor.constraint(equalToConstant: 44),
      latest.heightAnchor.constraint(equalToConstant: 44),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Only its own buttons take touches; the rest of it lies over the terminal.
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let hit = super.hitTest(point, with: event)
    return hit === self ? nil : hit
  }

  func show(_ state: State) {
    if state == .loading { spinner.startAnimating() } else { spinner.stopAnimating() }
    pill.setVisible(state == .loading, animated: window != nil)
    guard case .failed(let message) = state else {
      card.isHidden = true
      return
    }
    title.text = message.isEmpty
      ? String(localized: "session.activeContent.terminalTakingLonger", defaultValue: "Terminal is taking longer than expected")
      : L("Terminal Unavailable")
    reason.text = message
    reason.isHidden = message.isEmpty
    card.isHidden = false
  }

  func showsLatest(_ shows: Bool) {
    guard latest.isHidden == shows else { return }
    latest.isHidden = !shows
  }
}

/// A terminal tab before its terminal exists: the desktop is still starting it (MobileSessionActiveContent.tsx).
/// After a while it says so, and offers to ask again.
final class PendingTerminalViewController: UIViewController {
  /// Asks the desktop to bring the tab's terminal up.
  private let onRetry: () -> Void
  private let name: String?
  private let overlay = TerminalOverlay()
  private var wait: Task<Void, Never>?

  private static let attempts = 5
  private static let interval = Duration.seconds(3)

  init(title: String?, onRetry: @escaping () -> Void) {
    name = title
    self.onRetry = onRetry
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit { wait?.cancel() }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    overlay.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(overlay)
    overlay.pin(to: view)
    overlay.loadingTitle = name
    overlay.onRetry = { [weak self] in self?.start() }
    start()
  }

  private func start() {
    overlay.show(.loading)
    wait?.cancel()
    wait = Task { [weak self] in
      for _ in 0..<Self.attempts {
        guard (try? await Task.sleep(for: Self.interval)) != nil else { return }
        self?.onRetry()
      }
      guard (try? await Task.sleep(for: Self.interval)) != nil else { return }
      self?.overlay.show(.failed(""))
    }
  }
}
