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

  /// The token the cursor sits in, if any: `/word` as the whole first word, or `@path` after a space.
  static func at(_ text: String, cursor: Int) -> ComposerToken? {
    let ns = text as NSString
    guard cursor <= ns.length else { return nil }
    let before = ns.substring(to: cursor)
    // A slash command is the message's first word, still being typed.
    if before.hasPrefix("/"), !before.contains(where: \.isWhitespace) {
      return .command(query: String(before.dropFirst()), range: NSRange(location: 0, length: cursor))
    }
    // A mention starts after a space (or at the start) and runs to the cursor without one.
    let start = ns.rangeOfCharacter(from: .whitespacesAndNewlines, options: .backwards, range: NSRange(location: 0, length: cursor))
    let from = start.location == NSNotFound ? 0 : NSMaxRange(start)
    guard cursor > from else { return nil }
    let word = ns.substring(with: NSRange(location: from, length: cursor - from))
    let range = NSRange(location: from, length: cursor - from)
    return switch word.first {
    case "@": .file(query: String(word.dropFirst()), range: range)
    case "$": .skill(query: String(word.dropFirst()), range: range)
    default: nil
    }
  }
}

/// The list over the composer while a command or mention is being typed: a glass card of up to five rows,
/// each an icon, a name and a muted line; tapping one fills it in.
final class ChatSuggestionPanel: UIView, UITableViewDataSource, UITableViewDelegate {
  struct Row: Equatable {
    var icon: Lucide
    var title: String
    var detail: String?
    /// What replaces the typed token.
    var insert: String
    /// The skill's file, when the pick names one.
    var skill: PickedSkill?
    var isEnabled = true
  }

  struct Group: Equatable {
    var title: String?
    var rows: [Row]
  }

  var onPick: ((Row) -> Void)?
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
    table.register(UITableViewCell.self, forCellReuseIdentifier: "row")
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
    self.groups = groups.filter { !$0.rows.isEmpty }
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
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    var content = UIListContentConfiguration.subtitleCell()
    content.image = row.icon.image(size: 16, strokeWidth: 2)
    content.imageProperties.tintColor = Palette.textSecondary
    content.text = row.title
    content.textProperties.font = .systemFont(ofSize: 15, weight: .medium)
    content.textProperties.numberOfLines = 1
    content.secondaryText = row.detail
    content.secondaryTextProperties.font = .systemFont(ofSize: 12)
    content.secondaryTextProperties.color = Palette.textMuted
    content.secondaryTextProperties.numberOfLines = 1
    content.textToSecondaryTextVerticalPadding = 2
    content.directionalLayoutMargins = .init(top: 4, leading: 14, bottom: 4, trailing: 14)
    if !row.isEnabled { content.textProperties.color = Palette.textMuted }
    cell.contentConfiguration = content
    cell.selectionStyle = row.isEnabled ? .default : .none
    cell.backgroundColor = .clear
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
