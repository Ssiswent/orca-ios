import OrcaCore
import UIKit

/// What the composer is completing: a slash command at the start, or an @ file mention under the cursor
/// (MobileNativeChatComposer's command and file pickers).
enum ComposerToken: Equatable {
  case command(query: String, range: NSRange)
  case file(query: String, range: NSRange)
  /// `$name`, the way Codex names a skill.
  case skill(query: String, range: NSRange)

  var range: NSRange {
    switch self {
    case .command(_, let range), .file(_, let range), .skill(_, let range): range
    }
  }

  /// The token the cursor sits in, if any: `/word` as the whole first word, or `@path` after a space. A mention holds
  /// spaces while `keepsOpen` says its words still name something.
  static func at(_ text: String, cursor: Int, keepsOpen: ((_ query: String, _ start: Int) -> Bool)? = nil) -> ComposerToken? {
    let ns = text as NSString
    guard cursor <= ns.length else { return nil }
    let before = ns.substring(to: cursor)
    // A slash command is the message's first word, still being typed.
    if before.hasPrefix("/"), !before.contains(where: \.isWhitespace) {
      return .command(query: String(before.dropFirst()), range: NSRange(location: 0, length: cursor))
    }
    if let start = mentionStart(before as NSString, end: cursor) { return mention(before, from: start) }
    let space = ns.rangeOfCharacter(from: .whitespacesAndNewlines, options: .backwards, range: NSRange(location: 0, length: cursor))
    let from = space.location == NSNotFound ? 0 : NSMaxRange(space)
    if cursor > from, ns.character(at: from) == 0x24 {
      return .skill(
        query: ns.substring(with: NSRange(location: from + 1, length: cursor - from - 1)), range: NSRange(location: from, length: cursor - from))
    }
    let last = (before as NSString).range(of: "@", options: .backwards)
    guard let keepsOpen, last.location != NSNotFound, let start = mentionStart(before as NSString, end: last.location + 1),
      case .file(let query, let range) = mention(before, from: start), query.count <= 80, query.first?.isWhitespace == false,
      !query.contains(where: \.isNewline), keepsOpen(query, start)
    else { return nil }
    return .file(query: query, range: range)
  }

  private static func mention(_ before: String, from start: Int) -> ComposerToken {
    let ns = before as NSString
    return .file(query: ns.substring(from: start + 1), range: NSRange(location: start, length: ns.length - start))
  }

  /// The first `@` of the unspaced run ending at `end` that starts a mention: after a space, or after a script written
  /// without them. A later one belongs to its path (`@assets/a@2x`).
  private static func mentionStart(_ text: NSString, end: Int) -> Int? {
    let space = text.rangeOfCharacter(from: .whitespacesAndNewlines, options: .backwards, range: NSRange(location: 0, length: end))
    let from = space.location == NSNotFound ? 0 : NSMaxRange(space)
    let run = text.substring(with: NSRange(location: from, length: end - from))
    let trigger = /(^|[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}ー，。！？、：；（）【】《》「」『』“”‘’…—])@/
    guard let found = run.firstMatch(of: trigger) else { return nil }
    return from + run[..<found.range.upperBound].utf16.count - 1
  }
}

/// The list over the composer while a command or mention is being typed: a glass card of up to five rows,
/// each an icon, a name and a muted line; tapping one fills it in.
final class ChatSuggestionPanel: UIView, UITableViewDataSource, UITableViewDelegate {
  struct Row: Equatable {
    enum Trailing: Equatable {
      case words(String)
      /// A button beside the row, its own press.
      case button(String, Lucide)
    }

    var icon: Lucide
    /// A bot's picture, in the icon's place.
    var bot: Bot?
    var title: String
    var detail: String?
    /// What replaces the typed token.
    var insert: String
    /// The skill's file, when the pick names one.
    var skill: PickedSkill?
    /// What picking a bot's row does.
    var mention: BotMentionPick?
    var trailing: Trailing?
    /// The other computer a bot runs on, beside its name, and the session its picture is read through.
    var place: String?
    var home: UUID?
    var isDimmed = false
    var isEnabled = true
  }

  struct Group: Equatable {
    var title: String?
    var rows: [Row]
  }

  var onPick: ((Row) -> Void)?
  /// The button at a row's end.
  var onButton: ((Row) -> Void)?
  /// The computer the bots' own pictures are read from.
  weak var host: HostSession?
  private let glass = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
  private let table = UITableView(frame: .zero, style: .plain)
  private var groups: [Group] = []
  private var height: NSLayoutConstraint!
  private static let rowHeight: CGFloat = 48
  private static let headerHeight: CGFloat = 28

  init() {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    glass.cornerConfiguration = .uniformCorners(radius: .fixed(Radius.surface))
    glass.clipsToBounds = true
    glass.translatesAutoresizingMaskIntoConstraints = false
    addSubview(glass)
    table.backgroundColor = .clear
    table.separatorStyle = .none
    table.rowHeight = Self.rowHeight
    table.sectionHeaderTopPadding = 0
    table.sectionFooterHeight = 0
    table.dataSource = self
    table.delegate = self
    table.keyboardDismissMode = .none
    table.register(SuggestionCell.self, forCellReuseIdentifier: "row")
    table.translatesAutoresizingMaskIntoConstraints = false
    glass.contentView.addSubview(table)
    height = glass.heightAnchor.constraint(equalToConstant: 0)
    NSLayoutConstraint.activate([
      glass.topAnchor.constraint(equalTo: topAnchor),
      glass.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.sm),
      glass.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      glass.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      height,
    ])
    table.pin(to: glass.contentView)
    isHidden = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ rows: [Row]) { show(groups: [Group(rows: rows)]) }

  func show(groups: [Group]) {
    let groups = groups.filter { !$0.rows.isEmpty }
    // The same rows again keep where the list was scrolled to.
    guard groups != self.groups || isHidden != groups.isEmpty else { return }
    self.groups = groups
    isHidden = self.groups.isEmpty
    var shown = 0
    var room: CGFloat = 8
    for group in self.groups where shown < 5 {
      if group.title != nil { room += Self.headerHeight }
      room += CGFloat(min(group.rows.count, 5 - shown)) * Self.rowHeight
      shown += group.rows.count
    }
    height.constant = room
    table.contentInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
    table.reloadData()
    if !self.groups.isEmpty { table.setContentOffset(CGPoint(x: 0, y: -4), animated: false) }
  }

  func numberOfSections(in tableView: UITableView) -> Int { groups.count }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { groups[section].rows.count }

  func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
    groups[section].title == nil ? 0 : Self.headerHeight
  }

  func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    guard let title = groups[section].title else { return nil }
    let header = UIView()
    let label = TextLabel(title, size: 12, weight: .medium, color: Palette.textMuted)
    label.accessibilityTraits = .header
    header.addSubview(label)
    label.pin(to: header, insets: .init(top: 8, left: 14, bottom: 2, right: 14))
    return header
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let row = groups[indexPath.section].rows[indexPath.row]
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath) as! SuggestionCell
    cell.show(row, host: row.home.flatMap { AppModel.shared.session(for: $0) } ?? host)
    cell.onButton = { [weak self] in
      Haptics.select()
      self?.onButton?(row)
    }
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: false)
    let row = groups[indexPath.section].rows[indexPath.row]
    guard row.isEnabled else { return }
    UISelectionFeedbackGenerator().selectionChanged()
    onPick?(row)
  }
}

private final class SuggestionCell: UITableViewCell {
  var onButton: (() -> Void)?
  private let icon = LucideView(.fileText, size: 16, strokeWidth: 2, color: Palette.textSecondary)
  private let picture = BotAvatarView(size: 20, circular: true)
  private let title = TextLabel(size: 15, weight: .medium)
  private let detail = TextLabel(size: 12, color: Palette.textMuted)
  private let place = UIStackView()
  private let placeName = TextLabel(size: 12, color: Palette.textMuted)
  private let time = TextLabel(size: 12, color: Palette.textMuted)
  private let button = UIButton(configuration: .plain())

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    backgroundColor = .clear
    place.spacing = 4
    let server = LucideView(.server, size: 12, strokeWidth: 2, color: Palette.textMuted)
    place.addArrangedSubview(server)
    place.addArrangedSubview(placeName)
    place.alignment = .center
    title.setContentHuggingPriority(.required, for: .horizontal)
    let name = UIStackView(arrangedSubviews: [title, place])
    name.spacing = 6
    let words = UIStackView(arrangedSubviews: [name, detail])
    words.alignment = .leading
    words.axis = .vertical
    words.spacing = 2
    let leading = UIView()
    for view in [icon, picture] {
      view.translatesAutoresizingMaskIntoConstraints = false
      leading.addSubview(view)
      view.centerXAnchor.constraint(equalTo: leading.centerXAnchor).isActive = true
      view.centerYAnchor.constraint(equalTo: leading.centerYAnchor).isActive = true
    }
    leading.widthAnchor.constraint(equalToConstant: 20).isActive = true
    for label in [title, detail, placeName] {
      label.numberOfLines = 1
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    time.setContentHuggingPriority(.required, for: .horizontal)
    button.configuration?.imagePlacement = .trailing
    button.configuration?.imagePadding = 2
    button.configuration?.contentInsets = .init(top: 0, leading: Spacing.md, bottom: 0, trailing: 14)
    button.configuration?.baseForegroundColor = Palette.textMuted
    button.configuration?.titleTextAttributesTransformer = .init { incoming in
      var outgoing = incoming
      outgoing.font = .systemFont(ofSize: 13)
      return outgoing
    }
    button.setContentHuggingPriority(.required, for: .horizontal)
    button.setContentCompressionResistancePriority(.required, for: .horizontal)
    button.addAction(UIAction { [weak self] _ in self?.onButton?() }, for: .primaryActionTriggered)
    let row = UIStackView(arrangedSubviews: [leading, time, button])
    row.spacing = 10
    let holder = UIView()
    holder.addSubview(words)
    words.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      words.leadingAnchor.constraint(equalTo: holder.leadingAnchor), words.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
      words.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
    ])
    row.insertArrangedSubview(holder, at: 1)
    contentView.addSubview(row)
    row.translatesAutoresizingMaskIntoConstraints = false
    trailing = row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14), trailing,
      row.topAnchor.constraint(equalTo: contentView.topAnchor), row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
    ])
  }

  private var trailing: NSLayoutConstraint!

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ row: ChatSuggestionPanel.Row, host: HostSession?) {
    icon.icon = row.icon
    icon.isHidden = row.bot != nil
    picture.isHidden = row.bot == nil
    if let bot = row.bot { picture.show(bot, session: host) }
    title.text = row.title
    let isBright = row.isEnabled && !row.isDimmed
    title.textColor = isBright ? Palette.textPrimary : Palette.textMuted
    picture.alpha = isBright ? 1 : 0.5
    place.isHidden = row.place == nil
    place.alpha = isBright ? 1 : 0.5
    placeName.text = row.place
    detail.text = row.detail
    detail.isHidden = row.detail?.isEmpty ?? true
    selectionStyle = row.isEnabled ? .default : .none
    var spoken = [row.title, row.place, row.detail].compactMap(\.self)
    time.isHidden = true
    button.isHidden = true
    trailing.constant = -14
    switch row.trailing {
    case .words(let words)?:
      time.isHidden = false
      time.text = words
      spoken.append(words)
    case .button(let words, let image)?:
      button.isHidden = false
      trailing.constant = 0
      button.configuration?.title = words
      button.configuration?.image = image.image(size: 14, strokeWidth: 2)
    case nil: break
    }
    isAccessibilityElement = true
    accessibilityLabel = spoken.joined(separator: ", ")
    accessibilityTraits = row.isEnabled ? .button : [.button, .notEnabled]
    accessibilityCustomActions =
      if case .button(let words, _)? = row.trailing {
        [UIAccessibilityCustomAction(name: words) { [weak self] _ in
          self?.onButton?()
          return true
        }]
      } else { nil }
  }
}
