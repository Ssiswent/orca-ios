import OrcaCore
import UIKit

/// "Hand <workspace> to a bot" (workspace-hand-to-bot-sheet.tsx): which bot, and what it should do with the workspace.
/// The workspace moves under the bot, its agents keep running and work for it, and the bot's chat opens.
final class HandToBotViewController: UITableViewController {
  private let session: HostSession
  private let opened: Worktree
  /// Opens the bot's chat about it.
  private let onHandedOver: (Bot, String) -> Void
  private let goal = UITextView()
  private let goalPlaceholder = UILabel()
  private var purposes: [String: String] = [:]
  private var pickedId: String?
  /// A bot made here for this workspace, which may not be listed yet; it hears of it in its Home Chat.
  private var made: Bot?
  private var failure: String?
  private var busy = false

  init(session: HostSession, worktree: Worktree, onHandedOver: @escaping (Bot, String) -> Void) {
    self.session = session
    opened = worktree
    self.onHandedOver = onHandedOver
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  static func sheet(session: HostSession, worktree: Worktree, onHandedOver: @escaping (Bot, String) -> Void) -> UIViewController {
    let navigation = UINavigationController(
      rootViewController: HandToBotViewController(session: session, worktree: worktree, onHandedOver: onHandedOver))
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    return navigation
  }

  /// As last read, so the bot that has it follows a move made since this opened.
  private var worktree: Worktree { session.worktree(id: opened.id) ?? opened }
  private var name: String { opened.displayName.isEmpty ? opened.repo : opened.displayName }
  private var bots: [Bot] {
    let listed = session.bots.bots
    return made.map { made in listed.contains { $0.id == made.id } ? listed : [made] + listed } ?? listed
  }
  private var holder: Bot? { worktree.holder(among: session.worktrees, bots: bots) }
  private var picked: Bot? { bots.first { $0.id == pickedId } }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(format: String(localized: "bots.handToBot.title", defaultValue: "Hand %@ to a bot"), name)
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    tableView.keyboardDismissMode = .interactive
    let font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17))
    goal.font = font
    goal.adjustsFontForContentSizeCategory = true
    goal.backgroundColor = .clear
    goal.isScrollEnabled = false
    goal.textContainerInset = .zero
    goal.textContainer.lineFragmentPadding = 0
    goal.delegate = self
    goal.accessibilityLabel = String(localized: "bots.handToBot.goal", defaultValue: "What should it do with this?")
    goalPlaceholder.font = font
    goalPlaceholder.adjustsFontForContentSizeCategory = true
    goalPlaceholder.textColor = .placeholderText
    goalPlaceholder.text = String(localized: "bots.handToBot.goalPlaceholder", defaultValue: "e.g. get it merged by Friday")
    goalPlaceholder.isAccessibilityElement = false
    for view in [goal, goalPlaceholder] { view.translatesAutoresizingMaskIntoConstraints = false }
    updateButton()
    Task { [weak self, session] in
      let purposes = await session.api.botPurposes()
      guard let self, !purposes.isEmpty else { return }
      self.purposes = purposes
      self.tableView.reloadSections([0], with: .none)
    }
  }

  override func updateProperties() {
    super.updateProperties()
    _ = (session.bots, session.worktrees)
    tableView.reloadSections([0], with: .none)
    updateButton()
  }

  private func updateButton() {
    isModalInPresentation = busy
    navigationItem.leftBarButtonItem?.isEnabled = !busy
    goal.isEditable = !busy
    if busy {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      navigationItem.rightBarButtonItem = UIBarButtonItem(customView: spinner)
      return
    }
    let button = UIBarButtonItem(
      title: String(localized: "bots.handToBot.handOver", defaultValue: "Hand over"), style: .prominent, target: nil, action: nil)
    button.primaryAction = UIAction(title: button.title ?? "") { [weak self] _ in self?.handOver() }
    button.isEnabled = picked != nil
    navigationItem.rightBarButtonItem = button
  }

  private func handOver() {
    guard let bot = picked, !busy else { return }
    view.endEditing(true)
    busy = true
    failure = nil
    updateButton()
    tableView.reloadSections([0], with: .none)
    let worktree = worktree
    let agents = worktree.agents.map { agent in
      agent.agentType.map { NewWorkspaceViewController.agentNames[$0] ?? $0 } ?? "Agent"
    }
    Task {
      do {
        let sessionId = try await session.api.handOver(
          worktree, to: bot, agents: agents, goal: goal.text, inHome: bot.id == made?.id)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        await session.refresh()
        dismiss(animated: true) { [onHandedOver] in onHandedOver(bot, sessionId) }
      } catch {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        failure = Self.message(error, name: name, bot: bot.name)
        busy = false
        updateButton()
        tableView.reloadSections([0], with: .none)
      }
    }
  }

  private static func message(_ error: Error, name: String, bot: String) -> String {
    switch error as? BotHandOverFailure {
    case .notMoved(let reason): return reason
    case .putBack(let reason):
      return String(
        format: String(localized: "bots.handToBot.putBack", defaultValue: "%1$@ %2$@ stayed where it was."), reason, name)
    case .movedSince(let reason):
      return String(
        format: String(localized: "bots.handToBot.movedSince", defaultValue: "%1$@ %2$@ stays where you moved it."), reason, name)
    case .leftWithBot(let reason):
      return String(
        format: String(
          localized: "bots.handToBot.leftMoved",
          defaultValue: "%1$@ %2$@ is under %3$@ now; move it back from its menu."), reason, name, bot
      ).trimmingCharacters(in: CharacterSet(charactersIn: " 。"))
    case nil: return error.localizedDescription
    }
  }

  // MARK: Table

  override func numberOfSections(in tableView: UITableView) -> Int { 2 }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    section == 0 ? bots.count + 1 : 1
  }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    if section == 0 {
      switch opened.agents.count {
      case 0: return String(localized: "bots.handToBot.noAgents", defaultValue: "It has no agents running.")
      case 1:
        return String(localized: "bots.handToBot.oneAgent", defaultValue: "Its agent keeps running and works for the bot.")
      default:
        return String(
          format: String(
            localized: "bots.handToBot.agents", defaultValue: "Its %@ agents keep running and work for the bot."),
          "\(opened.agents.count)")
      }
    }
    return String(localized: "bots.handToBot.goal", defaultValue: "What should it do with this?") + " "
      + String(localized: "bots.handToBot.optional", defaultValue: "(optional)")
  }

  override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
    guard section == 0, let text = failure ?? moveNote else { return nil }
    let footer = UITableViewHeaderFooterView()
    var content = UIListContentConfiguration.footer()
    content.text = text
    if failure != nil { content.textProperties.color = Palette.statusRed }
    footer.contentConfiguration = content
    return footer
  }

  private var moveNote: String? {
    guard let holder, let picked else { return nil }
    return String(
      format: String(
        localized: "bots.handToBot.moveNote",
        defaultValue: "%1$@ has this workspace now. Handing it over moves it, and its agents, to %2$@."), holder.name, picked.name)
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    if indexPath.section == 1 {
      let cell = UITableViewCell()
      cell.selectionStyle = .none
      cell.contentView.addSubview(goal)
      cell.contentView.addSubview(goalPlaceholder)
      let margins = cell.contentView.layoutMarginsGuide
      NSLayoutConstraint.activate([
        goal.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
        goal.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
        goal.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: Spacing.md),
        goal.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -Spacing.md),
        goalPlaceholder.leadingAnchor.constraint(equalTo: goal.leadingAnchor),
        goalPlaceholder.trailingAnchor.constraint(lessThanOrEqualTo: goal.trailingAnchor),
        goalPlaceholder.topAnchor.constraint(equalTo: goal.topAnchor),
      ])
      return cell
    }
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    cell.accessoryView = nil
    cell.accessoryType = .none
    cell.isUserInteractionEnabled = !busy
    var content = UIListContentConfiguration.subtitleCell()
    content.imageProperties.reservedLayoutSize = CGSize(width: 32, height: 32)
    content.secondaryTextProperties.color = Palette.textSecondary
    content.secondaryTextProperties.numberOfLines = 1
    guard indexPath.row > 0 else {
      content.text = String(localized: "bots.handToBot.newBot", defaultValue: "New bot…")
      content.secondaryText = String(localized: "bots.handToBot.newBotNote", defaultValue: "Set one up for this workspace")
      content.image = Lucide.plus.image(size: 20)
      content.imageProperties.tintColor = Palette.textSecondary
      cell.contentConfiguration = content
      return cell
    }
    let bot = bots[indexPath.row - 1]
    content.text = bot.name
    content.secondaryText = purposes[bot.id]
    content.image = BotAvatarView.picture(of: bot, size: 32)
    if holder?.id == bot.id {
      content.textProperties.color = Palette.textMuted
      cell.isUserInteractionEnabled = false
      let has = UILabel()
      has.text = String(localized: "bots.handToBot.hasIt", defaultValue: "Has it now")
      has.font = .preferredFont(forTextStyle: .subheadline)
      has.textColor = Palette.textMuted
      has.sizeToFit()
      cell.accessoryView = has
    } else if bot.id == pickedId {
      cell.accessoryType = .checkmark
    }
    cell.contentConfiguration = content
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard !busy else { return }
    if indexPath.section == 1 {
      goal.becomeFirstResponder()
      return
    }
    Haptics.select()
    if indexPath.row == 0 { return newBot() }
    pickedId = bots[indexPath.row - 1].id
    updateButton()
    tableView.reloadSections([0], with: .none)
  }

  /// A bot made for this workspace takes it as soon as it exists; this page stays to say why when it can't.
  private func newBot() {
    let agents = worktree.agents.compactMap(\.agentType)
    let seed = NewBotViewController.Seed(
      name: opened.suggestedBotName, purpose: opened.suggestedBotPurpose,
      agent: agents.first { id in NewBotViewController.agents.contains { $0.id == id } },
      origin: String(
        format: String(
          localized: "bots.handToBot.newBotOrigin",
          defaultValue: "From %@. It takes the workspace over when you create it."), name))
    present(
      NewBotViewController.sheet(session: session, seed: seed) { [weak self] bot in
        guard let self else { return }
        made = bot
        pickedId = bot.id
        tableView.reloadSections([0], with: .none)
        handOver()
      }, animated: true)
  }
}

extension HandToBotViewController: UITextViewDelegate {
  func textViewDidChange(_ textView: UITextView) {
    goalPlaceholder.isHidden = !textView.text.isEmpty
    // The box grows with its text.
    UIView.performWithoutAnimation { tableView.performBatchUpdates(nil) }
  }
}
