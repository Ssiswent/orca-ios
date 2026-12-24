import Foundation

/// How loud speech is, from 16 kHz PCM16, over the room's own noise (dictation-audio-meter.ts).
public struct DictationMeter: Sendable, Equatable {
  public private(set) var level = 0.0
  public private(set) var isSpeaking = false
  private var noise = 0.004

  public init() {}

  /// `samples` in -1...1, about 50 ms of them.
  public mutating func hear(_ samples: [Float]) {
    guard !samples.isEmpty else { return }
    var sum = 0.0, peak = 0.0
    for sample in samples {
      sum += Double(sample * sample)
      peak = max(peak, Double(abs(sample)))
    }
    let rms = (sum / Double(samples.count)).squareRoot()
    noise = max(0.004, noise * 0.96 + min(rms, noise * 2) * 0.04)
    let raw = min(max((rms - noise) / 0.16, 0), 1)
    level += (raw - level) * (raw > level ? 0.58 : 0.2)
    isSpeaking = level >= 0.1 || peak >= 0.18
  }
}

/// The words a recogniser has given: some start over after a pause, and what came before still counts.
public struct DictationTranscript: Sendable, Equatable {
  private var settled = ""
  private var current = ""

  public init() {}

  public var text: String { DictationText.join(settled, current) }

  public mutating func hear(_ text: String) {
    // This one went on rather than starting over.
    if !settled.isEmpty, text.hasPrefix(settled) { settled = "" }
    current = text
  }

  /// The recogniser is done with what it said; the next words follow it.
  public mutating func settle() {
    settled = text
    current = ""
  }
}

public enum DictationText {
  /// `text` put where `range` (UTF-16) of `draft` is, with the spaces it needs, and where the caret lands.
  public static func insert(_ text: String, into draft: String, at range: NSRange) -> (text: String, caret: Int) {
    let whole = draft as NSString
    let start = min(max(range.location, 0), whole.length)
    let end = min(start + max(range.length, 0), whole.length)
    let head = join(whole.substring(to: start), text)
    return (join(head, whole.substring(from: end)), (head as NSString).length)
  }

  /// Chinese and Japanese don't space words, and punctuation binds to its neighbour.
  static func join(_ before: String, _ after: String) -> String {
    guard let last = before.last, let next = after.first, !last.isWhitespace, !next.isWhitespace else { return before + after }
    let bound = isUnspaced(last) || isUnspaced(next) || ",.;:!?%。，、！？；：）)]}”’»".contains(next) || "([{（《「『“‘«„".contains(last)
    return before + (bound ? "" : " ") + after
  }

  private static func isUnspaced(_ character: Character) -> Bool {
    guard let scalar = character.unicodeScalars.first?.value else { return false }
    switch scalar {
    case 0x2E80...0x2FDF, 0x3000...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFF9F, 0xFFE0...0xFFEF,
      0x20000...0x3FFFF:
      return true
    default: return false
    }
  }
}
