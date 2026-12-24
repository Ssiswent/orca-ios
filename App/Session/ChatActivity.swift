import OrcaCore
import UIKit

/// What a tool call is, as the official transcript classifies it (native-chat-tool-icon.ts): it picks the
/// run's icon and the words of its one-line summary.
typealias ToolCategory = ToolLine.Category

extension ToolLine.Category {
  /// Asking the person is its own row (the question), never a counted call (isNativeChatAskCall).
  static func isAsk(_ call: TranscriptItem.ToolCall) -> Bool {
    ["askuserquestion", "ask_user_question", "request_user_input", "askuser"].contains(call.name.lowercased())
  }

  static func of(_ call: TranscriptItem.ToolCall) -> ToolCategory { call.category }

  var icon: Lucide {
    switch self {
    case .read: .eye
    case .search: .search
    case .listFiles: .folder
    case .command: .squareTerminal
    case .fileChange: .pencil
    case .webSearch, .browser: .globe
    case .integration: .plug
    case .subagent: .bot
    case .plan: .listChecks
    case .other: .wrench
    }
  }

  /// One clause of the run's sentence ("已运行 2 条命令"), live or settled (chat.toolRun.*).
  func clause(_ count: Int, live: Bool) -> String {
    let stem: String
    switch self {
    case .read: stem = "Read"
    case .search: stem = "Search"
    case .listFiles: stem = "ListFiles"
    case .command: stem = "Unknown"
    case .fileChange: stem = "FileChange"
    case .webSearch: stem = "WebSearch"
    case .integration: stem = "McpToolCall"
    case .subagent: stem = "SubAgentActivity"
    case .other: stem = "Other"
    case .browser:
      return count == 1
        ? Self.word(live ? "liveBrowserOnce" : "settledBrowserOnce", live ? "Using the browser" : "Used the browser")
        : String.localizedStringWithFormat(Self.word(live ? "liveBrowserTimes" : "settledBrowserTimes", "%lld"), count)
    case .plan:
      return count == 1
        ? Self.word(live ? "liveTodoListOnce" : "settledTodoListOnce", live ? "Updating the plan" : "Updated the plan")
        : String.localizedStringWithFormat(Self.word(live ? "liveTodoListTimes" : "settledTodoListTimes", "%lld"), count)
    }
    // The catalog keeps i18next's _one/_other pair as one key with plural variations.
    let key = (live ? "live" : "settled") + stem
    return String.localizedStringWithFormat(Self.word(key, "%lld"), count)
  }

  private static func word(_ key: String, _ fallback: String) -> String {
    Bundle.main.localizedString(forKey: "chat.toolRun.\(key)", value: fallback, table: nil)
  }

  /// The run's sentence: its categories in first-use order, joined as the official copy joins them.
  static func sentence(for calls: [TranscriptItem.ToolCall], live: Bool) -> String {
    var order: [ToolCategory] = []
    var counts: [ToolCategory: Int] = [:]
    for call in calls {
      let category = of(call)
      if counts[category] == nil { order.append(category) }
      counts[category, default: 0] += 1
    }
    let clauses = order.map { $0.clause(counts[$0] ?? 0, live: live) }
    switch clauses.count {
    case 0: return ""
    case 1: return clauses[0]
    case 2: return String(format: word("pair", "%1$@ and %2$@"), clauses[0], clauses[1])
    default:
      let head = clauses.dropLast().joined(separator: Self.separator)
      return String(format: word("list", "%1$@, and %2$@"), head, clauses.last!)
    }
  }

  /// The catalogs put a space after the Chinese mark, which already has its own.
  private static var separator: String {
    let mark = word("separator", ", ")
    return mark.hasPrefix("、") ? "、" : mark
  }

  /// The icon a run shows: its one shared category's, else the generic wrench.
  static func icon(for calls: [TranscriptItem.ToolCall]) -> Lucide {
    let categories = Set(calls.map(of))
    return categories.count == 1 ? categories.first!.icon : .wrench
  }
}

/// One quiet activity line: a muted icon, the words, a spinner while it runs,
/// and a chevron when it opens. A step waiting on the person turns amber.
/// The thread down a turn's activity (connected rows, as iGhostVT draws them): a hairline above and below a
/// row's icon, drawn where the row before or after it is also activity, so a run of calls, thoughts and notes
/// reads as one line with its steps on it. Opened thoughts and calls continue it on their own rails.
final class TimelineRails {
  private let up = UIView()
  private let down = UIView()

  /// Adds the rails to `view`, centred on an icon `iconSize` wide at the row's leading margin and on `anchor`.
  init(in view: UIView, iconSize: CGFloat, centeredOn anchor: NSLayoutYAxisAnchor) {
    for rail in [up, down] {
      rail.backgroundColor = Palette.borderSubtle
      rail.isHidden = true
      rail.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(rail)
    }
    let x = Spacing.lg + 7
    NSLayoutConstraint.activate([
      up.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: x),
      up.widthAnchor.constraint(equalToConstant: 1),
      up.topAnchor.constraint(equalTo: view.topAnchor),
      up.bottomAnchor.constraint(equalTo: anchor, constant: -(iconSize / 2 + 4)),
      down.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: x),
      down.widthAnchor.constraint(equalToConstant: 1),
      down.topAnchor.constraint(equalTo: anchor, constant: iconSize / 2 + 4),
      down.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
  }

  func show(up joinsAbove: Bool, down joinsBelow: Bool) {
    up.isHidden = !joinsAbove
    down.isHidden = !joinsBelow
  }
}

final class ActivityRowView: UIView {
  private var rails: TimelineRails?
  private let icon = LucideView(.wrench, size: 15, strokeWidth: 2, color: Palette.textMuted)
  private let label = TextLabel(size: ChatProse.metaSize, color: Palette.textSecondary, lines: 1)
  private let detail = TextLabel(size: ChatProse.metaSize, color: Palette.textMuted, lines: 1)
  /// What went wrong, in the failure colour.
  private let mark = TextLabel(size: ChatProse.metaSize, color: Palette.statusRed, lines: 1)
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let chevron = LucideView(.chevronRight, size: 13, strokeWidth: 2, color: Palette.textMuted)

  var wrapsText = false

  init() {
    super.init(frame: .zero)
    spinner.transform = CGAffineTransform(scaleX: 0.65, y: 0.65)
    spinner.hidesWhenStopped = true
    detail.lineBreakMode = .byTruncatingTail
    detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    // A long sentence gives way before what went wrong does.
    label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    mark.setContentCompressionResistancePriority(.required, for: .horizontal)
    let row = UIStackView(arrangedSubviews: [spinner, icon, label, detail, mark, chevron, UIView()])
    row.spacing = Spacing.sm
    row.alignment = .center
    row.setCustomSpacing(4, after: spinner)
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.topAnchor.constraint(equalTo: topAnchor, constant: 7),
      row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
    ])
    rails = TimelineRails(in: self, iconSize: 15, centeredOn: row.centerYAnchor)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Joins this row to the activity above and below it.
  func connect(up: Bool, down: Bool) { rails?.show(up: up, down: down) }

  func show(icon glyph: Lucide, text: String, detail extra: String? = nil, failure: String? = nil, running: Bool, attention: Bool = false, opens: Bool = true, expanded: Bool = false) {
    icon.icon = glyph
    icon.color = attention ? Palette.statusAmber : failure != nil ? Palette.statusRed : Palette.textMuted
    mark.text = failure
    mark.isHidden = failure == nil
    label.numberOfLines = wrapsText ? 0 : 1
    label.font = .systemFont(ofSize: ChatProse.metaSize)
    label.text = text
    label.textColor = attention ? Palette.statusAmber : Palette.textSecondary
    detail.text = extra
    detail.isHidden = (extra ?? "").isEmpty
    // A running line swaps its icon for the spinner, in the same slot.
    if running { spinner.startAnimating() } else { spinner.stopAnimating() }
    icon.isHidden = running
    chevron.isHidden = !opens
    chevron.transform = expanded ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
    accessibilityLabel = [text, extra, failure].compactMap { $0 }.joined(separator: ", ")
    accessibilityTraits = opens ? .button : .staticText
    isAccessibilityElement = true
  }
}

/// A finished thought, opened in place under its row: the muted reasoning text.
final class ThoughtTextView: UIView {
  private let label = TextLabel(size: ChatProse.metaSize, color: Palette.textMuted, lines: 0)

  init() {
    super.init(frame: .zero)
    let rule = UIView()
    rule.backgroundColor = Palette.borderSubtle
    rule.translatesAutoresizingMaskIntoConstraints = false
    addSubview(rule)
    addSubview(label)
    NSLayoutConstraint.activate([
      rule.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg + 7),
      rule.widthAnchor.constraint(equalToConstant: 1),
      rule.topAnchor.constraint(equalTo: topAnchor),
      rule.bottomAnchor.constraint(equalTo: bottomAnchor),
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg + 23),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// The row should re-measure: a streaming thought grew a line.
  var onHeightChange: (() -> Void)?
  private var identity: String?
  private var full: [Character] = []
  private var shown = 0
  private var link: CADisplayLink?
  private var lastHeight: CGFloat = 0

  /// Reasoning arrives in pieces that start and end with blank lines; drawn as is, the gaps between pieces
  /// pile up. Each piece shows trimmed, with at most one blank line between its paragraphs. While the thought
  /// is still being written, what arrives types out over a moment instead of landing as a block.
  func show(_ text: String, id: String, streaming: Bool) {
    let target = Array(
      text.trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: "\n[ \t]*(\n[ \t]*)+", with: "\n\n", options: .regularExpression))
    let grew = id == identity && target.count > shown && target.starts(with: full.prefix(shown))
    identity = id
    full = target
    if streaming && grew {
      if link == nil {
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.add(to: .main, forMode: .common)
        self.link = link
      }
    } else {
      stop()
      shown = full.count
      label.text = String(full)
    }
  }

  @objc private func step() {
    let remaining = full.count - shown
    guard remaining > 0, window != nil else {
      stop()
      shown = full.count
      label.text = String(full)
      return
    }
    // About a third of a second for whatever is pending, never slower than a couple of characters a frame.
    shown += max(2, Int((Double(remaining) / 20).rounded(.up)))
    shown = min(shown, full.count)
    label.text = String(full.prefix(shown))
    let height = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height
    if abs(height - lastHeight) > 0.5 {
      lastHeight = height
      invalidateIntrinsicContentSize()
      onHeightChange?()
    }
    if shown == full.count { stop() }
  }

  private func stop() {
    link?.invalidate()
    link = nil
  }
}
