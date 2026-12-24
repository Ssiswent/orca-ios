import OrcaCore
import SwiftUI
import UIKit

/// Settings › Terminal (app/terminal-settings.tsx): the way to the font and the key row, how typing shows, and per
/// desktop whether a terminal goes back to desktop size when the phone leaves it.
final class TerminalSettingsViewController: SettingsPageViewController {
  /// The official choices for "when you leave the app": nil keeps the phone's size.
  private static let restoreChoices: [Double?] = [nil, 60_000, 5 * 60_000, 30 * 60_000]

  private let model = AppModel.shared
  /// Each desktop's saved delay: missing while loading, `.some(nil)` for "keep phone size".
  private var restoreMs: [PairedHost.ID: Double?] = [:]
  private var loading: Set<PairedHost.ID> = []

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "app.terminalSettings.title", defaultValue: "Terminal")
  }

  // Follows the desktops' connections.
  override func updateProperties() {
    super.updateProperties()
    _ = model.orderedHosts.map { model.session(for: $0.id)?.connectionState }
    rebuild()
    loadRestoreDelays()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    // The font may have changed on the page below.
    rebuild()
  }

  private func rebuild() {
    let hosts = model.orderedHosts
    sections = [
      Section(rows: [
        .value(
          title: String(localized: "app.terminalSettings.fontAndSize", defaultValue: "Font and size"),
          value: PhoneSettings.terminalFont.title + ", " + TerminalFontSettingsViewController.points(PhoneSettings.terminalFontSize),
          navigates: true
        ) { [weak self] in
          self?.navigationController?.pushViewController(TerminalFontSettingsViewController(), animated: true)
        },
        .value(title: String(localized: "app.terminalSettings.keyRow", defaultValue: "Key row"), navigates: true) { [weak self] in
          self?.navigationController?.pushViewController(UIHostingController(rootView: KeyboardBarSettingsView()), animated: true)
        },
      ]),
      typingSection(),
      Section(
        header: String(localized: "app.terminalSettings.leaveAppHeading", defaultValue: "When you leave the app"),
        footer: hosts.isEmpty
          ? nil : String(localized: "app.terminalSettings.leaveAppFooter", defaultValue: "Timers restore desktop size."),
        rows: hostRows()),
    ]
  }

  private func typingSection() -> Section {
    let mode = PhoneSettings.predictiveEcho
    let style = PhoneSettings.predictiveEchoStyle
    return Section(
      header: String(localized: "app.terminalSettings.typingHeading", defaultValue: "Typing"),
      footer: String(localized: "app.terminalSettings.predictiveEchoFooter", defaultValue: "Shows typing before the host replies."),
      rows: [
        .menu(
          title: String(localized: "app.terminalSettings.predictiveEcho", defaultValue: "Predictive local echo"), value: Self.name(mode),
          options: PredictiveEcho.Mode.allCases.map { choice in
            Option(title: Self.name(choice), subtitle: Self.detail(choice), selected: choice == mode) { [weak self] in
              PhoneSettings.predictiveEcho = choice
              self?.rebuild()
            }
          }),
        .menu(
          title: String(localized: "app.terminalSettings.predictiveEchoStyle", defaultValue: "Predicted text style"), value: Self.name(style),
          options: PredictiveEcho.Style.allCases.map { choice in
            Option(title: Self.name(choice), selected: choice == style) { [weak self] in
              PhoneSettings.predictiveEchoStyle = choice
              self?.rebuild()
            }
          }),
      ])
  }

  private static func name(_ mode: PredictiveEcho.Mode) -> String {
    switch mode {
    case .off: String(localized: "app.terminalSettings.predictiveEchoOff", defaultValue: "Off")
    case .auto: String(localized: "app.terminalSettings.predictiveEchoAuto", defaultValue: "Auto")
    case .always: String(localized: "app.terminalSettings.predictiveEchoAlways", defaultValue: "Always")
    }
  }

  private static func detail(_ mode: PredictiveEcho.Mode) -> String {
    switch mode {
    case .off:
      String(localized: "app.terminalSettings.predictiveEchoOffDetail", defaultValue: "Wait for the host to echo every keystroke.")
    case .auto:
      String(
        localized: "app.terminalSettings.predictiveEchoAutoDetail", defaultValue: "Predict typing automatically on high-latency links.")
    case .always:
      String(localized: "app.terminalSettings.predictiveEchoAlwaysDetail", defaultValue: "Predict typing once the prompt confirms echo.")
    }
  }

  private static func name(_ style: PredictiveEcho.Style) -> String {
    switch style {
    case .underline: String(localized: "app.terminalSettings.predictiveEchoStyleUnderline", defaultValue: "Underline")
    case .dim: String(localized: "app.terminalSettings.predictiveEchoStyleDim", defaultValue: "Dim")
    case .none: String(localized: "app.terminalSettings.predictiveEchoStyleNone", defaultValue: "None")
    }
  }

  private func hostRows() -> [Row] {
    let hosts = model.orderedHosts
    guard !hosts.isEmpty else {
      return [
        .value(
          title: String(localized: "app.terminalSettings.noComputers", defaultValue: "No computers paired yet."))
      ]
    }
    return hosts.map { host in
      let session = model.session(for: host.id)
      let name = session?.name ?? host.name
      let glyph = HostsSettingsViewController.glyph(session?.machineKind)
      guard session?.connectionState == .connected else {
        return .value(
          icon: glyph, title: name, value: String(localized: "app.terminalSettings.offline", defaultValue: "Offline"), enabled: false)
      }
      guard let saved = restoreMs[host.id] else {
        return .value(icon: glyph, title: name, value: "…", enabled: false)
      }
      let current = Self.nearestChoice(saved)
      return .menu(
        icon: glyph, title: name, value: Self.summary(saved),
        options: Self.restoreChoices.map { choice in
          Option(title: Self.label(choice), selected: choice == current) { [weak self] in
            self?.saveRestoreDelay(choice, for: host.id)
          }
        })
    }
  }

  private func loadRestoreDelays() {
    for host in model.orderedHosts {
      guard let session = model.session(for: host.id), session.connectionState == .connected,
        !loading.contains(host.id)
      else { continue }
      loading.insert(host.id)
      Task {
        let ms = try? await session.api.terminalAutoRestoreFit()
        loading.remove(host.id)
        restoreMs[host.id] = .some(ms)
        rebuild()
      }
    }
  }

  private func saveRestoreDelay(_ ms: Double?, for hostId: PairedHost.ID) {
    guard let session = model.session(for: hostId) else { return }
    restoreMs[hostId] = .some(ms)
    rebuild()
    Task {
      do {
        restoreMs[hostId] = .some(try await session.api.setTerminalAutoRestoreFit(ms: ms))
      } catch {
        // Show what the desktop kept; a failed read leaves the choice as tapped until the next visit.
        if let current = try? await session.api.terminalAutoRestoreFit() { restoreMs[hostId] = .some(current) }
      }
      rebuild()
    }
  }

  private static func label(_ ms: Double?) -> String {
    guard let ms else {
      return String(localized: "app.terminalSettings.phoneSize", defaultValue: "Phone size")
    }
    let minutes = Int(ms / 60_000)
    return String(localized: "app.terminalSettings.restoreAfterMinutes", defaultValue: "After \(minutes) minutes")
  }

  /// A preset's label, or the seconds of a delay the desktop holds that no preset matches.
  private static func summary(_ ms: Double?) -> String {
    guard let ms, !restoreChoices.contains(ms) else { return label(ms) }
    let seconds = Int((ms / 1000).rounded())
    return String(localized: "app.terminalSettings.restoreAfterSeconds", defaultValue: "After \(seconds)s")
  }

  /// A custom delay checks the nearest preset, as the official picker snaps it.
  private static func nearestChoice(_ ms: Double?) -> Double? {
    guard let ms else { return nil }
    return restoreChoices.compactMap { $0 }.min { abs($0 - ms) < abs($1 - ms) }
  }
}

/// Settings › Terminal › Font and size (app/terminal-font-settings.tsx), under a preview of the result.
final class TerminalFontSettingsViewController: SettingsPageViewController {
  private let preview = TerminalPreviewView()

  override func viewDidLoad() {
    super.viewDidLoad()
    // A sheet over a terminal names it by what it is opened for.
    if title == nil { title = String(localized: "app.terminalSettings.fontAndSize", defaultValue: "Font and size") }
    preview.frame.size.height = TerminalPreviewView.height + Spacing.sm + Spacing.xs
    tableView.tableHeaderView = preview
    rebuild()
  }

  private func rebuild() {
    preview.apply(size: PhoneSettings.terminalFontSize, columnsWidth: columnsWidth)
    let lineHeights = PhoneSettings.terminalLineHeights
    let weights = PhoneSettings.terminalWeights
    let size = PhoneSettings.terminalFontSize
    sections = [
      Section(
        footer: String(localized: "app.terminalSettings.pinchFooter", defaultValue: "Pinch in a terminal to change the size."),
        rows: [
          .slider(
            title: String(localized: "app.terminalSettings.size", defaultValue: "Size"), value: Self.points(size),
            range: PhoneSettings.terminalFontSizeRange, current: size, stepper: true,
            onPreview: { [weak self] next in
              self?.preview.apply(size: next, columnsWidth: self?.columnsWidth ?? 0)
              return Self.points(next)
            },
            onCommit: { [weak self] next in
              PhoneSettings.terminalFontSize = next
              self?.rebuild()
            }),
          .segmented(
            title: String(localized: "app.terminalSettings.lineSpacing", defaultValue: "Line spacing"),
            items: [
              String(localized: "app.terminalSettings.lineSpacingTight", defaultValue: "Tight"),
              String(localized: "app.terminalSettings.lineSpacingNormal", defaultValue: "Normal"),
              String(localized: "app.terminalSettings.lineSpacingRoomy", defaultValue: "Roomy"),
            ],
            selected: lineHeights.firstIndex(of: PhoneSettings.terminalLineHeight) ?? 0,
            onChange: { [weak self] index in
              PhoneSettings.terminalLineHeight = lineHeights[index]
              self?.rebuild()
            }),
          .segmented(
            title: String(localized: "app.terminalSettings.weight", defaultValue: "Weight"),
            items: [
              String(localized: "app.terminalSettings.weightLight", defaultValue: "Light"),
              String(localized: "app.terminalSettings.weightRegular", defaultValue: "Regular"),
              String(localized: "app.terminalSettings.weightMedium", defaultValue: "Medium"),
            ],
            selected: weights.firstIndex(of: PhoneSettings.terminalFontWeight) ?? 0,
            onChange: { [weak self] index in
              PhoneSettings.terminalFontWeight = weights[index]
              self?.rebuild()
            }),
        ]),
      fonts(PhoneSettings.TerminalFont.onDevice, header: String(localized: "app.terminalSettings.fontsOnDevice", defaultValue: "On this device")),
      fonts(
        PhoneSettings.TerminalFont.included, header: String(localized: "app.terminalSettings.fontsIncluded", defaultValue: "Included with Orca")),
      Section(rows: [
        .button(title: String(localized: "app.terminalSettings.resetFont", defaultValue: "Reset font settings")) {
          [weak self] in
          PhoneSettings.resetTerminalFont()
          self?.rebuild()
        }
      ]),
    ]
  }

  private func fonts(_ fonts: [PhoneSettings.TerminalFont], header: String) -> Section {
    Section(
      header: header,
      rows: fonts.map { font in
        .check(
          title: font.title,
          subtitle: font == .system ? String(localized: "app.terminalSettings.defaultFont", defaultValue: "Default") : nil,
          checked: font == PhoneSettings.terminalFont
        ) { [weak self] in
          PhoneSettings.terminalFont = font
          self?.rebuild()
        }
      })
  }

  static func points(_ size: Double) -> String {
    String(format: String(localized: "app.terminalSettings.sizePoints", defaultValue: "%1$@ pt"), "\(Int(size))")
  }

  /// The width a terminal gets on this phone, which the preview counts columns for: the whole window.
  private var columnsWidth: CGFloat {
    view.window?.bounds.width ?? view.window?.windowScene?.screen.bounds.width ?? tableView.bounds.width
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    // The window is known only now; the first pass counted on the table's width.
    preview.apply(size: PhoneSettings.terminalFontSize, columnsWidth: columnsWidth)
  }
}

/// The official preview (TerminalFontPreview.tsx): a Claude Code turn in the chosen font on the terminal's
/// background, and how many columns a terminal this wide gets at that size.
private final class TerminalPreviewView: UIView {
  static let height: CGFloat = 180

  private let label = UILabel()
  private let columns = UILabel()
  private let box = UIView()

  /// The terminal theme's colours (terminal-webview-html/theme.ts), the same in either app theme.
  private enum Tone {
    case plain, green, blue, magenta, yellow, red, dim, cursor

    var color: UIColor {
      switch self {
      case .plain, .cursor: UIColor(hex: 0xc0caf5)
      case .green: UIColor(hex: 0x9ece6a)
      case .blue: UIColor(hex: 0x7aa2f7)
      case .magenta: UIColor(hex: 0xbb9af7)
      case .yellow: UIColor(hex: 0xe0af68)
      case .red: UIColor(hex: 0xf7768e)
      case .dim: UIColor(hex: 0x414868)
      }
    }
  }

  /// terminal-font-preview-html.ts SAMPLE_LINES: prompt, tool rows, a rule and the input box, so weight
  /// and spacing show on real shapes.
  private static let sample: [[(String, Tone, Bool)]] = [
    [("➜", .green, false), (" ", .plain, false), ("~/orca", .blue, false), (" ", .plain, false), ("main", .magenta, false),
     (" ", .plain, false), ("❯", .dim, false), (" claude", .plain, false)],
    [("✻", .yellow, true), (" ", .plain, false), ("Claude Code", .plain, true), ("  ", .plain, false), ("~/orca/mobile", .dim, false)],
    [],
    [("●", .green, false), (" Read ", .plain, false), ("src/terminal/text-scaling.ts", .plain, true)],
    [("●", .green, false), (" Bash(pnpm test resume --maxWorkers=2)", .plain, false)],
    [("  ", .plain, false), ("⎿", .dim, false), ("  ", .plain, false), ("✓", .green, false), (" 42 passed ", .plain, false),
     ("(1.8s)", .dim, false), ("  ", .plain, false), ("0 failed", .red, false)],
    [(String(repeating: "─", count: 60), .dim, false)],
    [("❯", .dim, false), (" fix the flaky resume test", .plain, false), (" ", .cursor, false)],
    [("  ⏵⏵ accept edits on · 12% context left", .dim, false)],
  ]

  override init(frame: CGRect) {
    super.init(frame: frame)
    box.backgroundColor = Palette.terminalBg
    box.layer.cornerRadius = Radius.surface
    box.layer.cornerCurve = .continuous
    box.clipsToBounds = true
    box.isAccessibilityElement = true
    box.accessibilityLabel = String(localized: "app.terminalSettings.previewLabel", defaultValue: "Terminal preview")
    // Each sample line stays one line; the box cuts off what runs past its edge, as a terminal would.
    label.numberOfLines = 0
    columns.font = .systemFont(ofSize: 11)
    columns.textColor = UIColor(hex: 0xa9b1d6).withAlphaComponent(0.7)
    for view in [box, label, columns] { view.translatesAutoresizingMaskIntoConstraints = false }
    addSubview(box)
    box.addSubview(label)
    box.addSubview(columns)
    NSLayoutConstraint.activate([
      box.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor),
      box.trailingAnchor.constraint(equalTo: layoutMarginsGuide.trailingAnchor),
      box.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.sm),
      box.heightAnchor.constraint(equalToConstant: Self.height),
      label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
      label.topAnchor.constraint(equalTo: box.topAnchor, constant: 10),
      columns.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -Spacing.md),
      columns.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -Spacing.sm),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func apply(size: Double, columnsWidth: CGFloat) {
    let font = PhoneSettings.terminalFont.font(size: size, weight: PhoneSettings.terminalFontWeight)
    let bold = PhoneSettings.terminalFont.font(size: size, weight: PhoneSettings.terminalFontWeight + 200)
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineHeightMultiple = PhoneSettings.terminalLineHeight
    let text = NSMutableAttributedString()
    for (index, line) in Self.sample.enumerated() {
      for (run, tone, strong) in line {
        var attributes: [NSAttributedString.Key: Any] = [
          .font: strong ? bold : font, .foregroundColor: tone.color, .paragraphStyle: paragraph,
        ]
        if tone == .cursor { attributes[.backgroundColor] = tone.color }
        text.append(NSAttributedString(string: run, attributes: attributes))
      }
      if index < Self.sample.count - 1 {
        text.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: paragraph]))
      }
    }
    label.attributedText = text

    // As xterm sizes a cell: the width of "W", floored to device pixels.
    let scale = window?.screen.scale ?? traitCollection.displayScale
    let cell = floor(("W" as NSString).size(withAttributes: [.font: font]).width * scale) / max(scale, 1)
    guard cell > 0, columnsWidth > 0 else {
      columns.text = " "
      return
    }
    let count = Int(columnsWidth / cell)
    columns.text = String.localizedStringWithFormat(
      String(localized: "app.terminalSettings.previewColumns", defaultValue: "%lld columns"), count)
    box.accessibilityValue = columns.text
  }
}
