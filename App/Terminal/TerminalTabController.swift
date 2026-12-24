import Combine
import GhosttyTerminal
import OrcaCore
import SwiftUI
import UIKit

/// One terminal tab: the surface fills the tab down to its toolbar, a tap raises the keyboard, and the
/// keys a phone lacks are on the toolbar. Ghostty draws and handles touch, keyboard and IME; the host owns the PTY.
/// The emulator's grid is always the host PTY's grid: the phone asks for what fits above the keyboard, and
/// frames the view to whatever the host confirms.
final class TerminalTabController: UIViewController, WorkspaceContent, TerminalSurfaceGridResizeDelegate,
  TerminalSurfaceOpenURLHandlingDelegate, TerminalSurfaceClipboardConfirmationDelegate, TerminalSurfaceSearchDelegate,
  TerminalSurfaceLifecycleDelegate, TerminalSurfaceScrollbarDelegate, TerminalSurfaceHoverLinkDelegate
{
  let api: HostAPI
  let handle: String
  /// What this terminal is called and the link that opens it, for a dictation left running.
  var place: (() -> (title: String, link: URL?))?
  let worktreeId: String
  private(set) var model: TerminalSessionModel?
  private let features: TerminalHostFeatures

  /// A path tapped in the terminal, found on the host.
  var onOpenFile: ((ResolvedPath) -> Void)?
  var onQuickCommands: (() -> Void)?
  /// The keyboard came to this terminal.
  var onFocus: (() -> Void)?
  /// Beside another terminal: the one with the keys has its toolbar below both, placed by who shows them.
  var lendsToolbar = false {
    didSet {
      guard lendsToolbar != oldValue else { return }
      closePanels()
      if lendsToolbar {
        NSLayoutConstraint.deactivate(toolbarShown + toolbarSides)
        toolbar.removeFromSuperview()
      } else {
        view.addSubview(toolbar)
        NSLayoutConstraint.activate(toolbarSides)
      }
      layoutToolbar()
    }
  }

  let container = UIView()
  let terminal = LockableTerminalView(frame: .zero)
  private let ghostty: GhosttyTerminal.TerminalController
  /// iGhostVT's Find works through the library's state object; this controller stays the surface's delegate
  /// and passes on what the state needs to hear.
  private let state: TerminalViewState
  let search: TerminalSearch
  fileprivate lazy var findHost = UIHostingController(rootView: FindDock(search: search, placement: .inset(keyboardOverlap: 0)))
  private var watches: Set<AnyCancellable> = []
  /// The surface holds the session unretained, so this controller keeps it alive for the view's lifetime.
  private(set) var session: InMemoryTerminalSession!
  let overlay = TerminalOverlay()
  let toolbar = TerminalToolbar()
  let input = TerminalInputState()
  let links = ChatLinkHandler()
  /// Sits where a link was tapped, for the browser question to point at.
  let linkAnchor = UIView()
  /// What the snapshot's links read where they were drawn, by row and column.
  var linkLabels: [Int: String] = [:]
  var resolvingPath = false
  let echo = TerminalEcho()
  /// The rows on screen, counted from the top of the scrollback.
  private(set) var scroll: (top: Int, shown: Int, total: Int)?
  var scrollTop: Int? { scroll?.top }
  private var notesLinks = false
  private var toolbarSides: [NSLayoutConstraint] = []
  private var toolbarShown: [NSLayoutConstraint] = []
  private var toolbarHidden: [NSLayoutConstraint] = []
  /// Half open like a laptop: the output above the crease, the keys below it.
  private let creaseLayout = CreaseLayout()
  private var findRest: NSLayoutConstraint!

  /// Device pixels per cell, from the surface's own metrics.
  private(set) var cellPixels = CGSize.zero
  var scale: CGFloat { view.window?.screen.nativeScale ?? traitCollection.displayScale }
  /// The grid the host last confirmed.
  private(set) var hostGrid: (cols: Int, rows: Int)?
  /// The grid the engine has applied, as its IO thread reported it.
  private var appliedGrid: (cols: Int, rows: Int)?
  /// A snapshot waits until the engine has the host's grid, or it would be parsed at the old width and reflowed.
  private var pendingSnapshot: [UInt8]?
  private var heldOutput: [[UInt8]] = []
  private var snapshotDeadline: Task<Void, Never>?
  private var refit: Task<Void, Never>?
  private var observers: [NSObjectProtocol] = []
  #if DEBUG
    private var debugTyped = false
  #endif

  /// The desktop's palette for this terminal, so its background also paints the area around the grid.
  private var colors: [String: String]?
  private var contrast: Double?
  private(set) var hostSettings = TerminalHostSettings()
  /// Placeholders the programs drew, which typing replaces.
  private(set) var dimText = TerminalDimText()
  /// The link the emulator says is under the pointer.
  var hoveredLink: String?

  /// Where a web link tapped in the output opens; the view is where it was.
  var onOpenLink: ((URL, UIView) -> Void)?

  init(api: HostAPI, worktreeId: String, handle: String, features: TerminalHostFeatures, colors: [String: String]?, contrast: Double?) {
    self.colors = colors
    self.contrast = contrast
    self.api = api
    self.worktreeId = worktreeId
    self.handle = handle
    self.features = features
    let fontSize = TerminalAppearance.fontSize
    ghostty = GhosttyTerminal.TerminalController(
      configSource: .none, theme: TerminalAppearance.theme(colors: colors),
      terminalConfiguration: TerminalAppearance.configuration(fontSize: fontSize, colors: colors, contrast: contrast))
    state = TerminalViewState(controller: ghostty)
    search = TerminalSearch(terminal: state)
    super.init(nibName: nil, bundle: nil)
    session = InMemoryTerminalSession(
      write: { [weak self] data in
        DispatchQueue.main.async { self?.emulatorWrote(data) }
      },
      resize: { [weak self] viewport in
        DispatchQueue.main.async { self?.emulatorApplied(cols: Int(viewport.columns), rows: Int(viewport.rows)) }
      },
      suppressesPixelOnlyResizes: true)
    terminal.delegate = self
    terminal.controller = ghostty
    terminal.configuration = surfaceOptions()
    // The toolbar carries the keys, whether or not the keyboard is up.
    terminal.inputAccessoryItems = []
    terminal.terminalColumns = { [weak self] in self?.hostGrid?.cols }
    terminal.onFind = { [weak self] needle in self?.search.present(needle: needle) }
    wireInput()
    search.view = terminal
    search.isAvailable = { [weak self] in self?.model?.phase == .live }
    search.dismissals
      .sink { [weak self] terminalTakesFocus in
        if terminalTakesFocus { _ = self?.terminal.becomeFirstResponder() }
      }
      .store(in: &watches)
    search.$isPresented
      .sink { [weak self] _ in Task { @MainActor in self?.layoutToolbar() } }
      .store(in: &watches)
  }

  /// What the tab's row says about it, which can change while it is open.
  func update(agent: TerminalAgent?, colors: [String: String]?, contrast: Double?) {
    show(agent: agent)
    guard colors != self.colors || contrast != self.contrast else { return }
    self.colors = colors
    self.contrast = contrast
    ghostty.setTheme(TerminalAppearance.theme(colors: colors))
    applyAppearance()
    updateBackground()
  }

  /// The computer's own terminal preferences.
  func adopt(_ settings: TerminalHostSettings) {
    guard settings != hostSettings else { return }
    let resizesScrollback = settings.scrollbackRows != hostSettings.scrollbackRows
    hostSettings = settings
    applyAppearance()
    guard resizesScrollback else { return }
    // The engine sets its scrollback aside when it makes a surface, so a new one is made and the host asked for it all again.
    terminal.configuration = surfaceOptions()
    guard let model else { return }
    resetEcho()
    let isOpen = !isClosed
    if isOpen { model.stop() }
    model.forgetPosition()
    if isOpen { model.start() }
  }

  /// The variable reaches no program, there being none here; it is what tells the engine's view that this surface differs.
  private func surfaceOptions() -> TerminalSurfaceOptions {
    TerminalSurfaceOptions(
      backend: .inMemory(session), fontSize: TerminalAppearance.fontSize, envVars: ["ORCA_SCROLLBACK": "\(hostSettings.scrollbackRows)"])
  }

  func terminalDidUpdateHoverLink(_ url: String?) { hoveredLink = url }

  var terminalPalette: (text: UIColor, ground: UIColor, cursor: UIColor) {
    let ground = TerminalAppearance.background(for: traitCollection, colors: colors)
    let text = colors?["foreground"].flatMap(UIColor.init(hex:)) ?? TerminalAppearance.dark.flatMap { UIColor(hex: $0.foreground) } ?? .white
    return (text, ground, colors?["cursor"].flatMap(UIColor.init(hex:)) ?? text)
  }

  private func applyAppearance() {
    applyEchoSettings()
    ghostty.setTerminalConfiguration(TerminalAppearance.configuration(
      fontSize: TerminalAppearance.fontSize, colors: colors, contrast: contrast, host: hostSettings))
    // A surface that was pinched keeps its own size through a new configuration.
    if let size = terminal.fontSize, abs(size - TerminalAppearance.fontSize) >= 1 {
      terminal.performBindingAction("set_font_size:\(TerminalAppearance.fontSize)")
    }
  }

  /// The terminal's visible rows for picture in picture, trailing blank rows dropped.
  func pipLines() -> [String] {
    var rows = (session?.readViewportText() ?? "").components(separatedBy: "\n").map {
      $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
    }
    while rows.last?.isEmpty == true { rows.removeLast() }
    return rows
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    updateBackground()
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
      self.updateBackground()
    }

    container.clipsToBounds = true
    container.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(container)
    terminal.backgroundColor = .clear
    terminal.isOpaque = false
    container.addSubview(terminal)
    terminal.addSubview(echo.view)
    // Find sits between the terminal and the keyboard, and takes no room while it is closed.
    addChild(findHost)
    findHost.sizingOptions = .intrinsicContentSize
    findHost.safeAreaRegions = []
    findHost.view.backgroundColor = .clear
    findHost.view.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(findHost.view)
    findHost.didMove(toParent: self)
    toolbar.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(toolbar)
    overlay.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(overlay)
    overlay.onRetry = { [weak self] in self?.restart() }
    overlay.onLatest = { [weak self] in self?.terminal.performBindingAction("scroll_to_bottom") }
    overlay.pin(to: container)
    linkAnchor.isUserInteractionEnabled = false
    view.addSubview(linkAnchor)
    toolbarSides = [
      toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
    ]
    NSLayoutConstraint.activate(toolbarSides)
    toolbarShown = [
      container.bottomAnchor.constraint(equalTo: toolbar.topAnchor, constant: -Spacing.xs),
      toolbar.bottomAnchor.constraint(equalTo: findHost.view.topAnchor, constant: -Spacing.sm),
    ]
    // The terminal's bottom edge follows the keyboard, and the grid with it.
    toolbarHidden = [container.bottomAnchor.constraint(equalTo: findHost.view.topAnchor)]
    NSLayoutConstraint.activate([
      container.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      container.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      container.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      findHost.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      findHost.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
    ])
    findRest = findHost.view.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
    registerForTraitChanges([CreaseTrait.self]) { (self: Self, _) in self.view.setNeedsLayout() }
    layoutToolbar()
    toolbarDidLoad()

    let center = NotificationCenter.default
    // A screen that sat in the background is not trusted: a fresh subscription brings a fresh snapshot.
    observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.restart() }
    })
    observers.append(center.addObserver(forName: .orcaSettingsChanged, object: nil, queue: .main) { [weak self] change in
      guard (change.object as? String)?.hasPrefix("terminal") != false else { return }
      MainActor.assumeIsolated { self?.applyAppearance() }
    })
  }

  /// Find has its own row above the keyboard, and a hardware keyboard may want no toolbar.
  func layoutToolbar() {
    let hides = search.isPresented || terminal.barHiddenForHardwareKeyboard
    toolbar.isHidden = hides
    let below = !hides && !lendsToolbar
    let rest = (below ? toolbarShown : toolbarHidden) + [findRest!]
    NSLayoutConstraint.deactivate(creaseLayout.rest.filter { old in !rest.contains { $0 === old } })
    creaseLayout.rest = rest
    if creaseLayout.band == nil { NSLayoutConstraint.activate(rest) }
    NSLayoutConstraint.deactivate(creaseKeys)
    creaseKeys = creaseLayout.band.map { band in
      let first: UIView = below ? toolbar : findHost.view
      let below = first.topAnchor.constraint(equalTo: view.topAnchor, constant: band.maxY + Spacing.sm)
      below.priority = .defaultHigh
      // The keyboard has the lower half to itself: the keys go over it, and the output ends above them.
      return [
        below, findHost.view.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor),
        container.bottomAnchor.constraint(lessThanOrEqualTo: first.topAnchor, constant: -Spacing.xs),
      ]
    } ?? []
    NSLayoutConstraint.activate(creaseKeys)
    creaseFind?.isActive = false
    creaseFind = creaseLayout.band == nil || !below ? nil : findHost.view.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: Spacing.sm)
    creaseFind?.isActive = true
    if hides { closePanels() }
  }

  private var creaseKeys: [NSLayoutConstraint] = []
  private var creaseFind: NSLayoutConstraint?

  override func viewWillLayoutSubviews() {
    super.viewWillLayoutSubviews()
    let moved = creaseLayout.update(view) { band in
      let above = container.bottomAnchor.constraint(equalTo: view.topAnchor, constant: band.minY)
      above.priority = .defaultHigh
      return [above]
    }
    if moved { layoutToolbar() }
  }

  private func updateBackground() {
    let ground = TerminalAppearance.background(for: traitCollection, colors: colors)
    view.backgroundColor = ground
  }

  deinit {
    for observer in observers {
      NotificationCenter.default.removeObserver(observer)
    }
    // A model reading its stream holds itself; left alone it would keep the computer's terminal at phone size.
    if let model { Task { @MainActor in model.stop() } }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // Until the host has answered, the view fills the container so the surface can report its cells.
    if hostGrid == nil, terminal.bounds.size != container.bounds.size {
      terminal.frame = container.bounds
    }
    scheduleRefit()
    layoutTerminal()
    layoutPanels()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    resume()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    terminal.setSurfaceVisible(true)
    search.setSurfaceActive(true)
    resumeDictation()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    leaveDictation()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    terminal.setSurfaceVisible(false)
    search.setSurfaceActive(false)
  }

  /// Lets go of the stream. The screen stays, and opening the tab again brings only what it missed.
  func close() {
    refit?.cancel()
    // The position kept for next time counts what is held here as shown.
    replay()
    closePanels()
    model?.stop()
    leaveDictation()
    isClosed = true
  }

  private var isClosed = false
  private var hasScreen = false
  private lazy var refreshLine = RefreshLine(over: view)
  private var lowering: Task<Void, Never>?

  /// Opened again after `close()`.
  private func resume() {
    guard isClosed, let model else { return }
    isClosed = false
    model.markOpened()
    if let grid = requestedGrid() { model.resize(cols: grid.cols, rows: grid.rows) }
    model.start()
  }

  // MARK: Stream

  private func start(cols: Int, rows: Int) {
    guard model == nil else {
      return
    }
    let model = TerminalSessionModel(api: api, handle: handle, cols: cols, rows: rows, features: features)
    model.onSnapshot = { [weak self] serialized in
      self?.load(serialized)
    }
    model.onOutput = { [weak self] bytes in
      self?.output(bytes)
    }
    model.onHostSize = { [weak self] cols, rows in
      guard let self else { return }
      self.hostGrid = (cols, rows)
      self.layoutTerminal()
      self.replayIfReady()
    }
    model.onPhase = { [weak self] phase in
      self?.show(phase)
    }
    model.onInputRefused = { [weak self] in self?.resetEcho() }
    model.onFitFailed = {
      Toast.shared.show(String(
        localized: "session.terminalViewportResubscribe.fitFailed", defaultValue: "Couldn't fit the terminal to this screen"))
    }
    self.model = model
    show(model.phase)
    model.start()
  }

  private func restart() {
    guard view.window != nil, let model else {
      return
    }
    model.stop()
    model.forgetPosition()
    model.start()
  }

  private func load(_ serialized: [UInt8]) {
    resetEcho()
    pendingSnapshot = serialized
    heldOutput = []
    snapshotDeadline?.cancel()
    // Should the engine never report the grid (it already had it), the screen is not held for long.
    snapshotDeadline = Task { [weak self] in
      guard (try? await Task.sleep(for: .milliseconds(300))) != nil else {
        return
      }
      self?.replay()
    }
    replayIfReady()
  }

  private func replayIfReady() {
    guard pendingSnapshot != nil, let hostGrid, let appliedGrid, hostGrid == appliedGrid else {
      return
    }
    replay()
  }

  /// One write, so the renderer goes from the old screen to the new one without drawing the blank between.
  /// Queries inside a replay are not answered.
  private func replay() {
    guard let snapshot = pendingSnapshot else {
      return
    }
    pendingSnapshot = nil
    hasScreen = true
    snapshotDeadline?.cancel()
    session.discardPendingOutput()
    session.receiveReplay(Data("\u{1b}c\u{1b}[3J".utf8) + Data(snapshot))
    dimText = TerminalDimText()
    dimText.feed(snapshot)
    for chunk in heldOutput {
      dimText.feed(chunk)
      session.receive(Data(chunk))
    }
    heldOutput = []
    // The labels are read once the engine has drawn this and said where the screen is.
    linkLabels = [:]
    notesLinks = model?.links.isEmpty == false
  }

  private func output(_ bytes: [UInt8]) {
    if pendingSnapshot != nil {
      heldOutput.append(bytes)
    } else {
      session.receive(Data(bytes))
      dimText.feed(bytes)
      checkEcho()
    }
  }

  private func emulatorApplied(cols: Int, rows: Int) {
    appliedGrid = (cols, rows)
    replayIfReady()
  }

  // MARK: Sizing

  func terminalDidResize(_ size: TerminalGridMetrics) {
    guard size.cellWidthPixels > 0, size.cellHeightPixels > 0 else {
      return
    }
    let cell = CGSize(width: CGFloat(size.cellWidthPixels), height: CGFloat(size.cellHeightPixels))
    let cellChanged = cell != cellPixels
    cellPixels = cell
    if model == nil, let grid = requestedGrid() {
      start(cols: grid.cols, rows: grid.rows)
    } else if cellChanged {
      resetEcho()
      // A pinch or Cmd-plus changed the cell: ask for what now fits, and re-frame when the host answers.
      if let size = terminal.fontSize {
        TerminalAppearance.fontSize = size
      }
      scheduleRefit()
      layoutTerminal()
    }
  }

  /// The grid the visible area can hold: what is above the keyboard while it is up.
  private func requestedGrid() -> (cols: Int, rows: Int)? {
    guard cellPixels.width > 0, container.bounds.width > 0, container.bounds.height > 0 else {
      return nil
    }
    return TerminalInput.grid(
      width: Double(container.bounds.width * scale), height: Double(container.bounds.height * scale),
      cellWidth: Double(cellPixels.width), cellHeight: Double(cellPixels.height))
  }

  private func scheduleRefit() {
    guard model != nil else {
      return
    }
    refit?.cancel()
    refit = Task { [weak self] in
      // One answer per burst of layout passes: a rotation or split-view drag sends a single size.
      guard (try? await Task.sleep(for: .milliseconds(150))) != nil, let self, let grid = self.requestedGrid() else {
        return
      }
      self.model?.resize(cols: grid.cols, rows: grid.rows)
    }
  }

  /// Frames the view to exactly the host's grid, scaled down when the desktop's grid is wider than the phone.
  private func layoutTerminal() {
    guard cellPixels.width > 0, let grid = hostGrid else {
      return
    }
    // Half a pixel over, so the surface's rounding down cannot lose a column.
    let size = CGSize(
      width: (CGFloat(grid.cols) * cellPixels.width + 0.5) / scale,
      height: (CGFloat(grid.rows) * cellPixels.height + 0.5) / scale)
    var factor = min(1, container.bounds.width / size.width)
    if factor >= 0.95 {
      factor = 1
    }
    terminal.transform = .identity
    if terminal.bounds.size != size {
      terminal.frame = CGRect(origin: .zero, size: size)
    }
    terminal.layer.anchorPoint = .zero
    terminal.layer.position = .zero
    terminal.transform = CGAffineTransform(scaleX: factor, y: factor)
    liftForKeyboard()
  }

  /// Until the host has resized to what is left above the keyboard (or when it keeps the desktop's taller
  /// grid), slides the screen so the cursor's row stays in view.
  private func liftForKeyboard() {
    let visible = container.bounds.height
    let factor = terminal.transform.a
    let height = terminal.bounds.height * factor
    var offset: CGFloat = 0
    if height > visible {
      let cursorBottom = (terminal.caretRect(for: terminal.beginningOfDocument).maxY + cellPixels.height / scale) * factor
      offset = max(visible - height, min(0, visible - cursorBottom))
    }
    if abs(terminal.layer.position.y - offset) > 0.5 {
      terminal.layer.position.y = offset
    }
  }

  // MARK: Find

  func terminalDidAttachSurface(_ surface: TerminalSurface) { state.terminalDidAttachSurface(surface) }
  func terminalDidDetachSurface() { state.terminalDidDetachSurface() }
  func terminalDidStartSearch(needle: String?) { state.terminalDidStartSearch(needle: needle) }
  func terminalDidEndSearch() { state.terminalDidEndSearch() }
  func terminalDidUpdateSearchTotal(_ total: Int?) { state.terminalDidUpdateSearchTotal(total) }
  func terminalDidUpdateSearchSelected(_ selected: Int?) { state.terminalDidUpdateSearchSelected(selected) }

  func terminalDidUpdateScrollbar(_ scrollbar: TerminalScrollbar) {
    state.terminalDidUpdateScrollbar(scrollbar)
    scroll = (Int(scrollbar.offset), Int(scrollbar.len), Int(scrollbar.total))
    echoScrolled()
    if notesLinks {
      notesLinks = false
      noteLinkLabels()
    }
    overlay.showsLatest(scrollbar.offset + scrollbar.len < scrollbar.total)
  }

  // MARK: Clipboard

  func terminalDidRequestClipboardConfirmation(_ request: TerminalClipboardConfirmationRequest) {
    let title: String
    let message: String
    let preview = Self.preview(request.contents)
    switch request.kind {
    case .paste:
      title = L("Paste Unsafe Text?")
      message = String(format: L("This text contains line breaks or hidden characters that the program may run as commands: %@"), preview)
    case .osc52Read:
      title = L("Allow Clipboard Access?")
      message = String(format: L("A program in this terminal wants to read the clipboard: %@"), preview)
    case .osc52Write:
      title = L("Allow Clipboard Change?")
      message = String(format: L("A program in this terminal wants to replace the clipboard with: %@"), preview)
    }
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: L("Deny"), style: .cancel) { _ in request.respond(allow: false) })
    let allow = UIAlertAction(title: L("Allow"), style: .default) { _ in request.respond(allow: true) }
    alert.addAction(allow)
    alert.preferredAction = allow
    present(alert, animated: true)
  }

  static func preview(_ contents: String) -> String {
    let flat = contents.replacingOccurrences(of: "\r\n", with: " ⏎ ").replacingOccurrences(of: "\n", with: " ⏎ ")
    return "“" + (flat.count > 120 ? String(flat.prefix(120)) + "…" : flat) + "”"
  }

  // MARK: Status

  private func show(_ phase: TerminalSessionModel.Phase) {
    updateKeys()
    if phase != .live {
      resetEcho()
      // What is typed while the computer is away would not arrive. Reading the stream again takes a moment and is no such time.
      lowering = lowering ?? Task { [weak self] in
        guard (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
        _ = self?.terminal.resignFirstResponder()
      }
    } else {
      lowering?.cancel()
      lowering = nil
    }
    switch phase {
    case .connecting:
      // The last screen stays up while the stream catches up.
      overlay.show(hasScreen ? .none : .loading)
      refreshLine.set(hasScreen)
    case .live:
      overlay.show(.none)
      refreshLine.set(false)
      #if DEBUG
        // Simulator verification: type a line once, as nothing can press keys there.
        if let typed = ProcessInfo.processInfo.environment["ORCA_DEBUG_TYPE"], !debugTyped {
          debugTyped = true
          Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            self?.model?.send(typed.replacingOccurrences(of: "\\r", with: "\r"))
          }
        }
      #endif
    case .failed(let reason):
      overlay.show(.failed(reason))
      refreshLine.set(false)
      _ = terminal.resignFirstResponder()
    }
  }
}

extension TerminalTabController: CreasePage {
  var controlsBottom: NSLayoutYAxisAnchor { findHost.view.bottomAnchor }
}
