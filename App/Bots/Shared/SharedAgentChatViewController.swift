import OrcaCore
import UIKit

/// One of your chats with a teammate's agent (bots/shared-agents/MobileSharedAgentChat.tsx): the regular chat on the
/// agent's own host, with no workspace, terminal or tabs around it.
final class SharedAgentChatViewController: UIViewController {
  private var row: SharedAgents.Row
  private let sessionId: String
  private let chatTitle: String?
  private let bar = SharedAgentTitleView()
  private let away = UIStackView()
  private let awayWords = TextLabel(size: 13, color: Palette.textSecondary, lines: 0)
  private var chat: ChatViewController?
  /// What the shown chat was opened with; another line to the host, or its first word on what it supports, opens it again.
  private var opened: (session: HostSession, knewHost: Bool)?
  /// Its host has said what it supports, and which agent this is.
  private var knowsHost: Bool { row.session?.status != nil && row.bot != nil }

  init(row: SharedAgents.Row, sessionId: String, chatTitle: String?) {
    self.row = row
    self.sessionId = sessionId
    self.chatTitle = chatTitle
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    navigationItem.titleView = bar
    navigationItem.largeTitleDisplayMode = .never
    navigationItem.backButtonDisplayMode = .minimal
    let text = UIBarButtonItem(
      image: Lucide.aLargeSmall.image(size: 20, strokeWidth: 2),
      primaryAction: UIAction(image: Lucide.aLargeSmall.image(size: 20, strokeWidth: 2)) { [weak self] _ in
        self?.present(ChatTextSettingsController.sheet(), animated: true)
      })
    text.accessibilityLabel = String(localized: "session.header.textSize", defaultValue: "Text size")
    navigationItem.rightBarButtonItem = text
    away.addArrangedSubview(LucideView(.cloudOff, size: 15, strokeWidth: 2, color: Palette.textMuted))
    away.addArrangedSubview(awayWords)
    away.spacing = Spacing.sm
    away.alignment = .center
    away.isHidden = true
    away.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(away)
    NSLayoutConstraint.activate([
      away.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Spacing.sm),
      away.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
      away.trailingAnchor.constraint(lessThanOrEqualTo: view.layoutMarginsGuide.trailingAnchor),
    ])
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if isMovingFromParent { chat?.model.stop() }
  }

  override func updateProperties() {
    super.updateProperties()
    let current = AppModel.shared.sharedAgents.row(shareId: row.id, on: row.pairedHostId)
    if let current { row = current }
    let owner = row.listing.ownerName
    bar.show(
      row, title: chatTitle ?? String(localized: "bots.chats.untitled", defaultValue: "New chat"),
      line: String(localized: "bots.shared.chatOf", defaultValue: "\(row.name) · Shared by \(owner)"), live: row.isLive)
    guard current != nil else {
      close()
      away.isHidden = true
      contentUnavailableConfiguration = SharedAgentText.removed(row) { [weak self] in
        self?.navigationController?.popToRootViewController(animated: true)
      }
      return
    }
    contentUnavailableConfiguration = nil
    if let session = row.session, opened?.session !== session || (opened?.knewHost == false && knowsHost) {
      open(on: session)
    }
    awayWords.text = SharedAgentText.reconnecting(owner)
    away.isHidden = row.isLive
    chat?.additionalSafeAreaInsets.top = row.isLive ? 0 : 34
    chat?.canReachAgent = row.isLive
  }

  private func open(on session: HostSession) {
    close()
    opened = (session, knowsHost)
    let model = ChatSessionModel(
      api: session.api, sessionId: sessionId, capabilities: session.status?.capabilities ?? [], connectionId: nil, host: session,
      agent: row.bot?.agent)
    let next = ChatViewController(model: model)
    let home = "shared:" + row.listing.environmentId
    next.worktreeId = home
    next.imageLoader = ChatImageLoader(api: session.api, worktreeId: home)
    next.isBotChat = true
    addChild(next)
    view.insertSubview(next.view, belowSubview: away)
    next.view.pin(to: view)
    next.didMove(toParent: self)
    setContentScrollView(next.edgeScrollView)
    chat = next
  }

  private func close() {
    guard let chat else { return }
    chat.model.stop()
    chat.willMove(toParent: nil)
    chat.view.removeFromSuperview()
    chat.removeFromParent()
    self.chat = nil
    opened = nil
  }
}
