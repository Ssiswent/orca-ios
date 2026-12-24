import OrcaCore
import UIKit

/// Who would get access, from where (mobile/src/bots/bot-access-request-copy.ts).
struct BotAccessGrant {
  struct Person {
    var name: String
    var identity: String?
    /// `app`, `role` or `group`; nil for a person.
    var kind: String?
  }

  var people: [Person]
  var source: String
  /// What the connector goes by there: Feishu for a Lark app of that region.
  var service: String?
  var workspace: String?
  /// A person already on the list can approve too.
  var invited = false

  init(people: [Person], source: String, service: String? = nil, workspace: String?, invited: Bool = false) {
    self.people = people
    self.source = source
    self.service = service
    self.workspace = workspace
    self.invited = invited
  }

  init(_ request: BotAccessRequest) {
    self.init(
      people: [Person(name: request.person, identity: Self.identity(request))], source: request.source,
      workspace: request.workspaceName.isEmpty ? nil : request.workspaceName)
  }

  /// What the connector vouches for; Linear's handle can be edited and repeated, so its email leads.
  static func identity(_ request: BotAccessRequest) -> String {
    let handle = request.handle.isEmpty ? "" : "@\(request.handle)"
    let detail = request.detail == request.person ? "" : request.detail
    return (request.source == "linear" ? [detail, handle] : [handle, detail]).filter { !$0.isEmpty }.joined(separator: " · ")
  }

  static func line(_ request: BotAccessRequest) -> String {
    let connector = BotConnectorName.of(request.source)
    let place = request.workspaceName.isEmpty
      ? connector : String(localized: "bots.access.place", defaultValue: "\(connector) (\(request.workspaceName))")
    return [identity(request), place].filter { !$0.isEmpty }.joined(separator: " · ")
  }

  private var firstName: String? {
    guard people.count == 1 else { return nil }
    return people[0].kind == nil ? people[0].name.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? people[0].name : people[0].name
  }

  func title(bot: String) -> String {
    if let firstName { return String(localized: "bots.access.titleOne", defaultValue: "Give \(firstName) access to \(bot)?") }
    let count = people.count
    if people.allSatisfy({ $0.kind == "group" }) {
      return String(localized: "bots.access.titleManyGroups", defaultValue: "Give \(count) groups access to \(bot)?")
    }
    if people.allSatisfy({ $0.kind == "role" }) {
      return String(localized: "bots.access.titleManyRoles", defaultValue: "Give \(count) roles access to \(bot)?")
    }
    if people.contains(where: { $0.kind == "group" || $0.kind == "role" }) {
      return String(localized: "bots.access.titleMixed", defaultValue: "Give access to \(bot)?")
    }
    return String(localized: "bots.access.titleMany", defaultValue: "Give \(count) people access to \(bot)?")
  }

  var heading: String {
    firstName.map { String(localized: "bots.access.whatTheyCanDo", defaultValue: "What \($0) can do") }
      ?? String(localized: "bots.accessDecide.whatTheyCanDoMany", defaultValue: "What they can do")
  }

  /// Who and where; without a handle, the full name, since the title shows only the first.
  var who: String {
    let connector = service ?? BotConnectorName.of(source)
    let named = people.count == 1
      ? people[0].identity.flatMap { $0.isEmpty ? nil : $0 } ?? (people[0].name == firstName ? "" : people[0].name)
      : ConnectorText.names(people.map(\.name))
    let place = workspace.map { String(localized: "bots.access.place", defaultValue: "\(connector) (\($0))") } ?? connector
    return [named, place].filter { !$0.isEmpty }.joined(separator: " · ")
  }

  /// Who can approve its prompts once they are added. An app can't press the button; a role names nobody who can.
  var approval: String {
    let approvers = people.filter { $0.kind == nil }
    let one = approvers.count == 1 ? approvers[0].name.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? approvers[0].name : nil
    if approvers.count == people.count {
      return one.map { String(localized: "bots.access.confirmApproveOne", defaultValue: "\($0) can approve its prompts") }
        ?? String(localized: "bots.access.confirmApproveMany", defaultValue: "They can approve its prompts")
    }
    if invited || approvers.count > 1 {
      return String(
        localized: "bots.access.confirmApproveOnlyInvited", defaultValue: "Only you and invited people can approve its prompts")
    }
    return one.map { String(localized: "bots.access.confirmApproveOnlyOne", defaultValue: "Only you and \($0) can approve its prompts") }
      ?? String(localized: "bots.access.confirmApproveOwnerOnly", defaultValue: "Only you can approve its prompts")
  }

  /// Who a role or group lets in; nil for people.
  func scope(bot: String) -> String? {
    let groups = people.filter { $0.kind == "group" }.map(\.name)
    let roles = people.filter { $0.kind == "role" }.map(\.name)
    if !groups.isEmpty {
      let names = ConnectorText.names(groups)
      return groups.count == 1
        ? String(
          localized: "bots.access.confirmGroupScopeOne",
          defaultValue: "Everyone in \(names) can ask by @mentioning \(bot) in that group, not in DMs.")
        : String(
          localized: "bots.access.confirmGroupScopeMany",
          defaultValue: "Everyone in \(names) can ask by @mentioning \(bot) in those groups, not in DMs.")
    }
    guard !roles.isEmpty else { return nil }
    let server = workspace ?? service ?? BotConnectorName.of(source)
    return String(
      localized: "bots.access.confirmRoleScope",
      defaultValue: "Anyone with \(ConnectorText.names(roles)) in \(server) — including people added later — can ask \(bot).")
  }

  func connectorLine(bot: String) -> String {
    switch source {
    case "linear": String(localized: "bots.access.confirmLinear", defaultValue: "Update Linear issues as you")
    case "github": String(localized: "bots.access.confirmGitHub", defaultValue: "Comment and push on GitHub as you")
    case "discord": String(localized: "bots.access.reachDiscord", defaultValue: "Post in Discord as \(bot)")
    case "telegram": String(localized: "bots.access.reachTelegram", defaultValue: "Post in Telegram as \(bot)")
    case "lark": String(localized: "bots.access.reachLark", defaultValue: "Post in Feishu / Lark as \(bot)")
    default: String(localized: "bots.access.reachSlack", defaultValue: "Post in Slack as \(bot)")
    }
  }

  static func decideFailure(_ request: BotAccessRequest, _ code: String) -> String {
    switch code {
    case "expired": String(localized: "bots.accessDecide.expired", defaultValue: "This request was already answered or has expired.")
    case "full": String(localized: "bots.access.full", defaultValue: "Remove someone before adding \(request.person).")
    case "granted_not_added":
      String(
        localized: "bots.accessDecide.grantedNotAdded",
        defaultValue: "Access was given, but \(request.person) isn’t listed yet. Orca will add them.")
    case "signed_out":
      String(localized: "bots.accessDecide.signedOut", defaultValue: "Sign in to Orca on your computer to answer requests.")
    default: String(localized: "bots.access.decideFailed", defaultValue: "Couldn’t save your answer. Try again.")
    }
  }
}

/// "Give access?": what someone could do through the bot before the owner lets them ask it
/// (bots/MobileBotAccessDecision.tsx). The bot runs on the computer, so that is what they reach.
final class BotAccessConfirmViewController: SettingsPageViewController {
  private let grant: BotAccessGrant
  private let bot: Bot
  private let computer: String
  private let onGrant: () -> Void
  private let onDecline: (() -> Void)?

  static func sheet(
    grant: BotAccessGrant, bot: Bot, session: HostSession, onDecline: (() -> Void)? = nil, onGrant: @escaping () -> Void
  ) -> UIViewController {
    let page = BotAccessConfirmViewController(
      grant: grant, bot: bot, computer: session.name, onDecline: onDecline, onGrant: onGrant)
    let navigation = UINavigationController(rootViewController: page)
    navigation.sheetPresentationController?.detents = [.medium(), .large()]
    navigation.sheetPresentationController?.selectedDetentIdentifier = .large
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    return navigation
  }

  private init(grant: BotAccessGrant, bot: Bot, computer: String, onDecline: (() -> Void)?, onGrant: @escaping () -> Void) {
    self.grant = grant
    self.bot = bot
    self.computer = computer
    self.onDecline = onDecline
    self.onGrant = onGrant
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    let mode = bot.permissionMode.flatMap(BotPermissionMode.init)
    // An agent that never asks approvals always has full access.
    let full = mode == .fullAccess || BotPermissionMode.modes(of: bot.agent).isEmpty
    let high = full || mode == nil || bot.google
    let tone = high ? Palette.statusRed : Palette.statusAmber
    func row(_ icon: Lucide, _ text: String, warn: Bool = false) -> Row {
      .status(icon: icon, color: warn ? Palette.statusRed : Palette.textSecondary, title: text, detail: nil)
    }
    var rows = [row(.laptop, String(localized: "bots.access.confirmComputer", defaultValue: "Run commands and change files"))]
    if full {
      rows.append(row(.shieldOff, String(localized: "bots.access.confirmNoApprovals", defaultValue: "Acts without asking first"), warn: true))
    } else if mode == nil {
      rows.append(
        row(.shieldAlert, String(localized: "bots.access.confirmMaySkipApprovals", defaultValue: "May act without asking first"), warn: true))
    } else {
      rows.append(row(.shieldAlert, grant.approval))
    }
    if bot.google { rows.append(row(.mail, String(localized: "bots.access.confirmGoogle", defaultValue: "Use your Google account"))) }
    rows.append(.link(image: ConnectorMark.logo(grant.source, size: 18), title: grant.connectorLine(bot: bot.name), action: {}))
    let notes = [
      grant.scope(bot: bot.name),
      String(localized: "bots.access.removeAnyTime", defaultValue: "You can remove them from Who can ask at any time."),
    ].compactMap { $0 }
    sections = [
      Section(header: grant.heading, footer: notes.joined(separator: "\n\n"), rows: rows),
      Section(rows: [
        .button(title: String(localized: "bots.access.confirm", defaultValue: "Give access"), destructive: true) { [weak self] in
          self?.finish(self?.onGrant)
        }
      ] + (onDecline == nil ? [] : [
        .button(title: String(localized: "bots.access.decline", defaultValue: "Decline")) { [weak self] in self?.finish(self?.onDecline) }
      ])),
    ]
    tableView.tableHeaderView = header(tone: tone)
  }

  private func finish(_ action: (() -> Void)?) {
    Haptics.select()
    dismiss(animated: true) { action?() }
  }

  private func header(tone: UIColor) -> UIView {
    let tile = UIView()
    tile.backgroundColor = tone.withAlphaComponent(0.14)
    tile.layer.cornerRadius = 14
    let shield = LucideView(.shieldAlert, size: 24, strokeWidth: 2, color: tone)
    tile.addSubview(shield)
    shield.translatesAutoresizingMaskIntoConstraints = false
    let title = TextLabel(grant.title(bot: bot.name), size: 20, weight: .semibold, alignment: .center, lines: 0)
    title.accessibilityTraits = .header
    let who = TextLabel(grant.who, size: 15, color: Palette.textSecondary, alignment: .center, lines: 0)
    let warning = TextLabel(
      String(localized: "bots.access.confirmWarning", defaultValue: "They’ll act as you on \(computer)."), size: 15, weight: .medium,
      alignment: .center, lines: 0)
    let stack = UIStackView(arrangedSubviews: [tile, title, who, warning])
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = Spacing.sm
    stack.setCustomSpacing(Spacing.md, after: tile)
    let header = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 1))
    header.addSubview(stack)
    stack.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: header.topAnchor, constant: Spacing.sm),
      stack.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -Spacing.sm),
      stack.leadingAnchor.constraint(equalTo: header.safeAreaLayoutGuide.leadingAnchor, constant: Spacing.xl),
      stack.trailingAnchor.constraint(equalTo: header.safeAreaLayoutGuide.trailingAnchor, constant: -Spacing.xl),
      tile.widthAnchor.constraint(equalToConstant: 48), tile.heightAnchor.constraint(equalToConstant: 48),
      shield.centerXAnchor.constraint(equalTo: tile.centerXAnchor), shield.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
    ])
    return header
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    tableView.sizeHeaderToFit()
  }

  override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
    if case .button = sections[indexPath.section].rows[indexPath.row] { return true }
    return false
  }
}

extension UITableView {
  /// A table header doesn't size itself; call this from layout.
  func sizeHeaderToFit() {
    guard let header = tableHeaderView else { return }
    let height = header.systemLayoutSizeFitting(
      CGSize(width: bounds.width, height: UIView.layoutFittingCompressedSize.height), withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    ).height
    guard header.frame.size != CGSize(width: bounds.width, height: height) else { return }
    header.frame.size = CGSize(width: bounds.width, height: height)
    tableHeaderView = header
  }
}
