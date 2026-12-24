import OrcaCore
import UIKit

/// New bot (bots/MobileNewBotSheet.tsx): a mascot to shuffle, a name, what it is for, the desktop it runs on and
/// the agent it runs. Create makes it there and opens its Home Chat, where the bot speaks first.
final class NewBotViewController: SettingsPageViewController {
  struct Agent: Equatable {
    let id: String

    var title: String { BotRowText.agentName(id) }
    func image(_ size: CGFloat) -> UIImage { AgentMark.menuImage(for: id, size: size) }
  }

  /// A bot made to take a workspace over: its first turn is the hand-over.
  struct Seed {
    var name: String
    var purpose: String
    var agent: String?
    var origin: String
    /// The card in a bot's chat it was proposed on, which the new bot answers.
    var offer: BotCreateOffer?
    /// The proposer, when its card asked for `agent`.
    var askedBy: String?
  }

  /// The bot, the desktop it is on, and words to put in its Home Chat's composer.
  typealias Created = (Bot, HostSession, String?) -> Void

  private var session: HostSession
  private let sessions: [HostSession]
  private let seed: Seed?
  private let onCreated: Created
  private var mascotId = BotAvatarView.mascotIds.randomElement()
  /// The owner's own pick; until then the seed's agent, else the host's first.
  private var picked: String?
  private var choices: BotAgentChoices?
  /// The template this bot starts from: its purpose seeds the bot's SOUL.md.
  private var template: BotTemplate?
  /// What other apps keep on this desktop; Import from another app shows once the desktop answered.
  private var importRead = BotImportViewController.Read.loading
  private let avatar = BotAvatarView(size: 72)
  private let nameField = UITextField()
  private let purposeView = UITextView()
  private let purposePlaceholder = TextLabel(size: 15, color: Palette.textMuted)
  private lazy var nameCell = makeNameCell()
  private lazy var purposeCell = makePurposeCell()
  private var creating = false
  private var error: String?
  private var purposeRefused = false

  init(session: HostSession, sessions: [HostSession], seed: Seed? = nil, onCreated: @escaping Created) {
    self.session = session
    self.sessions = sessions
    self.seed = seed
    if let mascot = seed?.offer?.mascot, BotAvatarView.mascotIds.contains(mascot) { mascotId = mascot }
    self.onCreated = onCreated
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// `sessions` are the desktops Runs on offers; without them the bot stays on `session`.
  static func sheet(
    session: HostSession, sessions: [HostSession] = [], seed: Seed? = nil, onCreated: @escaping Created
  ) -> UIViewController {
    let navigation = UINavigationController(
      rootViewController: NewBotViewController(session: session, sessions: sessions, seed: seed, onCreated: onCreated))
    if let sheet = navigation.sheetPresentationController {
      sheet.detents = [.large()]
      sheet.prefersGrabberVisible = true
    }
    return navigation
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.new.title", defaultValue: "New bot")
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      title: String(localized: "bots.new.create", defaultValue: "Create"), image: nil,
      primaryAction: UIAction(title: String(localized: "bots.new.create", defaultValue: "Create")) { [weak self] _ in
        self?.create()
      })
    navigationItem.rightBarButtonItem?.style = .prominent
    tableView.tableHeaderView = makeHeader()
    tableView.keyboardDismissMode = .interactive
    nameField.text = seed?.name
    read()
    rebuild()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if name.isEmpty, template == nil, presentedViewController == nil { nameField.becomeFirstResponder() }
  }

  /// Follows the chosen desktop coming and going while the form is up.
  override func updateProperties() {
    super.updateProperties()
    _ = sessions.map { BotDirectory.refusal($0) }
    let reachable = BotDirectory.refusal(session) == nil
    if reachable, choices?.failed != false { read() }
    rebuild()
  }

  private var reading = false

  private func read() {
    guard !reading else { return }
    reading = true
    let session = session
    Task {
      let choices = await session.api.botAgentChoices()
      reading = false
      // A late answer from a desktop no longer chosen is dropped.
      guard session === self.session else { return read() }
      self.choices = choices
      rebuild()
      guard seed == nil else { return }
      let sources = try? await session.api.botImportSources()
      guard session === self.session else { return }
      importRead = sources.map { .ready($0) } ?? .failed
      rebuild()
    }
  }

  private var name: String { (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
  private var purpose: String { purposeView.text.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var reachable: Bool { BotDirectory.refusal(session) == nil }

  /// The kept agent moves to the desktop's default when it lacks it; until it answers, the kept one shows.
  private var agent: String {
    let kept = picked ?? seed?.agent
    guard let choices else { return kept ?? "claude" }
    if let kept, choices.agents.contains(kept) { return kept }
    return choices.preferred ?? choices.agents.first ?? "claude"
  }

  private var agentsReady: Bool { reachable && choices?.agents.isEmpty == false }

  private func updateCreate() {
    let ready = !name.isEmpty && agentsReady && !creating
    navigationItem.rightBarButtonItem?.isEnabled = ready
    navigationItem.leftBarButtonItem?.isEnabled = !creating
    isModalInPresentation = creating
    nameField.isEnabled = !creating
    purposeView.isEditable = !creating
  }

  // MARK: Rows

  private var choosesComputer: Bool { sessions.count > 1 }

  private func rebuild() {
    guard isViewLoaded else { return }
    navigationItem.subtitle =
      seed?.origin
      ?? (choosesComputer ? nil : String(localized: "bots.new.runsOnHost", defaultValue: "Runs on \(session.name)"))
    updateCreate()
    var form: [Row] = [.custom(nameCell)]
    if seed == nil, template == nil { form.append(.custom(purposeCell)) }
    if choosesComputer {
      form.append(
        .menu(
          icon: .monitor, title: String(localized: "bots.new.runsOn", defaultValue: "Runs on"), value: session.name,
          options: sessions.map { host in
            let refusal = BotDirectory.refusal(host)
            return Option(title: host.name, subtitle: refusal, selected: host === session, enabled: refusal == nil) { [weak self] in
              self?.move(to: host)
            }
          }, enabled: !creating))
    }
    if seed != nil {
      form.append(
        .value(icon: .monitor, title: String(localized: "bots.new.runsOn", defaultValue: "Runs on"), value: session.name, enabled: false))
    }
    form.append(agentRow)
    var sections = [Section(footerView: note.map(SettingsList.footer), rows: form)]
    if purposeRefused {
      sections.append(
        Section(rows: [
          .status(
            icon: .info, color: Palette.textSecondary,
            title: String(localized: "bots.list.updateOrcaOn", defaultValue: "Update Orca on \(session.name)"),
            detail: String(
              localized: "bots.new.longerPurposeNeedsNewerOrca",
              defaultValue: "What it’s for is over 200 characters. Shorten it, or update for longer ones."))
        ]))
    }
    if let error {
      sections.append(Section(rows: [.status(icon: .circleAlert, color: Palette.statusRed, title: error, detail: nil)]))
    }
    if seed == nil { sections += sourceSections }
    self.sections = sections
  }

  private var agentRow: Row {
    let title = String(localized: "bots.new.agent", defaultValue: "Agent")
    if reachable, choices == nil { return .spinner(title) }
    guard agentsReady, let choices else {
      return .value(title: title, value: String(localized: "bots.new.noAgent", defaultValue: "None"), enabled: false)
    }
    return .menu(
      title: title, value: BotRowText.agentName(agent),
      options: choices.agents.map { id in
        Option(
          title: BotRowText.agentName(id), image: AgentMark.menuImage(for: id, size: 18), selected: id == agent
        ) { [weak self] in
          self?.picked = id
          self?.rebuild()
        }
      }, enabled: !creating)
  }

  /// One at a time: why this desktop can't make the bot.
  private var note: String? {
    if let refusal = BotDirectory.refusal(session) {
      if session.connectionState == .connected { return refusal }
      return sessions.contains { $0 !== session && BotDirectory.refusal($0) == nil }
        ? String(localized: "bots.new.cantReach", defaultValue: "Can’t reach \(session.name). Pick another computer.")
        : String(localized: "bots.new.unreachable", defaultValue: "Can’t reach \(session.name).")
    }
    if choices?.agents.isEmpty == true {
      return String(localized: "bots.new.noChatAgents", defaultValue: "No chat agents available on \(session.name).")
    }
    guard let choices, let asked = seed?.agent, let bot = seed?.askedBy, picked == nil else { return nil }
    let agent = BotRowText.agentName(asked)
    return choices.agents.contains(asked)
      ? String(localized: "bots.new.agentAsked", defaultValue: "\(bot) asked for \(agent).")
      : String(
        localized: "bots.new.agentAskedUnavailableOn", defaultValue: "\(bot) asked for \(agent), which \(session.name) can’t run.")
  }

  private var sourceSections: [Section] {
    if let template {
      return [
        Section(
          header: String(localized: "bots.new.template", defaultValue: "Template"),
          rows: [
            .value(icon: .layoutTemplate, title: template.shownName, subtitle: template.shownLine, navigates: true, enabled: !creating) {
              [weak self] in self?.pickTemplate()
            },
            .button(
              title: String(localized: "bots.new.removeTemplate", defaultValue: "Remove template"), destructive: true, enabled: !creating
            ) { [weak self] in self?.use(nil) },
          ])
      ]
    }
    var rows: [Row] = [
      .value(
        icon: .layoutTemplate, title: String(localized: "bots.new.fromTemplate", defaultValue: "Use template"), navigates: true,
        enabled: !creating
      ) { [weak self] in self?.pickTemplate() }
    ]
    if case .ready = importRead {
      rows.append(
        .value(
          icon: .folderInput, title: String(localized: "bots.import.title", defaultValue: "Import from another app"),
          subtitle: importNudge, navigates: true, enabled: agentsReady && !creating
        ) { [weak self] in self?.importBot() })
    }
    rows.append(
      .value(
        icon: .link2, title: String(localized: "bots.share.receive.fromLink", defaultValue: "From a link"),
        subtitle: String(localized: "bots.share.receive.pasteDescription", defaultValue: "Paste a link someone shared."),
        navigates: true, enabled: agentsReady && !creating
      ) { [weak self] in self?.fromLink() })
    return [Section(rows: rows)]
  }

  /// "We found a bot in OpenClaw." (bot-import.ts botImportNudge): OpenClaw's, else Hermes'.
  private var importNudge: String? {
    guard case .ready(let sources) = importRead else { return nil }
    for app in ["openclaw", "hermes"] {
      let count = sources.first { $0.app == app }?.bots.count ?? 0
      guard count > 0, let label = BotImportSource.appNames[app] else { continue }
      return count == 1
        ? String(localized: "bots.import.nudgeOne", defaultValue: "We found a bot in \(label).")
        : String(localized: "bots.import.nudgeMany", defaultValue: "We found \(count) bots in \(label).")
    }
    return nil
  }

  private func makeNameCell() -> UITableViewCell {
    let cell = UITableViewCell()
    cell.backgroundColor = Palette.bgRaised
    cell.selectionStyle = .none
    nameField.placeholder = String(localized: "bots.new.namePlaceholder", defaultValue: "Name your bot")
    nameField.accessibilityLabel = String(localized: "bots.picture.nameLabel", defaultValue: "Bot name")
    nameField.font = .systemFont(ofSize: SettingsList.titleSize)
    nameField.returnKeyType = .done
    nameField.autocorrectionType = .no
    nameField.clearButtonMode = .whileEditing
    nameField.addAction(
      UIAction { [weak self] _ in
        guard let self else { return }
        if let text = nameField.text, text.count > BotDraft.nameLimit { nameField.text = String(text.prefix(BotDraft.nameLimit)) }
        updateCreate()
      }, for: .editingChanged)
    nameField.addAction(UIAction { [weak self] _ in self?.create() }, for: .editingDidEndOnExit)
    nameField.translatesAutoresizingMaskIntoConstraints = false
    cell.contentView.addSubview(nameField)
    NSLayoutConstraint.activate([
      nameField.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
      nameField.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
      nameField.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
      nameField.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
      nameField.heightAnchor.constraint(equalToConstant: 48),
    ])
    return cell
  }

  private func makePurposeCell() -> UITableViewCell {
    let cell = UITableViewCell()
    cell.backgroundColor = Palette.bgRaised
    cell.selectionStyle = .none
    purposeView.font = .systemFont(ofSize: SettingsList.titleSize)
    purposeView.textColor = Palette.textPrimary
    purposeView.backgroundColor = .clear
    purposeView.isScrollEnabled = false
    purposeView.textContainerInset = .init(top: 14, left: 0, bottom: 14, right: 0)
    purposeView.textContainer.lineFragmentPadding = 0
    purposeView.delegate = self
    purposeView.accessibilityLabel = String(localized: "bots.new.purposeLabel", defaultValue: "Identity")
    purposePlaceholder.text = String(localized: "bots.new.purposePlaceholder", defaultValue: "Who it is and what it does")
    purposePlaceholder.isAccessibilityElement = false
    for view in [purposeView, purposePlaceholder] as [UIView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      cell.contentView.addSubview(view)
    }
    NSLayoutConstraint.activate([
      purposeView.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
      purposeView.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
      purposeView.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
      purposeView.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
      purposeView.heightAnchor.constraint(greaterThanOrEqualToConstant: 84),
      purposePlaceholder.leadingAnchor.constraint(equalTo: purposeView.leadingAnchor),
      purposePlaceholder.topAnchor.constraint(equalTo: purposeView.topAnchor, constant: 14),
    ])
    return cell
  }

  /// The mascot, which draws another on a tap, as does the small button on it.
  private func makeHeader() -> UIView {
    let header = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: 104))
    if let mascotId { avatar.show(mascot: mascotId) }
    header.addSubview(avatar)
    avatar.isUserInteractionEnabled = true
    avatar.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(shuffle)))
    var configuration = UIButton.Configuration.glass()
    configuration.cornerStyle = .capsule
    configuration.image = Lucide.shuffle.image(size: 14, strokeWidth: 2)
    configuration.baseForegroundColor = Palette.textPrimary
    configuration.contentInsets = .init(top: 6, leading: 6, bottom: 6, trailing: 6)
    let button = UIButton(configuration: configuration)
    button.accessibilityLabel = String(localized: "bots.new.shuffle", defaultValue: "Another picture")
    button.translatesAutoresizingMaskIntoConstraints = false
    button.addTarget(self, action: #selector(shuffle), for: .primaryActionTriggered)
    header.addSubview(button)
    NSLayoutConstraint.activate([
      avatar.centerXAnchor.constraint(equalTo: header.centerXAnchor),
      avatar.topAnchor.constraint(equalTo: header.topAnchor, constant: Spacing.md),
      button.centerXAnchor.constraint(equalTo: avatar.trailingAnchor, constant: -4),
      button.centerYAnchor.constraint(equalTo: avatar.bottomAnchor, constant: -4),
    ])
    return header
  }

  @objc private func shuffle() {
    guard !creating, let next = BotAvatarView.mascotIds.filter({ $0 != mascotId }).randomElement() else { return }
    mascotId = next
    UISelectionFeedbackGenerator().selectionChanged()
    UIView.transition(with: avatar, duration: 0.2, options: .transitionCrossDissolve) {
      self.avatar.show(mascot: next)
    }
  }

  // MARK: Actions

  private func move(to host: HostSession) {
    guard host !== session else { return }
    session = host
    choices = nil
    importRead = .loading
    error = nil
    purposeRefused = false
    read()
    rebuild()
  }

  private func pickTemplate() {
    navigationController?.pushViewController(BotTemplatesViewController { [weak self] in self?.use($0) }, animated: true)
  }

  private func importBot() {
    guard let choices else { return }
    let session = session
    let onCreated = onCreated
    navigationController?.pushViewController(
      BotImportViewController(
        session: session, read: importRead, mascotId: mascotId, agent: Agent(id: agent),
        agents: choices.agents.map(Agent.init(id:))
      ) { bot, draft in onCreated(bot, session, draft) }, animated: true)
  }

  private func fromLink() {
    let session = session
    let onCreated = onCreated
    navigationController?.pushViewController(
      BotShareLinkViewController(session: session, agent: agent) { bot in onCreated(bot, session, nil) }, animated: true)
  }

  private func use(_ picked: BotTemplate?) {
    template = picked
    error = nil
    purposeRefused = false
    if let picked {
      nameField.text = BotDraft.freeName(picked.shownName, among: session.bots.bots.map(\.name))
      mascotId = picked.mascot
      avatar.show(mascot: picked.mascot)
    }
    rebuild()
  }

  private func create() {
    guard !name.isEmpty, agentsReady, !creating else { return }
    creating = true
    error = nil
    purposeRefused = false
    view.endEditing(true)
    rebuild()
    let session = session
    let name = name
    let agent = agent
    let mascotId = mascotId
    let fields = createFields
    let words = template?.line ?? seed?.purpose ?? purpose
    Task {
      do {
        guard let bot = try await session.api.createBot(name: name, agent: agent, mascotId: mascotId, extra: fields) else {
          throw HostAPI.invalidBotReply
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        await session.refresh()
        dismiss(animated: true) { self.onCreated(bot, session, nil) }
      } catch {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        creating = false
        if BotDraft.refusedForLength(error, purpose: words) {
          purposeRefused = true
        } else {
          self.error = (error as? RPCError)?.message ?? String(localized: "bots.new.failed", defaultValue: "Couldn’t create the bot")
        }
        rebuild()
      }
    }
  }

  /// What the seed, a template or the typed purpose adds to the create (bot-proposal.ts proposalCreateParams).
  /// A host without template packages takes the seed alone, and a newer template's id only from a host that knows it.
  private var createFields: [String: JSONValue] {
    if let offer = seed?.offer {
      let packages = session.status?.supports(HostCapability.botTemplates) ?? false
      return offer.seed(agent: agent, templateSkills: packages ? offer.templateId.flatMap(BotTemplate.named)?.skills : nil)
    }
    if let seed {
      var fields: [String: JSONValue] = ["takingOver": true]
      if !seed.purpose.isEmpty { fields["seed"] = ["purpose": .string(seed.purpose)] }
      return fields
    }
    guard let template else { return purpose.isEmpty ? [:] : ["seed": ["purpose": .string(purpose)]] }
    let packages = session.status?.supports(HostCapability.botTemplates) ?? false
    var seed: [String: JSONValue] = [
      "purpose": .string(template.line), "watches": .string(template.watches), "does": .string(template.does),
      "reports": .string(template.reports),
    ]
    if packages || template.isLegacy { seed["templateId"] = .string(template.id) }
    var fields: [String: JSONValue] = ["seed": .object(seed), "templateNameShown": .string(template.shownName)]
    if packages {
      fields["fromTemplate"] = ["id": .string(template.id), "skills": .array(template.skills.map { .string($0) })]
    }
    return fields
  }
}

extension NewBotViewController: UITextViewDelegate {
  func textViewDidChange(_ textView: UITextView) {
    if textView.markedTextRange == nil, textView.text.count > BotDraft.purposeLimit {
      textView.text = String(textView.text.prefix(BotDraft.purposeLimit))
    }
    purposePlaceholder.isHidden = !textView.text.isEmpty
    // The box grows with its text.
    UIView.performWithoutAnimation { tableView.performBatchUpdates(nil) }
  }
}
