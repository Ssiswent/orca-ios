import Foundation

/// Characters that hide text from the person reading a prompt: tags a model reads as ASCII, zero-width runs,
/// bidi overrides (prompt-hidden-characters.ts). Joiners, marks and selectors stay where they join something visible.
public struct HiddenCharacters: Sendable, Equatable {
  public enum Kind: Sendable, Hashable, CaseIterable { case tag, zeroWidth, direction, variationSelector, control, other }

  public private(set) var count = 0
  /// In the order they turned up.
  public private(set) var kinds: [Kind] = []

  public init() {}

  public mutating func add(_ other: HiddenCharacters) {
    count += other.count
    for kind in other.kinds where !kinds.contains(kind) { kinds.append(kind) }
  }

  private mutating func note(_ kind: Kind) {
    count += 1
    if !kinds.contains(kind) { kinds.append(kind) }
  }

  /// `text` without them, and what went. `before` and `after` are what it goes in between, so a joiner or mark
  /// at an edge keeps its context.
  public static func strip(_ text: String, before: String = "", after: String = "") -> (text: String, removed: HiddenCharacters?) {
    let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
      .replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{2029}", with: "\n")
    let scalars = Array(normalized.unicodeScalars)
    guard scalars.contains(where: isInvisible) else { return (normalized, nil) }
    var removed = HiddenCharacters()
    var rightToLeft: Bool?
    func isRightToLeft() -> Bool {
      if let rightToLeft { return rightToLeft }
      let found = [normalized, before, after].contains { $0.unicodeScalars.contains(where: isRTL) }
      rightToLeft = found
      return found
    }
    var kept = String.UnicodeScalarView()
    var previous = before.unicodeScalars.last
    var index = 0
    while index < scalars.count {
      let scalar = scalars[index]
      if scalar.value == 0x1F3F4, let length = flagLength(scalars, at: index) {
        kept.append(contentsOf: scalars[index..<index + length])
        previous = scalar
        index += length
        continue
      }
      index += 1
      if isInvisible(scalar) {
        let next = index < scalars.count ? scalars[index] : after.unicodeScalars.first
        if let kind = hidden(scalar, previous: previous, next: next, isRightToLeft: isRightToLeft) {
          removed.note(kind)
          continue
        }
      }
      kept.append(scalar)
      previous = scalar
    }
    // A kept trailing mark must not sit before an invisible character of the draft.
    if let last = kept.last, isDirectionMark(last), let next = after.unicodeScalars.first, isInvisible(next) {
      kept.removeLast()
      removed.note(.direction)
    }
    return (String(kept), removed.count == 0 ? nil : removed)
  }

  private static func hidden(
    _ scalar: Unicode.Scalar, previous: Unicode.Scalar?, next: Unicode.Scalar?, isRightToLeft: () -> Bool
  ) -> Kind? {
    if isDirectionMark(scalar) {
      let inRun = previous.map { isInvisible($0) && !isSelector($0) } ?? false
      return isRightToLeft() && !inRun ? nil : .direction
    }
    if scalar.value == 0x200C || scalar.value == 0x200D { return joins(previous, scalar, next) ? nil : .zeroWidth }
    if isSelector(scalar) { return selects(previous, scalar) ? nil : .variationSelector }
    switch scalar.value {
    case 0...8, 0xB, 0xC, 0xE...0x1F, 0x7F...0x9F: return .control
    case 0xE0000...0xE007F: return .tag
    case 0x202A...0x202E, 0x2066...0x2069: return .direction
    case 0xAD, 0x34F, 0x180E, 0x200B, 0x2060...0x2064, 0xFEFF: return .zeroWidth
    default: return .other
    }
  }

  static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0...8, 0xB, 0xC, 0xE...0x1F, 0x7F...0x9F, 0xE0000...0xE0FFF: true
    case 0x202A...0x202E, 0x2066...0x2069, 0x61C, 0x200E, 0x200F, 0x200B...0x200D: true
    case 0xAD, 0x34F, 0x180B...0x180F, 0x2060...0x2065, 0x206A...0x206F, 0xFEFF, 0xFE00...0xFE0F: true
    case 0x115F, 0x1160, 0x17B4, 0x17B5, 0x3164, 0xFFA0, 0xFFF0...0xFFFB, 0x1BCA0...0x1BCA3, 0x1D173...0x1D17A: true
    default: false
    }
  }

  private static func isDirectionMark(_ scalar: Unicode.Scalar) -> Bool { [0x61C, 0x200E, 0x200F].contains(scalar.value) }

  private static func isSelector(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x180B...0x180D, 0x180F, 0xFE00...0xFE0F, 0xE0100...0xE01EF: true
    default: false
    }
  }

  private static func isRTL(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x590...0x5FF, 0xFB1D...0xFB4F, 0x7C0...0x7FF, 0x780...0x7BF, 0x1E900...0x1E95F: true
    default: isArabic(scalar) && !isDirectionMark(scalar)
    }
  }

  private static func isArabic(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x600...0x6FF, 0x700...0x77F, 0x860...0x8FF, 0xFB50...0xFDFF, 0xFE70...0xFEFC, 0x1EE00...0x1EEFF: true
    default: false
    }
  }

  /// Scripts whose words need joiners: Arabic-script ZWNJ, Indic conjuncts and their kin.
  private static func isJoining(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x7C0...0x7FF, 0x900...0xDFF, 0x1000...0x109F, 0xAA60...0xAA7F, 0xA9E0...0xA9FF, 0x1780...0x17FF, 0xF00...0xFFF,
      0x1800...0x18AF, 0xA8E0...0xA8FF: true
    default: isArabic(scalar)
    }
  }

  private static func joins(_ previous: Unicode.Scalar?, _ scalar: Unicode.Scalar, _ next: Unicode.Scalar?) -> Bool {
    guard let previous else { return false }
    if scalar.value == 0x200D, let next, isPictograph(next),
      isPictograph(previous) || previous.value == 0xFE0F || (0x1F3FB...0x1F3FF).contains(previous.value)
    {
      return true
    }
    return isJoining(previous) && !isInvisible(previous) && (next.map { !isInvisible($0) } ?? true)
  }

  /// `Extended_Pictographic`, which Foundation doesn't expose: emoji that aren't digits, # or *.
  private static func isPictograph(_ scalar: Unicode.Scalar) -> Bool {
    scalar.properties.isEmoji && scalar.value > 0xA8 && !(0x1F3FB...0x1F3FF).contains(scalar.value)
      && !(0x1F1E6...0x1F1FF).contains(scalar.value)
  }

  /// Whether a selector picks a form its base really has, so one per letter can't carry a byte each.
  private static func selects(_ previous: Unicode.Scalar?, _ selector: Unicode.Scalar) -> Bool {
    guard let previous, !isInvisible(previous), !previous.properties.isWhitespace else { return false }
    switch selector.value {
    case 0xFE0E, 0xFE0F: return previous.properties.isEmoji
    case 0xE0100...: return previous.properties.isIdeographic
    case ..<0xFE00: return (0x1800...0x18AF).contains(previous.value)
    case 0xFE00...0xFE02 where previous.properties.isIdeographic: return true
    case 0xFE00...0xFE06: return hasStandardVariant(previous)
    default: return false
    }
  }

  /// Bases besides ideographs with a registered variant (StandardizedVariants.txt), by block: the few extra
  /// characters a block brings can't be told apart by eye anyway.
  private static func hasStandardVariant(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x30, 0x1000...0x1080, 0x2018, 0x2019, 0x201C, 0x201D, 0x210B, 0x2110, 0x2112, 0x211B, 0x212C, 0x2130, 0x2131,
      0x2133, 0x2205, 0x2229, 0x222A, 0x223D, 0x2242, 0x2243, 0x2248, 0x2268, 0x2269, 0x2272, 0x2273, 0x228A, 0x228B,
      0x2293...0x2295, 0x2297, 0x229C, 0x22CD, 0x22DA...0x22DD, 0x29B7, 0x2A3C, 0x2A3D, 0x2A6C, 0x2A9D, 0x2A9E, 0x2AAC,
      0x2AAD, 0x2ACB, 0x2ACC, 0x3001, 0x3002, 0x31C0...0x31E5, 0xA856...0xA868, 0xAA60...0xAA7A, 0xFF01, 0xFF0C, 0xFF0E,
      0xFF10, 0xFF1A, 0xFF1B, 0xFF1F, 0x1D49C...0x1D4CF: true
    default: false
    }
  }

  /// The flags emoji fonts draw with tags: England, Scotland and Wales. Any other run of tags hides text.
  private static func flagLength(_ scalars: [Unicode.Scalar], at index: Int) -> Int? {
    for region in ["gbeng", "gbsct", "gbwls"] {
      let tags = region.unicodeScalars.map { 0xE0000 + $0.value } + [0xE007F]
      if scalars.count > index + tags.count, zip(scalars[(index + 1)...], tags).allSatisfy({ $0.value == $1 }) { return tags.count + 1 }
    }
    return nil
  }
}
