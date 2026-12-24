import Foundation

public struct TerminalKeyModifiers: OptionSet, Sendable, Hashable, Codable {
  public let rawValue: Int

  public init(rawValue: Int) { self.rawValue = rawValue }

  public static let shift = TerminalKeyModifiers(rawValue: 1)
  public static let alt = TerminalKeyModifiers(rawValue: 2)
  public static let control = TerminalKeyModifiers(rawValue: 4)
}

/// A key with the modifiers held with it, whether from the toolbar, the shortcuts panel or a saved key.
/// Mirrors `terminal-accessory-keys.ts` and `terminal-key-mode-encoding.ts` in stablyai/orca.
public struct TerminalKeyBytes: Sendable, Hashable, Codable {
  public enum Key: Sendable, Hashable, Codable {
    case named(Name)
    case character(String)
  }

  public enum Name: String, Sendable, Hashable, Codable, CaseIterable {
    case escape, tab, enter, backspace, delete, insert, space
    case arrowUp, arrowDown, arrowLeft, arrowRight, home, end, pageUp, pageDown
    case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12

    public static let editing: [Name] = [.escape, .tab, .enter, .backspace, .delete, .insert, .space]
    public static let navigation: [Name] = [.arrowLeft, .arrowUp, .arrowDown, .arrowRight, .home, .end, .pageUp, .pageDown]
    public static let function: [Name] = [.f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12]

    /// Whether holding the key repeats it.
    public var repeats: Bool {
      switch self {
      case .backspace, .delete, .arrowUp, .arrowDown, .arrowLeft, .arrowRight: true
      default: false
      }
    }

    public var label: String {
      switch self {
      case .escape: "Esc"
      case .tab: "Tab"
      case .enter: "Enter"
      case .backspace: "⌫"
      case .delete: "Del"
      case .insert: "Ins"
      case .space: "Space"
      case .arrowUp: "↑"
      case .arrowDown: "↓"
      case .arrowLeft: "←"
      case .arrowRight: "→"
      case .home: "Home"
      case .end: "End"
      case .pageUp: "PgUp"
      case .pageDown: "PgDn"
      default: rawValue.uppercased()
      }
    }

    /// The final letter of `CSI … X`, for the keys sent that way.
    fileprivate var letter: String? {
      switch self {
      case .arrowUp: "A"
      case .arrowDown: "B"
      case .arrowRight: "C"
      case .arrowLeft: "D"
      case .home: "H"
      case .end: "F"
      case .f1: "P"
      case .f2: "Q"
      case .f3: "R"
      case .f4: "S"
      default: nil
      }
    }

    fileprivate var tilde: Int? {
      switch self {
      case .insert: 2
      case .delete: 3
      case .pageUp: 5
      case .pageDown: 6
      case .f5: 15
      case .f6: 17
      case .f7: 18
      case .f8: 19
      case .f9: 20
      case .f10: 21
      case .f11: 23
      case .f12: 24
      default: nil
      }
    }
  }

  public var key: Key
  public var modifiers: TerminalKeyModifiers

  /// Nil for a combination no terminal has bytes for, such as Ctrl+1.
  public init?(_ key: Key, _ modifiers: TerminalKeyModifiers = []) {
    self.key = key
    self.modifiers = modifiers
    if case .character(let text) = key {
      guard text.count == 1, let character = text.first, let ascii = character.asciiValue, (0x20...0x7e).contains(ascii) else { return nil }
      if modifiers.contains(.control), Self.control(character) == nil { return nil }
    }
  }

  public init(_ name: Name, _ modifiers: TerminalKeyModifiers = []) {
    key = .named(name)
    self.modifiers = modifiers
  }

  /// `Ctrl+Shift+F5`.
  public var label: String {
    var parts: [String] = []
    if modifiers.contains(.control) { parts.append("Ctrl") }
    if modifiers.contains(.alt) { parts.append("Alt") }
    if modifiers.contains(.shift) { parts.append("Shift") }
    switch key {
    case .named(let name): parts.append(name.label)
    case .character(let text): parts.append(modifiers.isEmpty ? text : text.uppercased())
    }
    return parts.joined(separator: "+")
  }

  public func encoded(modes: TerminalModes, hostPlatform: String?) -> String {
    switch key {
    case .character(let text):
      return encoded(character: text.first ?? " ")
    case .named(.enter):
      return encodedEnter(modes: modes, hostPlatform: hostPlatform)
    case .named(let name):
      return encoded(name, modes: modes)
    }
  }

  private func encoded(character: Character) -> String {
    var character = character
    if modifiers.contains(.shift) { character = Self.shifted(character) }
    let text = modifiers.contains(.control) ? Self.control(character).map(String.init) ?? "" : String(character)
    return (modifiers.contains(.alt) ? "\u{1b}" : "") + text
  }

  private func encodedEnter(modes: TerminalModes, hostPlatform: String?) -> String {
    let parameter = 1 + modifiers.rawValue
    if modifiers == .shift || modifiers == .alt {
      if modes.kittyFlags > 0 { return "\u{1b}[13;\(parameter)u" }
      return modes.modifyOtherKeys > 0 ? "\u{1b}[27;\(parameter);13~" : "\u{1b}\r"
    }
    if modifiers == .control {
      // ConPTY swallows the CSI-u form, so a host that may be Windows gets a plain Enter.
      let windows = hostPlatform == nil || hostPlatform == "win32"
      return modes.kittyFlags > 0 || !windows ? "\u{1b}[13;\(parameter)u" : "\r"
    }
    return modifiers.isEmpty ? "\r" : (modifiers.contains(.alt) ? "\u{1b}\r" : "\r")
  }

  private func encoded(_ name: Name, modes: TerminalModes) -> String {
    let parameter = 1 + modifiers.rawValue
    let alt = modifiers.contains(.alt) ? "\u{1b}" : ""
    if let letter = name.letter {
      if !modifiers.isEmpty { return "\u{1b}[1;\(parameter)\(letter)" }
      let isFunction = "PQRS".contains(letter)
      return (isFunction || (modes.applicationCursor && modes.kittyFlags == 0) ? "\u{1b}O" : "\u{1b}[") + letter
    }
    if let tilde = name.tilde {
      return modifiers.isEmpty ? "\u{1b}[\(tilde)~" : "\u{1b}[\(tilde);\(parameter)~"
    }
    switch name {
    case .tab:
      return alt + (modifiers.contains(.shift) ? "\u{1b}[Z" : "\t")
    case .backspace:
      if modifiers == .control { return "\u{17}" }
      return alt + (modifiers.contains(.control) ? "\u{08}" : "\u{7f}")
    case .space:
      return alt + (modifiers.contains(.control) ? "\u{00}" : " ")
    default:
      return alt + "\u{1b}"
    }
  }

  /// The control byte for a printable, with the digits and symbols xterm folds in.
  static func control(_ character: Character) -> Character? {
    guard let ascii = character.asciiValue else { return nil }
    let byte: UInt8
    switch character {
    case " ", "@", "2", "`": byte = 0x00
    case "3", "[", "{": byte = 0x1b
    case "4", "\\", "|": byte = 0x1c
    case "5", "]", "}": byte = 0x1d
    case "6", "^", "~": byte = 0x1e
    case "7", "/", "_": byte = 0x1f
    case "8", "?": byte = 0x7f
    case "a"..."z", "A"..."Z": byte = ascii & 0x1f
    default: return nil
    }
    return Character(UnicodeScalar(byte))
  }

  private static let shiftPairs: [Character: Character] = Dictionary(
    uniqueKeysWithValues: zip("`1234567890-=[]\\;',./", "~!@#$%^&*()_+{}|:\"<>?"))

  private static func shifted(_ character: Character) -> Character {
    shiftPairs[character] ?? Character(character.uppercased())
  }
}
