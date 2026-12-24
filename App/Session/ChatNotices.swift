import OrcaCore
import UIKit

/// What a notice row draws. One with something to press is a card: the chat waits on the person. Any other is
/// its sentence as a line, and only its mark is coloured (MobileNativeChatNoticeCard.tsx).
struct ChatNoticeLook: Equatable {
  struct Action: Equatable {
    enum Kind: Equatable {
      case continueInterrupted, continueNow, autoContinue, switchAccount
      case signInAccount(agent: String)
      case run(command: String)
      /// An agent's CLI, on the computer running this chat.
      case updateCLI(agent: String)
      case open(URL)
    }
    var kind: Kind
    var title: String
    var hint: String?
    var enabled = true
    var busy = false
  }

  var icon: Lucide
  var tone: ChatNotice.Tone?
  /// Settled: a neutral mark and quieter words.
  var muted = false
  var text: String
  /// A quiet line under the words: when a limit resets, or why a fix failed.
  var note: String?
  var actions: [Action] = []
  /// The full sentence and the host's own words open in a sheet.
  var opens = false
  /// Laid out in columns, so drawn in monospace.
  var mono = false
}

final class ChatNoticeView: UIView {
  var onAction: ((ChatNoticeLook.Action, UIView) -> Void)?
  private let card = UIView()
  private let icon = LucideView(.info, size: 15, strokeWidth: 2, color: Palette.textMuted)
  private let label = TextLabel(size: Typography.bodySize, color: Palette.textSecondary, lineHeight: 20, lines: 3)
  private let note = TextLabel(size: Typography.metaSize + 1, color: Palette.textMuted, lines: 0)
  private let chevron = LucideView(.chevronRight, size: 13, strokeWidth: 2, color: Palette.textMuted)
  private let buttons = UIStackView()
  private lazy var column = UIStackView(arrangedSubviews: [label, note, buttons])
  private var shown: [ChatNoticeLook.Action] = []
  private lazy var insets = [
    card.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.xs),
    card.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.xs),
  ]
  private lazy var padding = [
    icon.leadingAnchor.constraint(equalTo: card.leadingAnchor),
    column.topAnchor.constraint(equalTo: card.topAnchor),
    column.bottomAnchor.constraint(equalTo: card.bottomAnchor),
    chevron.trailingAnchor.constraint(equalTo: card.trailingAnchor),
  ]

  init() {
    super.init(frame: .zero)
    card.translatesAutoresizingMaskIntoConstraints = false
    card.layer.cornerRadius = Radius.surface
    card.layer.cornerCurve = .continuous
    column.axis = .vertical
    column.spacing = Spacing.xs
    column.translatesAutoresizingMaskIntoConstraints = false
    column.setCustomSpacing(Spacing.sm, after: note)
    buttons.spacing = Spacing.sm
    buttons.alignment = .center
    addSubview(card)
    for view in [icon, column, chevron] as [UIView] { card.addSubview(view) }
    NSLayoutConstraint.activate(
      insets + padding + [
        card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
        card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
        icon.topAnchor.constraint(equalTo: column.topAnchor, constant: 3),
        column.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Spacing.sm),
        chevron.leadingAnchor.constraint(equalTo: column.trailingAnchor, constant: Spacing.sm),
        chevron.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
      ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ look: ChatNoticeLook) {
    icon.icon = look.icon
    icon.color =
      switch look.tone {
      case .error where !look.muted: Palette.statusRed
      case .warning where !look.muted: Palette.statusAmber
      default: Palette.textMuted
      }
    let boxed = !look.actions.isEmpty
    label.font = look.mono ? Typography.mono(ChatProse.codeSize) : .systemFont(ofSize: Typography.bodySize, weight: boxed ? .medium : .regular)
    label.numberOfLines = look.mono ? 0 : boxed ? 6 : 3
    label.textColor = boxed ? Palette.textPrimary : look.muted ? Palette.textMuted : Palette.textSecondary
    label.text = look.text
    note.text = look.note
    note.isHidden = (look.note ?? "").isEmpty
    column.setCustomSpacing(note.isHidden ? Spacing.sm : Spacing.xs, after: label)
    chevron.isHidden = !look.opens
    card.backgroundColor = boxed ? Palette.bgRaised : .clear
    let inset = boxed ? Spacing.md : 0
    padding[0].constant = inset
    padding[1].constant = inset
    padding[2].constant = -inset
    padding[3].constant = -inset
    if shown != look.actions { fill(look.actions) }
    buttons.isHidden = !boxed
    isAccessibilityElement = !boxed
    accessibilityLabel = [look.text, look.note].compactMap { $0 }.joined(separator: ", ")
    accessibilityTraits = look.opens ? .button : .staticText
    accessibilityHint = look.opens ? String(localized: "chat.nativeChatToolLine.opensDetails", defaultValue: "Opens its details") : nil
  }

  private func fill(_ actions: [ChatNoticeLook.Action]) {
    shown = actions
    buttons.arrangedSubviews.forEach { $0.removeFromSuperview() }
    for (index, action) in actions.enumerated() {
      var configuration: UIButton.Configuration = index == 0 ? .filled() : .gray()
      configuration.title = action.title
      configuration.cornerStyle = .capsule
      configuration.buttonSize = .small
      configuration.showsActivityIndicator = action.busy
      if index == 0 {
        configuration.baseBackgroundColor = Palette.createActionFill
        configuration.baseForegroundColor = Palette.onCreateActionFill
      } else {
        configuration.baseForegroundColor = Palette.textPrimary
      }
      let button = UIButton(configuration: configuration)
      button.isEnabled = action.enabled && !action.busy
      button.accessibilityHint = action.hint
      button.titleLabel?.numberOfLines = 1
      button.addAction(
        UIAction { [weak self, weak button] _ in
          guard let self, let button else { return }
          self.onAction?(action, button)
        }, for: .primaryActionTriggered)
      buttons.addArrangedSubview(button)
    }
    buttons.addArrangedSubview(UIView())
  }
}

/// The sentences a notice draws, in the phone's language.
enum ChatNoticeWords {
  static func compacted(before: Int?, after: Int?, idle: Bool) -> String {
    let label = idle
      ? String(localized: "chat.notice.idleCompaction", defaultValue: "Context compacted while idle")
      : String(localized: "chat.notice.compaction", defaultValue: "Context compacted")
    let sizes: String
    switch (before.map(ContextSize.short), after.map(ContextSize.short)) {
    case (let before?, let after?):
      sizes = String(format: String(localized: "chat.notice.compactionTokens", defaultValue: "%1$@ → %2$@ tokens"), before, after)
    case (let before?, nil):
      sizes = String(format: String(localized: "chat.notice.compactionTokensBefore", defaultValue: "from %1$@ tokens"), before)
    case (nil, let after?):
      sizes = String(format: String(localized: "chat.notice.compactionTokensAfter", defaultValue: "now %1$@ tokens"), after)
    case (nil, nil): return label
    }
    return label + " · " + sizes
  }

  enum ContextSize {
    static func short(_ tokens: Int) -> String {
      tokens < 1000 ? "\(tokens)" : (Double(tokens) / 1000).formatted(.number.precision(.fractionLength(tokens < 10_000 ? 0...1 : 0...0))) + "k"
    }
  }

  static func orcaStop(_ cause: String, machine: String?, canContinue: Bool) -> String {
    let format: String =
      switch cause {
      case "update":
        String(
          localized: "chat.orcaStop.update",
          defaultValue: "Orca on %1$@ restarted for an update while this response was in progress.")
      case "reboot" where machine == nil:
        String(localized: "chat.orcaStop.rebootUnnamed", defaultValue: "The remote server restarted while this response was in progress.")
      case "quit": String(localized: "chat.orcaStop.quit", defaultValue: "Orca on %1$@ was closed while this response was in progress.")
      case "crash":
        String(localized: "chat.orcaStop.crash", defaultValue: "Orca on %1$@ stopped unexpectedly while this response was in progress.")
      case "reboot":
        String(localized: "chat.orcaStop.reboot", defaultValue: "%1$@ restarted while this response was in progress.")
      default: String(localized: "chat.orcaStop.remote", defaultValue: "Orca on %1$@ stopped while this response was in progress.")
      }
    let said = String(format: format, machine ?? String(localized: "chat.orcaStop.unnamedServer", defaultValue: "the remote server"))
    // Without a Continue button the sentence says a message does the same.
    return canContinue ? said : HostText.join([said, String(localized: "chat.orcaStop.canContinue", defaultValue: "You can continue in this conversation.")])
  }

  static func usageLimit(_ window: ChatNotice.UsageLimit.Window?) -> String {
    switch window {
    case .session: String(localized: "chat.usageLimit.sessionReached", defaultValue: "Session limit reached")
    case .weekly: String(localized: "chat.usageLimit.weeklyReached", defaultValue: "Weekly limit reached")
    case .weeklyModel: String(localized: "chat.usageLimit.weeklyModelReached", defaultValue: "Weekly model limit reached")
    case .credits: String(localized: "chat.usageLimit.creditsReached", defaultValue: "Extra usage limit reached")
    case nil: String(localized: "chat.usageLimit.limitReached", defaultValue: "Usage limit reached")
    }
  }

  /// "3:40 PM" today, "Mon 9:00 AM" this week, else with its date.
  static func clock(_ milliseconds: Double, now: Date = .now) -> String {
    let date = Date(timeIntervalSince1970: milliseconds / 1000)
    if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
    let near = date > now && date.timeIntervalSince(now) < 7 * 86_400
    return near
      ? date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
      : date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
  }

  static func review(_ review: ChatNotice.Review, agent: String) -> String {
    let format: String
    switch review {
    case .autoDenied(let action):
      return String(
        format: String(localized: "chat.notice.autoReviewDenied", defaultValue: "%1$@'s automatic review denied: %2$@"), agent, action)
    case .configuration:
      format = String(localized: "chat.notice.configurationWarning", defaultValue: "%1$@ configuration warning. View details.")
    case .deprecation: format = String(localized: "chat.notice.deprecationNotice", defaultValue: "%1$@ deprecation notice. View details.")
    case .approved: format = String(localized: "chat.notice.safetyReviewApproved", defaultValue: "%1$@ approved this action. View details.")
    case .permissionDenied: format = String(localized: "chat.notice.permissionDenied", defaultValue: "%1$@ denied permission. View details.")
    case .safetyReview:
      format = String(localized: "chat.notice.safetyReview", defaultValue: "%1$@ reported a safety review warning. View details.")
    }
    return String(format: format, agent)
  }

  /// "Claude switched models: A → B.", an account or a permission change, from the frame that states it.
  static func typed(_ notice: ChatNotice, agent: String) -> String? {
    guard let frame = notice.frame, let value = frame.value else { return nil }
    func text(_ keys: String...) -> String? {
      keys.lazy.compactMap { value[$0]?.stringValue }.first { !$0.isEmpty }
    }
    switch (frame.provider, frame.kind) {
    case ("claude", "message:assistant:content:fallback"):
      guard let from = value["from"]?["model"]?.stringValue ?? text("from"), let to = value["to"]?["model"]?.stringValue ?? text("to")
      else { return nil }
      return String(format: String(localized: "chat.notice.modelFallback", defaultValue: "Claude switched models: %1$@ → %2$@."), from, to)
    case ("codex", "notification:model/rerouted"):
      guard let from = text("fromModel", "from"), let to = text("toModel", "to") else { return nil }
      return String(
        format: String(localized: "chat.notice.codexModelRerouted", defaultValue: "Codex switched models: %1$@ → %2$@."), from, to)
    case ("orca", "notice:permission-next-message"):
      guard let mode = text("mode") else { return nil }
      guard let label = PermissionModeWords.name(mode) else {
        return String(
          format: String(
            localized: "chat.notice.permissionOwnNextMessage",
            defaultValue: "%1$@ settings apply from your next message. Stop this reply to apply them now."), agent)
      }
      return String(
        format: String(
          localized: "chat.notice.permissionNextMessage",
          defaultValue: "%1$@ applies from your next message. Stop this reply to apply it now."), label)
    case ("orca", "notice:account-switch"):
      let from = value["fromUnknown"]?.boolValue == true ? nil : text("from")
      let to = value["toUnknown"]?.boolValue == true ? nil : text("to")
      if let reason = text("reason") {
        let said = HostText.localized(reason)
        guard let to else {
          return String(
            format: String(
              localized: "chat.notice.accountNotMovedToUnknown", defaultValue: "Couldn't move this chat to the selected account: %1$@"), said)
        }
        return String(
          format: String(localized: "chat.notice.accountNotMoved", defaultValue: "Couldn't move this chat to %1$@: %2$@"), to, said)
      }
      switch (from, to) {
      case (let from?, let to?):
        return String(
          format: String(
            localized: "chat.notice.accountSwitch", defaultValue: "Finishing this turn on %1$@. Your next message uses %2$@."), from, to)
      case (nil, let to?):
        return String(
          format: String(
            localized: "chat.notice.accountSwitchFromUnknown",
            defaultValue: "Finishing this turn on the previous account. Your next message uses %1$@."), to)
      case (let from?, nil):
        return String(
          format: String(
            localized: "chat.notice.accountSwitchToUnknown",
            defaultValue: "Finishing this turn on %1$@. Your next message uses the selected account."), from)
      case (nil, nil):
        return String(
          localized: "chat.notice.accountSwitchBothUnknown",
          defaultValue: "Finishing this turn on the previous account. Your next message uses the selected account.")
      }
    default: return nil
    }
  }

  /// What the running turn's last line says about a provider call it is retrying (native-chat-retry-status.ts).
  static func retry(_ retry: ChatRetry, now: Date = .now) -> String {
    let wait = retry.retryAt.map { max(0, Int(($0 / 1000 - now.timeIntervalSince1970).rounded(.up))) } ?? 0
    let counted = retry.attempt.flatMap { attempt in
      retry.maxAttempts.flatMap { attempt > 0 && $0 >= attempt ? ("\(attempt)", "\($0)") : nil }
    }
    let http = retry.kind == "temporary_error" ? retry.httpStatus : nil
    let stem =
      switch retry.kind {
      case "rate_limited": "rateLimited"
      case "connection_error": "connectionProblem"
      case "temporary_error": http == nil ? "temporaryError" : "temporaryErrorWithHttpStatus"
      default: "serverBusy"
      }
    let form = wait > 0 ? (counted == nil ? "RetryingIn" : "RetryingInAttempts") : (counted == nil ? "Retrying" : "RetryingAttempts")
    var values: [CVarArg] = []
    if wait > 0 { values.append(WorkSummaryView.duration(wait)) }
    if let counted { values += [counted.0, counted.1] }
    if let http { values.append("\(http)") }
    let label = String(format: Bundle.main.localizedString(forKey: "chat.turnStatus.\(stem)\(form)", value: nil, table: nil), arguments: values)
    if let attempt = retry.attempt, attempt > 0, retry.maxAttempts == nil {
      return String(format: String(localized: "chat.turnStatus.retryWithAttemptNumber", defaultValue: "%1$@ (#%2$@)"), label, "\(attempt)")
    }
    return label
  }
}

/// mobile-permission-mode-copy.ts
enum PermissionModeWords {
  static func name(_ mode: String) -> String? {
    switch mode {
    case "ask": String(localized: "components.native-chat.composer.permissionAsk", defaultValue: "Ask for approval")
    case "accept-edits": String(localized: "components.native-chat.composer.permissionAcceptEdits", defaultValue: "Accept edits")
    case "auto": String(localized: "components.native-chat.composer.permissionAuto", defaultValue: "Approve for me")
    case "full-access": String(localized: "components.native-chat.composer.permissionFullAccess", defaultValue: "Full access")
    default: nil
    }
  }
}

/// A notice's full sentence, what can be changed about it, and the host's own words as code.
final class ChatNoticeSheet: UITableViewController {
  struct Toggle {
    var title: String
    var isOn: Bool
    var isEnabled: Bool
    var set: (Bool) async -> Bool
  }
  struct Link {
    var title: String
    var open: () -> Void
  }

  private enum Row {
    case sentence(String), fact(String, String), toggle(Toggle), link(Link), code(String)
  }
  private var groups: [[Row]]

  init(title: String, sentence: String?, facts: [(String, String)] = [], toggle: Toggle? = nil, link: Link? = nil, details: String?) {
    groups = [
      sentence.map { [.sentence($0)] } ?? [], facts.map { .fact($0.0, $0.1) },
      [toggle.map(Row.toggle), link.map(Row.link)].compactMap { $0 }, details.map { [.code($0)] } ?? [],
    ].filter { !$0.isEmpty }
    super.init(style: .insetGrouped)
    self.title = title
    navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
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
  }

  override func numberOfSections(in tableView: UITableView) -> Int { groups.count }
  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { groups[section].count }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
    cell.accessoryView = nil
    cell.accessoryType = .none
    cell.selectionStyle = .none
    var content = UIListContentConfiguration.valueCell()
    switch groups[indexPath.section][indexPath.row] {
    case .sentence(let text):
      content = .cell()
      content.text = text
    case .fact(let name, let value):
      content.text = name
      content.secondaryText = value
    case .toggle(let toggle):
      content.text = toggle.title
      let control = UISwitch()
      control.isOn = toggle.isOn
      control.isEnabled = toggle.isEnabled
      control.addAction(
        UIAction { [weak self, weak control] _ in
          guard let control else { return }
          control.isEnabled = false
          let wanted = control.isOn
          Task {
            let took = await toggle.set(wanted)
            control.isEnabled = true
            guard !took else { return }
            control.setOn(!wanted, animated: true)
            self?.say(String(localized: "chat.usageLimit.autoContinueFailed", defaultValue: "Couldn't change auto-continue. Try again."))
          }
        }, for: .valueChanged)
      cell.accessoryView = control
    case .link(let link):
      content.text = link.title
      cell.accessoryType = .disclosureIndicator
      cell.selectionStyle = .default
    case .code(let text):
      content = .cell()
      content.text = text
      content.textProperties.font = Typography.mono(ChatProse.codeSize)
      content.textProperties.color = Palette.textSecondary
    }
    cell.contentConfiguration = content
    return cell
  }

  private func say(_ message: String) {
    let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default))
    present(alert, animated: true)
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard case .link(let link) = groups[indexPath.section][indexPath.row] else { return }
    dismiss(animated: true) { link.open() }
  }

  override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint)
    -> UIContextMenuConfiguration?
  {
    let text: String
    switch groups[indexPath.section][indexPath.row] {
    case .sentence(let words), .code(let words): text = words
    default: return nil
    }
    return UIContextMenuConfiguration(actionProvider: { _ in
      UIMenu(children: [
        UIAction(title: String(localized: "common.copy", defaultValue: "Copy"), image: UIImage(systemName: "doc.on.doc")) { _ in
          UIPasteboard.general.string = text
        }
      ])
    })
  }
}

/// A plan the agent wrote, or what a slash command printed in columns.
final class ChatDocumentView: UIView {
  var onOpenURL: ((URL) -> Void)? {
    didSet { body.onOpenURL = onOpenURL }
  }
  private let title = TextLabel(size: Typography.metaSize + 1, color: Palette.textMuted)
  private let body = ChatAnswerMarkdownView()
  private let card = UIView()

  init() {
    super.init(frame: .zero)
    title.text = String(localized: "chat.notice.plan", defaultValue: "Plan")
    card.translatesAutoresizingMaskIntoConstraints = false
    card.layer.cornerRadius = Radius.surface
    card.layer.cornerCurve = .continuous
    let column = UIStackView(arrangedSubviews: [title, body])
    column.axis = .vertical
    column.spacing = Spacing.xs
    column.translatesAutoresizingMaskIntoConstraints = false
    addSubview(card)
    card.addSubview(column)
    NSLayoutConstraint.activate([
      card.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.xs),
      card.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.xs),
      card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      column.topAnchor.constraint(equalTo: card.topAnchor, constant: Spacing.md),
      column.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -Spacing.md),
      column.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Spacing.md),
      column.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Spacing.md),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ text: String, isPlan: Bool, id: String, width: CGFloat) {
    title.isHidden = !isPlan
    card.backgroundColor = isPlan ? Palette.bgRaised : .clear
    body.setWidth(width - (Spacing.lg + Spacing.md) * 2)
    // A fence longer than any in the output keeps the output in one block.
    body.show(isPlan ? text : "~~~~~~\n\(text)\n~~~~~~", streaming: false, identity: id)
  }
}

/// Above the first message while the page before it is read, or when it couldn't be.
final class OlderRowView: UIView {
  var onRetry: (() -> Void)?
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let label = TextLabel(size: Typography.metaSize + 1, color: Palette.textMuted, alignment: .center, lines: 2)
  private let retry = UIButton(configuration: .gray())

  init() {
    super.init(frame: .zero)
    spinner.accessibilityLabel = String(localized: "chat.listHeader.loadingEarlier", defaultValue: "Loading earlier messages")
    retry.configuration?.title = String(localized: "chat.listHeader.tryAgain", defaultValue: "Try Again")
    retry.configuration?.cornerStyle = .capsule
    retry.configuration?.buttonSize = .small
    retry.configuration?.baseForegroundColor = Palette.textPrimary
    retry.addAction(UIAction { [weak self] _ in self?.onRetry?() }, for: .primaryActionTriggered)
    spinner.keepWidth()
    let row = UIStackView(arrangedSubviews: [spinner, label, retry])
    row.spacing = Spacing.md
    row.alignment = .center
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: 44),
      row.centerXAnchor.constraint(equalTo: centerXAnchor),
      row.centerYAnchor.constraint(equalTo: centerYAnchor),
      row.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: Spacing.lg),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ failure: ChatSessionModel.OlderFailure?, animated: Bool) {
    label.isHidden = failure == nil
    retry.isHidden = failure != .retryable
    label.text = failure == .permanent
      ? String(localized: "chat.listHeader.earlierUnavailable", defaultValue: "Earlier messages can't be loaded.")
      : String(localized: "chat.listHeader.loadEarlierFailed", defaultValue: "Couldn't load earlier messages")
    guard failure == nil else { return spinner.stopAnimating() }
    guard !spinner.isAnimating else { return }
    spinner.startAnimating()
    guard animated else { return }
    // A page that comes at once never flashes it.
    spinner.alpha = 0
    UIView.animate(withDuration: 0.2, delay: 0.2) { self.spinner.alpha = 1 }
  }
}
