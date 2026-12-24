import OrcaCore
import UIKit

/// Every bot and room of the paired desktops for Feed's strip, asks first, then newest activity.
@MainActor
final class FeedBotStripModel {
  struct Row {
    enum Kind {
      case bot(Bot)
      case group(BotGroup)
      case shared(SharedAgents.Row)
    }

    let kind: Kind
    let session: HostSession
    let title: String
    let face: BotRowFacts.Face
    let offline: Bool
    let at: Double

    @MainActor var id: String {
      switch kind {
      case .bot(let bot): "\(session.host.id)/\(bot.id)"
      case .group(let group): "\(session.host.id)/group:\(group.id)"
      case .shared(let agent): "shared:\(agent.id)"
      }
    }

    /// The desktop it is on, or who shared it.
    @MainActor var place: String {
      if case .shared(let agent) = kind { agent.listing.ownerName } else { session.name }
    }

    @MainActor func open(from navigation: UINavigationController?) {
      switch kind {
      case .bot(let bot): BotDirectory.openRow(bot, in: session, from: navigation)
      case .group(let group):
        navigation?.pushViewController(BotGroupViewController(session: session, group: group), animated: true)
      case .shared(let agent): navigation?.pushViewController(SharedAgentViewController(row: agent), animated: true)
      }
    }
  }

  private static let totalKey = "feed.botsTotal"
  private static let guess = 6
  private let startedAt = Date()
  /// Settles once per launch; a later refresh or reconnect never brings placeholders back.
  private var settled = false

  func rows() -> [Row] {
    let now = Date().timeIntervalSince1970 * 1000
    var rows: [Row] = []
    for session in BotDirectory.sessions(AppModel.shared) {
      let offline = session.connectionState != .connected
      for bot in session.bots.bots {
        let facts = session.rowFacts(of: bot, now: now)
        rows.append(
          Row(
            kind: .bot(bot), session: session, title: bot.name, face: facts.face == .limited ? .idle : facts.face, offline: offline,
            at: max(facts.activityAt, bot.createdAt ?? 0)))
      }
      for group in session.botGroups {
        rows.append(
          Row(
            kind: .group(group), session: session, title: group.name,
            face: BotGroupRowConfiguration(group: group, session: session).face, offline: offline,
            at: group.latest?.at ?? group.createdAt))
      }
      for agent in AppModel.shared.sharedAgents.rows(on: session.host.id) {
        rows.append(
          Row(
            kind: .shared(agent), session: agent.session ?? session, title: agent.name, face: agent.isLive ? .idle : .asleep,
            offline: !agent.isLive, at: agent.bot.flatMap(SharedAgentText.activityAt) ?? 0))
      }
    }
    return rows.sorted {
      if ($0.face == .ask) != ($1.face == .ask) { return $0.face == .ask }
      return $0.at != $1.at ? $0.at > $1.at : $0.id < $1.id
    }
  }

  /// Grey stand-ins that keep the strip's room until the first read, as many as the last launch had.
  func placeholders(rows: Int) -> Int {
    if !settled {
      settled = Date().timeIntervalSince(startedAt) > Self.longestWait || !AppModel.shared.sessions.values.contains { session in
        switch session.connectionState {
        case .connecting, .handshaking: true
        // Its first try is about to begin.
        case .disconnected: Date().timeIntervalSince(startedAt) < Self.firstTry
        case .connected: session.botsAvailability == .loading
        default: false
        }
      }
    }
    if settled {
      UserDefaults.standard.set(rows, forKey: Self.totalKey)
      return 0
    }
    let last = UserDefaults.standard.object(forKey: Self.totalKey) as? Int ?? Self.guess
    return max(0, min(last, Self.guess) - rows)
  }

  /// A quick read never flashes them.
  var revealsPlaceholders: Bool { Date().timeIntervalSince(startedAt) > Self.revealDelay }
  static let revealDelay: TimeInterval = 0.3
  static let longestWait: TimeInterval = 6
  static let firstTry: TimeInterval = 1

  func isShown(_ hosts: [PairedHost]) -> Bool {
    guard !hosts.isEmpty else { return false }
    let count = rows().count
    return count > 0 || placeholders(rows: count) > 0
  }

  /// Names more than one desktop has, which then say theirs.
  static func shared(_ rows: [Row]) -> Set<String> {
    var places: [String: Set<String>] = [:]
    for row in rows {
      let place = if case .shared(let agent) = row.kind { agent.id } else { row.session.host.id.uuidString }
      places[name(row), default: []].insert(place)
    }
    return Set(places.filter { $0.value.count > 1 }.keys)
  }

  static func name(_ row: Row) -> String { row.title.trimmingCharacters(in: .whitespaces).lowercased() }
}

/// Feed's top strip (home/bots/MobileHomeBotStrip.tsx): each bot's face with its state, its name under it, and its
/// desktop's when two desktops have the same name.
final class FeedBotStripCell: UICollectionViewCell, UICollectionViewDelegate {
  private enum Item: Hashable {
    case row(String)
    case placeholder(Int)
  }

  static let tileWidth: CGFloat = 68
  var model: FeedBotStripModel? { didSet { setNeedsUpdateProperties() } }
  var onOpen: ((FeedBotStripModel.Row) -> Void)?
  /// The read settled with no bots to show.
  var onEmpty: (() -> Void)?
  private var waits = false
  private var rows: [String: FeedBotStripModel.Row] = [:]
  private var shared: Set<String> = []
  private var dataSource: UICollectionViewDiffableDataSource<Int, Item>!
  private let strip: UICollectionView = {
    let layout = UICollectionViewFlowLayout()
    layout.scrollDirection = .horizontal
    layout.minimumLineSpacing = Spacing.md
    layout.sectionInset = UIEdgeInsets(top: Spacing.sm, left: Spacing.lg, bottom: Spacing.sm, right: Spacing.lg)
    return UICollectionView(frame: .zero, collectionViewLayout: layout)
  }()
  private var height: NSLayoutConstraint!

  static func section() -> NSCollectionLayoutSection {
    let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(101))
    return NSCollectionLayoutSection(group: .vertical(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)]))
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    strip.backgroundColor = .clear
    strip.showsHorizontalScrollIndicator = false
    strip.alwaysBounceHorizontal = true
    strip.delegate = self
    contentView.addSubview(strip)
    strip.pin(to: contentView)
    height = strip.heightAnchor.constraint(equalToConstant: 101)
    height.priority = .init(999)
    height.isActive = true
    let tile = UICollectionView.CellRegistration<FeedBotTileCell, Item> { [weak self] cell, _, item in
      guard let self, case .row(let id) = item, let row = rows[id] else { return cell.showPlaceholder() }
      cell.show(row, desktop: shared.contains(FeedBotStripModel.name(row)) ? row.place : nil)
    }
    dataSource = UICollectionViewDiffableDataSource(collectionView: strip) { collection, indexPath, item in
      collection.dequeueConfiguredReusableCell(using: tile, for: indexPath, item: item)
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func updateProperties() {
    super.updateProperties()
    guard let model else { return }
    let list = model.rows()
    rows = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    shared = FeedBotStripModel.shared(list)
    let reveals = model.revealsPlaceholders
    let placeholders = model.placeholders(rows: list.count)
    if placeholders > 0, !waits {
      waits = true
      for delay in [FeedBotStripModel.revealDelay, FeedBotStripModel.longestWait] {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.05) { [weak self] in self?.setNeedsUpdateProperties() }
      }
    }
    if list.isEmpty, placeholders == 0 { onEmpty?() }
    // Two-line names keep one height, so a tile scrolling in moves nothing below.
    let tile = 64 + 5 + 16 + (shared.isEmpty ? 0 : 14) as CGFloat
    if height.constant != tile + Spacing.sm * 2 {
      height.constant = tile + Spacing.sm * 2
      (superview as? UICollectionView)?.collectionViewLayout.invalidateLayout()
    }
    (strip.collectionViewLayout as? UICollectionViewFlowLayout)?.itemSize = CGSize(width: Self.tileWidth, height: tile)
    var snapshot = NSDiffableDataSourceSnapshot<Int, Item>()
    snapshot.appendSections([0])
    snapshot.appendItems(list.map { .row($0.id) })
    if reveals { snapshot.appendItems((0..<placeholders).map { .placeholder($0) }) }
    snapshot.reconfigureItems(list.map { .row($0.id) })
    dataSource.apply(snapshot, animatingDifferences: false)
  }

  func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
    if case .row = dataSource.itemIdentifier(for: indexPath) { true } else { false }
  }

  func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    collectionView.deselectItem(at: indexPath, animated: false)
    guard case .row(let id) = dataSource.itemIdentifier(for: indexPath), let row = rows[id] else { return }
    Haptics.select()
    onOpen?(row)
  }
}

private final class FeedBotTileCell: UICollectionViewCell {
  private let face = BotFaceView(size: .strip)
  private let name = TextLabel(size: 12, lineHeight: 16, alignment: .center)
  private let desktop = TextLabel(size: 11, color: Palette.textMuted, lineHeight: 14, alignment: .center)
  private let circle = UIView()
  private let bar = UIView()

  override var isHighlighted: Bool { didSet { contentView.alpha = isHighlighted ? 0.6 : 1 } }

  override init(frame: CGRect) {
    super.init(frame: frame)
    desktop.lineBreakMode = .byTruncatingMiddle
    circle.layer.cornerRadius = 27
    bar.layer.cornerRadius = 5
    for view in [circle, bar] {
      view.backgroundColor = Palette.bgRaised
      view.translatesAutoresizingMaskIntoConstraints = false
    }
    for view in [circle, bar, face, name, desktop] as [UIView] { contentView.addSubview(view) }
    NSLayoutConstraint.activate([
      face.topAnchor.constraint(equalTo: contentView.topAnchor), face.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
      circle.centerXAnchor.constraint(equalTo: face.centerXAnchor), circle.centerYAnchor.constraint(equalTo: face.centerYAnchor),
      circle.widthAnchor.constraint(equalToConstant: 54), circle.heightAnchor.constraint(equalToConstant: 54),
      bar.topAnchor.constraint(equalTo: face.bottomAnchor, constant: 8), bar.centerXAnchor.constraint(equalTo: face.centerXAnchor),
      bar.widthAnchor.constraint(equalToConstant: 40), bar.heightAnchor.constraint(equalToConstant: 10),
      name.topAnchor.constraint(equalTo: face.bottomAnchor, constant: 5),
      name.leadingAnchor.constraint(equalTo: contentView.leadingAnchor), name.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      desktop.topAnchor.constraint(equalTo: name.bottomAnchor),
      desktop.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      desktop.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func showPlaceholder() {
    for view in [face, name, desktop] as [UIView] { view.isHidden = true }
    for view in [circle, bar] { view.isHidden = false }
    isAccessibilityElement = false
  }

  func show(_ row: FeedBotStripModel.Row, desktop host: String?) {
    for view in [face, name] as [UIView] { view.isHidden = false }
    for view in [circle, bar] { view.isHidden = true }
    switch row.kind {
    case .bot(let bot): face.show(bot, session: row.session, face: row.face)
    case .group(let group):
      face.show(BotGroupRowConfiguration(group: group, session: row.session).members, session: row.session, face: row.face)
    case .shared(let agent): face.show(agent.face, session: agent.session, face: row.face)
    }
    let loud = row.face == .ask || row.face == .unread
    name.font = .systemFont(ofSize: 12, weight: loud ? .semibold : .regular)
    name.textColor = loud ? Palette.textPrimary : Palette.textSecondary
    name.text = row.title
    desktop.text = host
    desktop.isHidden = host == nil
    let state: String? = switch row.face {
    case .ask: String(localized: "agents.sections.needsYou", defaultValue: "Needs you")
    case .working: String(localized: "agents.sections.working", defaultValue: "Working")
    case .unread: String(localized: "agents.list.unread", defaultValue: "Unread")
    case .asleep:
      row.offline
        ? String(localized: "agents.sections.offline", defaultValue: "Offline") : String(localized: "bots.row.paused", defaultValue: "Paused")
    default: nil
    }
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityLabel = [row.title, host, state].compactMap { $0 }.joined(separator: ", ")
  }
}
