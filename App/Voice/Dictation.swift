import AVFoundation
import OrcaCore
import Speech
import UIKit

/// One dictation at a time, heard by this phone's microphone and written out by the phone or by the computer,
/// as Settings › Voice says. The words go to whoever started it once it ends.
@MainActor
final class Dictation {
  static let shared = Dictation()

  enum Place { case phone, computer }

  enum Phase: Equatable {
    case idle, starting, recording, finishing
    /// It failed, and the recording waits to be tried again; the reason, in a few words.
    case kept(String)
  }

  struct Listener {
    var onChange: () -> Void
    /// About every 50 ms while recording: 0...1.
    var onLevel: (Double) -> Void
    /// The finished words.
    var onText: (String) -> Void
    var onProblem: (String) -> Void
    var onNotice: (String) -> Void
    /// The computer needs dictation turned on, or a model.
    var onSetup: (HostSession) -> Void
  }

  /// The screen the words belong to, which can be left while they are spoken.
  struct Home {
    /// Which chat or terminal: a new copy of its screen takes the dictation over.
    var key: String
    var title: String
    var link: URL?
    var isTerminal = false
  }

  private(set) var phase = Phase.idle {
    didSet {
      guard phase != oldValue else { return }
      listener?.onChange()
      DictationPill.shared.update()
    }
  }
  private(set) var home: Home?
  /// Its screen isn't in front: the pill stands in for the composer's controls.
  private(set) var isAway = false
  private(set) var place = Place.phone
  /// It moved from this phone to the computer, a moment ago.
  private(set) var justMoved = false
  private(set) var words = ""
  private(set) var startedAt: Date?
  private(set) var host: HostSession?

  private var listener: Listener?
  private var worktreeId: String?
  /// Bumped by every start and end, so work from an earlier dictation stops where it is.
  private var run = 0
  private var held = false
  private var stopsWhenOpen = false
  private var mayUseComputer = false
  private let engine = AVAudioEngine()
  private var tap: DictationTap?
  private var listening: Task<Void, Never>?
  private var meter = DictationMeter()
  private var lastSpeech = Date.distantPast
  private var silence: Double? = 60
  /// Everything heard, to give the computer if the first try fails; five minutes at most.
  private var recording = Data()
  private var recordsAll = true
  private static let recordingLimit = HostDictation.sampleRate * 2 * 300
  private var remote: HostDictation?
  private var phone: (any PhoneRecognizer)?

  private init() {
    NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
      guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue else { return }
      MainActor.assumeIsolated {
        let dictation = Dictation.shared
        guard dictation.phase == .recording else { return }
        dictation.fail(
          reason: String(localized: "dictation.failure.stopped", defaultValue: "Dictation stopped"),
          message: Self.interrupted)
      }
    }
    // Headphones came or went: the input has a new format, so listen on it afresh.
    NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { _ in
      MainActor.assumeIsolated {
        let dictation = Dictation.shared
        guard dictation.phase == .recording, let tap = dictation.tap else { return }
        dictation.engine.stop()
        if tap.install(on: dictation.engine.inputNode), (try? dictation.engine.start()) != nil { return }
        dictation.fail(
          reason: String(localized: "dictation.failure.stopped", defaultValue: "Dictation stopped"), message: Self.interrupted)
      }
    }
  }

  private static var interrupted: String {
    String(
      localized: "hooks.useMobileDictation.microphoneInterrupted",
      defaultValue: "Voice dictation stopped because the microphone was interrupted. Try again.")
  }

  // MARK: Start

  /// `held`: it lasts as long as a finger does, so silence never ends it.
  func start(_ listener: Listener, host: HostSession?, worktreeId: String?, held: Bool, home: Home? = nil) {
    discard(keepingWords: true)
    run += 1
    self.listener = listener
    self.home = home
    self.host = host
    self.worktreeId = worktreeId
    self.held = held
    phase = .starting
    let run = run
    Task { await open(run) }
  }

  /// Its screen went behind another; one that can't be found again ends it as Stop does.
  func leave() {
    guard phase != .idle, !isAway else { return }
    guard home != nil else { return finish() }
    isAway = true
    DictationPill.shared.update()
  }

  /// The screen that began it is in front again, or a new copy of it is. False when it isn't that screen's.
  func comeBack(to key: String, _ listener: Listener) -> Bool {
    guard phase != .idle, home?.key == key else { return false }
    self.listener = listener
    isAway = false
    DictationPill.shared.update()
    return true
  }

  private func open(_ run: Int) async {
    let preference = PhoneSettings.dictationEngine
    let setup = Task { [host, worktreeId] () -> DictationSetup? in
      guard let host, host.connectionState == .connected else { return nil }
      return try? await host.api.dictationSetup(worktreeId: worktreeId)
    }
    let phone = preference == .computer ? nil : await phoneRecognizer(setup)
    guard run == self.run else {
      phone?.cancel()
      return
    }
    self.phone = phone
    let onPhone = phone != nil
    if !onPhone {
      if preference == .phone {
        problem(
          String(
            localized: "hooks.useMobileDictation.phoneUnavailable",
            defaultValue: "Dictation on this phone isn’t ready. Download it in Voice settings, or choose Automatic."))
        return
      }
      guard host?.connectionState == .connected else {
        problem(Self.message(.connectionLost))
        return
      }
    }
    guard await AVAudioApplication.requestRecordPermission() else {
      if run == self.run {
        problem(String(localized: "orcaios.dictation.denied", defaultValue: "Allow Microphone and Speech Recognition for Orca in Settings."))
      }
      return
    }
    guard run == self.run else { return }
    mayUseComputer = preference != .phone
    place = onPhone ? .phone : .computer
    guard openMicrophone(run) else {
      problem(String(localized: "hooks.useMobileDictation.microphoneInitFailed", defaultValue: "Failed to initialize microphone"))
      return
    }
    startedAt = Date()
    lastSpeech = Date()
    phase = .recording
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    announce(listeningWords)
    if onPhone { recognise() } else { startRemote() }
    Task {
      guard let setup = await setup.value, run == self.run else { return }
      silence = setup.stopAfterSilenceSeconds
    }
    if stopsWhenOpen { finish() }
  }

  /// The recognizer this phone has for its language; nil when it can't write speech out by itself.
  private func phoneRecognizer(_ setup: Task<DictationSetup?, Never>) async -> (any PhoneRecognizer)? {
    guard await PhoneSpeech.status() == .ready else { return nil }
    let allowed = await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
    }
    guard allowed else { return nil }
    // Names the desktop knows how to spell are worth a moment's wait, not a stalled start.
    let spellings = await Self.within(.milliseconds(600)) { await setup.value }??.dictationTerms ?? []
    return try? await PhoneSpeech.recognizer(spellings: spellings)
  }

  private static func within<T: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () async -> T) async -> T? {
    let (stream, continuation) = AsyncStream<T?>.makeStream()
    Task { continuation.yield(await work()) }
    Task {
      try? await Task.sleep(for: limit)
      continuation.yield(nil)
    }
    for await first in stream { return first }
    return nil
  }

  private func openMicrophone(_ run: Int) -> Bool {
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.record, mode: .default, options: .duckOthers)
      try session.setActive(true, options: .notifyOthersOnDeactivation)
      let tap = DictationTap()
      guard tap.install(on: engine.inputNode) else { throw CocoaError(.featureUnsupported) }
      self.tap = tap
      engine.prepare()
      try engine.start()
      listening = Task { [weak self] in
        for await piece in tap.heard {
          guard let self, run == self.run else { return }
          self.hear(piece)
        }
      }
      return true
    } catch {
      closeMicrophone()
      return false
    }
  }

  private func closeMicrophone() {
    guard let tap else { return }
    self.tap = nil
    engine.stop()
    engine.inputNode.removeTap(onBus: 0)
    tap.close()
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    PiPCenter.shared.reclaimAudio()
  }

  private func hear(_ piece: DictationTap.Piece) {
    if recording.count + piece.audio.count <= Self.recordingLimit {
      recording.append(piece.audio)
    } else {
      recordsAll = false
    }
    if place == .computer { remote?.append(piece.audio) } else { phone?.hear(piece.audio) }
    guard phase == .recording else { return }
    meter.hear(piece.samples)
    listener?.onLevel(meter.level)
    if isAway { DictationPill.shared.hear(meter.level) }
    if meter.isSpeaking { lastSpeech = Date() }
    if !held, let silence, Date().timeIntervalSince(lastSpeech) >= silence {
      listener?.onNotice(
        String(
          format: String(localized: "session.useNativeChatDictation.stoppedAfterSilenceSeconds", defaultValue: "Stopped after %1$@ seconds of silence"),
          "\(Int(silence))"))
      finish()
    }
  }

  private func show(_ text: String) {
    guard text != words else { return }
    words = text
    lastSpeech = Date()
    listener?.onChange()
  }

  // MARK: This phone

  private func recognise() {
    let run = run
    phone?.onText = { [weak self] text in
      guard let self, run == self.run, self.place == .phone else { return }
      self.show(text)
    }
    phone?.onFailure = { [weak self] in
      guard let self, run == self.run, self.place == .phone, self.phase == .recording else { return }
      self.phoneStopped()
    }
  }

  /// Under Automatic the computer takes over from the first word, with what was recorded.
  private func phoneStopped() {
    guard mayUseComputer, recordsAll, host?.connectionState == .connected else {
      fail(
        reason: String(localized: "dictation.failure.phoneStopped", defaultValue: "Stopped on this phone"),
        message: String(
          localized: "hooks.useMobileDictation.phoneFailed", defaultValue: "Dictation on this phone stopped working. Try again."))
      return
    }
    stopRecogniser()
    place = .computer
    justMoved = true
    startRemote(recorded: recording)
    listener?.onChange()
    announce(
      String(
        format: String(localized: "dictation.announce.movedTo", defaultValue: "This phone stopped transcribing. Continuing on %1$@."),
        host?.name ?? ""))
    let run = run
    Task {
      try? await Task.sleep(for: .seconds(3))
      guard run == self.run else { return }
      justMoved = false
      listener?.onChange()
    }
  }

  private func stopRecogniser() {
    phone?.cancel()
    phone = nil
  }

  // MARK: The computer

  private func startRemote(recorded: Data = Data()) {
    guard let host else { return }
    let run = run
    let remote = HostDictation(api: host.api, worktreeId: worktreeId)
    self.remote = remote
    remote.onText = { [weak self] text in
      guard let self, run == self.run else { return }
      self.show(text)
    }
    remote.onLimit = { [weak self] in
      guard let self, run == self.run, self.phase == .recording else { return }
      self.listener?.onNotice(
        String(localized: "session.useNativeChatDictation.stoppedAtCloudLimit", defaultValue: "Dictation stopped at the 10-minute cloud limit."))
      self.finish()
    }
    remote.onFailure = { [weak self] failure in
      guard let self, run == self.run else { return }
      self.remoteFailed(failure)
    }
    remote.start(recorded: recorded)
  }

  private func remoteFailed(_ failure: DictationFailure) {
    let reason =
      switch failure {
      case .connectionLost: String(localized: "dictation.failure.connectionLost", defaultValue: "Connection lost")
      case .connectionSlow: String(localized: "dictation.failure.connectionSlow", defaultValue: "Connection too slow")
      default: String(localized: "dictation.failure.stopped", defaultValue: "Dictation stopped")
      }
    let setup = failure == .needsSetup ? host : nil
    // Trying again can't help a computer that needs an update.
    let hopeless = if case .refused(let message) = failure { message.hasPrefix("speech_unavailable") } else { false }
    fail(reason: reason, message: Self.message(failure), setup: setup, retries: !hopeless)
  }

  // MARK: End

  func finish() {
    if phase == .starting {
      stopsWhenOpen = true
      return
    }
    guard phase == .recording else { return }
    phase = .finishing
    let run = run
    let heard = listening
    closeMicrophone()
    announceSlowFinish(run)
    Task {
      await heard?.value
      guard run == self.run else { return }
      if place == .phone {
        guard let text = try? await phone?.finish() else {
          guard run == self.run else { return }
          // The computer hears the same recording.
          phoneStopped()
          if place == .computer { await finishRemote(run) }
          return
        }
        guard run == self.run else { return }
        settle(text)
      } else {
        await finishRemote(run)
      }
    }
  }

  private func finishRemote(_ run: Int) async {
    // A failure has already been told through `onFailure`.
    guard let text = try? await remote?.finish(), run == self.run else { return }
    remote = nil
    settle(text)
  }

  func retry() {
    guard case .kept = phase, host != nil else { return }
    place = .computer
    phase = .finishing
    words = ""
    let run = run
    startRemote(recorded: recording)
    announceSlowFinish(run)
    Task { await finishRemote(run) }
  }

  /// Ends it with nothing written.
  func cancel() {
    guard phase != .idle else { return }
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    discard(keepingWords: false)
    announce(String(localized: "dictation.announce.cancelled", defaultValue: "Dictation cancelled."))
  }

  private func settle(_ text: String) {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else {
      problem(String(localized: "hooks.useMobileDictation.noSpeech", defaultValue: "No speech detected."))
      return
    }
    let listener = listener
    let left = isAway ? home : nil
    reset()
    listener?.onText(text)
    guard let left else { return announce(String(localized: "dictation.announce.inserted", defaultValue: "Inserted.")) }
    let words = left.isTerminal
      ? String(format: String(localized: "dictation.announce.typedInto", defaultValue: "Typed into %1$@"), left.title)
      : String(format: String(localized: "dictation.announce.insertedIn", defaultValue: "Inserted in %1$@"), left.title)
    Toast.shared.show(
      words, seconds: 6,
      action: left.link.map { link in
        (String(localized: "dictation.pill.open", defaultValue: "Open"), { NotificationCenter.default.post(name: .orcaOpenURL, object: link) })
      })
  }

  /// Keeps the recording when the computer could still write it out; otherwise what was heard so far goes in.
  private func fail(reason: String, message: String, setup: HostSession? = nil, retries: Bool = true) {
    closeMicrophone()
    stopRecogniser()
    remote?.cancel()
    remote = nil
    if retries, setup == nil, mayUseComputer, recordsAll, !recording.isEmpty, host != nil {
      phase = .kept(reason)
      announce(
        reason == String(localized: "dictation.failure.stopped", defaultValue: "Dictation stopped")
          ? String(localized: "dictation.announce.stoppedKeptGeneric", defaultValue: "Dictation stopped. Your recording is kept.")
          : String(
            format: String(localized: "dictation.announce.stoppedKept", defaultValue: "Dictation stopped. %1$@. Your recording is kept."), reason))
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      return
    }
    let heard = words
    let listener = listener
    reset()
    if !heard.isEmpty { listener?.onText(heard) }
    if let setup { listener?.onSetup(setup) } else { listener?.onProblem(message) }
  }

  private func problem(_ message: String) {
    let listener = listener
    reset()
    listener?.onProblem(message)
  }

  private func discard(keepingWords: Bool) {
    let heard = words
    let listener = listener
    reset()
    if keepingWords, !heard.isEmpty { listener?.onText(heard) }
  }

  private func announce(_ text: String) { Announcer.say(text) }

  private var listeningWords: String {
    if place == .phone { return String(localized: "dictation.announce.listeningOnPhone", defaultValue: "Listening. Transcribing on this phone.") }
    return String(
      format: String(localized: "dictation.announce.listeningOn", defaultValue: "Listening. Transcribing on %1$@."), host?.name ?? "")
  }

  /// Finishing is said only when it is slow.
  private func announceSlowFinish(_ run: Int) {
    Task {
      try? await Task.sleep(for: .seconds(1))
      guard run == self.run, phase == .finishing else { return }
      announce(String(localized: "dictation.announce.finishing", defaultValue: "Finishing."))
    }
  }

  private func reset() {
    run += 1
    closeMicrophone()
    stopRecogniser()
    remote?.cancel()
    remote = nil
    listening = nil
    recording = Data()
    recordsAll = true
    meter = DictationMeter()
    words = ""
    startedAt = nil
    silence = 60
    justMoved = false
    stopsWhenOpen = false
    isAway = false
    phase = .idle
    listener = nil
    host = nil
    home = nil
  }

  /// A refusal in words (mobile-dictation-setup.ts).
  private static func message(_ failure: DictationFailure) -> String {
    switch failure {
    case .connectionSlow:
      return String(
        localized: "dictation.setup.connectionTooSlow",
        defaultValue: "Connection is too slow for voice dictation. Try again when the connection improves.")
    case .refused(let code): return DictationCopy.message(code)
    case .needsSetup: return DictationCopy.message("voice_dictation_unavailable")
    case .connectionLost:
      return DictationCopy.sessionLost
    }
  }
}

/// The microphone, on the audio thread: 16 kHz mono PCM16.
private final class DictationTap: @unchecked Sendable {
  struct Piece: Sendable {
    let audio: Data
    let samples: [Float]
  }

  let heard: AsyncStream<Piece>
  private let out: AsyncStream<Piece>.Continuation
  private var converter: AVAudioConverter?

  init() {
    (heard, out) = AsyncStream<Piece>.makeStream()
  }

  func close() { out.finish() }

  func install(on node: AVAudioInputNode) -> Bool {
    let format = node.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0,
      let target = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: Double(HostDictation.sampleRate), channels: 1, interleaved: true),
      let converter = AVAudioConverter(from: format, to: target)
    else { return false }
    self.converter = converter
    node.removeTap(onBus: 0)
    node.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 20), format: format) { @Sendable [self] buffer, _ in
      hear(buffer)
    }
    return true
  }

  private func hear(_ buffer: AVAudioPCMBuffer) {
    guard let converter else { return }
    let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
    guard
      let output = AVAudioPCMBuffer(
        pcmFormat: converter.outputFormat, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32)
    else { return }
    guard converter.feed(buffer, into: output) else { return }
    guard let samples = output.int16ChannelData?[0] else { return }
    let count = Int(output.frameLength)
    out.yield(
      Piece(
        audio: Data(bytes: samples, count: count * 2),
        samples: UnsafeBufferPointer(start: samples, count: count).map { Float($0) / 32768 }))
  }
}

/// What the desktop's dictation refusals mean (mobile-dictation-setup.ts).
enum DictationCopy {
  static var sessionLost: String {
    String(localized: "dictation.setup.sessionLost", defaultValue: "Dictation lost its connection to the computer. Try again.")
  }

  static func needsSetup(_ code: String) -> Bool {
    code == "voice_dictation_disabled" || code == "voice_model_not_selected" || code.hasPrefix("voice_model_not_ready:")
  }

  static func message(_ code: String) -> String {
    if needsSetup(code) {
      return String(
        localized: "components.dictationSetupSheet.description",
        defaultValue: "Download or pick a model and enable dictation on the paired computer — all from here.")
    }
    if code.hasPrefix("speech_unavailable") {
      return String(localized: "dictation.setup.serverUpdateRequired", defaultValue: "Update Orca on this server to use voice dictation.")
    }
    switch code {
    case "voice_model_in_use":
      return String(localized: "dictation.setup.modelInUse", defaultValue: "This speech model is busy. Wait a moment and try again.")
    case "voice_model_not_downloadable":
      return String(localized: "dictation.setup.modelNotDownloadable", defaultValue: "This speech model cannot be downloaded.")
    case "voice_model_unknown":
      return String(localized: "dictation.setup.modelUnknown", defaultValue: "This speech model is no longer available.")
    case "voice_model_not_deletable":
      return String(localized: "dictation.setup.modelNotDeletable", defaultValue: "This speech model cannot be deleted.")
    case "voice_model_delete_failed":
      return String(localized: "dictation.setup.deleteFailed", defaultValue: "Failed to delete model")
    case "voice_dictation_unavailable":
      return String(localized: "dictation.setup.dictationUnavailable", defaultValue: "Voice dictation is unavailable right now.")
    case "dictation_already_active":
      return String(
        localized: "dictation.setup.alreadyActive",
        defaultValue:
          "Dictation is already in use on the computer or another phone. Update Orca on the computer to dictate from several devices at once.")
    case "dictation_session_limit":
      return String(
        localized: "dictation.setup.sessionLimit",
        defaultValue: "Too many devices are dictating on this computer. Try again when one finishes.")
    case "dictation_model_busy":
      return String(
        localized: "dictation.setup.modelBusy",
        defaultValue: "Another device is dictating with a different speech model. Try again when it finishes.")
    case "dictation_cloud_blocked_by_team":
      return String(
        localized: "orcaios.dictation.cloudBlocked",
        defaultValue: "Cloud speech models are turned off by your team. Choose a model that runs on the computer in Settings > Voice.")
    case "dictation_requires_mobile_client":
      return String(localized: "dictation.setup.repairRequired", defaultValue: "Re-pair this phone with the computer to use dictation.")
    case "dictation_owner_mismatch", "dictation_stream_not_started", "dictation_stream_closing":
      return sessionLost
    default:
      return code
    }
  }
}
