import OrcaCore
import UIKit

/// A bot's picture (bots/MobileBotAvatar.tsx): the mascot on its tile colour, with the light rim on a dark
/// colour; otherwise its initial on the raised fill. Corners are a quarter of the size.
final class BotAvatarView: UIView {
  private let rim = UIImageView()
  private let mascot = UIImageView()
  private let letter = TextLabel(size: 14, weight: .semibold, alignment: .center)
  private let size: CGFloat
  /// The mascot's cell of its outfit's sheet.
  private let outfit = CALayer()
  private var upload: BotPictures.Key?

  static let defaultColor = UIColor(hex: 0xb3dbf4)

  /// `circular` as the lists draw it; a title or a card keeps the quarter corners.
  init(size: CGFloat, circular: Bool = false) {
    self.size = size
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    layer.cornerRadius = circular ? size / 2 : size / 4
    clipsToBounds = true
    for view in [rim, mascot] {
      view.translatesAutoresizingMaskIntoConstraints = false
      view.contentMode = .scaleAspectFill
      addSubview(view)
      view.pin(to: self)
    }
    outfit.frame = CGRect(x: 0, y: 0, width: size, height: size)
    outfit.isHidden = true
    outfit.actions = ["contents": NSNull(), "contentsRect": NSNull(), "hidden": NSNull()]
    layer.addSublayer(outfit)
    letter.font = .systemFont(ofSize: (size * 0.6).rounded(), weight: .semibold)
    addSubview(letter)
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: size), heightAnchor.constraint(equalToConstant: size),
      letter.centerXAnchor.constraint(equalTo: centerXAnchor), letter.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Every mascot, in the order the outfit sheets place them; ids are never renamed.
  static let allMascotIds = [
    "A1", "B1", "D1", "E1", "F1", "G1", "H1", "H2", "I1", "J1", "K2", "L2", "M1", "N1", "O1", "P3", "Q1", "R3", "S2", "T1",
  ]
  /// The ones a new picture is picked from; a bot that has the retired one keeps it.
  static let mascotIds = allMascotIds.filter { $0 != "S2" }
  static let outfits = [
    "tie", "detective", "hard-hat", "reviewer", "night-shift", "artist", "scientist", "party", "security",
  ]
  static let colors = [
    "#b3dbf4", "#ffffff", "#c9b8e8", "#f4c4cf", "#f8cfa8", "#f6e3a1", "#c5dfb5", "#b5e3d8", "#8fa3b8", "#3a3f4b", "#1f2126",
  ]

  /// A mascot on its default tile, before a bot has it.
  func show(mascot id: String) {
    guard Self.image(id) != nil else { return }
    show(mascot: id, color: nil, outfit: nil)
  }

  /// A name's first letter on the raised fill (bot-avatar-fallback.ts botInitial), for a bot from another app.
  func show(initialOf name: String) {
    backgroundColor = Palette.bgRaised
    mascot.image = nil
    rim.image = nil
    letter.isHidden = false
    letter.text = name.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "?"
  }

  /// `session` reads an uploaded picture from the bot's desktop; without it, or until it lands, the letter shows.
  func show(_ bot: Bot, session: HostSession? = nil) {
    upload = nil
    if let id = bot.mascotId, Self.image(id) != nil {
      show(mascot: id, color: bot.avatarColor, outfit: bot.avatarOutfit)
      return
    }
    // An emoji avatar draws itself; anything else falls back to the name's first letter.
    showLetter(bot.avatar.flatMap { $0.count <= 2 ? $0 : nil } ?? bot.name.first.map { String($0).uppercased() } ?? "?")
    guard let avatar = bot.avatar, avatar.count > 2, bot.mascotId == nil, let session else { return }
    let key = BotPictures.Key(hostId: session.host.id, botId: bot.id, avatar: avatar)
    upload = key
    if let picture = BotPictures.shared.picture(key) { return show(picture: picture) }
    Task { [weak self] in
      guard let picture = await BotPictures.shared.read(key, api: session.api), let self, self.upload == key else { return }
      self.show(picture: picture)
    }
  }

  func show(picture: UIImage) {
    mascot.image = picture
    rim.image = nil
    outfit.isHidden = true
    letter.isHidden = true
  }

  func show(mascot id: String, color hex: String?, outfit worn: String?) {
    let color = hex.flatMap(Self.color) ?? Self.defaultColor
    backgroundColor = color
    // The reviewer looks down at its page, so its sheet is the whole mascot.
    mascot.image = worn == "reviewer" ? nil : Self.image(id)
    rim.image = Self.isDark(color) ? Self.image("\(id)-rim") : nil
    letter.isHidden = true
    outfit.isHidden = true
    guard let worn, Self.outfits.contains(worn), let sheet = Self.image("outfit-\(worn)"),
      let index = Self.allMascotIds.firstIndex(of: id)
    else { return }
    let columns: CGFloat = 5
    let rows = CGFloat((Self.allMascotIds.count + 4) / 5)
    // Coral sits in the first column, so moving its hard hat right shows only empty space.
    let nudge: CGFloat = id == "G1" && worn == "hard-hat" ? 0.125 : 0
    outfit.contents = sheet.cgImage
    outfit.contentsRect = CGRect(
      x: (CGFloat(index % 5) - nudge) / columns, y: CGFloat(index / 5) / rows, width: 1 / columns, height: 1 / rows)
    outfit.isHidden = false
  }

  private func showLetter(_ text: String) {
    backgroundColor = Palette.bgRaised
    mascot.image = nil
    rim.image = nil
    outfit.isHidden = true
    letter.isHidden = false
    letter.text = text
  }

  /// A proposed bot's picture.
  static func picture(mascot: String?, name: String, size: CGFloat) -> UIImage {
    let view = BotAvatarView(size: size)
    if let mascot, image(mascot) != nil { view.show(mascot: mascot) } else { view.show(initialOf: name) }
    return view.rendered()
  }

  /// The bot's picture as an image, for a list row or a menu.
  static func picture(of bot: Bot, size: CGFloat, circular: Bool = false, session: HostSession? = nil) -> UIImage {
    let view = BotAvatarView(size: size, circular: circular)
    view.show(bot, session: session)
    return view.rendered()
  }

  private func rendered() -> UIImage {
    frame = CGRect(x: 0, y: 0, width: size, height: size)
    layoutIfNeeded()
    return UIGraphicsImageRenderer(bounds: bounds).image { layer.render(in: $0.cgContext) }.withRenderingMode(.alwaysOriginal)
  }

  private static var cache: [String: UIImage] = [:]

  private static func image(_ name: String) -> UIImage? {
    if let cached = cache[name] { return cached }
    guard let url = Bundle.main.url(forResource: name, withExtension: "webp"), let image = UIImage(contentsOfFile: url.path)
    else { return nil }
    cache[name] = image
    return image
  }

  static func color(_ hex: String) -> UIColor? {
    guard hex.hasPrefix("#"), hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
    return UIColor(hex: value)
  }

  /// shared/bots/bot-avatar-color.ts isDarkBotAvatarColor: relative luminance under 0.18.
  private static func isDark(_ color: UIColor) -> Bool {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
    color.getRed(&r, green: &g, blue: &b, alpha: nil)
    func channel(_ c: CGFloat) -> CGFloat { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b) < 0.18
  }
}

/// Uploaded bot pictures, read from the desktop that keeps them (`bots.avatar.read`), once per upload.
@MainActor
final class BotPictures {
  struct Key: Hashable {
    var hostId: UUID
    var botId: String
    var avatar: String
  }

  static let shared = BotPictures()
  private let pictures = NSCache<NSString, UIImage>()
  private var reads: [Key: Task<UIImage?, Never>] = [:]

  private func name(_ key: Key) -> NSString { "\(key.hostId)/\(key.botId)/\(key.avatar)" as NSString }

  func picture(_ key: Key) -> UIImage? { pictures.object(forKey: name(key)) }

  func read(_ key: Key, api: HostAPI) async -> UIImage? {
    if let picture = picture(key) { return picture }
    if let read = reads[key] { return await read.value }
    let read = Task { await api.botAvatar(botId: key.botId).flatMap(UIImage.init) }
    reads[key] = read
    let picture = await read.value
    reads[key] = nil
    if let picture { pictures.setObject(picture, forKey: name(key)) }
    return picture
  }
}

/// A bot in a list (bots/MobileBotHomeRow.tsx): its face with its state, its name over what it is doing or
/// asks, then how long ago.
struct BotRowConfiguration: UIContentConfiguration {
  let bot: Bot
  let session: HostSession
  let facts: BotRowFacts
  let online: Bool
  let line: String
  /// Told apart by its desktop when another row has its name.
  var hostName: String?
  /// Grouped rows sit 16 pt in from the group's edge; plain rows from the screen's.
  var inset: CGFloat = Spacing.lg
  /// Whether its chats show under it; nil draws no chevron.
  var unfolded: Bool? = nil
  var onToggle: (() -> Void)? = nil

  func makeContentView() -> UIView & UIContentView { BotRowView(configuration: self) }
  func updated(for state: UIConfigurationState) -> BotRowConfiguration { self }

  @MainActor static func make(bot: Bot, session: HostSession, hostName: String? = nil) -> BotRowConfiguration {
    let facts = session.rowFacts(of: bot)
    let online = session.connectionState == .connected
    return BotRowConfiguration(
      bot: bot, session: session, facts: facts, online: online, line: BotRowText.line(facts, bot: bot, online: online),
      hostName: hostName)
  }

  /// When it said what the row shows; an ask, a limit and a desktop that is away have no age.
  var at: Double? {
    if !online { return facts.activityAt > 0 ? facts.activityAt : nil }
    return facts.needsYou > 0 || facts.limit != nil ? nil : facts.line?.at
  }
}

final class BotRowView: RowContentView, UIContentView {
  private let face = BotFaceView(size: .row)
  private let name = TextLabel(size: 15)
  private let suggestions = UIStackView()
  private let suggestionCount = TextLabel(size: 11, color: Palette.textMuted, tabular: true)
  private let latest = TextLabel(size: 13, color: Palette.textMuted)
  private let time = TextLabel(size: 12, color: Palette.textMuted, tabular: true)
  private let fold = UIButton(type: .system)
  private var leading: NSLayoutConstraint!
  private var trailing: NSLayoutConstraint!

  var configuration: UIContentConfiguration { didSet { apply() } }

  init(configuration: BotRowConfiguration) {
    self.configuration = configuration
    super.init(frame: .zero)
    suggestions.addArrangedSubview(LucideView(.lightbulb, size: 12, strokeWidth: 2, color: Palette.textMuted))
    suggestions.addArrangedSubview(suggestionCount)
    suggestions.spacing = 2
    suggestions.alignment = .center
    let title = UIStackView(arrangedSubviews: [name, suggestions])
    title.spacing = 6
    title.alignment = .center
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let text = UIStackView(arrangedSubviews: [title, latest])
    text.axis = .vertical
    text.spacing = 3
    text.alignment = .leading
    text.translatesAutoresizingMaskIntoConstraints = false
    latest.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    time.translatesAutoresizingMaskIntoConstraints = false
    time.setContentCompressionResistancePriority(.required, for: .horizontal)
    time.setContentHuggingPriority(.required, for: .horizontal)
    fold.tintColor = Palette.textMuted
    fold.translatesAutoresizingMaskIntoConstraints = false
    fold.addAction(
      UIAction { [weak self] _ in
        UISelectionFeedbackGenerator().selectionChanged()
        (self?.configuration as? BotRowConfiguration)?.onToggle?()
      }, for: .primaryActionTriggered)
    for view in [face, text, time, fold] as [UIView] { addSubview(view) }
    leading = face.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg)
    trailing = time.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg)
    NSLayoutConstraint.activate([
      leading, trailing,
      heightAnchor.constraint(greaterThanOrEqualToConstant: 62),
      // Hug the 62 pt minimum; taller text pushes past it. Without it the height is open-ended.
      { let hug = heightAnchor.constraint(equalToConstant: 62); hug.priority = .defaultLow; return hug }(),
      face.centerYAnchor.constraint(equalTo: centerYAnchor),
      text.leadingAnchor.constraint(equalTo: face.trailingAnchor, constant: 10),
      text.centerYAnchor.constraint(equalTo: centerYAnchor),
      text.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: Spacing.sm),
      text.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -Spacing.sm),
      text.trailingAnchor.constraint(lessThanOrEqualTo: time.leadingAnchor, constant: -Spacing.sm),
      time.centerYAnchor.constraint(equalTo: title.centerYAnchor),
      // A 44 pt target around the 14 pt chevron, its glyph at the row's trailing edge.
      fold.widthAnchor.constraint(equalToConstant: 44),
      fold.heightAnchor.constraint(equalToConstant: 44),
      fold.centerXAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg - 7),
      fold.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    apply()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func apply() {
    guard let configuration = configuration as? BotRowConfiguration else { return }
    let facts = configuration.facts
    leading.constant = configuration.inset - 4
    face.show(configuration.bot, session: configuration.session, face: facts.face)
    name.text = configuration.bot.name
    let loud = facts.face == .ask || facts.face == .unread
    name.font = .systemFont(ofSize: 15, weight: loud ? .medium : .regular)
    name.textColor = facts.face == .asleep ? Palette.textSecondary : Palette.textPrimary
    suggestions.isHidden = facts.newSuggestions == 0
    suggestionCount.text = "\(facts.newSuggestions)"
    latest.text = [configuration.hostName, configuration.line].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    time.text = RelativeTime.short(configuration.at)
    fold.isHidden = configuration.unfolded == nil
    trailing.constant = configuration.unfolded == nil ? -Spacing.lg : -Spacing.lg - 22
    fold.setImage((configuration.unfolded == true ? Lucide.chevronDown : Lucide.chevronRight).image(size: 14), for: .normal)
    fold.accessibilityLabel = foldLabel(configuration)
    isAccessibilityElement = true
    accessibilityLabel = [
      configuration.bot.name, configuration.session.name,
      BotRowText.state(facts.face, bot: configuration.bot, online: configuration.online), configuration.line,
      facts.newSuggestions > 0
        ? String(localized: "bots.upNext.newInUpNext", defaultValue: "\(facts.newSuggestions) new in Suggestions") : nil,
    ].compactMap { $0 }.joined(separator: ", ")
    accessibilityCustomActions = configuration.unfolded == nil ? nil : [
      UIAccessibilityCustomAction(name: foldLabel(configuration)) { _ in
        configuration.onToggle?()
        return true
      }
    ]
  }

  private func foldLabel(_ configuration: BotRowConfiguration) -> String {
    configuration.unfolded == true
      ? String(localized: "bots.chats.fold", defaultValue: "Fold \(configuration.bot.name)")
      : String(localized: "bots.chats.unfold", defaultValue: "Unfold \(configuration.bot.name)")
  }
}
