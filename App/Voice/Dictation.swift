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

  private(set) var phase = Phase.idle { didSet { if phase != oldValue { listener?.onChange() } } }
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
  private var recognizer: SFSpeechRecognizer?
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var task: SFSpeechRecognitionTask?
  private var transcript = DictationTranscript()
  private var phoneDone = false
  private var phoneRestarted = Date.distantPast

  private init() {
    NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
      guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue else { return }
      MainActor.assumeIsolated {
        let dictation = Dictation.shared
        guard dictation.phase == .recording else { return }
        dictation.fail(
          reason: String(localized: "dictation.failure.stopped", defaultValue: "Dictation stopped"),
          message: String(
            localized: "hooks.useMobileDictation.microphoneInterrupted",
            defaultValue: "Voice dictation stopped because the microphone was interrupted. Try again."))
      }
    }
  }

  // MARK: Start

  /// `held`: it lasts as long as a finger does, so silence never ends it.
  func start(_ listener: Listener, host: HostSession?, worktreeId: String?, held: Bool) {
    discard(keepingWords: true)
    run += 1
    self.listener = listener
    self.host = host
    self.worktreeId = worktreeId
    self.held = held
    phase = .starting
    let run = run
    Task { await open(run) }
  }

  private func open(_ run: Int) async {
    let preference = PhoneSettings.dictationEngine
    let onPhone = preference == .computer ? false : await phoneIsReady()
    guard run == self.run else { return }
    if !onPhone {
      if preference == .phone {
        problem(String(localized: "orcaios.dictation.unavailable", defaultValue: "Dictation isn't available right now."))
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
    if onPhone { recognise() } else { startRemote() }
    readSilence(run)
    if stopsWhenOpen { finish() }
  }

  /// Speech heard on this phone stays on it, so only a language it can write out by itself counts.
  private func phoneIsReady() async -> Bool {
    let allowed = await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
    }
    guard allowed else { return false }
    recognizer = SFSpeechRecognizer(locale: .current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    return recognizer?.isAvailable == true && recognizer?.supportsOnDeviceRecognition == true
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

  private func readSilence(_ run: Int) {
    guard let host, host.connectionState == .connected else { return }
    Task {
      guard let setup = try? await host.api.dictationSetup(), run == self.run else { return }
      silence = setup.stopAfterSilenceSeconds
    }
  }

  private func hear(_ piece: DictationTap.Piece) {
    if recording.count + piece.audio.count <= Self.recordingLimit {
      recording.append(piece.audio)
    } else {
      recordsAll = false
    }
    if place == .computer { remote?.append(piece.audio) }
    guard phase == .recording else { return }
    meter.hear(piece.samples)
    listener?.onLevel(meter.level)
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
    guard let recognizer else { return phoneStopped() }
    let run = run
    let request = SFSpeechAudioBufferRecognitionRequest()
    request.shouldReportPartialResults = true
    request.addsPunctuation = true
    request.requiresOnDeviceRecognition = true
    self.request = request
    phoneRestarted = Date()
    tap?.feed(request)
    task = recognizer.recognitionTask(with: request) { [weak self] result, error in
      let text = result?.bestTranscription.formattedString
      // An utterance ended; what follows may start over from nothing.
      let paused = result?.speechRecognitionMetadata != nil
      let final = result?.isFinal == true
      let failed = error != nil
      Task { @MainActor in
        guard let self, run == self.run, self.request === request, self.place == .phone else { return }
        if let text, !text.isEmpty {
          self.transcript.hear(text)
          self.show(self.transcript.text)
        }
        if paused || final || failed { self.transcript.settle() }
        guard final || failed else { return }
        self.request = nil
        self.task = nil
        if self.phase == .finishing {
          self.phoneDone = true
        } else if self.phase == .recording {
          // It ends by itself after a long pause; one that ends at once isn't working.
          if Date().timeIntervalSince(self.phoneRestarted) > 1 { self.recognise() } else { self.phoneStopped() }
        }
      }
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
    let run = run
    Task {
      try? await Task.sleep(for: .seconds(3))
      guard run == self.run else { return }
      justMoved = false
      listener?.onChange()
    }
  }

  private func stopRecogniser() {
    tap?.feed(nil)
    task?.cancel()
    task = nil
    request = nil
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
    Task {
      await heard?.value
      guard run == self.run else { return }
      if place == .phone {
        if request == nil { phoneDone = true }
        request?.endAudio()
        for _ in 0..<40 where !phoneDone {
          try? await Task.sleep(for: .milliseconds(100))
          guard run == self.run else { return }
        }
        settle(transcript.text)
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
    Task { await finishRemote(run) }
  }

  /// Ends it with nothing written.
  func cancel() {
    guard phase != .idle else { return }
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    discard(keepingWords: false)
  }

  private func settle(_ text: String) {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else {
      problem(String(localized: "hooks.useMobileDictation.noSpeech", defaultValue: "No speech detected."))
      return
    }
    let listener = listener
    reset()
    listener?.onText(text)
  }

  /// Keeps the recording when the computer could still write it out; otherwise what was heard so far goes in.
  private func fail(reason: String, message: String, setup: HostSession? = nil, retries: Bool = true) {
    closeMicrophone()
    stopRecogniser()
    remote?.cancel()
    remote = nil
    if retries, setup == nil, mayUseComputer, recordsAll, !recording.isEmpty, host != nil {
      phase = .kept(reason)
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

  private func reset() {
    run += 1
    closeMicrophone()
    stopRecogniser()
    remote?.cancel()
    remote = nil
    listening = nil
    recording = Data()
    recordsAll = true
    transcript = DictationTranscript()
    meter = DictationMeter()
    words = ""
    startedAt = nil
    silence = 60
    justMoved = false
    phoneDone = false
    stopsWhenOpen = false
    phase = .idle
    listener = nil
    host = nil
  }

  /// A refusal in words (mobile-dictation-setup.ts).
  private static func message(_ failure: DictationFailure) -> String {
    switch failure {
    case .connectionSlow:
      return String(
        localized: "dictation.setup.connectionTooSlow",
        defaultValue: "Connection is too slow for voice dictation. Try again when the connection improves.")
    case .refused("dictation_already_active"):
      return String(
        localized: "dictation.setup.alreadyActive",
        defaultValue: "Dictation is already in use on the computer or another phone. Update Orca on the computer to dictate from several devices at once.")
    case .refused("dictation_session_limit"):
      return String(
        localized: "dictation.setup.sessionLimit",
        defaultValue: "Too many devices are dictating on this computer. Try again when one finishes.")
    case .refused("dictation_model_busy"):
      return String(
        localized: "dictation.setup.modelBusy",
        defaultValue: "Another device is dictating with a different speech model. Try again when it finishes.")
    case .refused("dictation_requires_mobile_client"):
      return String(localized: "dictation.setup.repairRequired", defaultValue: "Re-pair this phone with the computer to use dictation.")
    case .refused(let message) where message.hasPrefix("speech_unavailable"):
      return String(localized: "dictation.setup.serverUpdateRequired", defaultValue: "Update Orca on this server to use voice dictation.")
    case .refused(let message) where message.contains(" "):
      return message
    case .refused, .needsSetup:
      return String(localized: "dictation.setup.dictationUnavailable", defaultValue: "Voice dictation is unavailable right now.")
    case .connectionLost:
      return String(localized: "dictation.setup.sessionLost", defaultValue: "Dictation lost its connection to the computer. Try again.")
    }
  }
}

/// The microphone, on the audio thread: 16 kHz mono PCM16 for the computer, the raw buffers for the phone's recogniser.
private final class DictationTap: @unchecked Sendable {
  struct Piece: Sendable {
    let audio: Data
    let samples: [Float]
  }

  let heard: AsyncStream<Piece>
  private let out: AsyncStream<Piece>.Continuation
  private let lock = NSLock()
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var converter: AVAudioConverter?

  init() {
    (heard, out) = AsyncStream<Piece>.makeStream()
  }

  func feed(_ request: SFSpeechAudioBufferRecognitionRequest?) {
    lock.withLock { self.request = request }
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
    lock.withLock { request?.append(buffer) }
    guard let converter else { return }
    let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
    guard
      let output = AVAudioPCMBuffer(
        pcmFormat: converter.outputFormat, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32)
    else { return }
    nonisolated(unsafe) let input = buffer
    nonisolated(unsafe) var given = false
    converter.convert(to: output, error: nil) { _, status in
      status.pointee = given ? .noDataNow : .haveData
      defer { given = true }
      return given ? nil : input
    }
    guard output.frameLength > 0, let samples = output.int16ChannelData?[0] else { return }
    let count = Int(output.frameLength)
    out.yield(
      Piece(
        audio: Data(bytes: samples, count: count * 2),
        samples: UnsafeBufferPointer(start: samples, count: count).map { Float($0) / 32768 }))
  }
}
