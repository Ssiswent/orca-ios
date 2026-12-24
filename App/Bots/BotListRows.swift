import OrcaCore
import UIKit

/// A group chat among the bots: its members' faces, its name, and its newest post or how many are in it.
struct BotGroupRowConfiguration: UIContentConfiguration {
  let group: BotGroup
  let session: HostSession
  var hostName: String?
  var inset: CGFloat = Spacing.lg

  func makeContentView() -> UIView & UIContentView { BotListRowView(configuration: self) }
  func updated(for state: UIConfigurationState) -> BotGroupRowConfiguration { self }

  @MainActor var members: [Bot] { group.members.compactMap { session.bot(id: $0.botId) } }

  @MainActor var line: String {
    let text = group.latest.map { post in
      let author = post.authorName ?? String(localized: "bots.groups.you", defaultValue: "You")
      return "\(author): \(MarkdownPreview.plain(post.text))"
    } ?? String(
      localized: "bots.groups.memberAgents", defaultValue: "\(group.members.count + (group.remoteMembers?.count ?? 0)) agents")
    return [hostName, text].compactMap { $0 }.joined(separator: " · ")
  }

  /// The room's state is its busiest seat's.
  @MainActor var face: BotRowFacts.Face {
    guard session.connectionState == .connected else { return .asleep }
    let seats = Set(group.members.compactMap(\.seat).map(ChatPane.key))
    let agents = session.worktrees.flatMap(\.agents).filter { seats.contains($0.paneKey) }
    let now = Date().timeIntervalSince1970 * 1000
    if agents.contains(where: { $0.asksOwner(now: now) }) { return .ask }
    return agents.contains { $0.state == "working" } ? .working : .idle
  }
}

/// One of a desktop's sidebar folders: its tile and name; folded, its first members' faces.
struct BotFolderRowConfiguration: UIContentConfiguration {
  let folder: BotFolder
  let title: String
  let faces: [(Bot, HostSession)]
  let count: Int
  let hasGroup: Bool
  let folded: Bool
  let unread: Bool

  func makeContentView() -> UIView & UIContentView { BotListRowView(configuration: self) }
  func updated(for state: UIConfigurationState) -> BotFolderRowConfiguration { self }
}

private final class BotListRowView: RowContentView, UIContentView {
  private let face = BotFaceView(size: .row)
  private let tile = UIView()
  private let tileImage = UIImageView()
  private let tileText = TextLabel(size: 13, weight: .semibold, alignment: .center)
  private let title = TextLabel(size: 15)
  private let line = TextLabel(size: 13, color: Palette.textMuted)
  private let time = TextLabel(size: 12, color: Palette.textMuted, tabular: true)
  private let faces = UIStackView()
  private let chevron = UIImageView()
  private var leading: NSLayoutConstraint!

  var configuration: UIContentConfiguration { didSet { apply() } }

  init(configuration: UIContentConfiguration) {
    self.configuration = configuration
    super.init(frame: .zero)
    tile.layer.cornerRadius = 9
    tileImage.contentMode = .center
    for view in [tile, tileImage, tileText] as [UIView] { view.translatesAutoresizingMaskIntoConstraints = false }
    tile.addSubview(tileImage)
    tile.addSubview(tileText)
    tileImage.pin(to: tile)
    tileText.pin(to: tile)
    let text = UIStackView(arrangedSubviews: [title, line])
    text.axis = .vertical
    text.spacing = 3
    text.alignment = .leading
    faces.spacing = -6
    chevron.tintColor = Palette.textMuted
    let trailing = UIStackView(arrangedSubviews: [faces, time, chevron])
    trailing.spacing = Spacing.sm
    trailing.alignment = .center
    trailing.setContentHuggingPriority(.required, for: .horizontal)
    trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
    for view in [title, line] {
      view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    time.setContentCompressionResistancePriority(.required, for: .horizontal)
    for view in [face, tile, text, trailing] as [UIView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }
    leading = face.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg - 4)
    NSLayoutConstraint.activate([
      leading,
      heightAnchor.constraint(greaterThanOrEqualToConstant: 62),
      { let hug = heightAnchor.constraint(equalToConstant: 62); hug.priority = .defaultLow; return hug }(),
      face.centerYAnchor.constraint(equalTo: centerYAnchor),
      tile.centerXAnchor.constraint(equalTo: face.centerXAnchor), tile.centerYAnchor.constraint(equalTo: centerYAnchor),
      tile.widthAnchor.constraint(equalToConstant: 32), tile.heightAnchor.constraint(equalToConstant: 32),
      text.leadingAnchor.constraint(equalTo: face.trailingAnchor, constant: 10),
      text.centerYAnchor.constraint(equalTo: centerYAnchor),
      text.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: Spacing.sm),
      text.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -Spacing.sm),
      trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    apply()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func apply() {
    isAccessibilityElement = true
    if let group = configuration as? BotGroupRowConfiguration {
      leading.constant = group.inset - 4
      face.isHidden = false
      tile.isHidden = true
      face.show(group.members, session: group.session, face: group.face)
      title.text = group.group.name
      title.textColor = group.face == .asleep ? Palette.textSecondary : Palette.textPrimary
      title.font = .systemFont(ofSize: 15, weight: group.face == .ask ? .medium : .regular)
      line.text = group.line
      time.text = RelativeTime.short(group.group.latest?.at)
      time.isHidden = false
      faces.isHidden = true
      chevron.isHidden = true
      accessibilityLabel = [group.group.name, group.session.name, group.line].joined(separator: ", ")
      accessibilityTraits = .button
    } else if let folder = configuration as? BotFolderRowConfiguration {
      leading.constant = Spacing.lg - 4
      face.isHidden = true
      tile.isHidden = false
      let color = folder.folder.color.flatMap(BotAvatarView.color) ?? Palette.textSecondary
      tile.backgroundColor = color.withAlphaComponent(0.15)
      tileImage.tintColor = color
      tileText.textColor = color
      tileImage.image = nil
      tileText.text = nil
      switch folder.folder.icon {
      case .text(let text): tileText.text = text
      case .lucide(let name): tileImage.image = BotFolder.glyph(name).image(size: 17, strokeWidth: 2)
      case nil: tileImage.image = Lucide.layers.image(size: 17, strokeWidth: 2)
      }
      title.text = folder.title
      title.textColor = Palette.textPrimary
      title.font = .systemFont(ofSize: 15, weight: folder.folded && folder.unread ? .medium : .regular)
      line.text = folder.hasGroup
        ? String(localized: "home.bots.waits.items", defaultValue: "\(folder.count) items")
        : String(localized: "bots.groups.memberCount", defaultValue: "\(folder.count) bots")
      time.isHidden = true
      faces.isHidden = !folder.folded
      for view in faces.arrangedSubviews { view.removeFromSuperview() }
      if folder.folded {
        for (bot, session) in folder.faces.prefix(3) {
          let avatar = BotAvatarView(size: 20, circular: true)
          avatar.show(bot, session: session)
          faces.addArrangedSubview(avatar)
        }
        if folder.count > 3 {
          let more = TextLabel("  +\(folder.count - 3)", size: 12, color: Palette.textMuted, tabular: true)
          faces.addArrangedSubview(more)
          faces.setCustomSpacing(Spacing.sm, after: faces.arrangedSubviews[faces.arrangedSubviews.count - 2])
        }
      }
      chevron.isHidden = false
      chevron.image = (folder.folded ? Lucide.chevronRight : Lucide.chevronDown).image(size: 14)
      accessibilityLabel = [folder.title, line.text].compactMap { $0 }.joined(separator: ", ")
      accessibilityTraits = .button
      accessibilityExpandedStatus = folder.folded ? .collapsed : .expanded
    }
  }
}

extension BotFolder {
  /// A desktop folder's icon by the name it stores (home/bots/MobileHomeBotFolderRow.tsx FOLDER_ICONS).
  private static let glyphs: [String: Lucide] = [
    "Megaphone": .megaphone, "Telescope": .telescope, "Heart": .heart, "Star": .star, "Lightbulb": .lightbulb, "Music": .music,
    "Camera": .camera, "Coffee": .coffee, "Shield": .shield, "Compass": .compass, "Brain": .brain, "Terminal": .terminal,
    "Cloud": .cloud, "House": .house, "Puzzle": .puzzle, "CalendarDays": .calendarDays, "Clock": .clock, "Mail": .mail,
    "MessagesSquare": .messagesSquare, "Users": .users, "Contact": .contact, "ClipboardList": .clipboardList, "Target": .target,
    "Flag": .flag, "Bookmark": .bookmark, "GraduationCap": .graduationCap, "Newspaper": .newspaper, "NotebookPen": .notebookPen,
    "ShoppingCart": .shoppingCart, "Wallet": .wallet, "Landmark": .landmark, "TrendingUp": .trendingUp, "Plane": .plane,
    "MapPin": .mapPin, "Sun": .sun, "Moon": .moon, "Headphones": .headphones, "Film": .film, "Gamepad2": .gamepad2,
    "Gift": .gift, "Leaf": .leaf, "Mountain": .mountain, "Flame": .flame, "Zap": .zap, "KeyRound": .keyRound, "Lock": .lock,
    "HeartPulse": .heartPulse, "Dumbbell": .dumbbell, "Languages": .languages, "Search": .search, "Network": .network,
    "Workflow": .workflow, "MapPinned": .mapPinned, "PenTool": .penTool, "Mic": .mic, "Radio": .radio, "Bell": .bell,
    "Truck": .truck, "ShoppingBag": .shoppingBag, "Trophy": .trophy, "Folder": .folder, "FolderOpen": .folderOpen,
    "Package": .package, "Rocket": .rocket, "Globe": .globe, "Database": .database, "Server": .server, "Bot": .bot, "Box": .box,
    "Braces": .braces, "Cpu": .cpu, "Smartphone": .smartphone, "Palette": .palette, "Wrench": .wrench, "Sparkles": .sparkles,
    "Layers": .layers, "Laptop": .laptop, "Monitor": .monitor, "FileText": .fileText, "Blocks": .blocks, "Settings": .settings2,
    "Flask": .flaskConical, "Code": .codeXml, "Book": .bookOpen, "Chart": .chartColumn,
  ]

  static func glyph(_ name: String) -> Lucide { glyphs[name] ?? .layers }
}
