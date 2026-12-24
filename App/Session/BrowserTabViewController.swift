import OrcaCore
import UIKit

/// A desktop browser tab (browser/MobileBrowserPane.tsx): the page streams from the desktop as JPEG frames
/// (`browser.screencast`), and taps, drags and typing go back as page commands. Its controls sit in a bar under it.
final class BrowserTabViewController: UIViewController, WorkspaceContent, UIGestureRecognizerDelegate {
  private let api: HostAPI
  private let worktreeId: String
  /// Nil until the host has said what it can do.
  private var capabilities: Set<String>?
  private var page: BrowserTabState
  /// The address on screen: the stream and a finished navigation know it before the tab list does.
  private var url: String

  private let bar = BrowserBottomBar()
  private let keyboard: BrowserPageKeyboard
  private let viewport = UIView()
  private let frameBox = UIView()
  private let frameImage = UIImageView()
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let notice = UIStackView()
  private let noticeText = TextLabel(size: 13, alignment: .center, lines: 0)
  private let reconnectButton = UIButton(configuration: .glass())
  private let failure = UIView()
  private let failureTitle = TextLabel(size: Typography.titleSize, weight: .semibold, lines: 0)
  private let failureText = TextLabel(size: Typography.bodySize, color: Palette.textSecondary, lineHeight: 20, lines: 0)
  private let failureCode = TextLabel(size: Typography.metaSize, color: Palette.textMuted, lines: 0)
  private let proceedError = TextLabel(size: Typography.metaSize, color: Palette.statusRed, lineHeight: 18, lines: 0)
  private let retryButton = UIButton(type: .system)
  private let proceedButton = UIButton(type: .system)
  /// Proceed for one challenge: on its way, or what the host said instead.
  private var proceed: (challengeId: String, failure: BrowserCertificateProceedFailure?)?

  /// Nil until the pane's size is known, which decides it for a page never seen here.
  private var viewMode: BrowserViewMode?
  private var metadata: BrowserFrameMetadata?
  private var zoom = BrowserFrameGeometry.Zoom.none
  private var streamTask: Task<Void, Never>?
  private var startupTimer: Task<Void, Never>?
  private var resizeTimer: Task<Void, Never>?
  private var streamedSize: CGSize = .zero
  private var subscriptionId: String?
  private var busy = false
  private var isGoing = false
  private var hasFrame = false
  /// Why no frames come, and whether trying again could help.
  private var problem: (text: String, canReconnect: Bool)?
  private var focusesAddress = false
  private var foregroundObservers: [NSObjectProtocol] = []

  private lazy var queue = BrowserInputQueue { [weak self] step in await self?.type(step) ?? true }
  private var scroll = BrowserWheelBatch()
  private var scrollAnchor: (x: Double, y: Double)?
  private var scrollsInFlight = 0
  private var lastScroll = Date.distantPast
  /// The host moves the pointer as part of a wheel, so a move of its own isn't needed first.
  private var hostPositionsWheel = false
  private var lastDrag = CGPoint.zero
  private var glide: (link: CADisplayLink, velocity: CGPoint)?
  /// When a touch stopped a gliding page; that touch does nothing else.
  private var glideStoppedAt: TimeInterval?
  private var pinchStart: BrowserFrameGeometry.Zoom?

  private struct PageDialog {
    var type: String
    var message: String
    var text: String
    var origin: String?
    var failed = false
  }
  private var dialog: PageDialog?
  private var prompts: [BrowserPagePrompt] = []
  private var failedPrompt: String?
  /// Answered here, and not yet taken by the host.
  private var answering: Set<String> = []
  /// The question on screen, by `dialog` or its prompt's id.
  private var asked: (id: String, alert: UIAlertController)?

  init(
    api: HostAPI, worktreeId: String, tab: BrowserTabState, capabilities: Set<String>?, hostPlatform: String?
  ) {
    self.api = api
    self.worktreeId = worktreeId
    self.page = tab
    self.url = tab.url
    self.capabilities = capabilities
    keyboard = BrowserPageKeyboard(hostPlatform: hostPlatform)
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit {
    streamTask?.cancel()
    startupTimer?.cancel()
    resizeTimer?.cancel()
    foregroundObservers.forEach(NotificationCenter.default.removeObserver)
  }

  func close() {
    stopStream()
    stopGlide()
    resizeTimer?.cancel()
  }

  private func supports(_ capability: String) -> Bool { capabilities?.contains(capability) == true }
  private var controlsDisabled: Bool { page.pageId == nil || !supports(BrowserCapability.screencast) }
  private var certificateTrustSupported: Bool { supports(BrowserCertificateTrustCapability.certificateTrust) }

  // MARK: Layout

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    view.addSubview(keyboard)
    buildViewport()
    buildBar()
    for part in [viewport, bar] as [UIView] {
      part.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(part)
    }
    let safe = view.safeAreaLayoutGuide
    let rest = bar.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -Spacing.xs)
    rest.priority = .defaultHigh
    NSLayoutConstraint.activate([
      viewport.topAnchor.constraint(equalTo: safe.topAnchor),
      viewport.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      viewport.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      // Not tied to the bar: the page keeps its size while the bar rides the keyboard.
      bar.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: Spacing.md),
      bar.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -Spacing.md),
    ])
    creaseLayout.rest = [
      rest, viewport.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -(BrowserBottomBar.height + Spacing.xs + Spacing.sm)),
    ]
    NSLayoutConstraint.activate(creaseLayout.rest)
    registerForTraitChanges([CreaseTrait.self]) { (self: Self, _) in self.view.setNeedsLayout() }
    barOverKeyboard = bar.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor, constant: -Spacing.sm)
    keyboard.onSteps = { [weak self] in self?.queue.add($0) }
    queue.onFocusMove = { [weak self] in self?.keyboard.forget() }
    queue.onTypingLost = { [weak self] in
      self?.keyboard.forget()
      _ = self?.keyboard.resignFirstResponder()
    }
    let center = NotificationCenter.default
    foregroundObservers = [
      center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.stopStream() }
      },
      center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.restartStream() }
      },
    ]
    updateControls()
  }

  private var barOverKeyboard: NSLayoutConstraint?
  /// Half open like a laptop: the page above the crease, its address and buttons below it.
  private let creaseLayout = CreaseLayout()

  override func viewWillLayoutSubviews() {
    super.viewWillLayoutSubviews()
    creaseLayout.update(view) { band in
      let below = bar.topAnchor.constraint(equalTo: view.topAnchor, constant: band.maxY + Spacing.sm)
      below.priority = .defaultHigh
      return [viewport.bottomAnchor.constraint(equalTo: view.topAnchor, constant: band.minY), below]
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    layoutFrame()
    let size = viewport.bounds.size
    guard size != streamedSize, size.width > 0 else { return }
    guard streamedSize != .zero else { return restartStream() }
    // A new pane size asks the host for frames that fit it, once it has settled.
    resizeTimer?.cancel()
    resizeTimer = Task { [weak self] in
      guard (try? await Task.sleep(for: .milliseconds(150))) != nil, let self, self.viewport.bounds.size != self.streamedSize else { return }
      self.restartStream()
    }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    askNext()
    focusAddressIfNew()
  }

  /// Opens the address as soon as the page takes one, as a new blank tab wants.
  func editAddress() {
    focusesAddress = true
    focusAddressIfNew()
  }

  private func focusAddressIfNew() {
    guard focusesAddress, !controlsDisabled, view.window != nil else { return }
    focusesAddress = false
    if BrowserURL.isBlank(url) { bar.edit() }
  }

  private func buildBar() {
    bar.onBack = { [weak self] in self?.navigate("browser.back") }
    bar.onReload = { [weak self] in self?.navigate("browser.reload") }
    bar.onStop = { [weak self] in self?.stopLoading() }
    bar.onType = { [weak self] in
      guard let self else { return }
      self.keyboard.forget()
      self.keyboard.becomeFirstResponder()
    }
    bar.onGo = { [weak self] text in
      guard let url = BrowserURL.normalize(text) else {
        Toast.shared.show(String(localized: "browser.pane.invalidUrl", defaultValue: "Enter a valid URL."), kind: .error)
        return false
      }
      self?.go(to: url)
      return true
    }
    bar.onEditing = { [weak self] editing in
      self?.barOverKeyboard?.isActive = editing
    }
    bar.menu = { [weak self] in self?.pageMenu() ?? [] }
  }

  private func pageMenu() -> [UIMenuElement] {
    var pageItems: [UIMenuElement] = []
    if page.canGoForward {
      pageItems.append(
        UIAction(
          title: String(localized: "browser.paneView.forward", defaultValue: "Forward"), image: Lucide.arrowRight.image(size: 18)
        ) { [weak self] _ in self?.navigate("browser.forward") })
    }
    pageItems.append(
      UIAction(
        title: String(localized: "browser.pageMenu.desktopSite", defaultValue: "Desktop site"), image: Lucide.monitor.image(size: 18),
        state: viewMode == .web ? .on : .off
      ) { [weak self] _ in self?.select(self?.viewMode == .web ? .mobile : .web) })
    if supports(HostCapability.hardReload) {
      pageItems.append(
        UIAction(
          title: String(localized: "session.browserTabActionSheet.hardReload", defaultValue: "Hard reload"), image: Lucide.refreshCw.image(size: 18)
        ) { [weak self] _ in self?.navigate("browser.reload", ["ignoreCache": true]) })
    }
    var link: [UIMenuElement] = []
    let url = url
    if !BrowserURL.isBlank(url) {
      link.append(
        UIAction(
          title: String(localized: "session.linkActionSheet.copyLink", defaultValue: "Copy link"), image: Lucide.copy.image(size: 18)
        ) { _ in
          UIPasteboard.general.string = url
          Toast.shared.show(String(localized: "session.sheets.linkCopied", defaultValue: "Link copied"))
        })
    }
    if BrowserURL.opensOnPhone(url), let external = URL(string: url) {
      link.append(
        UIAction(
          title: String(localized: "session.linkActionSheet.openInBrowser", defaultValue: "Open in system browser"),
          image: Lucide.externalLink.image(size: 18)
        ) { _ in UIApplication.shared.open(external) })
    }
    var unsafe: [UIMenuElement] = []
    if shownFailure?.proceedChallenge != nil {
      unsafe.append(
        UIAction(
          title: String(localized: "browser.loadFailure.proceedUnsafe", defaultValue: "Proceed anyway (unsafe)"),
          image: Lucide.triangleAlert.image(size: 18), attributes: .destructive
        ) { [weak self] _ in self?.proceedCertificate() })
    }
    return [pageItems, link, unsafe].filter { !$0.isEmpty }.map { UIMenu(options: .displayInline, children: $0) }
  }

  private func buildViewport() {
    viewport.backgroundColor = Palette.bgBase
    viewport.clipsToBounds = true
    frameBox.clipsToBounds = true
    frameImage.contentMode = .scaleToFill
    frameImage.backgroundColor = Palette.bgBase
    frameBox.addSubview(frameImage)
    viewport.addSubview(frameBox)

    let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
    let secondary = UITapGestureRecognizer(target: self, action: #selector(secondaryTapped(_:)))
    secondary.allowedTouchTypes = [UITouch.TouchType.indirectPointer.rawValue as NSNumber]
    secondary.buttonMaskRequired = .secondary
    let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
    press.minimumPressDuration = 0.55
    let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
    pan.maximumNumberOfTouches = 2
    pan.allowedScrollTypesMask = .all
    let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
    tap.require(toFail: press)
    for recognizer in [tap, secondary, press, pan, pinch] as [UIGestureRecognizer] {
      recognizer.delegate = self
      viewport.addGestureRecognizer(recognizer)
    }

    spinner.color = Palette.textSecondary
    spinner.isUserInteractionEnabled = false
    noticeText.textColor = Palette.textPrimary
    reconnectButton.configuration?.title = String(localized: "browser.paneView.reconnect", defaultValue: "Reconnect")
    reconnectButton.addAction(UIAction { [weak self] _ in self?.restartStream() }, for: .primaryActionTriggered)
    notice.axis = .vertical
    notice.alignment = .center
    notice.spacing = Spacing.md
    notice.addArrangedSubview(noticeText)
    notice.addArrangedSubview(reconnectButton)
    notice.backgroundColor = Palette.bgPanel
    notice.layer.cornerRadius = Radius.surface
    notice.isLayoutMarginsRelativeArrangement = true
    notice.directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: Spacing.md, leading: Spacing.lg, bottom: Spacing.md, trailing: Spacing.lg)
    for part in [spinner, notice] as [UIView] {
      part.translatesAutoresizingMaskIntoConstraints = false
      viewport.addSubview(part)
      NSLayoutConstraint.activate([
        part.centerXAnchor.constraint(equalTo: viewport.centerXAnchor),
        part.centerYAnchor.constraint(equalTo: viewport.centerYAnchor),
        part.widthAnchor.constraint(lessThanOrEqualTo: viewport.widthAnchor, constant: -2 * Spacing.xl),
      ])
    }

    // A page that failed to load (MobileBrowserLoadFailure.tsx): the desktop failure page's words over the frame,
    // which shows only a blank page; Retry loads the failed address, Proceed passes a certificate warning.
    retryButton.configuration = Self.failureButton(primary: true)
    retryButton.addAction(UIAction { [weak self] _ in self?.retryFailedLoad() }, for: .primaryActionTriggered)
    proceedButton.configuration = Self.failureButton(primary: false)
    proceedButton.addAction(UIAction { [weak self] _ in self?.proceedCertificate() }, for: .primaryActionTriggered)
    failureCode.font = Typography.mono(Typography.metaSize)
    let actions = UIStackView(arrangedSubviews: [retryButton, proceedButton, UIView()])
    actions.spacing = Spacing.sm
    let column = UIStackView(arrangedSubviews: [failureTitle, failureText, failureCode, proceedError, actions])
    column.axis = .vertical
    column.spacing = Spacing.sm
    column.setCustomSpacing(Spacing.sm + Spacing.xs, after: failureText)
    column.setCustomSpacing(Spacing.sm + Spacing.xs, after: failureCode)
    column.setCustomSpacing(Spacing.sm + Spacing.md, after: proceedError)
    column.translatesAutoresizingMaskIntoConstraints = false
    failure.addSubview(column)
    failure.backgroundColor = Palette.bgBase
    viewport.addSubview(failure)
    failure.pin(to: viewport)
    let width = column.widthAnchor.constraint(equalTo: failure.widthAnchor, constant: -2 * Spacing.xl)
    width.priority = .defaultHigh
    NSLayoutConstraint.activate([
      column.centerXAnchor.constraint(equalTo: failure.centerXAnchor),
      column.centerYAnchor.constraint(equalTo: failure.centerYAnchor),
      column.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
      column.widthAnchor.constraint(lessThanOrEqualTo: failure.widthAnchor, constant: -2 * Spacing.xl),
      width,
    ])
  }

  /// The failure page's buttons: Retry filled in the primary colour, Proceed bare, both 34 pt.
  private static func failureButton(primary: Bool) -> UIButton.Configuration {
    var configuration = UIButton.Configuration.filled()
    configuration.baseBackgroundColor = primary ? Palette.textPrimary : .clear
    configuration.baseForegroundColor = primary ? Palette.bgBase : Palette.textSecondary
    configuration.cornerStyle = .fixed
    configuration.background.cornerRadius = Radius.control
    configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: Spacing.md, bottom: 8, trailing: Spacing.md)
    return configuration
  }

  private static func failureButtonTitle(_ title: String) -> AttributedString {
    AttributedString(title, attributes: AttributeContainer([.font: Typography.font(Typography.bodySize, .semibold)]))
  }

  // MARK: State

  /// The tab as the desktop now describes it: its address, whether it can go back or forward, and how it loads.
  func apply(_ next: BrowserTabState, capabilities: Set<String>?) {
    let learned = capabilities != nil && capabilities != self.capabilities
    if let capabilities { self.capabilities = capabilities }
    let pageChanged = next.pageId != page.pageId
    let urlChanged = next.url != page.url
    page = next
    if urlChanged || pageChanged { url = next.url }
    guard isViewLoaded else { return }
    if urlChanged { resetZoom() }
    if pageChanged {
      viewMode = nil
      keyboard.forget()
    }
    if pageChanged || (learned && streamTask == nil) { restartStream() }
    updateControls()
    focusAddressIfNew()
  }

  private func updateControls() {
    let disabled = controlsDisabled
    bar.apply(
      .init(
        url: url, isEnabled: !disabled, canGoBack: page.canGoBack, isLoading: page.loading || isGoing,
        canStop: supports(BrowserCapability.stop)))
    renderFailure(controlsDisabled: disabled)
    noticeText.text = problem?.text
    notice.isHidden = problem == nil || !failure.isHidden
    reconnectButton.isHidden = problem?.canReconnect != true
    let spins = busy && problem == nil && failure.isHidden && !hasFrame
    spinner.isHidden = !spins
    if spins { spinner.startAnimating() } else { spinner.stopAnimating() }
  }

  private func select(_ mode: BrowserViewMode) {
    guard mode != viewMode, let pageId = page.pageId else { return }
    Haptics.select()
    viewMode = mode
    BrowserPages.remember(mode, page: pageId, worktree: worktreeId)
    resetZoom()
    restartStream()
  }

  // MARK: Stream

  private func stopStream() {
    streamTask?.cancel()
    streamTask = nil
    startupTimer?.cancel()
    subscriptionId = nil
    streamedSize = .zero
    // The host tells a new stream what is still being asked.
    dialog = nil
    prompts = []
    askNext()
  }

  private func fail(_ text: String, canReconnect: Bool = true) {
    startupTimer?.cancel()
    busy = false
    problem = (text, canReconnect)
    dialog = nil
    prompts = []
    askNext()
    updateControls()
  }

  private func restartStream() {
    stopStream()
    let size = viewport.bounds.size
    guard isViewLoaded, size.width > 0, UIApplication.shared.applicationState != .background else { return }
    streamedSize = size
    problem = nil
    guard let capabilities else {
      return fail(
        String(localized: "browser.stream.checking", defaultValue: "Checking desktop browser streaming support."), canReconnect: false)
    }
    // Every host new enough to pair streams when it has a browser window, so a refusal means it has none.
    guard capabilities.contains(BrowserCapability.screencast) else {
      return fail(
        String(localized: "browser.stream.hostCannotStream", defaultValue: "This host can't stream browser tabs here."), canReconnect: false)
    }
    guard let pageId = page.pageId else {
      return fail(
        String(localized: "browser.stream.pageUnavailable", defaultValue: "Browser page is not available yet."), canReconnect: false)
    }
    let fitsDesktop = BrowserScreencastRequest.fitsDesktop(
      width: size.width, height: size.height, isTablet: traitCollection.userInterfaceIdiom == .pad)
    let mode = viewMode ?? BrowserPages.mode(page: pageId, worktree: worktreeId, url: url, fitsDesktop: fitsDesktop)
    viewMode = mode
    guard
      let request = BrowserScreencastRequest.params(
        width: size.width, height: size.height, pixelRatio: view.traitCollection.displayScale, mode: mode, sizeDesktopToPane: fitsDesktop)
    else { return }
    busy = true
    // The page as last seen here, until its first frame.
    hasFrame = false
    if let last = BrowserPages.frame(page: pageId, worktree: worktreeId, mode: mode) {
      frameImage.image = last.image
      metadata = last.metadata
      hasFrame = true
      layoutFrame()
    }
    updateControls()
    startupTimer = Task { [weak self] in
      guard (try? await Task.sleep(for: .seconds(15))) != nil, let self else { return }
      // The stream stays open: a frame that still comes takes this away.
      self.fail(String(localized: "browser.stream.timedOut", defaultValue: "Browser stream timed out."))
    }
    let api = api
    let worktreeId = worktreeId
    let pagePrompts = supports(BrowserCapability.pagePrompts)
    streamTask = Task { [weak self] in
      let subscription = await api.browserScreencast(
        worktreeId: worktreeId, pageId: pageId, request: request, pagePrompts: pagePrompts)
      do {
        for try await frame in subscription.frames {
          guard let self, !Task.isCancelled else { return }
          switch frame {
          case .reply(let reply):
            self.handle(BrowserScreencastEvent(reply))
          case .binary(let bytes):
            guard let decoded = BrowserScreencastFrame(bytes) else { continue }
            self.startupTimer?.cancel()
            if let subscriptionId = self.subscriptionId {
              Task { await api.browserScreencastAck(worktreeId: worktreeId, subscriptionId: subscriptionId, seq: decoded.seq) }
            }
            await self.show(decoded, pageId: pageId, mode: mode)
          }
        }
      } catch {
        guard let self, !Task.isCancelled else { return }
        self.fail((error as? RPCError)?.message ?? error.localizedDescription)
      }
    }
  }

  private func handle(_ event: BrowserScreencastEvent) {
    switch event {
    case .ready(let subscriptionId, let frameAck, let url):
      startupTimer?.cancel()
      // Hosts that don't count frames never echo frameAck; they get no acks.
      self.subscriptionId = frameAck ? subscriptionId : nil
      busy = false
      if let url { settle(at: url) }
      updateControls()
    case .end:
      fail(String(localized: "browser.stream.stopped", defaultValue: "Stream stopped"))
    case .error(let message):
      // A selector that moved mid-navigation is transient; the frames on screen still serve.
      let lowered = message.lowercased()
      guard !lowered.contains("selector_not_found"), !lowered.contains("selector not found") else { return }
      fail(message.isEmpty ? String(localized: "browser.stream.failed", defaultValue: "Browser stream failed.") : message)
    case .dialog(let type, let message, let defaultText, let origin):
      dialog = PageDialog(type: type, message: message, text: defaultText, origin: origin)
      askNext()
    case .dialogClosed:
      dialog = nil
      askNext()
    case .pagePrompt(let prompt):
      prompts.removeAll { $0.requestId == prompt.requestId }
      prompts.append(prompt)
      askNext()
    case .pagePromptClosed(let id):
      prompts.removeAll { $0.requestId == id }
      askNext()
    case .clipboardWrite(let text):
      if !text.isEmpty { UIPasteboard.general.string = text }
    case .download(let download):
      Toast.shared.show(Self.text(download), kind: download == .failed ? .error : .info, lines: 3)
    case .other:
      break
    }
  }

  private static func text(_ download: BrowserDownload) -> String {
    switch download {
    case .started(let path):
      String(format: String(localized: "browser.pagePrompt.downloadStarted", defaultValue: "Downloading to %1$@ on the host"), path)
    case .saved(let path):
      String(format: String(localized: "browser.pagePrompt.downloadSaved", defaultValue: "Saved to %1$@ on the host"), path)
    case .canceled: String(localized: "browser.pagePrompt.downloadCanceled", defaultValue: "Download canceled.")
    case .failed: String(localized: "browser.pagePrompt.downloadFailed", defaultValue: "Couldn't finish the download.")
    }
  }

  private func settle(at next: String) {
    guard next != url else { return }
    url = next
    resetZoom()
  }

  /// Decodes off the main thread, then swaps the picture in; the newest frame always wins.
  private func show(_ frame: BrowserScreencastFrame, pageId: String, mode: BrowserViewMode) async {
    let image = await Task.detached(priority: .userInitiated) { UIImage(data: frame.image)?.preparingForDisplay() }.value
    guard let image, !Task.isCancelled else { return }
    frameImage.image = image
    BrowserPages.keep(image, frame.metadata, page: pageId, worktree: worktreeId, mode: mode)
    if metadata != frame.metadata {
      metadata = frame.metadata
      layoutFrame()
    }
    if !hasFrame || busy || problem != nil {
      hasFrame = true
      busy = false
      problem = nil
      updateControls()
    }
  }

  // MARK: Geometry

  private var geometry: BrowserFrameGeometry? {
    BrowserFrameGeometry(width: viewport.bounds.width, height: viewport.bounds.height, metadata: metadata)
  }

  private func layoutFrame() {
    guard let geometry else { return }
    zoom = geometry.clamped(zoom)
    frameBox.transform = .identity
    frameBox.frame = CGRect(x: geometry.offsetX, y: geometry.offsetY, width: geometry.renderedWidth, height: geometry.renderedHeight)
    frameImage.frame = frameBox.bounds
    frameBox.transform = CGAffineTransform(translationX: zoom.offsetX, y: zoom.offsetY).scaledBy(x: zoom.scale, y: zoom.scale)
  }

  private func resetZoom() {
    zoom = .none
    layoutFrame()
  }

  // MARK: Gestures

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    // A failed load covers the page, and its card has buttons of its own.
    guard failure.isHidden, touch.view?.isDescendant(of: notice) != true else { return false }
    if glide != nil {
      stopGlide()
      glideStoppedAt = touch.timestamp
    }
    let stops = gestureRecognizer is UITapGestureRecognizer || gestureRecognizer is UILongPressGestureRecognizer
    return !(stops && glideStoppedAt == touch.timestamp)
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
    gestureRecognizer is UIPinchGestureRecognizer || other is UIPinchGestureRecognizer
  }

  private func pagePoint(_ point: CGPoint, clamping: Bool = false) -> (x: Double, y: Double)? {
    geometry?.pagePoint(x: point.x, y: point.y, zoom: zoom, clamping: clamping)
  }

  @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
    if bar.isEditing { view.endEditing(true) }
    guard let point = pagePoint(recognizer.location(in: viewport)) else { return }
    click(point, button: "left")
  }

  @objc private func secondaryTapped(_ recognizer: UITapGestureRecognizer) {
    guard let point = pagePoint(recognizer.location(in: viewport)) else { return }
    click(point, button: "right")
  }

  @objc private func pressed(_ recognizer: UILongPressGestureRecognizer) {
    guard recognizer.state == .began, let point = pagePoint(recognizer.location(in: viewport)) else { return }
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    click(point, button: "right")
    Toast.shared.show(String(localized: "browser.interactions.rightClick", defaultValue: "Right click"))
  }

  @objc private func dragged(_ recognizer: UIPanGestureRecognizer) {
    let translation = recognizer.translation(in: viewport)
    switch recognizer.state {
    case .began:
      stopGlide()
      scroll = BrowserWheelBatch()
      lastDrag = .zero
      // What was under the finger when it landed scrolls, wherever the finger goes.
      let location = recognizer.location(in: viewport)
      scrollAnchor = pagePoint(CGPoint(x: location.x - translation.x, y: location.y - translation.y), clamping: true)
    case .changed:
      defer { lastDrag = translation }
      guard pinchStart == nil else { return }
      drag(dx: translation.x - lastDrag.x, dy: translation.y - lastDrag.y)
    case .ended:
      let velocity = recognizer.velocity(in: viewport)
      let speed = hypot(velocity.x, velocity.y)
      guard speed >= 300, pinchStart == nil, zoom.scale <= BrowserFrameGeometry.minZoom else { return flushScroll(least: 1) }
      let factor = min(1, 6000 / speed)
      startGlide(CGPoint(x: velocity.x * factor, y: velocity.y * factor))
    default:
      flushScroll(least: 1)
    }
  }

  /// Zoomed in, a drag moves the picture until its edge; the rest of it, and all of it at 1×, scrolls the page.
  private func drag(dx: Double, dy: Double) {
    guard let geometry else { return }
    let wanted = BrowserFrameGeometry.Zoom(scale: zoom.scale, offsetX: zoom.offsetX + dx, offsetY: zoom.offsetY + dy)
    let clamped = geometry.clamped(wanted)
    if clamped != zoom {
      zoom = clamped
      layoutFrame()
    }
    let wheel = geometry.wheelDelta(
      screenDx: wanted.offsetX - clamped.offsetX, screenDy: wanted.offsetY - clamped.offsetY, zoomScale: zoom.scale)
    scroll.add(dx: wheel.dx, dy: wheel.dy)
    if Date().timeIntervalSince(lastScroll) >= 0.024 { flushScroll(least: 8) }
  }

  private func startGlide(_ velocity: CGPoint) {
    let link = CADisplayLink(target: BrowserGlideTarget { [weak self] in self?.glideStep($0) }, selector: #selector(BrowserGlideTarget.step(_:)))
    glide = (link, velocity)
    link.add(to: .main, forMode: .common)
  }

  private func glideStep(_ seconds: Double) {
    guard var current = glide else { return }
    let decay = exp(-seconds / 0.5)
    current.velocity = CGPoint(x: current.velocity.x * decay, y: current.velocity.y * decay)
    glide = current
    drag(dx: current.velocity.x * seconds, dy: current.velocity.y * seconds)
    if hypot(current.velocity.x, current.velocity.y) < 120 {
      stopGlide()
      flushScroll(least: 1)
    }
  }

  private func stopGlide() {
    glide?.link.invalidate()
    glide = nil
  }

  @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
    guard let geometry else { return }
    switch recognizer.state {
    case .began:
      pinchStart = zoom
    case .changed:
      guard let start = pinchStart else { return }
      // The point under the fingers stays under them.
      let center = recognizer.location(in: viewport)
      let baseX = geometry.offsetX + geometry.renderedWidth / 2
      let baseY = geometry.offsetY + geometry.renderedHeight / 2
      let anchorX = (center.x - baseX - start.offsetX) / start.scale
      let anchorY = (center.y - baseY - start.offsetY) / start.scale
      let scale = min(BrowserFrameGeometry.maxZoom, max(BrowserFrameGeometry.minZoom, start.scale * recognizer.scale))
      zoom = geometry.clamped(.init(scale: scale, offsetX: center.x - baseX - anchorX * scale, offsetY: center.y - baseY - anchorY * scale))
      layoutFrame()
    default:
      pinchStart = nil
    }
  }

  // MARK: Commands

  /// Wheels while others are on their way add up into the next.
  private func flushScroll(least: Double) {
    guard scrollsInFlight < (hostPositionsWheel ? 2 : 1), let anchor = scrollAnchor, let pageId = page.pageId, !controlsDisabled,
      let wheel = scroll.take(least: least)
    else { return }
    lastScroll = Date()
    scrollsInFlight += 1
    let api = api
    let worktreeId = worktreeId
    let moves = !hostPositionsWheel
    let at: [String: JSONValue] = ["x": .number(anchor.x), "y": .number(anchor.y)]
    Task { [weak self] in
      // Scroll bursts race navigation; a failed wheel is dropped rather than shown.
      if moves { _ = try? await api.browserCommand("browser.mouseMove", worktreeId: worktreeId, pageId: pageId, at) }
      let reply = try? await api.browserCommand(
        "browser.mouseWheel", worktreeId: worktreeId, pageId: pageId,
        at.merging(["dx": .number(wheel.dx), "dy": .number(wheel.dy)]) { $1 })
      guard let self else { return }
      if reply?["positioned"]?.boolValue == true { self.hostPositionsWheel = true }
      self.scrollsInFlight -= 1
      self.flushScroll(least: 8)
    }
  }

  private func click(_ point: (x: Double, y: Double), button: String) {
    guard let pageId = page.pageId, !controlsDisabled else { return }
    let api = api
    let worktreeId = worktreeId
    let at: [String: JSONValue] = ["x": .number(point.x), "y": .number(point.y)]
    var press: [String: JSONValue] = ["button": .string(button)]
    // What a tap copies on the page lands on the phone's clipboard.
    if button == "left" { press["captureClipboard"] = true }
    var fields = at.merging(press) { $1 }
    fields["fileChooserRefusal"] = 1
    if button == "left", let geometry { fields["radius"] = .number(geometry.clickRadius(zoomScale: zoom.scale)) }
    queue.add([
      .run { [fields, press] in
        do {
          let reply = try await api.browserCommand(
            "browser.mouseClick", worktreeId: worktreeId, pageId: pageId, fields, timeout: .seconds(5))
          await Self.takeClipboard(reply)
        } catch let error as RPCError {
          if error.code == "browser_file_chooser_opened" {
            await Toast.shared.show(error.message, kind: .error, lines: 3)
            return
          }
          // A host without mouseClick: the same press as move, down and up. Only a refusal is replayed; a click
          // that timed out may still run.
          _ = try? await api.browserCommand("browser.mouseMove", worktreeId: worktreeId, pageId: pageId, at)
          let down = try? await api.browserCommand("browser.mouseDown", worktreeId: worktreeId, pageId: pageId, press)
          let up = try? await api.browserCommand("browser.mouseUp", worktreeId: worktreeId, pageId: pageId, press)
          if await !Self.takeClipboard(up) { await Self.takeClipboard(down) }
        } catch {}
      }
    ])
  }

  @discardableResult
  private static func takeClipboard(_ reply: JSONValue?) -> Bool {
    guard let text = reply?["clipboardText"]?.stringValue, !text.isEmpty else { return false }
    UIPasteboard.general.string = text
    return true
  }

  private func navigate(_ method: String, _ fields: [String: JSONValue] = [:]) {
    guard let pageId = page.pageId, !controlsDisabled else { return }
    Haptics.select()
    let api = api
    let worktreeId = worktreeId
    queue.add([.run { _ = try? await api.browserCommand(method, worktreeId: worktreeId, pageId: pageId, fields) }])
  }

  /// Not queued: it must reach a page whose load holds everything else up.
  private func stopLoading() {
    guard let pageId = page.pageId else { return }
    Haptics.select()
    let api = api
    let worktreeId = worktreeId
    Task { _ = try? await api.browserCommand("browser.stop", worktreeId: worktreeId, pageId: pageId) }
  }

  private func go(to target: String) {
    guard let pageId = page.pageId, !controlsDisabled else { return }
    isGoing = true
    updateControls()
    let api = api
    let worktreeId = worktreeId
    queue.add([
      .run { [weak self] in
        do {
          let settled = try await api.browserGoto(worktreeId: worktreeId, pageId: pageId, url: target)
          await self?.went(to: settled, error: nil)
        } catch {
          await self?.went(to: nil, error: (error as? RPCError)?.message ?? error.localizedDescription)
        }
      }
    ])
  }

  private func went(to settled: String?, error: String?) {
    isGoing = false
    if let settled { settle(at: settled) }
    // A page that failed to load says so itself.
    if let error, page.loadError == nil { Toast.shared.show(error, kind: .error, lines: 3) }
    updateControls()
  }

  /// As desktop's streamed pane: reloading the host's error page only refreshes it, so load the failed URL again.
  private func retryFailedLoad() {
    let failed = page.loadError?.validatedUrl ?? ""
    go(to: failed.isEmpty ? page.url : failed)
  }

  /// Sends typing or a key; false when it may not have reached the page.
  private func type(_ step: BrowserInputStep) async -> Bool {
    guard let pageId = page.pageId, !controlsDisabled else { return false }
    do {
      switch step {
      case .text(let text):
        try await api.browserCommand("browser.keyboardInsertText", worktreeId: worktreeId, pageId: pageId, ["text": .string(text)])
      case .key(let key):
        var fields: [String: JSONValue] = ["key": .string(key)]
        // The keys that press a page's Copy button.
        if ["Enter", "Space", "Shift+Space", " "].contains(key) { fields["captureClipboard"] = true }
        Self.takeClipboard(try await api.browserCommand("browser.keypress", worktreeId: worktreeId, pageId: pageId, fields))
      case .run: break
      }
      return true
    } catch {
      let unknown = (error as? ConnectionError)?.leavesOutcomeUnknown == true
      Toast.shared.show(
        unknown
          ? String(
            localized: "browser.useBrowserCommands.deliveryUnconfirmed", defaultValue: "Delivery unconfirmed — check page before retrying")
          : String(localized: "browser.useBrowserCommands.typingFailed", defaultValue: "Typing didn't reach the page"), kind: .error)
      return false
    }
  }

  // MARK: Load failure

  private var shownFailure: BrowserLoadFailure?

  /// The failure page for a network or certificate failure; any other the streamed page shows itself.
  private func renderFailure(controlsDisabled: Bool) {
    let shown = page.loadError.flatMap {
      BrowserLoadFailure(
        loadError: $0, certificateFailure: page.certificateFailure, pageId: page.pageId, canProceed: certificateTrustSupported)
    }
    shownFailure = shown
    failure.isHidden = shown == nil
    guard let shown else { return }
    let text = Self.failureText(shown)
    failureTitle.text = text.title
    failureText.text = text.description
    failureText.isHidden = text.description == nil
    failureCode.text = shown.errorName
    failureCode.isHidden = shown.errorName == nil
    // Proceed's state belongs to the challenge it answered; a new challenge starts clean.
    let active = shown.proceedChallenge.flatMap { challenge in proceed?.challengeId == challenge.challengeId ? proceed : nil }
    let submitting = active != nil && active?.failure == nil
    proceedError.text = active?.failure.map(Self.proceedFailureText)
    proceedError.isHidden = proceedError.text == nil
    retryButton.configuration?.attributedTitle = Self.failureButtonTitle(
      String(localized: "browser.loadFailure.retry", defaultValue: "Retry"))
    retryButton.isEnabled = !controlsDisabled && !submitting
    retryButton.alpha = retryButton.isEnabled ? 1 : 0.5
    proceedButton.isHidden = shown.proceedChallenge == nil
    proceedButton.configuration?.attributedTitle = Self.failureButtonTitle(
      submitting
        ? String(localized: "browser.loadFailure.connecting", defaultValue: "Connecting…")
        : String(localized: "browser.loadFailure.proceedUnsafe", defaultValue: "Proceed Anyway (Unsafe)"))
    proceedButton.isEnabled = !submitting
    proceedButton.alpha = submitting ? 0.5 : 1
  }

  /// Accepts the host's certificate challenge, as desktop's Proceed; on success the host reloads the page and
  /// this view goes away, so the button stays on Connecting… until then.
  private func proceedCertificate() {
    guard let challenge = shownFailure?.proceedChallenge, let pageId = page.pageId,
      proceed?.challengeId != challenge.challengeId || proceed?.failure != nil
    else { return }
    proceed = (challenge.challengeId, nil)
    updateControls()
    let api = api
    let worktreeId = worktreeId
    Task { [weak self] in
      let refused = await api.browserCertificateProceed(worktreeId: worktreeId, pageId: pageId, challengeId: challenge.challengeId)
      guard let self, let refused, self.proceed?.challengeId == challenge.challengeId else { return }
      self.proceed = (challenge.challengeId, refused)
      self.updateControls()
    }
  }

  /// The headline, and a sentence only when it adds something (browser-load-failure.ts, desktop's words).
  private static func failureText(_ shown: BrowserLoadFailure) -> (title: String, description: String?) {
    let host = shown.host ?? ""
    func withHost(_ format: String) -> String { String(format: format, host) }
    switch shown.presentation {
    case .certificate(let reason):
      let host = shown.host ?? String(localized: "orcaios.browser.loadFailure.thisAddress", defaultValue: "this address")
      let format =
        switch reason {
        case .nameMismatch:
          String(localized: "browser.loadFailure.certificateNameMismatch", defaultValue: "The certificate doesn't match %1$@.")
        case .dateInvalid:
          String(
            localized: "browser.loadFailure.certificateDateInvalid",
            defaultValue: "The certificate for %1$@ isn't valid at the current date and time.")
        case .authorityInvalid:
          String(
            localized: "browser.loadFailure.certificateAuthorityInvalid",
            defaultValue: "Orca doesn't trust the authority that issued the certificate for %1$@.")
        case .unverified:
          String(localized: "browser.loadFailure.certificateVerificationFailed", defaultValue: "Orca couldn't verify the certificate for %1$@.")
        }
      return (
        String(localized: "browser.loadFailure.connectionNotSecure", defaultValue: "Connection isn't secure"), String(format: format, host)
      )
    case .network(let kind):
      switch kind {
      case .notRunning:
        return (
          withHost(String(localized: "orcaios.browser.loadFailure.notRunningTitle", defaultValue: "Nothing is running on %1$@ yet")),
          String(localized: "orcaios.browser.loadFailure.notRunningDescription", defaultValue: "Start the dev server for this address.")
        )
      case .refused:
        return (
          withHost(String(localized: "orcaios.browser.loadFailure.refusedTitle", defaultValue: "%1$@ refused to connect")),
          String(
            localized: "orcaios.browser.loadFailure.refusedDescription", defaultValue: "The site may be down, or the address may be wrong.")
        )
      case .dns:
        return (
          withHost(String(localized: "orcaios.browser.loadFailure.dnsTitle", defaultValue: "Couldn't find %1$@")),
          String(localized: "orcaios.browser.loadFailure.dnsDescription", defaultValue: "Check the address for typos.")
        )
      case .offline:
        return (String(localized: "orcaios.browser.loadFailure.offlineTitle", defaultValue: "You're offline"), nil)
      case .timeout:
        return (withHost(String(localized: "orcaios.browser.loadFailure.timeoutTitle", defaultValue: "%1$@ took too long to respond")), nil)
      case .reset:
        return (
          withHost(String(localized: "orcaios.browser.loadFailure.resetTitle", defaultValue: "The connection to %1$@ was interrupted")), nil
        )
      case .blocked:
        return (
          withHost(String(localized: "orcaios.browser.loadFailure.blockedTitle", defaultValue: "%1$@ is blocked")),
          String(
            localized: "orcaios.browser.loadFailure.blockedDescription",
            defaultValue: "An extension blocked this page. To open it, allow this site in the extension, then retry.")
        )
      case .other:
        return (
          shown.host == nil
            ? String(localized: "orcaios.browser.loadFailure.otherTitleWithoutHost", defaultValue: "Can't load this page")
            : withHost(String(localized: "orcaios.browser.loadFailure.otherTitle", defaultValue: "Can't reach %1$@")),
          nil
        )
      }
    }
  }

  private static func proceedFailureText(_ failure: BrowserCertificateProceedFailure) -> String {
    switch failure {
    case .hostUpdateNeeded:
      String(
        localized: "browser.loadFailure.certificateProceedNeedsHostUpdate",
        defaultValue: "Update Orca on this host to accept certificate warnings from your phone.")
    case .expired:
      String(
        localized: "browser.loadFailure.certificateChallengeExpired",
        defaultValue: "This certificate approval expired. Retry the page to request a new one.")
    case .changed:
      String(
        localized: "browser.loadFailure.certificateChallengeChanged",
        defaultValue: "The certificate request changed. Retry the page and review the new warning.")
    case .requestFailed:
      String(
        localized: "browser.loadFailure.certificateProceedFailed",
        defaultValue: "Orca could not approve this certificate request. Retry the page and try again.")
    case .unavailable:
      String(
        localized: "browser.loadFailure.certificateChallengeUnavailable",
        defaultValue: "This certificate request is no longer available. Retry the page to request a new one.")
    }
  }

  // MARK: Questions from the page

  private static let dialogId = "dialog"

  /// Shows the page's own dialog, or else the oldest thing it asks; takes away one the host has closed.
  private func askNext() {
    let prompt = prompts.first { !answering.contains($0.requestId) }
    let wanted = dialog != nil ? Self.dialogId : prompt?.requestId
    if let asked {
      guard asked.id != wanted else { return }
      self.asked = nil
      asked.alert.dismiss(animated: true) { [weak self] in self?.askNext() }
      return
    }
    guard let wanted, isViewLoaded, view.window != nil else { return }
    var presenter: UIViewController = self
    while let next = presenter.presentedViewController { presenter = next }
    guard !presenter.isBeingDismissed, !(presenter is UIAlertController) else {
      // Whatever is on its way out, or being answered, goes first.
      Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(400))
        self?.askNext()
      }
      return
    }
    guard let alert = dialog.map(dialogAlert) ?? prompt.map(promptAlert) else { return }
    asked = (wanted, alert)
    presenter.present(alert, animated: true)
  }

  /// The page's alert, confirm or prompt; the host's `dialogClosed` takes it away too.
  private func dialogAlert(_ dialog: PageDialog) -> UIAlertController {
    let title =
      dialog.origin.map {
        String(format: String(localized: "browser.paneView.dialogTitleWithOrigin", defaultValue: "%1$@ says"), Self.site($0))
      } ?? String(localized: "browser.paneView.dialogTitleNoOrigin", defaultValue: "This page says")
    let failed = String(localized: "browser.useBrowserCommands.dialogAnswerFailed", defaultValue: "That answer did not reach the page.")
    let alert = UIAlertController(
      title: title, message: dialog.failed ? "\(dialog.message)\n\n\(failed)" : dialog.message, preferredStyle: .alert)
    if dialog.type == "prompt" {
      alert.addTextField { field in
        field.text = dialog.text
        field.accessibilityLabel = String(localized: "browser.paneView.dialogAnswer", defaultValue: "Answer")
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
      }
    }
    if dialog.type != "alert" {
      alert.addAction(
        UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel) { [weak self] _ in
          self?.answer(dialog, accept: false, text: nil)
        })
    }
    alert.addAction(
      UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default) { [weak self, weak alert] _ in
        self?.answer(dialog, accept: true, text: dialog.type == "prompt" ? alert?.textFields?.first?.text ?? "" : nil)
      })
    return alert
  }

  private func answer(_ dialog: PageDialog, accept: Bool, text: String?) {
    self.dialog = nil
    asked = nil
    guard let pageId = page.pageId else { return }
    // A default left as it was is the page's own to fill in.
    let typed = text == dialog.text ? nil : text
    let api = api
    let worktreeId = worktreeId
    Task { [weak self] in
      do {
        try await api.browserCommand(
          accept ? "browser.dialogAccept" : "browser.dialogDismiss", worktreeId: worktreeId, pageId: pageId,
          typed.map { ["text": .string($0)] } ?? [:], timeout: .seconds(5))
      } catch {
        // The page still waits, so the question comes back.
        guard let self, self.dialog == nil, self.streamTask != nil, (error as? RPCError)?.isUnsupportedMethod != true else { return }
        var again = dialog
        again.failed = true
        if let text { again.text = text }
        self.dialog = again
        self.askNext()
      }
      self?.askNext()
    }
  }

  private static func site(_ origin: String) -> String {
    if origin == "file://" { return String(localized: "browser.pagePrompt.localFiles", defaultValue: "Local files") }
    return origin.hasPrefix("https://") ? String(origin.dropFirst("https://".count)) : origin
  }

  private func promptAlert(_ prompt: BrowserPagePrompt) -> UIAlertController {
    let copy = Self.copy(prompt.kind)
    var lines = copy.lines
    if failedPrompt == prompt.requestId {
      lines.append(String(localized: "browser.pagePrompt.answerFailed", defaultValue: "That answer did not reach the page."))
    }
    let alert = UIAlertController(title: copy.title, message: lines.joined(separator: "\n"), preferredStyle: .alert)
    var signsIn = false
    if case .signIn = prompt.kind {
      signsIn = true
      alert.addTextField { field in
        field.placeholder = String(localized: "browser.pagePrompt.username", defaultValue: "Username")
        field.textContentType = .username
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
      }
      alert.addTextField { field in
        field.placeholder = String(localized: "browser.pagePrompt.password", defaultValue: "Password")
        field.textContentType = .password
        field.isSecureTextEntry = true
      }
    }
    alert.addAction(
      UIAlertAction(title: copy.decline, style: .cancel) { [weak self] _ in self?.answer(prompt, .no) })
    alert.addAction(
      UIAlertAction(title: copy.accept, style: .default) { [weak self, weak alert] _ in
        let fields = alert?.textFields ?? []
        self?.answer(
          prompt, signsIn ? .credentials(username: fields.first?.text ?? "", password: fields.last?.text ?? "") : .yes)
      })
    return alert
  }

  private func answer(_ prompt: BrowserPagePrompt, _ answer: BrowserPagePrompt.Answer) {
    asked = nil
    answering.insert(prompt.requestId)
    let api = api
    Task { [weak self] in
      let took = await api.answerBrowserPrompt(prompt, answer)
      self?.answering.remove(prompt.requestId)
      // Declining always closes it: the host times the question out itself.
      if !took, answer != .no {
        self?.failedPrompt = prompt.requestId
        self?.askNext()
        return
      }
      self?.prompts.removeAll { $0.requestId == prompt.requestId }
      self?.askNext()
      if case .externalApp(let scheme, _, let url) = prompt.kind, answer == .yes { Self.open(url, scheme: scheme) }
    }
  }

  /// A streamed page's link opens on the phone, never on the host; Orca's own links don't.
  private static func open(_ link: String?, scheme: String) {
    let failed = {
      Toast.shared.show(
        String(
          format: String(localized: "browser.pagePrompt.openFailed", defaultValue: "Couldn't open an app for this %1$@ link."), scheme),
        kind: .error, lines: 2)
    }
    guard let url = link.flatMap(URL.init(string:)), url.scheme?.lowercased() != "orca" else { return failed() }
    UIApplication.shared.open(url) { opened in if !opened { failed() } }
  }

  private static func copy(_ kind: BrowserPagePrompt.Kind) -> (title: String, lines: [String], decline: String, accept: String) {
    let cancel = String(localized: "common.cancel", defaultValue: "Cancel")
    switch kind {
    case .sitePermission(let origin, let permissions):
      return (
        origin == "file://"
          ? String(
            localized: "browser.pagePrompt.fileTitle",
            defaultValue: "All local files in this browser share these permissions on the host computer")
          : String(
            format: String(localized: "browser.pagePrompt.permissionTitle", defaultValue: "On the computer running this page, %1$@ wants to:"),
            site(origin)),
        permissions.map(permissionLine), String(localized: "browser.pagePrompt.block", defaultValue: "Block"),
        String(localized: "browser.pagePrompt.allow", defaultValue: "Allow")
      )
    case .signIn(let origin, let retry):
      var lines = [
        String(
          format: String(localized: "browser.pagePrompt.signInDescription", defaultValue: "%1$@ is asking for a username and password."),
          origin)
      ]
      if origin.hasPrefix("http:") {
        lines.append(
          String(
            localized: "browser.pagePrompt.signInInsecure",
            defaultValue: "The computer running this page has an unencrypted connection to this site."))
      }
      if retry {
        lines.append(String(localized: "browser.pagePrompt.signInRetry", defaultValue: "That username or password didn't work."))
      }
      return (
        String(localized: "browser.pagePrompt.signInTitle", defaultValue: "Sign in"), lines, cancel,
        String(localized: "browser.pagePrompt.signIn", defaultValue: "Sign in")
      )
    case .externalApp(let scheme, let origin, _):
      return (
        String(
          format: String(localized: "browser.pagePrompt.openLinkTitle", defaultValue: "Open this %1$@ link on this device?"), scheme),
        [
          origin.map {
            String(
              format: String(
                localized: "browser.pagePrompt.openLinkDescription", defaultValue: "%1$@ wants to open another app on this device."), $0)
          }
            ?? String(
              localized: "browser.pagePrompt.openLinkAnonymous",
              defaultValue: "A page in the browser wants to open another app on this device.")
        ], cancel, String(localized: "browser.pagePrompt.openLink", defaultValue: "Open link")
      )
    case .cookieImport(let refresh, let sites, let more, let source):
      let list = sites.joined(separator: ", ") + (more > 0 ? " +\(more)" : "")
      let total = sites.count + max(more, 0)
      return (
        total == 1 && sites.count == 1
          ? String(
            format: String(localized: "browser.pagePrompt.cookieImportTitleSingle", defaultValue: "An agent wants your %1$@ sign-in"),
            sites[0])
          : String.localizedStringWithFormat(
            String(localized: "browser.pagePrompt.cookieImportTitleMany", defaultValue: "An agent wants sign-ins for %1$lld sites"), total),
        [
          String(
            format: refresh
              ? String(
                localized: "browser.pagePrompt.cookieRefreshDescription",
                defaultValue: "Refresh %1$@ cookies from %2$@ into this profile. Other sites aren't touched.")
              : String(
                localized: "browser.pagePrompt.cookieImportDescription",
                defaultValue: "Import %1$@ cookies from %2$@ into this profile. Other sites aren't touched."), list, source)
        ], String(localized: "browser.pagePrompt.dontAllow", defaultValue: "Don't allow"),
        refresh
          ? String(localized: "browser.pagePrompt.refresh", defaultValue: "Refresh")
          : String(localized: "browser.pagePrompt.import", defaultValue: "Import")
      )
    }
  }

  private static func permissionLine(_ permission: String) -> String {
    switch permission {
    case "camera": String(localized: "browser.pagePrompt.ask.camera", defaultValue: "Use the camera")
    case "microphone": String(localized: "browser.pagePrompt.ask.microphone", defaultValue: "Use the microphone")
    case "location": String(localized: "browser.pagePrompt.ask.location", defaultValue: "Get the computer’s location")
    case "notifications": String(localized: "browser.pagePrompt.ask.notifications", defaultValue: "Show notifications")
    case "clipboard":
      String(localized: "browser.pagePrompt.ask.clipboard", defaultValue: "See text and images copied to the clipboard")
    case "midi": String(localized: "browser.pagePrompt.ask.midi", defaultValue: "Use connected MIDI devices")
    case "window-management":
      String(localized: "browser.pagePrompt.ask.windowManagement", defaultValue: "Manage windows on all connected displays")
    case "idle-detection":
      String(localized: "browser.pagePrompt.ask.idleDetection", defaultValue: "Know when someone is actively using the computer")
    case "local-network":
      String(
        localized: "browser.pagePrompt.ask.localNetwork", defaultValue: "Access apps on the computer and devices on its local network")
    default: permission
    }
  }
}

/// A display link holds its target, so the page isn't it.
private final class BrowserGlideTarget: NSObject {
  private let onStep: (Double) -> Void
  init(_ onStep: @escaping (Double) -> Void) { self.onStep = onStep }
  @objc func step(_ link: CADisplayLink) { onStep(min(link.targetTimestamp - link.timestamp, 0.05)) }
}

/// What the phone remembers of the pages it showed: their view, and the last picture of a few.
@MainActor
enum BrowserPages {
  private static let viewModes = "orcaios.browserViewModes"
  private static var openedHere: Set<String> = []
  private static var frames: [(key: String, image: UIImage, metadata: BrowserFrameMetadata?)] = []

  static func markOpenedHere(page: String, worktree: String) { openedHere.insert("\(worktree):\(page)") }

  /// The view chosen before; else the pane's own fit, the phone's for a page opened from it, or the file's.
  static func mode(page: String, worktree: String, url: String, fitsDesktop: Bool) -> BrowserViewMode {
    let key = "\(worktree):\(page)"
    if let kept = kept.first(where: { $0.first == key })?.last.flatMap(BrowserViewMode.init) { return kept }
    if fitsDesktop { return .web }
    return openedHere.contains(key) ? .mobile : BrowserViewMode.initial(for: url)
  }

  static func remember(_ mode: BrowserViewMode, page: String, worktree: String) {
    let key = "\(worktree):\(page)"
    UserDefaults.standard.set(Array(([[key, mode.rawValue]] + kept.filter { $0.first != key }).prefix(40)), forKey: viewModes)
  }

  private static var kept: [[String]] { UserDefaults.standard.array(forKey: viewModes) as? [[String]] ?? [] }

  static func frame(page: String, worktree: String, mode: BrowserViewMode) -> (image: UIImage, metadata: BrowserFrameMetadata?)? {
    frames.first { $0.key == "\(worktree):\(page):\(mode.rawValue)" }.map { ($0.image, $0.metadata) }
  }

  static func keep(_ image: UIImage, _ metadata: BrowserFrameMetadata?, page: String, worktree: String, mode: BrowserViewMode) {
    let key = "\(worktree):\(page):\(mode.rawValue)"
    frames.removeAll { $0.key == key }
    frames.insert((key, image, metadata), at: 0)
    if frames.count > 4 { frames.removeLast() }
  }
}

extension BrowserTabViewController: CreasePage {
  var controlsBottom: NSLayoutYAxisAnchor { bar.bottomAnchor }
}
