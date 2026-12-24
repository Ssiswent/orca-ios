import AVFoundation
import OrcaCore
import UIKit

/// Scan code (app/pair-scan.tsx): a live QR scanner, with Paste code beside it. Presented in its own navigation
/// controller; pairing ends on the new desktop's page.
final class PairingViewController: UIViewController {
  private enum Phase: Equatable {
    case scanning
    /// `canAsk` while the system has not put the camera question yet.
    case cameraOff(canAsk: Bool)
    case connecting
    case paired
    case failed(String)
  }

  /// How the last code came in, which is what Try again goes back to.
  private enum Source { case camera, paste }

  private let attempt = PairingAttempt()
  private let preview = UIView()
  private let capture = AVCaptureSession()
  private let captureQueue = DispatchQueue(label: "orca.pairing.capture")
  private var previewLayer: AVCaptureVideoPreviewLayer?
  private let reticle = LucideView(.qrCode, size: 48, strokeWidth: 1.5, color: UIColor.white.withAlphaComponent(0.85))
  private let mark = UIImageView()
  private let spinner = UIActivityIndicatorView(style: .large)
  private let titleLabel = TextLabel(size: 20, weight: .semibold, lineHeight: 26, alignment: .center, lines: 0)
  private let messageLabel = TextLabel(size: 16, color: Palette.textSecondary, lineHeight: 22, alignment: .center, lines: 0)
  private let primary = UIButton(configuration: .orcaProminent())
  private let secondary = UIButton(configuration: .glass())
  private var primaryAction: (() -> Void)?
  private var secondaryAction: (() -> Void)?
  private var logButton: UIBarButtonItem?
  private var source = Source.camera
  private var phase: Phase = .scanning { didSet { render() } }
  private let initialOffer: PairingOffer?

  /// `offer` is a code already pasted: it pairs at once, without the camera.
  init(offer: PairingOffer? = nil) {
    initialOffer = offer
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "app.pairScan.scanCode", defaultValue: "Scan code")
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
      if self.phase == .connecting { self.navigationItem.rightBarButtonItem = self.logButton }
      (self.navigationController?.topViewController as? PairingLogViewController)?.show()
    }

    preview.translatesAutoresizingMaskIntoConstraints = false
    preview.backgroundColor = Palette.bgRaised
    preview.layer.cornerRadius = Radius.surface
    preview.clipsToBounds = true
    mark.contentMode = .center
    spinner.hidesWhenStopped = true
    spinner.color = Palette.textPrimary
    for view in [reticle, mark, spinner] as [UIView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      preview.addSubview(view)
      NSLayoutConstraint.activate([
        view.centerXAnchor.constraint(equalTo: preview.centerXAnchor),
        view.centerYAnchor.constraint(equalTo: preview.centerYAnchor),
      ])
    }

    primary.addAction(UIAction { [weak self] _ in self?.primaryAction?() }, for: .primaryActionTriggered)
    secondary.addAction(UIAction { [weak self] _ in self?.secondaryAction?() }, for: .primaryActionTriggered)
    secondary.configuration?.baseForegroundColor = Palette.textPrimary
    // Errors can span several lines. Keep the actions available and let the rest scroll above them.
    let actions = UIStackView(arrangedSubviews: [primary, secondary])
    actions.axis = .vertical
    actions.spacing = Spacing.md
    actions.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(actions)
    // Hidden stack items must still collapse.
    for button in [primary, secondary] {
      button.configuration?.imagePadding = Spacing.sm
      let height = button.heightAnchor.constraint(greaterThanOrEqualToConstant: 50)
      height.priority = UILayoutPriority(999)
      height.isActive = true
    }

    let scroll = UIScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.contentInsetAdjustmentBehavior = .never
    view.addSubview(scroll)
    let status = UIStackView(arrangedSubviews: [titleLabel, messageLabel])
    status.axis = .vertical
    status.spacing = Spacing.sm
    status.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(preview)
    scroll.addSubview(status)

    let guide = view.safeAreaLayoutGuide
    let content = scroll.contentLayoutGuide
    let frame = scroll.frameLayoutGuide
    let preferredWidth = preview.widthAnchor.constraint(equalTo: frame.widthAnchor, multiplier: 0.8)
    // Shrink the preview before scrolling, but never compress a multiline error to make it fit.
    preferredWidth.priority = UILayoutPriority(748)
    let fitGuide = content.heightAnchor.constraint(lessThanOrEqualTo: frame.heightAnchor)
    fitGuide.priority = UILayoutPriority(749)
    // In a short landscape sheet, keep the scanner large enough to aim.
    let minimumPreview = preview.heightAnchor.constraint(greaterThanOrEqualToConstant: 144)
    minimumPreview.priority = UILayoutPriority(752)
    NSLayoutConstraint.activate([
      actions.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: Spacing.lg),
      actions.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -Spacing.lg),
      actions.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -Spacing.lg),
      scroll.topAnchor.constraint(equalTo: guide.topAnchor),
      scroll.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: actions.topAnchor, constant: -Spacing.md),
      content.widthAnchor.constraint(equalTo: frame.widthAnchor),
      fitGuide,
      preview.topAnchor.constraint(equalTo: content.topAnchor, constant: Spacing.xl),
      preview.centerXAnchor.constraint(equalTo: content.centerXAnchor),
      preferredWidth,
      minimumPreview,
      preview.heightAnchor.constraint(lessThanOrEqualTo: frame.heightAnchor),
      preview.heightAnchor.constraint(equalTo: preview.widthAnchor),
      status.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: Spacing.xl),
      status.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Spacing.xl),
      status.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Spacing.xl),
      status.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Spacing.sm),
    ])
    render()
    NotificationCenter.default.addObserver(
      self, selector: #selector(becameActive), name: UIApplication.didBecomeActiveNotification, object: nil)
    if let initialOffer {
      source = .paste
      pair(initialOffer)
    } else {
      startCamera()
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    previewLayer?.frame = preview.bounds
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    if phase == .scanning, previewLayer != nil { runCamera(true) }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    runCamera(false)
    // Not when the first-run choices replaced this page: they still hold the system's question back.
    if navigationController?.isBeingDismissed ?? false { attempt.cancel() }
  }

  /// Back from Settings, the camera may have been allowed or refused.
  @objc private func becameActive() {
    guard case .cameraOff = phase else { return }
    startCamera()
  }

  // MARK: State

  private func render() {
    guard isViewLoaded else { return }
    var heading: String?
    var message: String?
    var symbol: (Lucide, UIColor)?
    primaryAction = nil
    secondaryAction = nil
    spinner.stopAnimating()
    previewLayer?.isHidden = phase != .scanning
    reticle.isHidden = phase != .scanning
    if phase != .connecting, attempt.entries.isEmpty { navigationItem.rightBarButtonItem = nil }
    let paste = (String(localized: "app.pairScan.pasteCode", defaultValue: "Paste code"), Lucide.clipboard)
    let scan = (String(localized: "app.pairScan.scanCode", defaultValue: "Scan code"), Lucide.qrCode)
    func offer(_ button: UIButton, _ label: (String, Lucide?)?) {
      button.isHidden = label == nil
      guard let label else { return }
      button.configuration?.title = label.0
      button.configuration?.image = label.1?.image(size: 18, strokeWidth: 2)
    }
    switch phase {
    case .scanning:
      message = String(localized: "app.pairScan.pointAtCode", defaultValue: "Point at the code in Orca on your computer")
      offer(primary, nil)
      offer(secondary, paste)
      secondaryAction = { [weak self] in self?.pasteCode() }
    case .cameraOff(let canAsk):
      heading = String(localized: "app.pairScan.cameraOff", defaultValue: "Camera is off")
      message = String(
        localized: "app.pairScan.allowCameraOrPaste", defaultValue: "Allow the camera to scan, or paste the code.")
      symbol = (.qrCode, Palette.textMuted)
      offer(
        primary,
        (
          canAsk
            ? String(localized: "app.pairScan.allowCamera", defaultValue: "Allow camera")
            : String(localized: "app.pairScan.openSettings", defaultValue: "Open Settings"), nil
        ))
      offer(secondary, paste)
      primaryAction = { [weak self] in
        if canAsk {
          self?.askForCamera()
        } else if let url = URL(string: UIApplication.openSettingsURLString) {
          UIApplication.shared.open(url)
        }
      }
      secondaryAction = { [weak self] in self?.pasteCode() }
    case .connecting:
      message = String(localized: "app.pairScan.connecting", defaultValue: "Connecting…")
      spinner.startAnimating()
      offer(primary, nil)
      offer(secondary, nil)
    case .paired:
      symbol = (.circleCheck, Palette.statusGreen)
      message = String(localized: "connection.connectionHealth.connected", defaultValue: "Connected")
      offer(primary, nil)
      offer(secondary, nil)
    case .failed(let reason):
      heading = String(localized: "app.pairScan.couldNotPair", defaultValue: "Couldn’t pair")
      message = reason
      symbol = (.circleAlert, Palette.statusRed)
      let again: () -> Void = { [weak self] in self?.scanAgain() }
      let pasting: () -> Void = { [weak self] in self?.pasteCode() }
      offer(primary, (String(localized: "app.pairScan.retry", defaultValue: "Try again"), nil))
      offer(secondary, source == .camera ? paste : scan)
      primaryAction = source == .camera ? again : pasting
      secondaryAction = source == .camera ? pasting : again
      UIAccessibility.post(notification: .screenChanged, argument: titleLabel)
    }
    titleLabel.text = heading
    titleLabel.isHidden = heading == nil
    messageLabel.text = message
    mark.isHidden = symbol == nil
    mark.image = symbol?.0.image(size: 56, strokeWidth: 1.5)
    mark.tintColor = symbol?.1
  }

  private func scanAgain() {
    source = .camera
    startCamera()
  }

  // MARK: Camera

  private func startCamera() {
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .notDetermined: askForCamera()
    case .authorized: openCamera()
    default: phase = .cameraOff(canAsk: false)
    }
  }

  private func askForCamera() {
    AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
      DispatchQueue.main.async {
        guard let self else { return }
        switch self.phase {
        case .connecting, .paired: return
        default: granted ? self.openCamera() : (self.phase = .cameraOff(canAsk: false))
        }
      }
    }
  }

  private func openCamera() {
    if previewLayer == nil {
      let output = AVCaptureMetadataOutput()
      guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device),
        capture.canAddInput(input), capture.canAddOutput(output)
      else {
        phase = .cameraOff(canAsk: false)
        return
      }
      capture.addInput(input)
      capture.addOutput(output)
      output.setMetadataObjectsDelegate(self, queue: .main)
      output.metadataObjectTypes = [.qr]
      let layer = AVCaptureVideoPreviewLayer(session: capture)
      layer.videoGravity = .resizeAspectFill
      layer.frame = preview.bounds
      preview.layer.insertSublayer(layer, at: 0)
      previewLayer = layer
    }
    phase = .scanning
    runCamera(true)
  }

  private func runCamera(_ on: Bool) {
    let capture = capture
    captureQueue.async {
      if on, !capture.isRunning { capture.startRunning() } else if !on, capture.isRunning { capture.stopRunning() }
    }
  }

  // MARK: Codes

  private func pasteCode() {
    runCamera(false)
    Self.askForCode(
      over: self,
      invalid: { [weak self] in
        self?.source = .paste
        self?.phase = .failed(Self.invalidCode)
      },
      cancelled: { [weak self] in if self?.phase == .scanning { self?.runCamera(true) } },
      then: { [weak self] offer in
        self?.source = .paste
        self?.pair(offer)
      })
  }

  private static var invalidCode: String {
    String(
      localized: "app.pairScan.invalidPairingCode",
      defaultValue: "Not a valid pairing code — copy it from your computer and paste again")
  }

  /// Asks for a pasted code. Without `invalid`, a wrong one is asked for again with the reason.
  static func askForCode(
    over controller: UIViewController, message: String? = nil, invalid: (() -> Void)? = nil, cancelled: (() -> Void)? = nil,
    then: @escaping (PairingOffer) -> Void
  ) {
    let alert = UIAlertController(
      title: String(localized: "app.pairScan.pasteCodeTitle", defaultValue: "Paste pairing code"),
      message: message
        ?? String(
          localized: "app.pairScan.pasteCodeMessage", defaultValue: "Copy the code shown under the QR on your computer."),
      preferredStyle: .alert)
    alert.addTextField { field in
      field.placeholder = String(
        localized: "app.pairScan.pasteCodePlaceholder", defaultValue: "orca://pair?code=... or paste the code")
      field.autocapitalizationType = .none
      field.autocorrectionType = .no
      field.clearButtonMode = .whileEditing
    }
    alert.addAction(
      UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel) { _ in cancelled?() })
    let pair = UIAlertAction(title: String(localized: "app.pairConfirm.pairButton", defaultValue: "Pair"), style: .default) {
      [weak controller, weak alert] _ in
      if let offer = PairingCode.parse(alert?.textFields?.first?.text ?? "") {
        then(offer)
      } else if let invalid {
        invalid()
      } else if let controller {
        askForCode(over: controller, message: invalidCode, then: then)
      }
    }
    alert.addAction(pair)
    alert.preferredAction = pair
    controller.present(alert, animated: true)
  }

  private func pair(_ offer: PairingOffer) {
    runCamera(false)
    phase = .connecting
    let format = String(localized: "app.pairScan.pairingFailed", defaultValue: "Pairing failed: %1$@")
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

extension PairingViewController: AVCaptureMetadataOutputObjectsDelegate {
  func metadataOutput(
    _ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection
  ) {
    guard phase == .scanning, presentedViewController == nil,
      let value = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue
    else { return }
    source = .camera
    if let offer = PairingCode.parse(value) {
      Haptics.select()
      pair(offer)
    } else {
      runCamera(false)
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      phase = .failed(
        PairingCode.isInstallLink(value)
          ? String(
            localized: "app.pairScan.downloadCodeScanned",
            defaultValue: "That’s the download code. Scan the pairing code in Settings → Mobile on your computer.")
          : String(localized: "app.pairScan.invalidQrCode", defaultValue: "Not a valid Orca QR code"))
    }
  }
}
