import GhosttyTerminal
import GhosttyTheme
import OrcaCore
import UIKit

/// How terminals look: the desktop's palette, the reader's font from Settings › Terminal, a blinking block
/// cursor. The view paints no padding so its grid is exact.
@MainActor
enum TerminalAppearance {
  // The official terminal is Tokyo Night in both appearances (theme terminalBg #1a1b26).
  static let lightThemeName = "TokyoNight Night"
  static let darkThemeName = "TokyoNight Night"

  static var light: GhosttyThemeDefinition? { GhosttyThemeCatalog.theme(named: lightThemeName) }
  static var dark: GhosttyThemeDefinition? { GhosttyThemeCatalog.theme(named: darkThemeName) }

  /// The desktop's palette as the theme for both appearances; the bundled theme when it sent none.
  static func theme(colors: [String: String]?) -> TerminalTheme {
    guard let colors, colors["background"] != nil else { return theme }
    let configuration = TerminalConfiguration { builder in apply(colors, to: &builder) }
    return TerminalTheme(light: configuration, dark: configuration)
  }

  static var theme: TerminalTheme {
    guard let light, let dark else {
      return .default
    }
    return TerminalTheme(light: light.toTerminalConfiguration(), dark: dark.toTerminalConfiguration())
  }

  /// xterm theme keys in ANSI palette order, as the desktop sends them.
  private static let ansiNames = [
    "black", "red", "green", "yellow", "blue", "magenta", "cyan", "white",
    "brightBlack", "brightRed", "brightGreen", "brightYellow", "brightBlue", "brightMagenta", "brightCyan", "brightWhite",
  ]

  private static func apply(_ colors: [String: String], to builder: inout TerminalConfiguration.Builder) {
    if let background = colors["background"] { builder.withCustom("background", background) }
    if let foreground = colors["foreground"] { builder.withCustom("foreground", foreground) }
    if let cursor = colors["cursor"] { builder.withCustom("cursor-color", cursor) }
    if let selection = colors["selectionBackground"], selection.count == 7 {
      builder.withCustom("selection-background", selection)
    }
    for (index, name) in ansiNames.enumerated() {
      if let value = colors[name], value.hasPrefix("#") { builder.withCustom("palette", "\(index)=\(value)") }
    }
  }

  /// `colors` is the desktop's palette; when present it wins over the bundled theme, so both screens match.
  /// `contrast` is the desktop's floor between text and its background, or nil for the usual one.
  static func configuration(
    fontSize: Float, colors: [String: String]? = nil, contrast: Double? = nil, host: TerminalHostSettings = TerminalHostSettings()
  ) -> TerminalConfiguration {
    TerminalConfiguration { builder in
      builder.withFontSize(fontSize)
      applyFont(to: &builder)
      if let colors { apply(colors, to: &builder) }
      let ground = colors?["background"].flatMap(UIColor.init(hex:)) ?? Palette.terminalBg
      builder.withMinimumContrast(contrast ?? (interfaceStyle(for: ground) == .light ? 4.5 : 3))
      builder.withCursorStyleBlink(true)
      builder.withWindowPaddingX(0)
      builder.withWindowPaddingY(0)
      builder.withCustom("window-padding-balance", "false")
      builder.withCustom("window-padding-color", "extend")
      // Counted in bytes, about eight a cell: this keeps the rows of a screen up to 200 columns wide.
      builder.withCustom("scrollback-limit", "\(host.scrollbackRows * 2000)")
      builder.withCustom("selection-word-chars", quoted(host.wordSeparator))
      builder.withCustom("scroll-to-bottom", (host.scrollsOnInput ? "keystroke" : "no-keystroke") + ", no-output")
    }
  }

  /// As the engine's config reads a string; one it cannot read is ignored whole.
  private static func quoted(_ text: String) -> String {
    let escaped = text.map { character -> String in
      switch character {
      case "\\": "\\\\"
      case "\"": "\\\""
      case "\t": "\\t"
      case "\n": "\\n"
      case "\r": "\\r"
      default: String(character)
      }
    }
    return "\"" + escaped.joined() + "\""
  }

  private static func applyFont(to builder: inout TerminalConfiguration.Builder) {
    // A family the engine cannot find would leave it to pick any face at all; its own monospaced one is better.
    for family in PhoneSettings.terminalFont.families where canFind(family) { builder.withFontFamily(family) }
    let weight = PhoneSettings.terminalFontWeight
    if PhoneSettings.terminalFont.isVariable {
      builder.withCustom("font-variation", "wght=\(weight)")
      builder.withCustom("font-variation-bold", "wght=\(weight + 200)")
    }
    let extra = Int(((PhoneSettings.terminalLineHeight - 1) * 100).rounded())
    if extra > 0 { builder.withCustom("adjust-cell-height", "\(extra)%") }
  }

  private static var found: [String: Bool] = [:]

  /// Whether a family is there by name, asked the way the engine asks.
  private static func canFind(_ family: String) -> Bool {
    if let known = found[family] { return known }
    let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
    let collection = CTFontCollectionCreateWithFontDescriptors([descriptor] as CFArray, nil)
    let matches = CTFontCollectionCreateMatchingFontDescriptors(collection) as? [CTFontDescriptor] ?? []
    let result = matches.first.map { CTFontDescriptorCopyAttribute($0, kCTFontFamilyNameAttribute) as? String == family } ?? false
    found[family] = result
    return result
  }

  /// The theme's background for an appearance, painted around the terminal so the screen reads as one surface.
  static func background(for traits: UITraitCollection, colors: [String: String]? = nil) -> UIColor {
    if let background = colors?["background"].flatMap(UIColor.init(hex:)) { return background }
    let definition = traits.userInterfaceStyle == .dark ? dark : light
    return definition.flatMap { UIColor(hex: $0.background) } ?? .systemBackground
  }

  /// Pick the system contrast mode from the actual canvas, including custom desktop colors.
  static func interfaceStyle(for background: UIColor) -> UIUserInterfaceStyle {
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    guard background.getRed(&red, green: &green, blue: &blue, alpha: nil) else { return .unspecified }
    func linear(_ component: CGFloat) -> CGFloat {
      component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
    }
    let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    return luminance < 0.179 ? .dark : .light
  }

  /// One size for pinching and Settings › Terminal.
  static var fontSize: Float {
    get { Float(PhoneSettings.terminalFontSize) }
    set { PhoneSettings.terminalFontSize = Double(newValue) }
  }
}

extension UIColor {
  convenience init?(hex: String) {
    let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
    guard digits.count == 6, let value = UInt32(digits, radix: 16) else {
      return nil
    }
    self.init(hex: value)
  }
}
