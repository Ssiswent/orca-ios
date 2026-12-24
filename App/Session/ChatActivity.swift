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

/// What an activity line shows: its mark, its words, and its state or time at the end.
struct ActivityLook: Equatable {
  enum Badge: Equatable { case failed, passed, working, idle, asks }
  enum Value: Equatable {
    case text(String, failed: Bool)
    /// Epoch ms.
    case time(Double)
    /// Counts from the first; stands still once it has an end.
    case clock(from: Double, to: Double?)
  }

  var icon: Lucide
  /// Another agent's own mark, in the icon's place.
  var agent: String?
  var text: String
  var detail: String?
  var failure: String?
  var running: Bool
  var attention = false
  var opens = true
  var expanded = false
  var badge: Badge?
  /// How many messages the row stands for.
  var count = 0
  var value: Value?
  /// The person's words with an answer, under the line.
  var note: String?
  /// Not taken by the agent yet.
  var dimmed = false
  /// One of an opened group's rows.
  var indented = false
}

final class ActivityRowView: UIView {
  private var rails: TimelineRails?
  private let icon = LucideView(.wrench, size: 15, strokeWidth: 2, color: Palette.textMuted)
  private let logo = UIImageView()
  private let badge = EventBadgeView()
  private let label = TextLabel(size: ChatProse.metaSize, color: Palette.textSecondary, lines: 1)
  private let detail = TextLabel(size: ChatProse.metaSize, color: Palette.textMuted, lines: 1)
  /// What went wrong, in the failure colour.
  private let mark = TextLabel(size: ChatProse.metaSize, color: Palette.statusRed, lines: 1)
  private let value = TextLabel(size: ChatProse.metaSize - 1, color: Palette.textMuted, lines: 1, tabular: true)
  private let note = TextLabel(size: ChatProse.metaSize, color: Palette.textPrimary, lines: 0)
  private let noteBox = UIStackView()
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let chevron = LucideView(.chevronRight, size: 13, strokeWidth: 2, color: Palette.textMuted)
  private let endChevron = LucideView(.chevronRight, size: 13, strokeWidth: 2, color: Palette.textMuted)
  private let row: UIStackView
  private var leading: NSLayoutConstraint!
  private var clock: Timer?
  private var counting: (from: Double, to: Double?)?

  init() {
    row = UIStackView(arrangedSubviews: [spinner, icon, logo, label, detail, mark, chevron, UIView(), value, endChevron])
    super.init(frame: .zero)
    spinner.transform = CGAffineTransform(scaleX: 0.65, y: 0.65)
    spinner.hidesWhenStopped = true
    logo.contentMode = .scaleAspectFit
    logo.tintColor = Palette.textSecondary
    logo.setContentHuggingPriority(.required, for: .horizontal)
    detail.lineBreakMode = .byTruncatingTail
    detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    // A long sentence gives way before what went wrong or its time does.
    label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    mark.setContentCompressionResistancePriority(.required, for: .horizontal)
    value.setContentCompressionResistancePriority(.required, for: .horizontal)
    value.setContentHuggingPriority(.required, for: .horizontal)
    row.spacing = Spacing.sm
    row.alignment = .center
    row.setCustomSpacing(4, after: spinner)
    row.setCustomSpacing(4, after: value)
    row.isUserInteractionEnabled = false
    noteBox.isLayoutMarginsRelativeArrangement = true
    noteBox.directionalLayoutMargins = .init(top: 0, leading: 23, bottom: 0, trailing: 0)
    noteBox.addArrangedSubview(note)
    let column = UIStackView(arrangedSubviews: [row, noteBox])
    column.axis = .vertical
    column.spacing = Spacing.xs
    column.translatesAutoresizingMaskIntoConstraints = false
    badge.translatesAutoresizingMaskIntoConstraints = false
    addSubview(column)
    addSubview(badge)
    leading = column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg)
    NSLayoutConstraint.activate([
      column.topAnchor.constraint(equalTo: topAnchor, constant: 7),
      column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
      leading,
      column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      logo.widthAnchor.constraint(equalToConstant: 15),
      logo.heightAnchor.constraint(equalToConstant: 15),
      badge.centerXAnchor.constraint(equalTo: column.leadingAnchor, constant: 14),
      badge.centerYAnchor.constraint(equalTo: row.centerYAnchor, constant: 7),
    ])
    rails = TimelineRails(in: self, iconSize: 15, centeredOn: row.centerYAnchor)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Joins this row to the activity above and below it.
  func connect(up: Bool, down: Bool) { rails?.show(up: up, down: down) }

  var wrapsText = false

  func show(icon: Lucide, text: String, running: Bool, opens: Bool = true) {
    show(ActivityLook(icon: icon, text: text, running: running, opens: opens))
  }

  func show(_ look: ActivityLook) {
    // A reused row changes shape at once: a stack that hides a view inside the list's own animation can leave
    // it drawn where it was.
    UIView.performWithoutAnimation { draw(look) }
  }

  private func draw(_ look: ActivityLook) {
    label.numberOfLines = wrapsText ? 0 : 1
    leading.constant = look.indented ? Spacing.lg + 23 : Spacing.lg
    let picture = look.agent.flatMap { AgentMark.icon(for: $0)?.image(size: 15) ?? AgentMark.logo(for: $0, size: 15) }
    logo.image = picture
    logo.setHidden(picture == nil || look.running)
    icon.icon = look.icon
    icon.color = look.attention ? Palette.statusAmber : look.failure != nil ? Palette.statusRed : Palette.textMuted
    // A running line swaps its icon for the spinner, in the same slot.
    icon.setHidden(look.running || picture != nil)
    if look.running { spinner.startAnimating() } else { spinner.stopAnimating() }
    badge.show(look.running ? nil : look.badge, count: look.count)
    mark.text = look.failure
    mark.setHidden(look.failure == nil)
    label.text = look.text
    label.textColor = look.attention ? Palette.statusAmber : Palette.textSecondary
    detail.text = look.detail
    detail.setHidden((look.detail ?? "").isEmpty)
    note.text = look.note
    noteBox.setHidden((look.note ?? "").isEmpty)
    show(look.value)
    let atEnd = look.value != nil
    chevron.setHidden(!look.opens || atEnd)
    endChevron.setHidden(!look.opens || !atEnd)
    for view in [chevron, endChevron] { view.transform = look.expanded ? CGAffineTransform(rotationAngle: .pi / 2) : .identity }
    row.alpha = look.dimmed ? 0.55 : 1
    accessibilityLabel = [look.text, look.detail, look.failure, look.badge?.words, value.isHidden ? nil : value.text, look.note]
      .compactMap { $0 }.joined(separator: ", ")
    accessibilityTraits = look.opens ? .button : .staticText
    isAccessibilityElement = true
  }

  private func show(_ kind: ActivityLook.Value?) {
    counting = nil
    value.setHidden(kind == nil)
    value.textColor = Palette.textMuted
    switch kind {
    case .text(let words, let failed):
      value.text = words
      value.textColor = failed ? Palette.statusRed : Palette.textMuted
    case .time(let at): value.text = MessageClock.short(at)
    case .clock(let from, let to):
      counting = (from, to)
      count()
    case nil: value.text = nil
    }
    runClock()
  }

  private func count() {
    guard let (from, to) = counting else { return }
    value.text = WorkSummaryView.duration(max(1, Int(((to ?? Date().timeIntervalSince1970 * 1000) - from) / 1000)))
  }

  private func runClock() {
    let runs = window != nil && counting != nil && counting?.to == nil
    if !runs {
      clock?.invalidate()
      clock = nil
    } else if clock == nil {
      let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.count() } }
      RunLoop.main.add(timer, forMode: .common)
      clock = timer
    }
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    runClock()
  }
}

private extension UIView {
  /// A stack view counts each change, so the same value set twice inside an animation sticks.
  func setHidden(_ hidden: Bool) {
    if isHidden != hidden { isHidden = hidden }
  }
}

extension ActivityLook.Badge {
  var words: String? {
    switch self {
    case .failed: String(localized: "chat.eventRow.failed", defaultValue: "Failed")
    case .working: String(localized: "chat.eventRow.running", defaultValue: "Running")
    case .idle: String(localized: "components.native-chat.workerDock.idle", defaultValue: "Idle")
    case .asks: String(localized: "components.native-chat.workerDock.coordinator", defaultValue: "Waiting on coordinator")
    case .passed: nil
    }
  }
}

/// A state at the corner of a row's mark, or how many messages it stands for.
private final class EventBadgeView: UIView {
  private let disc = UIView()
  private let glyph = LucideView(.x, size: 6, strokeWidth: 4, color: Palette.bgBase)
  private let number = TextLabel(size: 8, weight: .semibold, color: Palette.bgBase, alignment: .center)

  init() {
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    // A ring of the page's own colour cuts it out of the mark behind it.
    backgroundColor = Palette.bgBase
    layer.cornerRadius = 5.5
    disc.layer.cornerRadius = 4.5
    for view in [disc, glyph, number] as [UIView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: 11),
      widthAnchor.constraint(greaterThanOrEqualToConstant: 11),
      disc.topAnchor.constraint(equalTo: topAnchor, constant: 1),
      disc.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
      disc.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
      disc.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
      glyph.centerXAnchor.constraint(equalTo: disc.centerXAnchor),
      glyph.centerYAnchor.constraint(equalTo: disc.centerYAnchor),
      number.centerYAnchor.constraint(equalTo: disc.centerYAnchor),
      number.leadingAnchor.constraint(equalTo: disc.leadingAnchor, constant: 2),
      number.trailingAnchor.constraint(equalTo: disc.trailingAnchor, constant: -2),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ badge: ActivityLook.Badge?, count: Int) {
    isHidden = badge == nil && count < 2
    let counts = count > 1
    number.isHidden = !counts
    number.text = counts ? "\(count)" : ""
    glyph.isHidden = counts || (badge != .failed && badge != .passed)
    glyph.icon = badge == .passed ? .check : .x
    disc.layer.borderWidth = !counts && badge == .idle ? 1.5 : 0
    disc.layer.borderColor = Palette.textMuted.resolvedColor(with: traitCollection).cgColor
    disc.backgroundColor =
      switch badge {
      case _ where counts: Palette.textMuted
      case .failed: Palette.statusRed
      case .passed: Palette.statusGreen
      case .working, .asks: Palette.statusAmber
      case .idle, nil: .clear
      }
  }
}

/// A finished thought, opened in place under its row: the muted reasoning text.
final class ThoughtTextView: UIView {
  /// The row should re-measure: a streaming thought grew a line.
  var onHeightChange: (() -> Void)?
  var onOpenURL: ((URL) -> Void)? { didSet { body.onOpenURL = onOpenURL } }
  var onOpenPath: ((String) -> Void)? { didSet { body.onOpenPath = onOpenPath } }

  private let body = ChatAnswerMarkdownView()
  private let scroll = UIScrollView()
  private lazy var height = scroll.heightAnchor.constraint(equalToConstant: 0)
  private var identity: String?
  /// Past this it scrolls in place: a long thought still being written must not run away with the chat.
  private static let tallest: CGFloat = 240
  private static let leading = Spacing.lg + 23

  init() {
    super.init(frame: .zero)
    let rule = UIView()
    rule.backgroundColor = Palette.borderSubtle
    rule.translatesAutoresizingMaskIntoConstraints = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.showsHorizontalScrollIndicator = false
    addSubview(rule)
    addSubview(scroll)
    scroll.addSubview(body)
    body.isMuted = true
    body.onHeightChange = { [weak self] in self?.grew() }
    height.priority = .init(999)
    NSLayoutConstraint.activate([
      rule.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg + 7),
      rule.widthAnchor.constraint(equalToConstant: 1),
      rule.topAnchor.constraint(equalTo: topAnchor),
      rule.bottomAnchor.constraint(equalTo: bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.leading),
      scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      scroll.topAnchor.constraint(equalTo: topAnchor, constant: 2),
      scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
      height,
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Reasoning arrives in pieces that start and end with blank lines; drawn as is, the gaps between pieces
  /// pile up. While the thought is still being written, what arrives types out over a moment.
  func show(_ text: String, id: String, streaming: Bool, measuring: Bool, width: CGFloat) {
    let words = text.replacingOccurrences(of: "\n[ \t]*(\n[ \t]*)+", with: "\n\n", options: .regularExpression)
    if id != identity { scroll.contentOffset = .zero }
    identity = id
    body.measures = measuring
    body.reveals = streaming && !measuring
    body.setWidth(width - Self.leading - Spacing.lg)
    body.show(words, streaming: streaming, identity: id, scale: 12 / 13)
    fit()
  }

  private func grew() {
    let before = height.constant
    let follows = scroll.contentOffset.y >= scroll.contentSize.height - scroll.bounds.height - 24
    fit()
    if follows, scroll.contentSize.height > height.constant { scroll.contentOffset.y = scroll.contentSize.height - height.constant }
    if abs(before - height.constant) > 0.5 { onHeightChange?() }
  }

  private func fit() {
    let natural = body.intrinsicContentSize.height
    height.constant = min(natural, Self.tallest)
    scroll.isScrollEnabled = natural > Self.tallest
    layoutBody(natural)
  }

  private func layoutBody(_ natural: CGFloat) {
    guard scroll.bounds.width > 0 else { return }
    body.frame = CGRect(x: 0, y: 0, width: scroll.bounds.width, height: natural)
    scroll.contentSize = body.frame.size
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    layoutBody(body.intrinsicContentSize.height)
  }
}

/// A question or approval: a half-height glass sheet that opens on its own when one
/// arrives, one question a page with its choices as glass buttons, single or multiple choice, its own words
/// when the question takes them (they replace the choices), Previous and Next, and Submit once every
/// question that needs an answer has one. Closing never answers; the transcript keeps a line to reopen it.
final class PromptSheetController: UIViewController, UITextViewDelegate {
  enum Response {
    case option(String)
    case answers([TranscriptItem.Answer])
  }

  private let item: TranscriptItem
  private let prompt: TranscriptItem.Prompt
  private let onAnswer: (Response) async -> String?
  /// The pages: the structured questions, or one made of the prompt itself.
  private let questions: [TranscriptItem.Question]
  private let structured: Bool
  private var page = 0
  private var picked: [String: [String]] = [:]
  private var typed: [String: String] = [:]
  private var submitting = false

  private let scroll = UIScrollView()
  private let stack = UIStackView()
  private let error = TextLabel(size: 14, color: Palette.statusRed, lines: 0)
  private var previousButton: UIBarButtonItem!
  private var nextButton: UIBarButtonItem!

  init?(item: TranscriptItem, onAnswer: @escaping (Response) async -> String?) {
    switch item.body {
    case .approval(let prompt), .question(let prompt): self.prompt = prompt
    default: return nil
    }
    self.item = item
    self.onAnswer = onAnswer
    structured = !prompt.questions.isEmpty
    questions =
      structured
      ? prompt.questions
      : [.init(id: "", text: prompt.title, header: nil, multiSelect: false, options: prompt.options, freeText: nil, skippable: false)]
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  var isApproval: Bool { if case .approval = item.body { true } else { false } }

  static func sheet(item: TranscriptItem, onAnswer: @escaping (Response) async -> String?) -> UIViewController? {
    guard let controller = PromptSheetController(item: item, onAnswer: onAnswer) else { return nil }
    let navigation = UINavigationController(rootViewController: controller)
    if let sheet = navigation.sheetPresentationController {
      // Half height on the system's glass sheet; drag up for long prompts.
      sheet.detents = [.medium(), .large()]
      sheet.prefersGrabberVisible = true
      sheet.prefersScrollingExpandsWhenScrolledToEdge = true
    }
    return navigation
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    // Clear, so the sheet's own Liquid Glass shows through.
    view.backgroundColor = .clear
    navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
      self?.dismiss(animated: true)
    })
    let submit = UIBarButtonItem(
      title: String(localized: "orcaios.chat.submit", defaultValue: "Submit"), style: .prominent, target: nil, action: nil)
    submit.primaryAction = UIAction(title: submit.title ?? "") { [weak self] _ in self?.submit() }
    navigationItem.rightBarButtonItem = submit
    previousButton = UIBarButtonItem(
      title: String(localized: "orcaios.chat.previous", defaultValue: "Previous"),
      primaryAction: UIAction { [weak self] _ in self?.turn(to: (self?.page ?? 1) - 1) })
    nextButton = UIBarButtonItem(
      title: String(localized: "orcaios.chat.next", defaultValue: "Next"),
      primaryAction: UIAction { [weak self] _ in self?.turn(to: (self?.page ?? 0) + 1) })
    toolbarItems = [previousButton, .flexibleSpace(), nextButton]

    scroll.alwaysBounceVertical = true
    scroll.keyboardDismissMode = .interactive
    scroll.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    scroll.pin(to: view)
    stack.axis = .vertical
    stack.spacing = Spacing.sm
    stack.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: Spacing.md),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Spacing.xl),
      stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: Spacing.lg),
      stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -Spacing.lg),
    ])
    draw()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    navigationController?.setToolbarHidden(questions.count < 2, animated: false)
  }

  // MARK: State

  private func answered(_ question: TranscriptItem.Question) -> Bool {
    let words = (typed[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return !(picked[question.id] ?? []).isEmpty || !words.isEmpty || (question.freeText?.allowEmpty == true && typed[question.id] != nil)
  }

  private var complete: Bool { questions.allSatisfy { answered($0) || $0.skippable } }

  private func turn(to index: Int) {
    guard questions.indices.contains(index) else { return }
    view.endEditing(true)
    page = index
    UISelectionFeedbackGenerator().selectionChanged()
    draw()
  }

  private func toggle(_ option: TranscriptItem.PromptOption, in question: TranscriptItem.Question) {
    guard !submitting else { return }
    UISelectionFeedbackGenerator().selectionChanged()
    var ids = picked[question.id] ?? []
    if question.multiSelect {
      if let at = ids.firstIndex(of: option.id) { ids.remove(at: at) } else { ids.append(option.id) }
    } else {
      ids = [option.id]
    }
    picked[question.id] = ids
    // A choice replaces typed words, as typed words replace choices.
    typed[question.id] = nil
    draw()
    // A single choice on a page that isn't the last moves on.
    if !question.multiSelect, page < questions.count - 1 {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.turn(to: (self?.page ?? 0) + 1) }
    }
  }

  func textViewDidChange(_ textView: UITextView) {
    let question = questions[page]
    typed[question.id] = textView.text
    if !textView.text.isEmpty, !(picked[question.id] ?? []).isEmpty {
      picked[question.id] = []
      // Redraw the choices without taking the keyboard away.
      for case let button as UIButton in stack.arrangedSubviews {
        if let option = question.options.first(where: { $0.id == button.accessibilityIdentifier }) {
          button.configuration = Self.optionLook(option, selected: false, multi: question.multiSelect)
        }
      }
    }
    textView.viewWithTag(9)?.isHidden = !textView.text.isEmpty
    updateBars()
  }

  // MARK: Drawing

  private func draw() {
    stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    let question = questions[page]
    title =
      questions.count > 1
      ? "\(page + 1) / \(questions.count)"
      : isApproval
        ? String(localized: "orcaios.chat.approvalTitle", defaultValue: "Needs your approval")
        : String(localized: "orcaios.chat.questionTitle", defaultValue: "Question")
    if let header = question.header, !header.isEmpty {
      stack.addArrangedSubview(TextLabel(header.uppercased(), size: 12, weight: .semibold, color: Palette.textMuted))
    }
    stack.addArrangedSubview(TextLabel(question.text, size: 19, weight: .semibold, lines: 0))
    if !structured, let detail = prompt.detail, !detail.isEmpty {
      let body = TextLabel(size: 15, color: Palette.textSecondary, lines: 0)
      body.text = detail
      stack.addArrangedSubview(body)
    }
    if question.multiSelect {
      stack.addArrangedSubview(
        TextLabel(String(localized: "orcaios.chat.chooseAny", defaultValue: "Choose any that apply"), size: 13, color: Palette.textMuted))
    }
    stack.setCustomSpacing(Spacing.md, after: stack.arrangedSubviews.last!)
    let chosen = picked[question.id] ?? []
    for option in question.options {
      let button = UIButton(
        configuration: Self.optionLook(option, selected: chosen.contains(option.id), multi: question.multiSelect),
        primaryAction: UIAction { [weak self] _ in self?.toggle(option, in: question) })
      button.accessibilityIdentifier = option.id
      button.accessibilityTraits = chosen.contains(option.id) ? [.button, .selected] : .button
      button.contentHorizontalAlignment = .leading
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
      stack.addArrangedSubview(button)
    }
    if let freeText = question.freeText {
      let field = UITextView()
      field.font = .systemFont(ofSize: 16)
      field.backgroundColor = Palette.bgRaised.withAlphaComponent(0.6)
      field.layer.cornerRadius = Radius.control
      field.layer.cornerCurve = .continuous
      field.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
      field.isScrollEnabled = false
      field.text = typed[question.id]
      field.delegate = self
      field.heightAnchor.constraint(greaterThanOrEqualToConstant: freeText.multiline ? 88 : 46).isActive = true
      let placeholder = UILabel()
      placeholder.text = freeText.placeholder ?? String(localized: "chat.ask.answerPlaceholder", defaultValue: "Type your answer")
      placeholder.textColor = Palette.textMuted
      placeholder.font = field.font
      placeholder.tag = 9
      placeholder.isHidden = !(field.text ?? "").isEmpty
      placeholder.translatesAutoresizingMaskIntoConstraints = false
      field.addSubview(placeholder)
      NSLayoutConstraint.activate([
        placeholder.leadingAnchor.constraint(equalTo: field.leadingAnchor, constant: 15),
        placeholder.topAnchor.constraint(equalTo: field.topAnchor, constant: 12),
      ])
      stack.setCustomSpacing(Spacing.md, after: stack.arrangedSubviews.last!)
      stack.addArrangedSubview(field)
    }
    error.isHidden = true
    stack.addArrangedSubview(error)
    updateBars()
  }

  private func updateBars() {
    previousButton.isEnabled = page > 0 && !submitting
    nextButton.isEnabled = page < questions.count - 1 && !submitting
    navigationItem.rightBarButtonItem?.isEnabled = complete && !submitting
  }

  /// An answer as a glass button; the picked one is the tinted, prominent glass.
  private static func optionLook(_ option: TranscriptItem.PromptOption, selected: Bool, multi: Bool) -> UIButton.Configuration {
    var look = selected ? UIButton.Configuration.prominentGlass() : UIButton.Configuration.glass()
    look.title = option.label
    look.subtitle = option.description
    look.titleAlignment = .leading
    look.cornerStyle = .large
    look.baseForegroundColor = selected ? .white : Palette.textPrimary
    if selected { look.baseBackgroundColor = Palette.accentBlue }
    let mark = multi ? (selected ? "checkmark.square.fill" : "square") : (selected ? "checkmark.circle.fill" : "circle")
    look.image = UIImage(systemName: mark)
    look.imagePadding = 12
    look.contentInsets = .init(top: 12, leading: 14, bottom: 12, trailing: 14)
    return look
  }

  // MARK: Submit

  /// Stays open while the answer travels; a refusal keeps every answer for a retry.
  private func submit() {
    guard complete, !submitting else { return }
    view.endEditing(true)
    let response: Response
    if structured {
      response = .answers(
        questions.compactMap { question in
          let words = (typed[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
          let ids = picked[question.id] ?? []
          if ids.isEmpty && words.isEmpty && typed[question.id] == nil { return nil }
          return .init(questionId: question.id, optionIds: words.isEmpty ? ids : [], other: words.isEmpty ? nil : words)
        })
    } else {
      guard let id = picked[""]?.first else { return }
      response = .option(id)
    }
    submitting = true
    updateBars()
    Task {
      if let refusal = await onAnswer(response) {
        submitting = false
        updateBars()
        error.text = refusal
        error.isHidden = false
        UINotificationFeedbackGenerator().notificationOccurred(.error)
      } else {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dismiss(animated: true)
      }
    }
  }
}
