import Foundation

/// What a host's terminals understand, read from its status.
public struct TerminalHostFeatures: Sendable, Equatable {
  public var orderedInput = false
  public var queryReplies = false
  public var programStatus = false
  /// Node's name for the host's system; nil on a host that does not say.
  public var platform: String?

  public init() {}

  public init(_ status: HostStatus?) {
    guard let status else { return }
    orderedInput = status.supports(HostCapability.terminalOrderedInput)
    queryReplies = status.supports(HostCapability.terminalQueryReply)
    programStatus = status.supports(HostCapability.terminalProgramStatus)
    platform = status.hostPlatform
  }
}

/// A hyperlink a program wrote (OSC 8), by the snapshot's own rows and columns.
public struct TerminalLinkRange: Sendable, Equatable {
  public let row: Int
  public let startCol: Int
  public let endCol: Int
  public let uri: String

  init?(_ json: JSONValue) {
    guard let row = json["row"]?.intValue, let start = json["startCol"]?.intValue, let end = json["endCol"]?.intValue,
      let uri = json["uri"]?.stringValue
    else { return nil }
    self.row = row
    startCol = start
    endCol = end
    self.uri = uri
  }
}

/// One terminal tab's stream, turned into what an emulator view needs: a screen to load, bytes to feed.
/// The view owns the emulator; this owns the subscription, its size, its modes and input.
@MainActor
public final class TerminalSessionModel {
  public enum Phase: Sendable, Equatable {
    case connecting
    case live
    /// The reason may be empty, when the terminal just never answered.
    case failed(String)
  }

  public enum PasteResult: Sendable, Equatable {
    case sent
    case tooLarge
    case disconnected
    case refused
  }

  /// Clear the emulator and feed this: the whole screen and scrollback as escape sequences.
  public var onSnapshot: (([UInt8]) -> Void)?
  public var onOutput: (([UInt8]) -> Void)?
  /// The size the host PTY actually has, which can differ from what the phone asked for.
  public var onHostSize: ((_ cols: Int, _ rows: Int) -> Void)?
  public var onPhase: ((Phase) -> Void)?
  public var onDisplayMode: ((TerminalDisplayMode) -> Void)?
  /// The host kept another size after every attempt. Said once.
  public var onFitFailed: (() -> Void)?
  /// Typing the host refused, which never reached the program.
  public var onInputRefused: (() -> Void)?

  public private(set) var phase: Phase = .connecting {
    didSet {
      if phase != oldValue {
        onPhase?(phase)
      }
    }
  }

  public private(set) var displayMode = TerminalDisplayMode.auto {
    didSet {
      if displayMode != oldValue {
        onDisplayMode?(displayMode)
      }
    }
  }

  public let handle: String
  public let features: TerminalHostFeatures
  public private(set) var modes = TerminalModes()
  /// The directory the shell is in, when the host knows it.
  public private(set) var cwd: String?
  public private(set) var links: [TerminalLinkRange] = []

  private let api: HostAPI
  private let input: TerminalInputSender
  private var viewport: TerminalViewport
  private var hostSize: TerminalViewport?
  private var streamTask: Task<Void, Never>?
  private var subscriptionId: String?
  /// Bumped with each stream started or stopped, so a stopped one's frames are not applied.
  private var generation = 0

  // The stream being shown.
  private var ackToken: String?
  private var resumeToken: String?
  private var streamId: Int?
  private var snapshotStreamId: Int?
  private var units = 0
  private var applying = false
  private var unacked = 0
  private var ackTask: Task<Void, Never>?
  private var layoutSequence: Int?

  private var resume: TerminalResumePosition?
  private var openedByUser = true

  private var fitTask: Task<Void, Never>?
  private var fitAttempts = 0
  private var announcedFitFailure = false
  private var resizeCount = 0
  private var changesDisplayMode = false
  private var pastes = false
  private var gestures = TerminalGestureLimiter()
  private var gestureTask: Task<Void, Never>?
  private var gestureInFlight = false
  private var watchdog: Task<Void, Never>?

  static let ackUnits = 128 * 1024
  static let fitBackoff: [Duration] = [.zero, .milliseconds(750), .seconds(3)]
  public nonisolated static let typedLimit = 256 * 1024

  public init(api: HostAPI, handle: String, cols: Int, rows: Int, features: TerminalHostFeatures = TerminalHostFeatures()) {
    self.api = api
    self.handle = handle
    self.features = features
    viewport = TerminalViewport(cols: cols, rows: rows)
    input = TerminalInputSender(api: api, handle: handle, ordered: features.orderedInput)
  }

  // MARK: Stream

  public func start() {
    guard streamTask == nil else {
      return
    }
    generation += 1
    let generation = generation
    armWatchdog()
    streamTask = Task { [weak self] in
      var delay: Duration = .milliseconds(300)
      while !Task.isCancelled {
        guard let self else {
          return
        }
        let wentLive = self.phase == .live
        let pause = await self.read(generation: generation)
        guard generation == self.generation, let pause else {
          return
        }
        if pause {
          delay = wentLive || self.phase == .live ? .milliseconds(300) : delay
          guard (try? await Task.sleep(for: delay)) != nil else {
            return
          }
          delay = min(delay * 2, .seconds(8))
        }
      }
    }
  }

  /// Reads one subscription to its end. Whether to wait before the next one, or nil when this stream was stopped.
  private func read(generation: Int) async -> Bool? {
    let sentIntent = openedByUser
    let taken = resume
    resume = nil
    ackToken = nil
    resumeToken = nil
    streamId = nil
    applying = false
    units = 0
    unacked = 0
    layoutSequence = nil
    let subscription = await api.terminal(
      api.terminalSubscribeParams(handle: handle, viewport: viewport, resume: taken, openedByUser: sentIntent), handle: handle)
    guard generation == self.generation else {
      await api.connection.unsubscribe(subscription.requestId)
      return nil
    }
    subscriptionId = subscription.requestId
    var decoder: TerminalFrameDecoder?
    var failure: String?
    do {
      read: for try await frame in subscription.frames {
        guard generation == self.generation else { return nil }
        switch frame {
        case .reply(let reply):
          switch reply["type"]?.stringValue {
          case "subscribed":
            openedByUser = false
            subscribed(reply, resuming: taken != nil)
            if let id = streamId {
              decoder = TerminalFrameDecoder(streamId: UInt32(truncatingIfNeeded: id))
            }
          case "scrollback":
            openedByUser = false
            // An old host without the binary stream answers with the screen as JSON.
            if let serialized = reply["serialized"]?.stringValue {
              loaded(Array(serialized.utf8), meta: reply)
            }
          case "data":
            if let chunk = reply["chunk"]?.stringValue {
              note(reply)
              took(Array(chunk.utf8))
            }
          case "resized":
            resized(reply)
          default:
            break
          }
        case .binary(let bytes):
          guard let terminalFrame = TerminalFrame(bytes), let event = decoder?.decode(terminalFrame) else {
            continue
          }
          switch event {
          case .snapshot(let serialized, let meta):
            loaded(serialized, meta: meta)
          case .output(let output):
            took(output)
          case .resized(let meta):
            resized(meta)
          case .metadata(let meta):
            note(meta)
          case .failed(let message):
            // The screen can no longer be trusted; a new subscription brings a fresh snapshot.
            failure = message
            break read
          }
        }
      }
    } catch let error as RPCError {
      failure = error.message.isEmpty ? error.code : error.message
    } catch ConnectionError.interrupted {
      guard generation == self.generation else { return nil }
      keepPosition()
      endStream()
      phase = .connecting
      return false
    } catch {
      failure = nil
    }
    await api.connection.unsubscribe(subscription.requestId)
    guard generation == self.generation else { return nil }
    resumeToken = nil
    let refits = refitting
    refitting = false
    endStream()
    if let failure, phase != .live {
      watchdog?.cancel()
      phase = .failed(failure)
    } else if !refits, phase == .live {
      phase = .connecting
    }
    return !refits
  }

  /// Set while a stream is ended on purpose to open the next one at once.
  private var refitting = false

  /// Ends the stream. What was shown is remembered, so starting again brings only what was missed.
  public func stop() {
    keepPosition()
    generation += 1
    streamTask?.cancel()
    streamTask = nil
    fitTask?.cancel()
    watchdog?.cancel()
    if let subscriptionId {
      let connection = api.connection
      Task { await connection.unsubscribe(subscriptionId) }
    }
    endStream()
    phase = .connecting
  }

  /// The screen no longer shows what the stream was at: the next start brings a fresh snapshot.
  public func forgetPosition() {
    resume = nil
    resumeToken = nil
  }

  /// The person opened this terminal, again if it was stopped.
  public func markOpened() {
    openedByUser = true
    announcedFitFailure = false
    fitAttempts = 0
  }

  /// Opens a new stream in place of the current one.
  private func resubscribe(fresh: Bool) {
    guard let subscriptionId else { return }
    if fresh { forgetPosition() } else { keepPosition() }
    refitting = true
    let connection = api.connection
    Task { await connection.unsubscribe(subscriptionId) }
  }

  private func keepPosition() {
    if applying, let resumeToken {
      resume = TerminalResumePosition(streamToken: resumeToken, units: units)
    }
    resumeToken = nil
  }

  private func endStream() {
    flushAck()
    ackTask?.cancel()
    ackTask = nil
    ackToken = nil
    subscriptionId = nil
    applying = false
    input.reset()
    gestures.clear()
  }

  private func armWatchdog() {
    watchdog?.cancel()
    watchdog = Task { [weak self] in
      while true {
        guard (try? await Task.sleep(for: .seconds(15))) != nil, let self, self.phase == .connecting else { return }
        // A phone that is offline is not a terminal that will not load.
        if await self.api.connection.state == .connected {
          if self.phase == .connecting { self.phase = .failed("") }
          return
        }
      }
    }
  }

  // MARK: Frames

  private func subscribed(_ reply: JSONValue, resuming: Bool) {
    streamId = reply["streamId"]?.intValue
    let token = reply["outputAck"]?.boolValue == true ? reply["streamToken"]?.stringValue : nil
    ackToken = token
    resumeToken = token
    units = 0
    layoutSequence = reply["seq"]?.intValue
    noteSize(reply)
    guard resuming, reply["resumed"]?.boolValue == true else {
      applying = false
      return
    }
    applying = true
    snapshotStreamId = streamId
    note(reply)
    becameLive()
    checkFit()
  }

  private func loaded(_ serialized: [UInt8], meta: JSONValue) {
    // A switched network path can replay a snapshot this screen already holds.
    if let id = streamId, meta["type"]?.stringValue == "scrollback", meta["streamId"]?.intValue == id, snapshotStreamId == id {
      return
    }
    if let id = streamId, snapshotStreamId == id {
      // Redrawn mid-stream: the host no longer keeps a position for it.
      resumeToken = nil
    }
    let isResize = meta["kind"]?.stringValue == "resized"
    if isResize, isStale(meta) {
      return
    }
    snapshotStreamId = streamId
    applying = true
    units = 0
    modes.reset()
    modes.scan(serialized)
    if let flags = meta["kittyKeyboardFlags"]?.intValue {
      modes.adoptKittyFlags(flags)
    }
    links = (meta["oscLinks"]?.arrayValue ?? []).compactMap(TerminalLinkRange.init)
    note(meta)
    noteSize(meta)
    onSnapshot?(serialized)
    becameLive()
    if !isResize {
      checkFit()
    }
  }

  private func becameLive() {
    watchdog?.cancel()
    phase = .live
  }

  private func took(_ output: [UInt8]) {
    let count = Self.utf16Count(output)
    if applying {
      units += count
    }
    credit(count)
    modes.scan(output)
    onOutput?(output)
  }

  private func resized(_ meta: JSONValue) {
    guard !isStale(meta) else { return }
    if let serialized = meta["serialized"]?.stringValue {
      loaded(Array(serialized.utf8), meta: meta)
      return
    }
    note(meta)
    noteSize(meta)
  }

  /// A size older than one already shown, from a host whose layouts are numbered. A large step back is a
  /// restarted host's count instead.
  private func isStale(_ meta: JSONValue) -> Bool {
    guard let sequence = meta["seq"]?.intValue else { return false }
    if let last = layoutSequence, sequence < last, last - sequence <= 20 {
      return true
    }
    layoutSequence = sequence
    return false
  }

  private func note(_ meta: JSONValue) {
    if let mode = meta["displayMode"]?.stringValue.flatMap(TerminalDisplayMode.init) {
      displayMode = mode
    }
    if let value = meta["cwd"] {
      let path = value.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      cwd = path.isEmpty ? nil : path
    }
  }

  private func noteSize(_ meta: JSONValue) {
    if let cols = meta["cols"]?.intValue, let rows = meta["rows"]?.intValue, cols > 0, rows > 0 {
      let size = TerminalViewport(cols: cols, rows: rows)
      hostSize = size
      resizeCount += 1
      if size == viewport {
        fitConverged()
      }
      onHostSize?(cols, rows)
    }
  }

  /// UTF-16 code units, the host's measure of output, straight from the UTF-8.
  static func utf16Count(_ bytes: [UInt8]) -> Int {
    bytes.reduce(0) { $0 + ($1 & 0xc0 == 0x80 ? 0 : $1 >= 0xf0 ? 2 : 1) }
  }

  private func credit(_ count: Int) {
    guard ackToken != nil, count > 0 else { return }
    unacked += count
    if unacked >= Self.ackUnits {
      flushAck()
    } else if ackTask == nil {
      ackTask = Task { [weak self] in
        guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
        self?.flushAck()
      }
    }
  }

  private func flushAck() {
    ackTask?.cancel()
    ackTask = nil
    guard let ackToken, unacked > 0 else { return }
    let count = unacked
    unacked = 0
    let api = api
    Task { await api.ackTerminalOutput(streamToken: ackToken, units: count) }
  }

  // MARK: Size

  /// The view's grid changed. Reported after a short pause so a keyboard animation or rotation sends one size.
  public func resize(cols: Int, rows: Int) {
    let next = TerminalViewport(cols: min(cols, 1000), rows: min(rows, 500))
    guard cols > 0, rows > 0, next != viewport else {
      return
    }
    viewport = next
    fitAttempts = 0
    updateReplay()
    fitTask?.cancel()
    fitTask = Task { [weak self] in
      guard (try? await Task.sleep(for: .milliseconds(120))) != nil else { return }
      await self?.fit()
    }
  }

  private func updateReplay() {
    guard let subscriptionId else { return }
    let params = api.terminalSubscribeParams(handle: handle, viewport: viewport, openedByUser: openedByUser)
    let connection = api.connection
    Task { await connection.updateReplayParams(of: subscriptionId, params) }
  }

  /// Asks for the phone's size in place, or by a new stream on a host that will not.
  private func fit() async {
    // The desktop's own size is not this phone's to change; the grid is scaled to the screen instead.
    guard displayMode != .desktop, subscriptionId != nil, phase == .live else { return }
    let asked = viewport
    let resizes = resizeCount
    let reply = try? await api.updateTerminalViewport(handle: handle, viewport: asked)
    guard !Task.isCancelled, asked == viewport else { return }
    if let reply, reply.updated {
      // A size that arrived meanwhile and disagrees means another viewer won; asking again would only fight it.
      if reply.applied, resizeCount == resizes || hostSize == asked {
        fitConverged()
      }
      return
    }
    if phase == .live {
      resubscribe(fresh: false)
    }
  }

  /// After a screen arrives at a size other than the one asked for: a terminal the desktop sized answers the
  /// first subscribe with its own grid.
  private func checkFit() {
    guard displayMode != .desktop else {
      fitConverged()
      return
    }
    guard let hostSize else { return }
    guard hostSize != viewport else {
      fitConverged()
      return
    }
    guard fitAttempts < Self.fitBackoff.count else {
      if !announcedFitFailure {
        announcedFitFailure = true
        onFitFailed?()
      }
      return
    }
    let delay = Self.fitBackoff[fitAttempts]
    fitAttempts += 1
    fitTask?.cancel()
    fitTask = Task { [weak self] in
      guard (try? await Task.sleep(for: delay)) != nil else { return }
      await self?.fit()
      // Only a new screen would ask again, and a host that took the size may send none.
      guard (try? await Task.sleep(for: .seconds(1))) != nil, let self, self.phase == .live else { return }
      self.checkFit()
    }
  }

  private func fitConverged() {
    fitAttempts = 0
    announcedFitFailure = false
  }

  /// Phone size and desktop size, one change at a time. The host answers on the stream; a refusal changes nothing.
  public func toggleDisplayMode() {
    guard !changesDisplayMode else { return }
    changesDisplayMode = true
    let next: TerminalDisplayMode = displayMode == .desktop ? .auto : .desktop
    Task {
      try? await api.setTerminalDisplayMode(next, handle: handle, viewport: viewport)
      changesDisplayMode = false
    }
  }

  /// The grid last asked for.
  public var requestedGrid: (cols: Int, rows: Int) {
    (viewport.cols, viewport.rows)
  }

  public var hostAPI: HostAPI {
    api
  }

  // MARK: Input

  /// Keystrokes, escape sequences included, in typed order.
  /// Never queued across a dropped stream: stale keystrokes landing later would be worse than losing them.
  public func send(_ text: String) {
    guard !text.isEmpty, phase == .live else {
      return
    }
    guard text.utf8.count <= Self.typedLimit else {
      onInputRefused?()
      return
    }
    input.send(text, typed: !text.contains("\u{1b}")) { [weak self] accepted in
      if !accepted { self?.onInputRefused?() }
    }
  }

  /// A key named by what it does; the bytes depend on what the program asked for.
  public func send(key: TerminalKeyBytes) {
    send(key.encoded(modes: modes, hostPlatform: features.platform))
  }

  /// The emulator's own answer to a program. Kept from a host that cannot tell it from typing.
  public func sendQueryReply(_ text: String) {
    guard features.queryReplies, phase == .live else { return }
    guard features.programStatus || !text.hasPrefix("\u{1b}]7501;") else { return }
    Task { await api.sendTerminalQueryReply(text, handle: handle) }
  }

  /// Takes what the emulator wrote when it is scrolling and nothing else: wheel reports, or the arrow keys a
  /// drag becomes in a program that has no wheel.
  public func sendScroll(_ text: String, arrowsScroll: Bool) -> Bool {
    guard let sequences = TerminalGestureLimiter.scrollSequences(text, arrowsScroll: arrowsScroll) else { return false }
    sendScroll(sequences)
    return true
  }

  /// Scrolling inside a program that reads the wheel, held to what the host can keep up with.
  public func sendScroll(_ sequences: [String]) {
    guard phase == .live else { return }
    gestures.add(sequences, now: ProcessInfo.processInfo.systemUptime)
    pumpGestures()
  }

  private func pumpGestures() {
    guard !gestureInFlight, phase == .live else { return }
    if let text = gestures.take(now: ProcessInfo.processInfo.systemUptime) {
      gestureInFlight = true
      input.send(text, typed: false) { [weak self] _ in
        self?.gestureInFlight = false
        self?.pumpGestures()
      }
    } else if !gestures.isEmpty, gestureTask == nil {
      gestureTask = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(20))
        self?.gestureTask = nil
        self?.pumpGestures()
      }
    }
  }

  /// Text as one paste, bracketed when the program asked for that.
  public func paste(_ text: String) async -> PasteResult {
    guard let chunks = TerminalInput.paste(text, modes: modes) else { return .tooLarge }
    return await deliver(chunks, bracketed: modes.bracketedPaste)
  }

  /// Words dictated for this terminal, which still go to it once another one is on screen.
  public func sendDictated(_ words: String) async -> PasteResult {
    if phase == .live { return await paste(words) }
    let accepted = try? await api.sendTerminalInput(words, handle: handle)
    return accepted == nil ? .disconnected : accepted == true ? .sent : .refused
  }

  /// A paste already framed for the program it goes to.
  public func pasteFramed(_ text: String) async -> PasteResult {
    await deliver(TerminalInput.chunks(text), bracketed: true)
  }

  private func deliver(_ chunks: [String], bracketed: Bool) async -> PasteResult {
    guard phase == .live else { return .disconnected }
    // A second tap while the first is still on its way would paste twice.
    guard !pastes, !chunks.isEmpty else { return .sent }
    pastes = true
    defer { pastes = false }
    let accepted = await withCheckedContinuation { continuation in
      input.paste(chunks, bracketed: bracketed) { continuation.resume(returning: $0) }
    }
    return accepted ? .sent : phase == .live ? .refused : .disconnected
  }

  // MARK: Actions

  /// Empties the screen and scrollback on the host. The fresh screen follows on a new stream.
  public func clear() async -> Bool {
    guard (try? await api.clearTerminalBuffer(handle: handle)) == true else { return false }
    resubscribe(fresh: true)
    return true
  }
}
