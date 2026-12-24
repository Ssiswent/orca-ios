import Foundation

/// One thing done to a page: text typed, a key pressed, or a command such as a tap.
public enum BrowserInputStep: Sendable {
  case text(String)
  case key(String)
  case run(@Sendable () async -> Void)
}

/// What the page must do to turn a field's old text into its new one: delete, then type
/// (use-mobile-browser-live-typing.ts).
public enum BrowserTyping {
  public static func steps(from previous: String, to next: String) -> [BrowserInputStep] {
    // Whole characters: an emoji whose skin tone changed is deleted and typed again, never split.
    let common = zip(previous, next).prefix { $0.unicodeScalars.elementsEqual($1.unicodeScalars) }.count
    let deleted = previous.dropFirst(common)
    let typed = String(next.dropFirst(common))
    let count = deleted.reduce(0) { $0 + backspaces(for: $1) }
    return Array(repeating: .key("Backspace"), count: count) + (typed.isEmpty ? [] : [.text(typed)])
  }

  /// Chromium's Backspace takes an emoji whole, and anything else one code point at a time.
  private static func backspaces(for character: Character) -> Int {
    let scalars = character.unicodeScalars
    let whole = scalars.contains {
      $0.properties.isEmojiPresentation || (0x1F1E6...0x1F1FF).contains($0.value) || ($0.properties.isEmoji && $0.value > 0xFF)
    }
    return whole ? 1 : scalars.count
  }
}

/// Typing and taps go to the page one at a time and in order: a tap on the next field must not land before the
/// text still being typed into this one (use-mobile-browser-page-input-queue.ts).
@MainActor
public final class BrowserInputQueue {
  private var steps: [BrowserInputStep] = []
  private var isPumping = false
  /// Sends text or a key; false when it didn't reach the page.
  private let send: (BrowserInputStep) async -> Bool
  /// Typing stopped matching the page, so what follows it was dropped.
  public var onTypingLost: (() -> Void)?
  /// A tap or navigation went in, after which the page's focus may be elsewhere.
  public var onFocusMove: (() -> Void)?

  public init(send: @escaping (BrowserInputStep) async -> Bool) { self.send = send }

  public func add(_ next: [BrowserInputStep]) {
    for step in next {
      switch (steps.last, step) {
      case (.text(let waiting)?, .text(let text)): steps[steps.count - 1] = .text(waiting + text)
      case (_, .run):
        onFocusMove?()
        steps.append(step)
      default: steps.append(step)
      }
    }
    pump()
  }

  private func pump() {
    guard !isPumping else { return }
    isPumping = true
    Task {
      while !steps.isEmpty {
        let step = steps.removeFirst()
        if case .run(let work) = step {
          await work()
        } else if await !send(step) {
          steps.removeAll { if case .run = $0 { false } else { true } }
          onTypingLost?()
        }
      }
      isPumping = false
    }
  }
}

/// Adds up a drag's wheel until it is worth sending, carrying what rounding leaves (browser-wheel-batcher.ts).
public struct BrowserWheelBatch: Sendable, Equatable {
  private var dx = 0.0
  private var dy = 0.0

  public init() {}

  public mutating func add(dx: Double, dy: Double) {
    self.dx += dx
    self.dy += dy
  }

  /// Whole pixels to send, once there are `least` of them.
  public mutating func take(least: Double) -> (dx: Double, dy: Double)? {
    guard abs(dx) + abs(dy) >= least else { return nil }
    let whole = (dx: dx.rounded(.towardZero), dy: dy.rounded(.towardZero))
    guard whole.dx != 0 || whole.dy != 0 else { return nil }
    dx -= whole.dx
    dy -= whole.dy
    return (whole.dx + 0, whole.dy + 0)
  }
}
