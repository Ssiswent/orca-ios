import OrcaCore
import UIKit

/// Threads this phone put away; the desktop keeps every one (bots/closed-bot-group-threads-store.ts).
enum BotGroupClosedThreads {
  private static func key(_ hostId: String, _ groupId: String) -> String { "orca.closedGroupThreads.\(hostId).\(groupId)" }

  static func ids(hostId: String, groupId: String) -> Set<String> {
    Set(UserDefaults.standard.stringArray(forKey: key(hostId, groupId)) ?? [])
  }

  static func set(_ id: String, closed: Bool, hostId: String, groupId: String) {
    var ids = ids(hostId: hostId, groupId: groupId)
    if closed { ids.insert(id) } else { ids.remove(id) }
    UserDefaults.standard.set(ids.sorted(), forKey: key(hostId, groupId))
  }
}

/// The member waiting on the owner, over the composer; with several, a menu of them (bots/MobileBotGroupApprovalDock.tsx).
final class BotGroupPromptStrip: UIView {
  struct Waiting: Equatable {
    var seat: String
    var name: String
    var title: String
  }

  var onOpen: ((String) -> Void)?
  private let button = UIButton(configuration: .glass())
  private var shown: [Waiting] = []

  init() {
    super.init(frame: .zero)
    button.contentHorizontalAlignment = .leading
    button.configuration?.image = Lucide.messageSquareMore.image(size: 18)
    button.configuration?.imagePadding = Spacing.sm
    button.configuration?.titleLineBreakMode = .byTruncatingTail
    button.configuration?.subtitleLineBreakMode = .byTruncatingTail
    button.configuration?.baseForegroundColor = Palette.textPrimary
    button.configuration?.cornerStyle = .large
    button.preferredMenuElementOrder = .fixed
    button.translatesAutoresizingMaskIntoConstraints = false
    button.addAction(UIAction { [weak self] _ in
      guard let self, let first = shown.first else { return }
      onOpen?(first.seat)
    }, for: .primaryActionTriggered)
    addSubview(button)
    NSLayoutConstraint.activate([
      button.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.xs),
      button.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.sm),
      button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ waiting: [Waiting]) {
    guard waiting != shown || isHidden != waiting.isEmpty else { return }
    if waiting.count > shown.count { Haptics.select() }
    shown = waiting
    isHidden = waiting.isEmpty
    guard let first = waiting.first else { return }
    button.configuration?.title = first.name + " " + String(localized: "bots.groups.needsYou", defaultValue: "· Needs you")
      + (waiting.count > 1
        ? String(localized: "bots.groups.valuePending", defaultValue: " · \(String(waiting.count)) pending") : "")
    button.configuration?.subtitle = first.title
    button.showsMenuAsPrimaryAction = waiting.count > 1
    button.menu = waiting.count > 1
      ? UIMenu(
        title: String(localized: "bots.groups.pendingRequests", defaultValue: "Pending requests"),
        children: waiting.map { row in
          UIAction(title: row.name, subtitle: row.title) { [weak self] _ in self?.onOpen?(row.seat) }
        }) : nil
  }
}

/// A room nobody has written in: who is here (bots/MobileBotGroupTranscript.tsx).
final class BotGroupEmptyView: UIView {
  private let faces = BotFaceStackView(size: 72)
  private let title = TextLabel(size: 17, weight: .semibold, alignment: .center, lines: 2)
  private let names = TextLabel(size: 14, color: Palette.textSecondary, alignment: .center, lines: 0)

  init() {
    super.init(frame: .zero)
    let stack = UIStackView(arrangedSubviews: [faces, title, names])
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = Spacing.md
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -40),
      stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -Spacing.xl * 2),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ bots: [Bot], title name: String?, group: String) {
    faces.show(bots)
    title.text = name ?? String(localized: "bots.groups.newThread", defaultValue: "New thread in \(group)")
    names.text = Self.here(bots.map(\.name))
    names.isHidden = bots.isEmpty
  }

  /// "A is here.", "A, B and C are here.", "A, B, C and 2 more are here."
  private static func here(_ names: [String]) -> String {
    var shown = names.count > 4 ? Array(names.prefix(3)) : names
    let last = names.count > 4
      ? String(localized: "bots.groups.moreCount", defaultValue: "\(names.count - 3) more") : shown.count > 1 ? shown.removeLast() : nil
    let list = shown.joined(separator: String(localized: "bots.needs.listSeparator", defaultValue: ", "))
    let everyone = last.map { String(localized: "bots.groups.andNames", defaultValue: "\(list) and \($0)") } ?? list
    return String(format: String(localized: "bots.groups.membersHere", defaultValue: "%1$@ are here."), everyone)
  }
}

/// A room's nav title: its faces, its name over who is there or working, and its rooms under a tap.
final class BotGroupTitleView: UIButton {
  private let faces = BotFaceStackView(size: 24)
  private let name = TextLabel(size: 17, weight: .semibold)
  private let line = TextLabel(size: 11, color: Palette.textSecondary)
  private let chevron = LucideView(.chevronDown, size: 12, strokeWidth: 2.4, color: Palette.textMuted)

  init(menu: @escaping () -> [UIMenuElement]) {
    super.init(frame: .zero)
    let top = UIStackView(arrangedSubviews: [name, chevron])
    top.spacing = Spacing.xs
    top.alignment = .center
    let column = UIStackView(arrangedSubviews: [top, line])
    column.axis = .vertical
    let row = UIStackView(arrangedSubviews: [faces, column])
    row.spacing = Spacing.sm
    row.alignment = .center
    row.isUserInteractionEnabled = false
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    row.pin(to: self)
    chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
    self.menu = UIMenu(children: [UIDeferredMenuElement.uncached { $0(menu()) }])
    showsMenuAsPrimaryAction = true
    accessibilityTraits = .button
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(title: String, line words: String?, faces bots: [Bot], session: HostSession) {
    faces.show(bots, session: session)
    guard name.text != title || line.text != words else { return }
    name.text = title
    line.text = words
    line.isHidden = words == nil
    accessibilityLabel = [title, words].compactMap { $0 }.joined(separator: ", ")
    sizeToFit()
  }
}
