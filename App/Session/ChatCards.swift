import OrcaCore
import UIKit

/// What one of Orca's own rows in a chat draws: a line, or a card that waits on the person
/// (MobileNativeChatNotificationRow.tsx, MobileChatCard.tsx).
struct ChatCardLook: Equatable {
  enum Mark: Equatable {
    case icon(Lucide)
    /// A connector's logo.
    case source(String)
    case bot(Bot)
    /// A bot that isn't made yet.
    case face(mascot: String?, name: String)
    case status(BotItem.Status)
    case remote(URL)
    case spinner
  }
  enum Tone: Equatable { case muted, red, amber, green }
  struct Button: Equatable {
    enum Style: Equatable { case filled, quiet, plain }
    var id: String
    var title: String
    var style = Style.quiet
    var enabled = true
    var busy = false
  }
  /// One line inside a card: something to tick, a step, or a finding.
  struct Entry: Equatable {
    var id: String?
    var mark: Mark
    var tone = Tone.muted
    var title: String
    var detail: String?
    var isOn: Bool?
    var trailing: Button?
    /// Names the lines under it.
    var isHeader = false
  }

  var mark: Mark
  var tone = Tone.muted
  var isCard = false
  /// Said over a card's title.
  var heading: String?
  var title: String
  /// After a line's title.
  var preview: String?
  var warning: String?
  var warningIsAmber = false
  /// A card's words; `<b>` marks a name to look for.
  var text: String?
  var entries: [Entry] = []
  var note: String?
  var problem: String?
  var problemIsAmber = false
  var buttons: [Button] = []
  /// The whole row opens something.
  var opens = false
}

extension ChatCardLook.Tone {
  var color: UIColor {
    switch self {
    case .muted: Palette.textMuted
    case .red: Palette.statusRed
    case .amber: Palette.statusAmber
    case .green: Palette.statusGreen
    }
  }
}

/// A mark at a fixed size: a glyph, a logo, an item's status, a picture from the web, or a spinner.
final class ChatCardMarkView: UIView {
  private let icon: LucideView
  private let image = UIImageView()
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let size: CGFloat
  private var remote: URL?
  private static let pictures = NSCache<NSURL, UIImage>()

  init(size: CGFloat) {
    self.size = size
    icon = LucideView(.info, size: size, strokeWidth: 2, color: Palette.textMuted)
    super.init(frame: .zero)
    image.contentMode = .scaleAspectFit
    image.tintColor = Palette.textMuted
    image.layer.cornerRadius = Radius.mark
    image.clipsToBounds = true
    spinner.transform = CGAffineTransform(scaleX: size / 20, y: size / 20)
    for view in [icon, image, spinner] as [UIView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
      NSLayoutConstraint.activate([
        view.centerXAnchor.constraint(equalTo: centerXAnchor),
        view.centerYAnchor.constraint(equalTo: centerYAnchor),
      ])
    }
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: size), heightAnchor.constraint(equalToConstant: size),
      image.widthAnchor.constraint(equalToConstant: size), image.heightAnchor.constraint(equalToConstant: size),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ mark: ChatCardLook.Mark, tone: ChatCardLook.Tone) {
    remote = nil
    icon.isHidden = true
    image.isHidden = true
    if mark == .spinner { spinner.startAnimating() } else { spinner.stopAnimating() }
    switch mark {
    case .icon(let glyph):
      icon.isHidden = false
      icon.icon = glyph
      icon.color = tone.color
    case .source(let source):
      image.isHidden = false
      image.image = ConnectorMark.image(source, size: size)
    case .bot(let bot):
      image.isHidden = false
      image.image = BotAvatarView.picture(of: bot, size: size)
    case .face(let mascot, let name):
      image.isHidden = false
      image.image = BotAvatarView.picture(mascot: mascot, name: name, size: size)
    case .status(let status):
      image.isHidden = false
      image.image = BotItemStatusText.glyph(status, size: size - 2)
    case .remote(let url):
      image.isHidden = false
      load(url)
    case .spinner: break
    }
  }

  private func load(_ url: URL) {
    if let known = Self.pictures.object(forKey: url as NSURL) {
      image.image = known
      return
    }
    remote = url
    image.image = Lucide.plug.image(size: size)
    Task { [weak self] in
      guard let (data, _) = try? await URLSession.shared.data(from: url), let picture = UIImage(data: data) else { return }
      Self.pictures.setObject(picture, forKey: url as NSURL)
      if self?.remote == url { self?.image.image = picture }
    }
  }
}

/// One or more looks of a row, one under another.
final class ChatCardView: UIView, AnswerBlock {
  /// Which look, which of its actions (`open` for the row itself), and the control to point a menu at.
  var onAction: ((Int, String, UIView) -> Void)?
  private let stack = UIStackView()
  private var parts: [ChatCardPart] = []
  private lazy var sides = [
    stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
    stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
  ]

  /// `inset` leaves the transcript's edge around it; inside an answer or a sheet there is one already.
  init(inset: Bool = true) {
    super.init(frame: .zero)
    stack.axis = .vertical
    stack.spacing = Spacing.sm
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    if !inset { sides.forEach { $0.constant = 0 } }
    let bottom = stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.xs)
    bottom.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate(sides + [stack.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.xs), bottom])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ looks: [ChatCardLook]) {
    for (index, look) in looks.enumerated() {
      if index == parts.count {
        let part = ChatCardPart()
        part.onAction = { [weak self] id, source in self?.onAction?(index, id, source) }
        parts.append(part)
        stack.addArrangedSubview(part)
      }
      parts[index].show(look)
    }
    while parts.count > max(1, looks.count) { parts.removeLast().removeFromSuperview() }
  }

  func height(width: CGFloat) -> CGFloat {
    bounds.size.width = width
    setNeedsLayout()
    layoutIfNeeded()
    return ceil(
      systemLayoutSizeFitting(
        CGSize(width: width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
      ).height)
  }
}

private final class ChatCardPart: UIControl {
  var onAction: ((String, UIView) -> Void)?
  private let mark = ChatCardMarkView(size: 15)
  private let heading = TextLabel(size: Typography.metaSize + 1, color: Palette.textMuted)
  private let title = TextLabel(size: Typography.bodySize, color: Palette.textSecondary, lineHeight: 20)
  private let text = TextLabel(size: Typography.bodySize, color: Palette.textSecondary, lineHeight: 20, lines: 0)
  private let entries = UIStackView()
  private let note = TextLabel(size: Typography.metaSize + 1, color: Palette.textMuted, lines: 0)
  private let problem = TextLabel(size: Typography.metaSize + 1, color: Palette.statusRed, lines: 0)
  private let buttons = ChatCardButtons()
  private let chevron = LucideView(.chevronRight, size: 13, strokeWidth: 2, color: Palette.textMuted)
  private lazy var column = UIStackView(arrangedSubviews: [heading, title, text, entries, note, problem, buttons])
  private var shown: ChatCardLook?
  private lazy var padding = [
    mark.leadingAnchor.constraint(equalTo: leadingAnchor),
    column.topAnchor.constraint(equalTo: topAnchor),
    column.bottomAnchor.constraint(equalTo: bottomAnchor),
    chevron.trailingAnchor.constraint(equalTo: trailingAnchor),
  ]

  init() {
    super.init(frame: .zero)
    layer.cornerRadius = Radius.surface
    layer.cornerCurve = .continuous
    column.axis = .vertical
    column.spacing = Spacing.xs
    column.translatesAutoresizingMaskIntoConstraints = false
    entries.axis = .vertical
    entries.spacing = Spacing.xxs
    buttons.onPress = { [weak self] id, source in self?.onAction?(id, source) }
    for view in [mark, column, chevron] as [UIView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }
    addAction(
      UIAction { [weak self] _ in
        guard let self, self.shown?.opens == true else { return }
        self.onAction?("open", self)
      }, for: .touchUpInside)
    NSLayoutConstraint.activate(
      padding + [
        mark.topAnchor.constraint(equalTo: column.topAnchor, constant: 3),
        column.leadingAnchor.constraint(equalTo: mark.trailingAnchor, constant: Spacing.sm),
        chevron.leadingAnchor.constraint(equalTo: column.trailingAnchor, constant: Spacing.sm),
        chevron.centerYAnchor.constraint(equalTo: mark.centerYAnchor),
      ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isHighlighted: Bool {
    didSet { alpha = isHighlighted && shown?.opens == true ? 0.6 : 1 }
  }

  /// The row takes every tap its own controls don't.
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard let hit = super.hitTest(point, with: event) else { return nil }
    return hit is UIControl ? hit : self
  }

  func show(_ look: ChatCardLook) {
    guard shown != look else { return }
    let before = shown
    shown = look
    mark.show(look.mark, tone: look.tone)
    heading.text = look.heading
    heading.isHidden = look.heading == nil
    title.font = .systemFont(ofSize: Typography.bodySize, weight: .medium)
    title.textColor = look.isCard ? Palette.textPrimary : Palette.textSecondary
    title.numberOfLines = look.isCard ? 0 : 1
    let after = [(look.preview, Palette.textMuted), (look.warning, look.warningIsAmber ? Palette.statusAmber : Palette.statusRed)]
      .compactMap { words, color in words.flatMap { $0.isEmpty ? nil : ("  " + $0, color) } }
    title.runs = [(look.title, look.isCard ? Palette.textPrimary : Palette.textSecondary)] + after
    text.runs = look.text.map(Self.emphasised)
    text.isHidden = (look.text ?? "").isEmpty
    note.text = look.note
    note.isHidden = (look.note ?? "").isEmpty
    problem.text = look.problem
    problem.textColor = look.problemIsAmber ? Palette.statusAmber : Palette.statusRed
    problem.isHidden = (look.problem ?? "").isEmpty
    if before?.entries != look.entries { fill(look.entries) }
    entries.isHidden = look.entries.isEmpty
    buttons.show(look.buttons)
    buttons.isHidden = look.buttons.isEmpty
    chevron.isHidden = !look.opens
    backgroundColor = look.isCard ? Palette.bgRaised : .clear
    let inset = look.isCard ? Spacing.md : 0
    for (constraint, sign) in zip(padding, [1, 1, -1, -1] as [CGFloat]) { constraint.constant = inset * sign }
    column.setCustomSpacing(Spacing.sm, after: text)
    column.setCustomSpacing(Spacing.sm, after: entries)
    column.setCustomSpacing(Spacing.sm, after: note)
    column.setCustomSpacing(Spacing.sm, after: problem)
    let plain = !look.isCard && look.buttons.isEmpty && look.entries.isEmpty
    isAccessibilityElement = plain
    accessibilityTraits = look.opens ? .button : .staticText
    accessibilityLabel = [look.title, look.preview, look.warning].compactMap { $0 }.joined(separator: ", ")
    spoken.accessibilityLabel = [
      look.heading, look.title, look.preview, look.warning, look.text?.replacing(/<\/?b>/, with: ""), look.note, look.problem,
    ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    spoken.accessibilityTraits = look.opens ? .button : .staticText
    accessibilityElements = plain ? nil : [spoken] + ([entries, buttons] as [UIView]).filter { !$0.isHidden }
  }

  /// VoiceOver hears a card's words as one, then its lines and buttons.
  private lazy var spoken = ChatCardSpoken(self) { [weak self] in
    guard let self, self.shown?.opens == true else { return false }
    self.onAction?("open", self)
    return true
  }

  /// "Press <b>Create</b>" with the name standing out.
  static func emphasised(_ words: String) -> [(String, UIColor)] {
    words.components(separatedBy: "<b>").enumerated().flatMap { index, piece -> [(String, UIColor)] in
      guard index > 0, let end = piece.range(of: "</b>") else { return [(piece, Palette.textSecondary)] }
      return [(String(piece[..<end.lowerBound]), Palette.textPrimary), (String(piece[end.upperBound...]), Palette.textSecondary)]
    }.filter { !$0.0.isEmpty }
  }

  private func fill(_ list: [ChatCardLook.Entry]) {
    entries.arrangedSubviews.forEach { $0.removeFromSuperview() }
    for entry in list {
      let row = ChatCardEntryView(entry)
      row.onPress = { [weak self] id, source in self?.onAction?(id, source) }
      entries.addArrangedSubview(row)
    }
  }
}

private final class ChatCardEntryView: UIControl {
  var onPress: ((String, UIView) -> Void)?

  init(_ entry: ChatCardLook.Entry) {
    super.init(frame: .zero)
    guard !entry.isHeader else {
      let title = TextLabel(entry.title, size: Typography.metaSize + 1, weight: .medium, color: Palette.textMuted)
      addSubview(title)
      title.pin(to: self, insets: UIEdgeInsets(top: Spacing.sm, left: 0, bottom: 0, right: 0))
      isUserInteractionEnabled = false
      return
    }
    let mark = ChatCardMarkView(size: 16)
    switch entry.isOn {
    case true?: mark.show(.icon(.squareCheck), tone: .muted)
    case false?: mark.show(.icon(.square), tone: .muted)
    case nil: mark.show(entry.mark, tone: entry.tone)
    }
    let title = TextLabel(entry.title, size: Typography.bodySize, color: Palette.textPrimary, lineHeight: 20, lines: 0)
    if entry.title.contains("<b>") { title.runs = ChatCardPart.emphasised(entry.title) }
    let detail = TextLabel(entry.detail, size: Typography.metaSize + 1, color: Palette.textMuted, lines: 0)
    detail.isHidden = (entry.detail ?? "").isEmpty
    let words = UIStackView(arrangedSubviews: [title, detail])
    words.axis = .vertical
    words.isUserInteractionEnabled = false
    mark.isUserInteractionEnabled = false
    let row = UIStackView(arrangedSubviews: [mark, words])
    row.spacing = Spacing.sm
    row.alignment = entry.detail == nil ? .center : .top
    row.translatesAutoresizingMaskIntoConstraints = false
    if let trailing = entry.trailing {
      let button = ChatCardButtons.button(trailing) { [weak self] source in self?.onPress?(trailing.id, source) }
      button.setContentHuggingPriority(.required, for: .horizontal)
      button.setContentCompressionResistancePriority(.required, for: .horizontal)
      row.addArrangedSubview(button)
      row.alignment = .center
    }
    row.isUserInteractionEnabled = entry.trailing != nil
    addSubview(row)
    NSLayoutConstraint.activate([
      row.topAnchor.constraint(equalTo: topAnchor, constant: 6), row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
      row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
    ])
    isAccessibilityElement = entry.trailing == nil
    accessibilityLabel = [entry.title.replacing(/<\/?b>/, with: ""), entry.detail].compactMap { $0 }.joined(separator: ", ")
    accessibilityTraits = entry.id == nil ? .staticText : entry.isOn == true ? [.button, .selected] : .button
    guard let id = entry.id else {
      isUserInteractionEnabled = entry.trailing != nil
      return
    }
    addAction(
      UIAction { [weak self] _ in
        guard let self else { return }
        self.onPress?(id, self)
      }, for: .touchUpInside)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }
}

private final class ChatCardSpoken: UIAccessibilityElement {
  private weak var card: UIView?
  private let press: () -> Bool

  init(_ card: UIView, press: @escaping () -> Bool) {
    self.card = card
    self.press = press
    super.init(accessibilityContainer: card)
  }

  override var accessibilityFrame: CGRect {
    get { card.map { UIAccessibility.convertToScreenCoordinates($0.bounds, in: $0) } ?? .zero }
    set {}
  }

  override func accessibilityActivate() -> Bool { press() }
}

/// A card's buttons, which go on to another line rather than shorten.
final class ChatCardButtons: UIView {
  var onPress: ((String, UIView) -> Void)?
  private var shown: [ChatCardLook.Button] = []
  private var views: [UIButton] = []
  private var measured: CGFloat = 0

  func show(_ list: [ChatCardLook.Button]) {
    guard list != shown else { return }
    shown = list
    views.forEach { $0.removeFromSuperview() }
    views = list.map { item in Self.button(item) { [weak self] source in self?.onPress?(item.id, source) } }
    views.forEach(addSubview)
    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  static func button(_ item: ChatCardLook.Button, press: @escaping (UIView) -> Void) -> UIButton {
    var configuration: UIButton.Configuration =
      switch item.style {
      case .filled: .filled()
      case .quiet: .gray()
      case .plain: .plain()
      }
    configuration.title = item.title
    configuration.titleLineBreakMode = .byTruncatingTail
    configuration.cornerStyle = .capsule
    configuration.buttonSize = .small
    configuration.showsActivityIndicator = item.busy
    if item.style == .filled {
      configuration.baseBackgroundColor = Palette.createActionFill
      configuration.baseForegroundColor = Palette.onCreateActionFill
    } else {
      configuration.baseForegroundColor = item.style == .plain ? Palette.textSecondary : Palette.textPrimary
    }
    let button = UIButton(configuration: configuration)
    button.isEnabled = item.enabled && !item.busy
    button.addAction(
      UIAction { [weak button] _ in
        guard let button else { return }
        press(button)
      }, for: .primaryActionTriggered)
    return button
  }

  private func arrange(_ width: CGFloat, place: (UIButton, CGRect) -> Void) -> CGFloat {
    var x: CGFloat = 0
    var y: CGFloat = 0
    var line: CGFloat = 0
    for view in views {
      let size = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      let fitted = CGSize(width: min(ceil(size.width), width), height: ceil(size.height))
      if x > 0, x + fitted.width > width {
        x = 0
        y += line + Spacing.sm
        line = 0
      }
      place(view, CGRect(origin: CGPoint(x: x, y: y), size: fitted))
      x += fitted.width + Spacing.sm
      line = max(line, fitted.height)
    }
    return y + line
  }

  override var intrinsicContentSize: CGSize {
    CGSize(width: UIView.noIntrinsicMetric, height: arrange(measured > 0 ? measured : 300) { _, _ in })
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    _ = arrange(bounds.width) { $0.frame = $1 }
    guard abs(measured - bounds.width) > 0.5 else { return }
    measured = bounds.width
    invalidateIntrinsicContentSize()
  }
}

// MARK: Sheets

/// What a row or card opens to: facts, quotes, findings and links, kept current while it is open.
final class ChatCardSheet: UITableViewController {
  enum Row {
    case text(String, UIColor = Palette.textPrimary)
    /// Folded to a few lines until opened.
    case long(String)
    case markdown(String)
    case fact(String, String)
    case entry(ChatCardLook.Mark, ChatCardLook.Tone, title: String, detail: String?, value: String?, open: (() -> Void)?)
    case action(String, busy: Bool = false, destructive: Bool = false, run: (UIView) -> Void)
    /// Ticked or not, or with a word for what a tap does; the sheet stays.
    case choice(String, detail: String?, value: String? = nil, isOn: Bool? = nil, run: (() -> Void)?)
  }
  struct Group {
    var header: String?
    var footer: String?
    var rows: [Row]
    init(_ rows: [Row]) { self.init(nil, footer: nil, rows) }
    init(_ header: String?, _ rows: [Row]) { self.init(header, footer: nil, rows) }
    init(_ header: String? = nil, footer: String?, _ rows: [Row]) {
      self.header = header
      self.footer = footer
      self.rows = rows
    }
  }

  private let read: () -> [Group]
  private let subtitle: () -> String?
  /// Choices over the rows, such as every run or only the ones that failed; `read` sees which is on.
  private let choices: UISegmentedControl?
  private var groups: [Group] = []
  private var unfolded: Set<IndexPath> = []
  private static let foldedLines = 4

  init(
    title: String, subtitle: @escaping @autoclosure () -> String? = nil, choices: [String] = [], onChoose: ((Int) -> Void)? = nil,
    groups: @escaping () -> [Group]
  ) {
    read = groups
    self.choices = choices.isEmpty ? nil : UISegmentedControl(items: choices)
    self.subtitle = subtitle
    super.init(style: .insetGrouped)
    self.title = title
    navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    self.choices?.selectedSegmentIndex = 0
    self.choices?.addAction(
      UIAction { [weak self] action in
        guard let control = action.sender as? UISegmentedControl else { return }
        onChoose?(control.selectedSegmentIndex)
        self?.setNeedsUpdateProperties()
      }, for: .valueChanged)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func inSheet() -> UIViewController {
    let nav = UINavigationController(rootViewController: self)
    nav.sheetPresentationController?.detents = [.medium(), .large()]
    nav.sheetPresentationController?.prefersGrabberVisible = true
    return nav
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
    tableView.register(ChatCardMarkdownCell.self, forCellReuseIdentifier: "markdown")
    if let choices { showChoices(choices) }
  }

  private func showChoices(_ control: UISegmentedControl) {
    let header = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 48))
    control.translatesAutoresizingMaskIntoConstraints = false
    header.addSubview(control)
    NSLayoutConstraint.activate([
      control.leadingAnchor.constraint(equalTo: header.layoutMarginsGuide.leadingAnchor),
      control.trailingAnchor.constraint(equalTo: header.layoutMarginsGuide.trailingAnchor),
      control.topAnchor.constraint(equalTo: header.topAnchor, constant: Spacing.sm),
    ])
    tableView.tableHeaderView = header
  }

  override func updateProperties() {
    super.updateProperties()
    groups = read().filter { !$0.rows.isEmpty }
    navigationItem.subtitle = subtitle()
    tableView.reloadData()
  }

  override func numberOfSections(in tableView: UITableView) -> Int { groups.count }
  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { groups[section].rows.count }
  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { groups[section].header }
  override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { groups[section].footer }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let row = groups[indexPath.section].rows[indexPath.row]
    if case .markdown(let words) = row {
      let cell = tableView.dequeueReusableCell(withIdentifier: "markdown", for: indexPath) as! ChatCardMarkdownCell
      cell.show(words)
      return cell
    }
    let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
    cell.accessoryType = .none
    cell.accessoryView = nil
    cell.selectionStyle = .none
    var content = UIListContentConfiguration.cell()
    switch row {
    case .text(let words, let color):
      content.text = words
      content.textProperties.color = color
    case .long(let words):
      content.text = words
      content.textProperties.numberOfLines = unfolded.contains(indexPath) ? 0 : Self.foldedLines
      cell.selectionStyle = .default
    case .fact(let name, let value):
      content = .valueCell()
      content.text = name
      content.secondaryText = value
    case .entry(let mark, let tone, let title, let detail, let value, let open):
      content = .subtitleCell()
      content.text = title
      content.secondaryText = detail
      content.secondaryTextProperties.color = Palette.textSecondary
      content.image = Self.image(mark, tone)
      content.imageProperties.tintColor = tone.color
      if let value {
        let label = TextLabel(value, size: Typography.metaSize + 1, color: Palette.textMuted)
        label.translatesAutoresizingMaskIntoConstraints = true
        label.sizeToFit()
        cell.accessoryView = label
      } else if open != nil {
        cell.accessoryType = .disclosureIndicator
      }
      if open != nil { cell.selectionStyle = .default }
    case .action(let title, let busy, let destructive, _):
      content.text = title
      content.textProperties.color = destructive ? Palette.statusRed : Palette.accentBlue
      cell.selectionStyle = .default
      if busy {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        cell.accessoryView = spinner
      }
    case .choice(let title, let detail, let value, let isOn, let run):
      content = .subtitleCell()
      content.text = title
      content.secondaryText = detail
      content.secondaryTextProperties.color = Palette.textSecondary
      cell.selectionStyle = run == nil ? .none : .default
      if isOn == true { cell.accessoryType = .checkmark }
      if let value {
        let label = TextLabel(value, size: Typography.metaSize + 1, color: run == nil ? Palette.textMuted : Palette.accentBlue)
        label.translatesAutoresizingMaskIntoConstraints = true
        label.sizeToFit()
        cell.accessoryView = label
      }
    case .markdown: break
    }
    cell.contentConfiguration = content
    return cell
  }

  private static func image(_ mark: ChatCardLook.Mark, _ tone: ChatCardLook.Tone) -> UIImage? {
    switch mark {
    case .icon(let glyph): glyph.image(size: 18).withRenderingMode(.alwaysTemplate)
    case .source(let source): ConnectorMark.image(source, size: 18).withTintColor(Palette.textSecondary, renderingMode: .alwaysOriginal)
    case .bot(let bot): BotAvatarView.picture(of: bot, size: 18)
    case .face(let mascot, let name): BotAvatarView.picture(mascot: mascot, name: name, size: 18)
    case .status(let status): BotItemStatusText.glyph(status, size: 14)
    case .remote: Lucide.plug.image(size: 18)
    case .spinner: nil
    }
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    switch groups[indexPath.section].rows[indexPath.row] {
    case .long:
      unfolded.formSymmetricDifference([indexPath])
      tableView.reloadRows(at: [indexPath], with: .automatic)
    case .entry(_, _, _, _, _, let open?): dismiss(animated: true, completion: open)
    case .action(_, let busy, _, let run):
      if !busy, let cell = tableView.cellForRow(at: indexPath) { run(cell) }
    case .choice(_, _, _, _, let run?): run()
    default: break
    }
  }

  override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint)
    -> UIContextMenuConfiguration?
  {
    let words: String
    switch groups[indexPath.section].rows[indexPath.row] {
    case .text(let text, _), .long(let text), .markdown(let text): words = text
    default: return nil
    }
    return UIContextMenuConfiguration(actionProvider: { _ in
      UIMenu(children: [
        UIAction(title: String(localized: "common.copy", defaultValue: "Copy"), image: UIImage(systemName: "doc.on.doc")) { _ in
          UIPasteboard.general.string = words
        }
      ])
    })
  }
}

private final class ChatCardMarkdownCell: UITableViewCell {
  private let body = ChatAnswerMarkdownView()
  private static let margin: CGFloat = 16

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    body.measures = true
    body.onOpenURL = { UIApplication.shared.open($0) }
    body.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(body)
    body.pin(to: contentView, insets: UIEdgeInsets(top: Spacing.md, left: Self.margin, bottom: Spacing.md, right: Self.margin))
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ words: String) { body.show(words, streaming: false, identity: words) }

  override func systemLayoutSizeFitting(
    _ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority, verticalFittingPriority vertical: UILayoutPriority
  ) -> CGSize {
    body.setWidth(targetSize.width - Self.margin * 2)
    return super.systemLayoutSizeFitting(targetSize, withHorizontalFittingPriority: horizontal, verticalFittingPriority: vertical)
  }
}

/// One thing to type or paste for a card: a key, an address a browser ended on, an answer in your own words.
final class ChatCardFieldSheet: UITableViewController, UITextFieldDelegate, UITextViewDelegate {
  struct Ask {
    var title: String
    var label: String?
    var placeholder: String
    var note: String?
    var button: String
    var secure = false
    /// Words rather than one line.
    var long = false
    var link: (title: String, open: () -> Void)?
  }

  private let ask: Ask
  /// Nil once it was taken, else why not.
  private let send: (String) async -> String?
  private let field = UITextField()
  private let words = UITextView()
  private var problem: String?
  private lazy var submit = UIBarButtonItem(title: ask.button, primaryAction: UIAction { [weak self] _ in self?.finish() })

  init(_ ask: Ask, send: @escaping (String) async -> String?) {
    self.ask = ask
    self.send = send
    super.init(style: .insetGrouped)
    title = ask.title
    navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    submit.style = .prominent
    submit.isEnabled = false
    navigationItem.rightBarButtonItem = submit
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func inSheet() -> UIViewController {
    let nav = UINavigationController(rootViewController: self)
    nav.sheetPresentationController?.detents = [.medium(), .large()]
    return nav
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
    field.placeholder = ask.placeholder
    field.isSecureTextEntry = ask.secure
    field.autocorrectionType = .no
    field.autocapitalizationType = .none
    field.textContentType = ask.secure ? .password : nil
    field.clearButtonMode = .whileEditing
    field.returnKeyType = .done
    field.delegate = self
    field.addAction(UIAction { [weak self] _ in self?.changed() }, for: .editingChanged)
    words.font = .preferredFont(forTextStyle: .body)
    words.backgroundColor = .clear
    words.textContainerInset = .init(top: Spacing.md, left: Spacing.md, bottom: Spacing.md, right: Spacing.md)
    words.accessibilityLabel = ask.placeholder
    words.delegate = self
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if ask.long { words.becomeFirstResponder() } else { field.becomeFirstResponder() }
  }

  private var typed: String { (ask.long ? words.text : field.text)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }

  private func changed() { submit.isEnabled = !typed.isEmpty }
  func textViewDidChange(_ textView: UITextView) { changed() }
  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    finish()
    return false
  }

  private func finish() {
    let text = typed
    guard !text.isEmpty, submit.isEnabled else { return }
    submit.isEnabled = false
    Task {
      if let refusal = await send(text) {
        problem = refusal
        submit.isEnabled = true
        tableView.reloadSections([0], with: .none)
        if ask.long { words.becomeFirstResponder() } else { field.becomeFirstResponder() }
      } else {
        dismiss(animated: true)
      }
    }
  }

  override func numberOfSections(in tableView: UITableView) -> Int { ask.link == nil ? 1 : 2 }
  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 1 }
  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { section == 0 ? ask.label : nil }
  override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
    section == 0 ? problem ?? ask.note : nil
  }

  override func tableView(_ tableView: UITableView, willDisplayFooterView view: UIView, forSection section: Int) {
    guard section == 0, problem != nil else { return }
    (view as? UITableViewHeaderFooterView)?.textLabel?.textColor = Palette.statusRed
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
    if indexPath.section == 1 {
      var content = UIListContentConfiguration.cell()
      content.text = ask.link?.title
      content.textProperties.color = Palette.accentBlue
      cell.contentConfiguration = content
      return cell
    }
    cell.selectionStyle = .none
    let input: UIView = ask.long ? words : field
    guard input.superview !== cell.contentView else { return cell }
    input.translatesAutoresizingMaskIntoConstraints = false
    cell.contentView.addSubview(input)
    input.pin(to: cell.contentView, insets: ask.long ? .zero : UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16))
    let height = input.heightAnchor.constraint(equalToConstant: ask.long ? 140 : 48)
    height.priority = UILayoutPriority(999)
    height.isActive = true
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    if indexPath.section == 1 { ask.link?.open() }
  }
}
