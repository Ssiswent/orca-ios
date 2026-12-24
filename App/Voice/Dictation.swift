import AVFoundation
import OrcaCore
import Speech
import UIKit

/// Dictation: tap to listen, the words arrive as they are recognised, tap again to stop. Heard by this phone or by the
/// computer, as Settings › Voice › Transcribe on says.
@MainActor
final class Dictation {
  static let shared = Dictation()

  struct Failure {
    var message: String
    /// The computer's dictation is off or has no model; its Voice settings fix that.
    var needsSetup = false
  }

  private enum Engine {
    case phone(any PhoneRecognizer)
    case computer(HostDictation)
  }

  /// One tap-to-tap dictation; anything arriving for an older one is dropped.
  private final class Run {
    let api: HostAPI?
    let worktreeId: String?
    private let onText: (String) -> Void
    let onListening: () -> Void
    let onEnd: (Failure?) -> Void
    private(set) var hasText = false
    var engine: Engine?
    /// What the phone heard, for the computer to hear again if the phone's recognizer gives up.
    var recording = Data()
    var keepsRecording = false
    var lastSpeech = Date()
    var silenceLimit: Double? = 60
    var stopping = false
    var audio: Task<Void, Never>?

    init(
      api: HostAPI?, worktreeId: String?, onListening: @escaping () -> Void, onText: @escaping (String) -> Void,
      onEnd: @escaping (Failure?) -> Void
    ) {
      self.api = api
      self.onListening = onListening
      self.worktreeId = worktreeId
      self.onText = onText
      self.onEnd = onEnd
    }

    func show(_ text: String) {
      hasText = hasText || !text.isEmpty
      onText(text)
    }
  }

  private static let maxRecordingBytes = 16_000 * 2 * 600
  private let microphone = Microphone()
  private var run: Run?
  /// The computer refuses a phone's next dictation while its last is still closing.
  private var closing: Task<Void, Never>?

  /// Listening, or about to.
  var isListening: Bool { run.map { !$0.stopping } ?? false }
  /// Stopped, with the last words still being read.
  var isFinishing: Bool { run?.stopping ?? false }

  private init() {
    let center = NotificationCenter.default
    center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
      let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
      guard began else { return }
      MainActor.assumeIsolated { self?.interrupted() }
    }
    center.addObserver(forName: .AVAudioEngineConfigurationChange, object: microphone.engine, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        // Headphones came or went: the input has a new format, so listen on it afresh.
        guard let self, let run = self.run, !run.stopping, run.audio != nil else { return }
        if (try? self.microphone.restart()) == nil { self.interrupted() }
      }
    }
  }

  // MARK: Start

  /// Starts listening; `onListening` comes when the microphone is open. `onText` receives the whole transcript each time it changes; `onEnd` comes once, after the last text.
  func start(
    api: HostAPI?, worktreeId: String?, onListening: @escaping () -> Void = {}, onText: @escaping (String) -> Void,
    onEnd: @escaping (Failure?) -> Void
  ) {
    cancel()
    let run = Run(api: api, worktreeId: worktreeId, onListening: onListening, onText: onText, onEnd: onEnd)
    self.run = run
    Task {
      do {
        try await begin(run)
      } catch {
        end(run, failure: Self.failure(error))
      }
    }
  }

  private func begin(_ run: Run) async throws {
    guard await AVAudioApplication.requestRecordPermission() else { throw Refused(Self.denied) }
    guard run === self.run else { return }
    let setup = Task { () -> DictationSetup? in
      guard let api = run.api, await api.connection.state == .connected else { return nil }
      return try? await api.dictationSetup(worktreeId: run.worktreeId)
    }
    let preference = PhoneSettings.dictationEngine
    if preference != .computer {
      // Names the desktop knows how to spell are worth a moment's wait, not a stalled start.
      let spellings = await Self.within(.milliseconds(600)) { await setup.value }??.dictationTerms ?? []
      let recognizer: (any PhoneRecognizer)?
      do {
        recognizer = try await phoneRecognizer(spellings: spellings)
      } catch {
        // Automatic has the computer to turn to.
        if preference == .phone { throw error }
        recognizer = nil
      }
      guard run === self.run else {
        recognizer?.cancel()
        return
      }
      if let recognizer {
        run.engine = .phone(recognizer)
        run.keepsRecording = preference == .automatic && run.api != nil
        listen(to: recognizer, run)
      } else if preference == .phone {
        throw Refused(
          String(
            localized: "hooks.useMobileDictation.phoneUnavailable",
            defaultValue: "Dictation on this phone isn’t ready. Download it in Voice settings, or choose Automatic."))
      }
    }
    let host: HostDictation?
    if run.engine == nil {
      guard let api = run.api else {
        throw Refused(String(localized: "orcaios.dictation.unavailable", defaultValue: "Dictation isn't available right now."))
      }
      host = HostDictation(connection: api.connection)
      run.engine = .computer(host!)
    } else {
      host = nil
    }
    // The microphone opens before the computer answers, so the first words are not lost.
    let audio = try microphone.start()
    run.lastSpeech = Date()
    run.audio = Task { [weak self] in
      for await pcm in audio { await self?.heard(pcm, run) }
    }
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    run.onListening()
    watchSilence(run, setup)
    if let host { try await open(host, run) }
  }

  private func phoneRecognizer(spellings: [String]) async throws -> (any PhoneRecognizer)? {
    guard await PhoneSpeech.status() == .ready else { return nil }
    let allowed = await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
    }
    guard allowed else { throw Refused(Self.denied) }
    return try await PhoneSpeech.recognizer(spellings: spellings)
  }

  private func listen(to recognizer: any PhoneRecognizer, _ run: Run) {
    recognizer.onText = { [weak self] text in
      if self?.run === run { run.show(text) }
    }
    recognizer.onFailure = { [weak self] in
      guard let self, self.run === run, !run.stopping else { return }
      Task { await self.fallBack(run, finishing: false) }
    }
  }

  private func open(_ host: HostDictation, _ run: Run) async throws {
    Task { [weak self] in
      for await event in host.events {
        guard let self, self.run === run else { return }
        switch event {
        case .text(let text):
          run.show(text)
        case .audioLimit:
          Toast.shared.show(
            String(localized: "session.useNativeChatDictation.stoppedAtCloudLimit", defaultValue: "Dictation stopped at the 10-minute cloud limit."),
            kind: .info)
          self.stop()
        case .failed(let error, let message):
          self.end(run, failure: message.map(Self.refusal) ?? Self.failure(error ?? .connectionLost))
        }
      }
    }
    await closing?.value
    try await host.start(worktreeId: run.worktreeId)
  }

  private func heard(_ pcm: Data, _ run: Run) async {
    guard self.run === run else { return }
    if DictationAudio.isSpeech(pcm) { run.lastSpeech = Date() }
    if run.keepsRecording {
      run.recording.append(pcm)
      if run.recording.count > Self.maxRecordingBytes {
        run.keepsRecording = false
        run.recording = Data()
      }
    }
    switch run.engine {
    case .phone(let recognizer): recognizer.hear(pcm)
    case .computer(let host): await host.hear(pcm)
    case nil: break
    }
  }

  /// A forgotten microphone stops by itself after the computer's Voice setting, a minute by default.
  private func watchSilence(_ run: Run, _ setup: Task<DictationSetup?, Never>) {
    Task { [weak self] in
      if let setup = await setup.value { run.silenceLimit = setup.stopAfterSilenceSeconds }
      while let limit = run.silenceLimit {
        let left = run.lastSpeech.addingTimeInterval(limit).timeIntervalSinceNow
        if left <= 0 { break }
        try? await Task.sleep(for: .seconds(left))
        guard self?.run === run, !run.stopping else { return }
      }
      guard let self, let limit = run.silenceLimit, self.run === run, !run.stopping else { return }
      Toast.shared.show(
        String(
          format: String(
            localized: "session.useNativeChatDictation.stoppedAfterSilenceSeconds", defaultValue: "Stopped after %1$@ seconds of silence"),
          "\(Int(limit))"),
        kind: .info)
      self.stop()
    }
  }

  // MARK: Stop

  /// Stops listening; the rest of the words follow, then `onEnd`.
  func stop() {
    guard let run, !run.stopping else { return }
    run.stopping = true
    Task { await finish(run) }
  }

  /// Drops the dictation without waiting for its last words.
  func cancel() {
    guard let run else { return }
    end(run, failure: nil)
  }

  private func interrupted() {
    guard let run, !run.stopping else { return }
    Toast.shared.show(
      String(
        localized: "hooks.useMobileDictation.microphoneInterrupted",
        defaultValue: "Voice dictation stopped because the microphone was interrupted. Try again."), kind: .error)
    stop()
  }

  private func finish(_ run: Run) async {
    microphone.stop()
    // Everything heard goes to the engine before it is told to finish.
    await run.audio?.value
    guard self.run === run else { return }
    do {
      let text: String
      switch run.engine {
      case .phone(let recognizer):
        do {
          text = try await recognizer.finish()
        } catch {
          await fallBack(run, finishing: true)
          return
        }
      case .computer(let host):
        text = try await host.finish()
      case nil:
        end(run, failure: nil)
        return
      }
      guard self.run === run else { return }
      if !text.isEmpty { run.show(text) }
      end(
        run,
        failure: !run.hasText
          ? Failure(message: String(localized: "hooks.useMobileDictation.noSpeech", defaultValue: "No speech detected.")) : nil)
    } catch {
      end(run, failure: Self.failure(error))
    }
  }

  /// The phone's recognizer gave up: with Automatic the computer hears the same recording and carries on.
  private func fallBack(_ run: Run, finishing: Bool) async {
    guard self.run === run, case .phone(let recognizer) = run.engine else { return }
    recognizer.cancel()
    guard run.keepsRecording, !run.recording.isEmpty, let api = run.api, await api.connection.state == .connected else {
      end(
        run,
        failure: Failure(
          message: String(
            localized: "hooks.useMobileDictation.phoneFailed", defaultValue: "Dictation on this phone stopped working. Try again.")))
      return
    }
    let host = HostDictation(connection: api.connection)
    let recording = run.recording
    run.keepsRecording = false
    run.recording = Data()
    run.engine = .computer(host)
    // Hearing it first keeps it ahead of whatever the microphone brings next.
    await host.hear(recording)
    do {
      try await open(host, run)
      if finishing { await finish(run) }
    } catch {
      end(run, failure: Self.failure(error))
    }
  }

  private func end(_ run: Run, failure: Failure?) {
    guard self.run === run else { return }
    self.run = nil
    microphone.stop()
    switch run.engine {
    case .phone(let recognizer): recognizer.cancel()
    case .computer(let host): closing = Task { await host.cancel() }
    case nil: break
    }
    PiPCenter.shared.reclaimAudio()
    run.onEnd(failure)
  }

  // MARK: Messages

  private struct Refused: Error {
    let message: String
    init(_ message: String) { self.message = message }
  }

  private static var denied: String {
    String(localized: "orcaios.dictation.denied", defaultValue: "Allow Microphone and Speech Recognition for Orca in Settings.")
  }

  private static func failure(_ error: Error) -> Failure? {
    switch error {
    case is CancellationError:
      return nil
    case let error as Refused:
      return Failure(message: error.message)
    case HostDictationError.connectionTooSlow:
      return Failure(
        message: String(
          localized: "dictation.setup.connectionTooSlow",
          defaultValue: "Connection is too slow for voice dictation. Try again when the connection improves."))
    case is HostDictationError, is ConnectionError:
      return Failure(message: DictationCopy.sessionLost)
    case let error as RPCError:
      return refusal(error.message)
    default:
      return Failure(
        message: String(localized: "hooks.useMobileDictation.microphoneInitFailed", defaultValue: "Failed to initialize microphone"))
    }
  }

  private static func refusal(_ code: String) -> Failure {
    Failure(message: DictationCopy.message(code), needsSetup: DictationCopy.needsSetup(code))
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
}

extension UIView {
  /// Offers the computer's Voice settings, where its dictation is turned on and gets a model.
  func offerDictationSetup(_ message: String, on api: HostAPI?) {
    var responder: UIResponder? = self
    while let next = responder, !(next is UIViewController) { responder = next.next }
    guard let controller = responder as? UIViewController else { return }
    let alert = UIAlertController(
      title: String(localized: "components.dictationSetupSheet.title", defaultValue: "Set up voice dictation"), message: message,
      preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    alert.addAction(
      UIAlertAction(title: String(localized: "settings.voiceSettingsScreen.title", defaultValue: "Voice"), style: .default) { [weak controller] _ in
        let model = AppModel.shared
        let hostId = model.orderedHosts.first { model.session(for: $0.id)?.api.connection === api?.connection }?.id
        let page = VoiceSettingsViewController(hostId: hostId)
        page.navigationItem.leftBarButtonItem = UIBarButtonItem(
          systemItem: .close, primaryAction: UIAction { [weak page] _ in page?.dismiss(animated: true) })
        controller?.present(UINavigationController(rootViewController: page), animated: true)
      })
    controller.present(alert, animated: true)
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

/// The microphone as 16 kHz, 16-bit, mono chunks.
@MainActor
private final class Microphone {
  let engine = AVAudioEngine()
  private var output: AsyncStream<Data>.Continuation?
  private static let format = AVAudioFormat(
    commonFormat: .pcmFormatInt16, sampleRate: Double(DictationAudio.sampleRate), channels: 1, interleaved: true)!

  func start() throws -> AsyncStream<Data> {
    stop()
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.record, mode: .measurement, options: .duckOthers)
    try session.setActive(true, options: .notifyOthersOnDeactivation)
    let (stream, output) = AsyncStream<Data>.makeStream()
    self.output = output
    do {
      try restart()
    } catch {
      stop()
      throw error
    }
    return stream
  }

  func restart() throws {
    guard let output else { return }
    engine.stop()
    let input = engine.inputNode
    input.removeTap(onBus: 0)
    let source = input.outputFormat(forBus: 0)
    guard source.sampleRate > 0, source.channelCount > 0, let converter = AVAudioConverter(from: source, to: Self.format) else {
      throw CocoaError(.featureUnsupported)
    }
    let format = Self.format
    input.installTap(onBus: 0, bufferSize: 4096, format: source) { @Sendable buffer, _ in
      let capacity = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / source.sampleRate) + 32
      guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity),
        converter.feed(buffer, into: converted), let samples = converted.int16ChannelData
      else { return }
      output.yield(Data(bytes: samples[0], count: Int(converted.frameLength) * 2))
    }
    engine.prepare()
    try engine.start()
  }

  func stop() {
    guard let output else { return }
    self.output = nil
    engine.stop()
    engine.inputNode.removeTap(onBus: 0)
    output.finish()
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }
}
