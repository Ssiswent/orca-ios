import OrcaCore
import UIKit

extension Notification.Name {
  /// Posted when any `PhoneSettings` value changes; `object` is the changed key's name.
  static let orcaSettingsChanged = Notification.Name("orca.settingsChanged")
}

/// Settings kept on this phone (the official app's AsyncStorage preferences), under `orca.settings.<name>`.
/// Each setter posts `.orcaSettingsChanged` so open screens can apply it.
enum PhoneSettings {
  enum TerminalFont: String, CaseIterable {
    case system
    case menlo
    case courierNew = "courier-new"
    case jetBrainsMono = "jetbrains-mono"
    case firaCode = "fira-code"
    case geistMono = "geist-mono"

    static let onDevice: [TerminalFont] = [.system, .menlo, .courierNew]
    static let included: [TerminalFont] = [.jetBrainsMono, .firaCode, .geistMono]

    var title: String {
      switch self {
      case .system: "SF Mono"
      case .menlo: "Menlo"
      case .courierNew: "Courier New"
      case .jetBrainsMono: "JetBrains Mono"
      case .firaCode: "Fira Code"
      case .geistMono: "Geist Mono"
      }
    }

    /// The files of a font that comes with the app; its accented letters are in the second.
    private var files: [String] {
      switch self {
      case .jetBrainsMono: ["JetBrainsMono-Latin", "JetBrainsMono-LatinExt"]
      case .firaCode: ["FiraCode-Latin", "FiraCode-LatinExt"]
      case .geistMono: ["GeistMono-Latin", "GeistMono-LatinExt"]
      default: []
      }
    }

    private static let registered: Void = {
      for name in included.flatMap(\.files) {
        guard let url = Bundle.main.url(forResource: name, withExtension: "ttf") else { continue }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
      }
    }()

    /// Family names in the order to look for a character.
    var families: [String] {
      if case .system = self { return [UIFont.monospacedSystemFont(ofSize: 13, weight: .regular).familyName] }
      _ = Self.registered
      return files.isEmpty ? [title] : [title, title + " Ext"]
    }

    /// Whether the font has every weight; the others only have regular and bold.
    var isVariable: Bool { self == .system || !files.isEmpty }

    /// The font at `size`; `weight` is the official 300/400/500 scale.
    func font(size: CGFloat, weight: Int) -> UIFont {
      let uiWeight: UIFont.Weight = weight <= 300 ? .light : weight >= 700 ? .bold : weight >= 500 ? .medium : .regular
      let system = UIFont.monospacedSystemFont(ofSize: size, weight: uiWeight)
      switch self {
      case .system: return system
      case .menlo: return UIFont(name: weight >= 600 ? "Menlo-Bold" : "Menlo-Regular", size: size) ?? system
      case .courierNew: return UIFont(name: weight >= 600 ? "CourierNewPS-BoldMT" : "CourierNewPSMT", size: size) ?? system
      default:
        let axis = 0x7767_6874  // 'wght'
        let descriptor = UIFontDescriptor(fontAttributes: [
          .family: families[0], UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [axis: weight],
        ])
        let font = UIFont(descriptor: descriptor, size: size)
        return font.familyName == families[0] ? font : system
      }
    }
  }

  enum LinkOpenMode: String, CaseIterable {
    case ask
    case orcaBrowser = "orca-browser"
    case phoneBrowser = "phone-browser"
  }

  enum DictationEngine: String, CaseIterable {
    case automatic, phone, computer
  }

  // MARK: Terminal

  static let terminalFontSizeRange: ClosedRange<Double> = 8...26
  static let terminalLineHeights: [Double] = [1, 1.15, 1.3]
  static let terminalWeights: [Int] = [300, 400, 500]

  private static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

  /// The terminal's text size in points, whole points from 8 to 26 (13 on a phone, 15 on an iPad).
  static var terminalFontSize: Double {
    get { double("terminalFontSize").map { min(max($0.rounded(), 8), 26) } ?? defaultTerminalFontSize }
    set { set(min(max(newValue.rounded(), 8), 26), "terminalFontSize") }
  }
  static var defaultTerminalFontSize: Double { isPad ? 15 : 13 }

  static var terminalFont: TerminalFont {
    get { string("terminalFont").flatMap(TerminalFont.init) ?? .system }
    set { set(newValue.rawValue, "terminalFont") }
  }

  /// Line height multiplier: 1 (Tight), 1.15 (Normal) or 1.3 (Roomy).
  static var terminalLineHeight: Double {
    get { double("terminalLineHeight").flatMap { terminalLineHeights.contains($0) ? $0 : nil } ?? (isPad ? 1.15 : 1) }
    set { set(newValue, "terminalLineHeight") }
  }

  /// Regular text weight: 300 (Light), 400 (Regular) or 500 (Medium); bold is two steps heavier.
  static var terminalFontWeight: Int {
    get { double("terminalFontWeight").map(Int.init).flatMap { terminalWeights.contains($0) ? $0 : nil } ?? (isPad ? 400 : 300) }
    set { set(newValue, "terminalFontWeight") }
  }

  // MARK: Typing in a terminal

  /// Whether typed characters show before the host echoes them.
  static var predictiveEcho: PredictiveEcho.Mode {
    get { string("terminalPredictiveEchoMode").flatMap(PredictiveEcho.Mode.init) ?? .off }
    set { set(newValue.rawValue, "terminalPredictiveEchoMode") }
  }

  static var predictiveEchoStyle: PredictiveEcho.Style {
    get { string("terminalPredictiveEchoStyle").flatMap(PredictiveEcho.Style.init) ?? .underline }
    set { set(newValue.rawValue, "terminalPredictiveEchoStyle") }
  }

  /// How two terminals share the screen.
  static var terminalSplitLayout: TerminalPaneLayout {
    get { string("terminalSplitLayout").flatMap(TerminalPaneLayout.init) ?? .auto }
    set { set(newValue.rawValue, "terminalSplitLayout") }
  }

  static func resetTerminalFont() {
    remove(["terminalFontSize", "terminalFont", "terminalLineHeight", "terminalFontWeight"])
  }

  // MARK: Chat UI

  // Chat text size, font and spacing live in `ChatTextSettings` (App/Session/ChatTextSettings.swift).

  /// Agent sessions that can show as a chat open in Chat UI instead of the terminal.
  static var openSessionsInChat: Bool {
    get { defaults.bool(forKey: key("openSessionsInChat")) }
    set { set(newValue, "openSessionsInChat") }
  }
  /// Whether this phone was ever told how sessions open.
  static var sessionViewChosen: Bool { defaults.object(forKey: key("openSessionsInChat")) != nil }

  // MARK: Browser

  /// Where web links tapped in terminal output and chat open.
  static var linkOpenMode: LinkOpenMode {
    get { string("linkOpenMode").flatMap(LinkOpenMode.init) ?? .ask }
    set { set(newValue.rawValue, "linkOpenMode") }
  }

  // MARK: Voice

  /// Where dictation is transcribed.
  static var dictationEngine: DictationEngine {
    get { string("dictationEngine").flatMap(DictationEngine.init) ?? .automatic }
    set { set(newValue.rawValue, "dictationEngine") }
  }

  // MARK: Storage

  private static let defaults = UserDefaults.standard

  static func key(_ name: String) -> String { "orca.settings.\(name)" }

  /// Every key this enum stores, for a reset.
  static let allNames = [
    "terminalFontSize", "terminalFont", "terminalLineHeight", "terminalFontWeight",
    "terminalPredictiveEchoMode", "terminalPredictiveEchoStyle", "terminalSplitLayout", "openSessionsInChat",
    "linkOpenMode", "dictationEngine",
  ]

  static func resetAll() { remove(allNames) }

  private static func double(_ name: String) -> Double? {
    defaults.object(forKey: key(name)) == nil ? nil : defaults.double(forKey: key(name))
  }

  private static func string(_ name: String) -> String? { defaults.string(forKey: key(name)) }

  private static func set(_ value: Any, _ name: String) {
    defaults.set(value, forKey: key(name))
    NotificationCenter.default.post(name: .orcaSettingsChanged, object: name)
  }

  private static func remove(_ names: [String]) {
    for name in names { defaults.removeObject(forKey: key(name)) }
    NotificationCenter.default.post(name: .orcaSettingsChanged, object: nil)
  }
}
