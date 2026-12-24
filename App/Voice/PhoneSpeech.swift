import AVFoundation
import OrcaCore
import Speech

/// Whether this phone can transcribe by itself, and the language download that makes it able to.
enum PhoneSpeech {
  enum Status: Equatable {
    case checking
    case ready
    case needsDownload
    case downloading(Double)
    case unsupported
  }

  /// The phone's first language, the one people dictate in.
  static var locale: Locale { Locale.preferredLanguages.first.map(Locale.init(identifier:)) ?? .current }

  /// About how much English takes; the system reports no size for any language beforehand.
  static var downloadMegabytes: Int? { locale.language.languageCode == .english ? 450 : nil }

  static func status() async -> Status {
    if let transcriber = await transcriber() {
      switch await AssetInventory.status(forModules: [transcriber]) {
      case .installed: return .ready
      case .downloading: return systemRecognizer == nil ? .checking : .ready
      case .supported: return systemRecognizer == nil ? .needsDownload : .ready
      default: break
      }
    }
    return systemRecognizer == nil ? .unsupported : .ready
  }

  static func download(progress: @escaping @MainActor (Double) -> Void) async throws {
    guard let transcriber = await transcriber(),
      let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber])
    else { return }
    let watch = request.progress.observe(\.fractionCompleted) { value, _ in
      let fraction = min(1, max(0, value.fractionCompleted))
      Task { @MainActor in progress(fraction) }
    }
    defer { watch.invalidate() }
    try await request.downloadAndInstall()
  }

  /// The recognizer to listen with, or nil when none is ready.
  @MainActor
  static func recognizer(spellings: [String]) async throws -> (any PhoneRecognizer)? {
    if let transcriber = await transcriber(), await AssetInventory.status(forModules: [transcriber]) == .installed {
      return try await AnalyzerRecognizer(transcriber: transcriber, spellings: spellings)
    }
    guard let recognizer = systemRecognizer else { return nil }
    return SystemRecognizer(recognizer: recognizer, spellings: spellings)
  }

  private static func transcriber() async -> SpeechTranscriber? {
    guard SpeechTranscriber.isAvailable, let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
      return nil
    }
    return SpeechTranscriber(
      locale: supported, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
  }

  private static var systemRecognizer: SFSpeechRecognizer? {
    guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else { return nil }
    return recognizer
  }
}

/// A recognizer that runs on this phone. Audio is 16 kHz, 16-bit, mono.
@MainActor
protocol PhoneRecognizer: AnyObject {
  /// The whole transcript so far, each time it changes.
  var onText: ((String) -> Void)? { get set }
  /// It stopped by itself and hears nothing more.
  var onFailure: (() -> Void)? { get set }
  func hear(_ pcm: Data)
  /// Reads the tail and returns the whole text.
  func finish() async throws -> String
  func cancel()
}

struct PhoneSpeechFailed: Error {}

private let pcmFormat = AVAudioFormat(
  commonFormat: .pcmFormatInt16, sampleRate: Double(DictationAudio.sampleRate), channels: 1, interleaved: true)!

private func buffer(_ pcm: Data) -> AVAudioPCMBuffer? {
  let frames = AVAudioFrameCount(pcm.count / 2)
  guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: frames), let channel = buffer.int16ChannelData else {
    return nil
  }
  buffer.frameLength = frames
  pcm.withUnsafeBytes { UnsafeMutableRawPointer(channel[0]).copyMemory(from: $0.baseAddress!, byteCount: Int(frames) * 2) }
  return buffer
}

/// `SpeechAnalyzer`, once the language is on the phone.
@MainActor
private final class AnalyzerRecognizer: PhoneRecognizer {
  var onText: ((String) -> Void)?
  var onFailure: (() -> Void)?

  private let analyzer: SpeechAnalyzer
  private let input: AsyncStream<AnalyzerInput>.Continuation
  private let converter: AVAudioConverter?
  private var results: Task<Void, Error>?
  private var committed = ""
  private var tentative = ""
  private var stopped = false

  init(transcriber: SpeechTranscriber, spellings: [String]) async throws {
    analyzer = SpeechAnalyzer(modules: [transcriber])
    let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber], considering: pcmFormat)
    converter = format.flatMap { $0 == pcmFormat ? nil : AVAudioConverter(from: pcmFormat, to: $0) }
    let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
    self.input = input
    if !spellings.isEmpty {
      let context = AnalysisContext()
      context.contextualStrings[.general] = Array(spellings.prefix(100))
      try? await analyzer.setContext(context)
    }
    try await analyzer.start(inputSequence: stream)
    results = Task { [weak self] in
      do {
        for try await result in transcriber.results {
          self?.take(String(result.text.characters), final: result.isFinal)
        }
      } catch {
        self?.failed()
        throw error
      }
    }
  }

  private func take(_ text: String, final: Bool) {
    if final {
      committed += text
      tentative = ""
    } else {
      tentative = text
    }
    if !stopped { onText?((committed + tentative).trimmingCharacters(in: .whitespacesAndNewlines)) }
  }

  private func failed() {
    guard !stopped else { return }
    stopped = true
    onFailure?()
  }

  func hear(_ pcm: Data) {
    guard !stopped, let buffer = buffer(pcm) else { return }
    guard let converter else {
      input.yield(AnalyzerInput(buffer: buffer))
      return
    }
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * converter.outputFormat.sampleRate / pcmFormat.sampleRate) + 32
    guard let converted = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else { return }
    if converter.feed(buffer, into: converted) { input.yield(AnalyzerInput(buffer: converted)) }
  }

  func finish() async throws -> String {
    guard !stopped else { throw PhoneSpeechFailed() }
    stopped = true
    input.finish()
    try await analyzer.finalizeAndFinishThroughEndOfInput()
    try await results?.value
    return (committed + tentative).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func cancel() {
    stopped = true
    input.finish()
    results?.cancel()
    Task { [analyzer] in await analyzer.cancelAndFinishNow() }
  }
}

/// `SFSpeechRecognizer` kept on the device, for a language the system already dictates in.
@MainActor
private final class SystemRecognizer: PhoneRecognizer {
  var onText: ((String) -> Void)?
  var onFailure: (() -> Void)?

  private let request = SFSpeechAudioBufferRecognitionRequest()
  private var task: SFSpeechRecognitionTask?
  /// Sentences the recognizer closed after a pause; it starts the next one from nothing.
  private var committed = ""
  private var current = ""
  private var stopped = false
  private var ended = false
  private var finishing: CheckedContinuation<String, Error>?

  init(recognizer: SFSpeechRecognizer, spellings: [String]) {
    request.shouldReportPartialResults = true
    request.addsPunctuation = true
    request.requiresOnDeviceRecognition = true
    request.contextualStrings = Array(spellings.prefix(100))
    task = recognizer.recognitionTask(with: request) { [weak self] result, error in
      let text = result?.bestTranscription.formattedString
      let closesSentence = result?.speechRecognitionMetadata != nil
      let final = result?.isFinal == true
      let failed = error != nil
      Task { @MainActor in self?.take(text, closesSentence: closesSentence, final: final, failed: failed) }
    }
  }

  private var text: String { (committed + current).trimmingCharacters(in: .whitespacesAndNewlines) }

  private func take(_ text: String?, closesSentence: Bool, final: Bool, failed: Bool) {
    guard !ended else { return }
    if let text, !text.isEmpty {
      // Some versions repeat what was already closed, whole or just its last sentence.
      let closed = committed.trimmingCharacters(in: .whitespacesAndNewlines)
      if !closed.isEmpty, text.hasPrefix(closed) { committed = "" }
      current = final && closed.hasSuffix(text) ? "" : text
    }
    if final || failed {
      ended = true
      if let finishing {
        self.finishing = nil
        // It also reports an error when the tail was silence; what it already heard stands.
        if failed, self.text.isEmpty { finishing.resume(throwing: PhoneSpeechFailed()) } else { finishing.resume(returning: self.text) }
      } else if !stopped {
        stopped = true
        onFailure?()
      }
      return
    }
    if !stopped { onText?(self.text) }
    if closesSentence, !current.isEmpty {
      committed += current + " "
      current = ""
    }
  }

  func hear(_ pcm: Data) {
    guard !stopped, let buffer = buffer(pcm) else { return }
    request.append(buffer)
  }

  func finish() async throws -> String {
    guard !stopped, !ended else { throw PhoneSpeechFailed() }
    stopped = true
    request.endAudio()
    let timeout = Task { [weak self] in
      try await Task.sleep(for: .seconds(10))
      self?.take(nil, closesSentence: false, final: true, failed: false)
    }
    defer { timeout.cancel() }
    return try await withCheckedThrowingContinuation { finishing = $0 }
  }

  func cancel() {
    stopped = true
    ended = true
    task?.cancel()
  }
}

extension AVAudioConverter {
  /// Converts one buffer, keeping the resampler's state for the next.
  func feed(_ buffer: AVAudioPCMBuffer, into output: AVAudioPCMBuffer) -> Bool {
    var given = false
    var error: NSError?
    let status = convert(to: output, error: &error) { _, state in
      if given {
        state.pointee = .noDataNow
        return nil
      }
      given = true
      state.pointee = .haveData
      return buffer
    }
    return status != .error && output.frameLength > 0
  }
}
