import OrcaCore
import UIKit

/// Asks before pairing from an `orca://pair` link, naming the address and the key to compare with the computer
/// (app/pair-confirm.tsx). A link without a readable code says so instead.
final class PairConfirmViewController: UIViewController {
  private enum Phase {
    case asking(PairingOffer)
    case connecting
    case paired
    case failed(String)
  }

  private let attempt = PairingAttempt()
  private let icon = UIImageView()
  private let spinner = UIActivityIndicatorView(style: .large)
  private let titleLabel = TextLabel(size: 22, weight: .semibold, lineHeight: 28, alignment: .center, lines: 0)
  private let messageLabel = TextLabel(size: 16, color: Palette.textSecondary, lineHeight: 22, alignment: .center, lines: 0)
  private let facts = UIStackView()
  private let primary = UIButton(configuration: .orcaProminent())
  private let secondary = UIButton(configuration: .glass())
  private var logButton: UIBarButtonItem?
  private var phase: Phase { didSet { render() } }

  private let serverName: String?

  /// `link` is the whole `orca://pair` URL. `serverName` only when this app asked that server for the pairing.
  init(link: String, serverName: String? = nil) {
    self.serverName = serverName
    if let offer = PairingCode.parse(link) {
      phase = .asking(offer)
    } else if (PairingCode.extractCode(fromURL: link) ?? "").isEmpty {
      phase = .failed(String(localized: "app.pair.missingCode", defaultValue: "Missing pairing code"))
    } else {
      phase = .failed(String(localized: "connection.pairConfirmState.invalidCode", defaultValue: "Not a valid pairing code"))
    }
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    let log = UIBarButtonItem(
      image: Lucide.scrollText.image(size: 20, strokeWidth: 2),
      primaryAction: UIAction { [weak self] _ in
        guard let self else { return }
        self.navigationController?.pushViewController(PairingLogViewController(attempt: self.attempt), animated: true)
      })
    log.accessibilityLabel = String(localized: "diagnostics.troubleshootView.connectionLog", defaultValue: "Connection log")
    logButton = log
    attempt.onEntries = { [weak self] in
      guard let self else { return }
      self.navigationItem.rightBarButtonItem = self.logButton
      (self.navigationController?.topViewController as? PairingLogViewController)?.show()
    }

    icon.contentMode = .center
    spinner.hidesWhenStopped = true
    titleLabel.accessibilityTraits = .header
    facts.axis = .vertical
    facts.spacing = Spacing.md
    facts.isLayoutMarginsRelativeArrangement = true
    facts.directionalLayoutMargins = .init(
      top: Spacing.lg, leading: Spacing.lg, bottom: Spacing.lg, trailing: Spacing.lg)
    facts.backgroundColor = Palette.bgPanel
    facts.layer.cornerRadius = Radius.surface
    if case .asking(let offer) = phase {
      facts.addArrangedSubview(
        fact(
          String(localized: "app.pairConfirm.addressLabel", defaultValue: "Address"), HostEndpoint.display(offer.endpoint),
          mono: false))
      if let fingerprint = PairingFlow.fingerprint(publicKeyB64: offer.publicKeyB64) {
        facts.addArrangedSubview(
          fact(
            String(localized: "app.pairConfirm.keyFingerprintLabel", defaultValue: "Key fingerprint"), fingerprint, mono: true))
      }
    }

    let column = UIStackView(arrangedSubviews: [icon, spinner, titleLabel, messageLabel, facts])
    column.axis = .vertical
    column.spacing = Spacing.md
    column.setCustomSpacing(Spacing.xl, after: messageLabel)
    column.translatesAutoresizingMaskIntoConstraints = false
    let scroll = UIScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(column)
    let actions = UIStackView(arrangedSubviews: [primary, secondary])
    actions.axis = .vertical
    actions.spacing = Spacing.md
    actions.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    view.addSubview(actions)
    primary.addAction(UIAction { [weak self] _ in self?.primaryTapped() }, for: .primaryActionTriggered)
    secondary.configuration?.title = String(localized: "common.cancel", defaultValue: "Cancel")
    secondary.configuration?.baseForegroundColor = Palette.textPrimary
    secondary.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .primaryActionTriggered)

    // Hidden stack items must still collapse.
    for button in [primary, secondary] {
      let height = button.heightAnchor.constraint(greaterThanOrEqualToConstant: 50)
      height.priority = UILayoutPriority(999)
      height.isActive = true
    }

    let guide = view.safeAreaLayoutGuide
    let content = scroll.contentLayoutGuide
    let frame = scroll.frameLayoutGuide
    let centre = column.centerYAnchor.constraint(equalTo: content.centerYAnchor)
    centre.priority = .defaultHigh
    NSLayoutConstraint.activate([
      actions.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: Spacing.lg),
      actions.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -Spacing.lg),
      actions.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -Spacing.lg),
      scroll.topAnchor.constraint(equalTo: guide.topAnchor),
      scroll.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: actions.topAnchor, constant: -Spacing.md),
      content.widthAnchor.constraint(equalTo: frame.widthAnchor),
      content.heightAnchor.constraint(greaterThanOrEqualTo: frame.heightAnchor),
      column.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Spacing.xl),
      column.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Spacing.xl),
      column.topAnchor.constraint(greaterThanOrEqualTo: content.topAnchor, constant: Spacing.lg),
      column.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -Spacing.lg),
      centre,
    ])
    render()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    // Not when the first-run choices replaced this page: they still hold the system's question back.
    if navigationController?.isBeingDismissed ?? false { attempt.cancel() }
  }

  private func fact(_ name: String, _ value: String, mono: Bool) -> UIView {
    let label = TextLabel(name, size: 13, color: Palette.textSecondary, lineHeight: 18)
    let field = UITextView()
    field.text = value
    field.font = mono ? .monospacedSystemFont(ofSize: 16, weight: .regular) : .systemFont(ofSize: 16)
    field.textColor = Palette.textPrimary
    field.backgroundColor = .clear
    field.isEditable = false
    field.isScrollEnabled = false
    field.textContainerInset = .zero
    field.textContainer.lineFragmentPadding = 0
    field.textContainer.maximumNumberOfLines = mono ? 0 : 2
    field.textContainer.lineBreakMode = mono ? .byWordWrapping : .byTruncatingMiddle
    field.accessibilityLabel = name
    field.accessibilityValue = value
    let column = UIStackView(arrangedSubviews: [label, field])
    column.axis = .vertical
    column.spacing = 2
    return column
  }

  private func render() {
    guard isViewLoaded else { return }
    var symbol: Lucide? = .laptop
    var tint = Palette.textPrimary
    var message: String?
    spinner.stopAnimating()
    facts.isHidden = true
    primary.isHidden = true
    secondary.isHidden = true
    switch phase {
    case .asking:
      titleLabel.text =
        serverName.map { String(format: String(localized: "app.pairConfirm.pairNamedServer", defaultValue: "Pair with %1$@?"), $0) }
        ?? String(localized: "app.pairConfirm.pairThisComputer", defaultValue: "Pair with this computer?")
      message = String(localized: "app.pairConfirm.onlyYourOwn", defaultValue: "Only pair with a computer you trust.")
      facts.isHidden = false
      primary.configuration?.title = String(localized: "app.pairConfirm.pairButton", defaultValue: "Pair")
      primary.isHidden = false
      secondary.isHidden = false
    case .connecting:
      symbol = nil
      spinner.startAnimating()
      titleLabel.text = String(localized: "app.pairConfirm.connecting", defaultValue: "Connecting…")
      secondary.isHidden = false
    case .paired:
      symbol = .circleCheck
      tint = Palette.statusGreen
      titleLabel.text = String(localized: "connection.connectionHealth.connected", defaultValue: "Connected")
    case .failed(let reason):
      symbol = .circleAlert
      tint = Palette.statusRed
      titleLabel.text = String(localized: "app.pairScan.couldNotPair", defaultValue: "Couldn’t pair")
      message = reason
      primary.configuration?.title = String(localized: "app.pairConfirm.backToHome", defaultValue: "Back to home")
      primary.isHidden = false
      UIAccessibility.post(notification: .screenChanged, argument: titleLabel)
    }
    icon.image = symbol?.image(size: 44, strokeWidth: 1.5)
    icon.tintColor = tint
    icon.isHidden = symbol == nil
    messageLabel.text = message
    messageLabel.isHidden = message == nil
  }

  private func primaryTapped() {
    guard case .asking(let offer) = phase else {
      dismiss(animated: true)
      return
    }
    phase = .connecting
    let format = String(localized: "app.pairConfirm.pairingFailed", defaultValue: "Pairing failed: %1$@")
    attempt.start(offer, failureFormat: format) { [weak self] result in
      guard let self else { return }
      switch result {
      case .success(let host):
        self.phase = .paired
        self.finishPairing(with: host)
      case .failure(let failure):
        self.phase = .failed(failure.message)
      }
    }
  }
}
