import OrcaCore
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// A room is tied to the paired host that listed it, including when another host has the same group ID.
final class BotGroupViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, DetailPage {
  let session: HostSession
  var groupId: String { group.id }
  private let room: BotGroupRoom
  private var group: BotGroup
  private var history: BotGroupHistory?
  private var historyConnection: Date?
  private var lines: [BotGroupTranscriptRow] = []
  private var updates: Task<Void, Never>?
  private var readTask: Task<Void, Never>?
  private var readId: UUID?
  private var refreshQueued = false
  private var readError: String?
  private var sendError: String?
  private var outgoing = BotGroupOutgoing()
  private var showsEarlier = false
  private var followsTail = true
  private var updatingRows = false
  private var measuredWidth: CGFloat = 0
  private var measuredHeights: [String: CGFloat] = [:]
  private var sizingCells: [BotGroupTranscriptCell.Kind: BotGroupTranscriptCell] = [:]
  private var renderedBots: [Bot] = []
  private var attachmentSessionId: String?
  private var attachmentError: String?
  private var mentionToken: ComposerToken?
  /// The rooms are under the name (bots/MobileBotGroupRoomBar.tsx).
  private var actionsItem: UIBarButtonItem?
  private lazy var itemsItem: UIBarButtonItem = {
    let item = UIBarButtonItem(
      image: Lucide.listChecks.image(size: 20, strokeWidth: 2), primaryAction: UIAction { [weak self] _ in self?.openItems() })
    item.accessibilityLabel = String(localized: "session.header.items", defaultValue: "Items")
    return item
  }()
  private lazy var titleView = BotGroupTitleView { [weak self] in self?.roomMenu() ?? [] }
  private let links = ChatLinkHandler()
  private var resolvingPath = false
  private let readers: BotGroupReaders
  private var reading = BotGroupTranscriptRow.Reading()
  private var turnReads: [String: Task<Void, Never>] = [:]
  private var saving = false
  private var repliesTitle: String?
  private var repliesMenu: [String] = []
  private lazy var images = ChatImageLoader(api: session.api, worktreeId: group.folderWorkspaceId.map { "folder:\($0)" } ?? "")
  private let prompts = BotGroupPromptStrip()
  private let empty = BotGroupEmptyView()
  #if DEBUG && targetEnvironment(simulator)
  private var preview = false
  private var previewOpensKeyboard = false

  func showPreview(messages: [BotGroupMessage], keyboard: Bool, atTop: Bool, attachments: [OutgoingAttachment]) {
    preview = true
    previewOpensKeyboard = keyboard
    loadViewIfNeeded()
    status.isHidden = true
    composer.setGroupSendState(available: true, sending: false)
    if !attachments.isEmpty {
      composer.setMentionMenu(UIMenu(children: [UIAction(title: "Avery") { [weak self] _ in self?.composer.insertMention("Avery") }]))
      composer.restore(text: "", attachments: attachments)
    }
    followsTail = !atTop
    reloadRows(BotGroupTranscriptRow.rows(messages: messages, replies: []), earlier: true, followTail: !atTop)
  }
  #endif

  private let table = UITableView(frame: .zero, style: .plain)
  private let status = TextLabel(size: 14, color: Palette.textSecondary, alignment: .center)
  private let composer = ChatComposerView(
    groupPlaceholder: String(localized: "bots.groups.composerPlaceholder", defaultValue: "Message the group, @ to mention a bot"))
  private let input = UIStackView()
  private let suggestions = ChatSuggestionPanel()
  private let toBottom = UIButton(configuration: .glass())
  private let dim = UIView()
  /// Half open like a laptop: the room above the crease, what is typed or answered below it, then other sessions.
  private let creaseLayout = CreaseLayout()
  private var shelf: AgentsViewController?

  init(session: HostSession, group: BotGroup, threadId: String? = nil) {
    self.session = session
    self.group = group
    room = BotGroupRoom(groupId: group.id, threadId: threadId)
    readers = BotGroupReaders(session: session)
    super.init(nibName: nil, bundle: nil)
    hidesBottomBarWhenPushed = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.largeTitleDisplayMode = .never
    view.backgroundColor = Palette.bgBase
    table.backgroundColor = Palette.bgBase
    table.dataSource = self
    table.delegate = self
    table.keyboardDismissMode = .interactive
    table.separatorStyle = .none
    table.estimatedRowHeight = 0
    table.contentInsetAdjustmentBehavior = .never
    table.alwaysBounceVertical = true
    table.register(UITableViewCell.self, forCellReuseIdentifier: "earlier")
    for kind in BotGroupTranscriptCell.Kind.allCases {
      table.register(BotGroupTranscriptCell.self, forCellReuseIdentifier: kind.rawValue)
    }
    table.refreshControl = UIRefreshControl(frame: .zero, primaryAction: UIAction { [weak self] _ in self?.load() })
    status.numberOfLines = 0
    status.font = .preferredFont(forTextStyle: .footnote)
    status.adjustsFontForContentSizeCategory = true
    table.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(table)
    input.addArrangedSubview(status)
    input.addArrangedSubview(prompts)
    prompts.isHidden = true
    prompts.onOpen = { [weak self] seat in self?.answer(seat) }
    empty.isHidden = true
    table.backgroundView = empty
    input.addArrangedSubview(composer)
    input.axis = .vertical
    input.translatesAutoresizingMaskIntoConstraints = false
    dim.backgroundColor = .black
    dim.alpha = 0
    dim.isUserInteractionEnabled = false
    dim.translatesAutoresizingMaskIntoConstraints = false
    // Under the composer but over the transcript while using its full-screen editor.
    table.addSubview(dim)
    view.addSubview(input)
    view.addSubview(toBottom)
    view.addSubview(suggestions)
    toBottom.configuration?.image = UIImage(systemName: "arrow.down")
    toBottom.configuration?.cornerStyle = .capsule
    toBottom.accessibilityLabel = String(localized: "chat.scrollToBottom", defaultValue: "Scroll to bottom")
    toBottom.translatesAutoresizingMaskIntoConstraints = false
    toBottom.isHidden = true
    toBottom.addAction(UIAction { [weak self] _ in
      self?.followsTail = true
      self?.scrollToBottom(animated: !UIAccessibility.isReduceMotionEnabled)
    }, for: .primaryActionTriggered)
    NSLayoutConstraint.activate([
      table.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      table.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      table.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      input.topAnchor.constraint(greaterThanOrEqualTo: table.topAnchor),
      input.leadingAnchor.constraint(equalTo: table.leadingAnchor),
      input.trailingAnchor.constraint(equalTo: table.trailingAnchor),
      dim.topAnchor.constraint(equalTo: table.frameLayoutGuide.topAnchor),
      dim.leadingAnchor.constraint(equalTo: table.frameLayoutGuide.leadingAnchor),
      dim.trailingAnchor.constraint(equalTo: table.frameLayoutGuide.trailingAnchor),
      dim.bottomAnchor.constraint(equalTo: table.frameLayoutGuide.bottomAnchor),
      toBottom.trailingAnchor.constraint(equalTo: table.trailingAnchor, constant: -Spacing.lg),
      suggestions.leadingAnchor.constraint(equalTo: input.leadingAnchor),
      suggestions.trailingAnchor.constraint(equalTo: input.trailingAnchor),
    ])
    creaseLayout.rest = [
      table.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
      input.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
      toBottom.bottomAnchor.constraint(equalTo: input.topAnchor, constant: -Spacing.sm),
      suggestions.bottomAnchor.constraint(equalTo: composer.topAnchor),
    ]
    NSLayoutConstraint.activate(creaseLayout.rest)
    registerForTraitChanges([CreaseTrait.self]) { (self: Self, _) in self.view.setNeedsLayout() }
    view.keyboardLayoutGuide.usesBottomSafeArea = true
    composer.onSend = { [weak self] text, attachments, _ in self?.send(text, attachments: attachments) }
    composer.dictationPlace = { [weak self] in (self?.session, nil) }
    composer.dictationHome = { [weak self] in
      guard let self else { return nil }
      return .init(key: self.draftKey, title: self.group.name, link: self.launchPlace)
    }
    composer.onLateDictation = { [draftKey] words in ChatDraftStore.add(words, to: draftKey) }
    composer.onDictationSetup = { [weak self] host in self?.present(VoiceSettingsViewController.sheet(for: host), animated: true) }
    composer.onStop = { [weak self] in self?.stop() }
    composer.modelChip.configuration?.image = nil
    composer.onError = { [weak self] error in
      self?.attachmentError = error
      self?.updateControls()
    }
    composer.onAttachmentEdit = { [weak self] in
      self?.attachmentError = nil
      self?.updateControls()
    }
    composer.onPickPhotos = { [weak self] in self?.pickPhotos() }
    composer.onTakePhoto = { [weak self] in self?.takePhoto() }
    composer.onPickFiles = { [weak self] in self?.pickFiles() }
    composer.onOpenImages = { [weak self] images, index in
      self?.present(ImageViewerController(sources: images.map { .image($0) }, index: index), animated: true)
    }
    composer.upload = { [weak self] attachment, progress in
      guard let self, let member = attachmentSessionId, let connectedAt = session.lastConnectedAt else {
        throw AttachmentError.unsupportedByHost
      }
      let path = try await session.api.uploadFile(attachment.data, name: attachment.name, sessionId: member, progress: progress)
      guard session.lastConnectedAt == connectedAt, attachmentSessionId == member else { throw ConnectionError.interrupted }
      return path
    }
    composer.fullTextHeight = { [weak self] in
      guard let self else { return 0 }
      let room = view.keyboardLayoutGuide.layoutFrame.minY - view.safeAreaInsets.top - Spacing.md
      return room - (composer.bounds.height - composer.textView.bounds.height)
    }
    composer.onFullScreen = { [weak self] progress in self?.dim.alpha = 0.22 * progress }
    composer.onHeightChange = { [weak self] in self?.view.setNeedsLayout() }
    composer.onToken = { [weak self] token in
      self?.updateMentionSuggestions(token)
      self?.updateReplies()
    }
    suggestions.onPick = { [weak self] row in
      guard let self, let mentionToken else { return }
      composer.complete(mentionToken, with: row.insert)
    }
    NotificationCenter.default.addObserver(self, selector: #selector(chatTextChanged), name: ChatTextSettings.changed, object: nil)
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: BotGroupViewController, _) in
      controller.chatTextChanged()
    }
    let draft = ChatDraftStore.load(draftKey)
    if !draft.text.isEmpty || !draft.attachments.isEmpty { composer.restore(text: draft.text, attachments: draft.attachments) }
    NotificationCenter.default.addObserver(
      self, selector: #selector(saveDraft), name: UIApplication.didEnterBackgroundNotification, object: nil)
    session.watchChatStatuses()
    if let cached = session.cachedBotGroupHistory(room) {
      history = cached
      group = cached.group
      renderedBots = session.bots.bots
      render(followTail: true)
    }
    updateControls()
  }

  override func viewWillLayoutSubviews() {
    super.viewWillLayoutSubviews()
    creaseLayout.update(view) { band in
      let fold = view.topAnchor
      return [
        table.bottomAnchor.constraint(equalTo: fold, constant: band.minY),
        input.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor),
        toBottom.bottomAnchor.constraint(lessThanOrEqualTo: input.topAnchor, constant: -Spacing.sm),
        suggestions.bottomAnchor.constraint(lessThanOrEqualTo: composer.topAnchor),
      ]
        + [
          // A tall draft pushes up past the crease, never under the keyboard.
          input.topAnchor.constraint(equalTo: fold, constant: band.maxY + Spacing.sm),
          toBottom.bottomAnchor.constraint(equalTo: fold, constant: band.minY - Spacing.sm),
          suggestions.bottomAnchor.constraint(equalTo: fold, constant: band.minY),
        ].map { $0.priority = .defaultHigh; return $0 }
    }
    followShelf()
  }

  /// Under the composer, the sessions to switch to, as below any chat; the keyboard takes their place.
  private func followShelf() {
    guard let band = creaseLayout.band else {
      guard let shelf else { return }
      shelf.willMove(toParent: nil)
      shelf.view.removeFromSuperview()
      shelf.removeFromParent()
      self.shelf = nil
      return
    }
    if let shelf {
      let typing = view.keyboardLayoutGuide.layoutFrame.minY < band.maxY
      // A tall composer leaves it a sliver.
      shelf.view.isHidden = typing || (1..<120).contains(shelf.view.frame.height)
      return
    }
    let shelf = AgentsViewController()
    self.shelf = shelf
    shelf.onOpen = { [weak self] host, row in
      guard let navigation = self?.navigationController else { return }
      let next = SessionViewController(
        session: host, worktreeId: row.worktreeId, sessionId: row.agent.orcaSessionId, paneKey: row.agent.paneKey)
      navigation.setViewControllers(navigation.viewControllers.dropLast() + [next], animated: false)
    }
    addChild(shelf)
    shelf.view.translatesAutoresizingMaskIntoConstraints = false
    view.insertSubview(shelf.view, aboveSubview: table)
    NSLayoutConstraint.activate([
      shelf.view.topAnchor.constraint(equalTo: input.bottomAnchor, constant: Spacing.sm),
      shelf.view.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      shelf.view.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      shelf.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    shelf.didMove(toParent: self)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let width = table.bounds.width
    // As in single chat, keep the viewport stable and inset the rows above the input.
    let bottom = max(0, table.frame.maxY - input.frame.minY + Spacing.sm)
    let insetChanged = abs(table.contentInset.bottom - bottom) > 0.5
    let previousOffset = table.contentOffset.y
    if insetChanged {
      table.contentInset.bottom = bottom
      table.verticalScrollIndicatorInsets.bottom = bottom
    }
    if width > 0, abs(width - measuredWidth) > 0.5 {
      measuredWidth = width
      reloadRows(followTail: true)
    } else if insetChanged || lastTableHeight != table.bounds.height {
      if followsTail {
        scrollToBottom(animated: false)
      } else if !table.isDragging, !table.isDecelerating {
        // A stationary reader keeps the same row and pixel offset unless the new end is nearer.
        table.layoutIfNeeded()
        table.contentOffset.y = min(max(previousOffset, -table.adjustedContentInset.top), bottomOffset)
      }
      updateBottomControl()
    }
    lastTableHeight = table.bounds.height
  }

  private var lastTableHeight: CGFloat = 0

  @objc private func chatTextChanged() {
    guard isViewLoaded else { return }
    reloadRows(followTail: true)
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    #if DEBUG && targetEnvironment(simulator)
    if preview { return }
    #endif
    historyConnection = nil
    updateControls()
    let invalidations = session.botGroupUpdates(groupId: room.groupId)
    updates = Task { [weak self] in
      for await _ in invalidations { self?.load() }
    }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    composer.resumeDictation()
    if followsTail { scrollToBottom(animated: false) }
    #if DEBUG && targetEnvironment(simulator)
    if previewOpensKeyboard {
      previewOpensKeyboard = false
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
        self?.composer.setText("@Avery ")
      }
    }
    #endif
  }

  private var draftKey: String { "group.\(session.host.id).\(room.threadId ?? room.groupId)" }

  @objc private func saveDraft() {
    ChatDraftStore.save(draftKey, text: composer.draftText, attachments: composer.attachments)
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    saveDraft()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    composer.leaveDictation()
    readers.stop()
    for read in turnReads.values { read.cancel() }
    turnReads = [:]
    updates?.cancel()
    updates = nil
    cancelRead()
  }

  private func cancelRead() {
    readTask?.cancel()
    readTask = nil
    readId = nil
    refreshQueued = false
    table.refreshControl?.endRefreshing()
  }

  override func updateProperties() {
    super.updateProperties()
    updateControls()
  }

  private func updateControls() {
    #if DEBUG && targetEnvironment(simulator)
    if preview { return }
    #endif
    let connected = session.connectionState == .connected
    let unavailable = !session.isBotGroupRoomAvailable(room)
    if unavailable {
      cancelRead()
      if history != nil { clearHistory() }
    }
    if updates != nil, connected, !unavailable, let history { readers.follow(history.group) }
    if history != nil {
      reading.live = readers.live(in: history!)
      render(followTail: true)
    }
    let working = group.members.filter { readers.isWorking($0.seat) }.count
    if composer.isWorking != (working > 0) { composer.setWorking(working > 0) }
    prompts.show(group.members.compactMap { member in
      guard let prompt = readers.prompt(member.seat), let seat = member.seat else { return nil }
      return .init(seat: seat, name: session.bot(id: member.botId)?.name ?? "", title: prompt.item.receipt?.title ?? "")
    })
    updateReplies()
    updateAttachmentAvailability()
    composer.setGroupSendState(available: canSend, sending: outgoing.isSending)
    if unavailable {
      status.text = String(localized: "bots.groups.roomUnavailable", defaultValue: "This group chat is unavailable.")
    } else if !connected {
      status.text = String(localized: "bots.groups.offline", defaultValue: "Waiting for the desktop…")
    } else if let error = attachmentError ?? sendError ?? readError {
      status.text = error
    } else if history == nil {
      status.text = String(localized: "bots.groups.loading", defaultValue: "Loading messages…")
    } else {
      status.text = nil
    }
    status.isHidden = status.text == nil
    empty.isHidden = history == nil || !lines.isEmpty || showsEarlier
    if !empty.isHidden { empty.show(faces, title: room.threadId == nil ? group.name : nil, group: group.name) }

    title = roomTitle(room.threadId)
    let total = group.members.count + (group.remoteMembers?.count ?? 0)
    let present = working > 0
      ? String(localized: "bots.groups.workingCount", defaultValue: "\(working) working")
      : total > 0 ? String(localized: "bots.groups.memberCount", defaultValue: "\(total) bots") : nil
    if navigationItem.titleView !== titleView { navigationItem.titleView = titleView }
    titleView.show(title: title ?? "", line: present, faces: faces, session: session)
    let bots = session.bots.bots
    if bots != renderedBots {
      renderedBots = bots
      if !lines.isEmpty { reloadRows(followTail: true) }
    }
    let mentions = mentionChoices
    composer.setMentionMenu(unavailable || mentions.isEmpty ? nil : UIMenu(children: mentions.map { choice in
      UIAction(title: choice.title, subtitle: choice.detail, image: choice.icon.image(size: 16)) { [weak self] _ in
        self?.composer.insertMention(String(choice.insert.dropFirst()))
      }
    }))
    updateMentionSuggestions(mentionToken)
    if actionsItem == nil {
      let actions = UIBarButtonItem(image: Lucide.ellipsis.image(size: 20), style: .plain, target: nil, action: nil)
      actions.accessibilityLabel = String(localized: "bots.groups.groupActions", defaultValue: "Group actions")
      actions.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.groupMenu() ?? []) }])
      actionsItem = actions
    }
    let items = session.status?.supports(HostCapability.botItems) == true
    if let actionsItem, navigationItem.rightBarButtonItems?.count != (items ? 2 : 1) {
      navigationItem.rightBarButtonItems = items ? [actionsItem, itemsItem] : [actionsItem]
    }
  }

  /// The room's faces: its members as the desktop lists them, then those on other computers.
  private var faces: [Bot] {
    group.members.compactMap { session.bot(id: $0.botId) } + (group.remoteMembers ?? []).map(\.face)
  }

  private func roomTitle(_ threadId: String?) -> String {
    guard let threadId else { return group.name }
    return group.threads?.first { $0.id == threadId }.map(threadTitle)
      ?? String(localized: "bots.groups.newThreadTab", defaultValue: "New thread")
  }

  // MARK: Threads

  private var newThread: UIAction {
    UIAction(
      title: String(localized: "bots.groups.newThreadTab", defaultValue: "New thread"),
      subtitle: String(localized: "bots.groups.newThreadHint", defaultValue: "starts fresh"), image: Lucide.plus.image(size: 18),
      attributes: session.connectionState == .connected && !saving ? [] : .disabled
    ) { [weak self] _ in self?.startThread() }
  }

  private func roomMenu() -> [UIMenuElement] {
    let closed = BotGroupClosedThreads.ids(hostId: session.host.id.uuidString, groupId: room.groupId)
    let threads = group.threads ?? []
    func row(_ threadId: String?, _ icon: Lucide) -> UIAction {
      UIAction(title: roomTitle(threadId), image: icon.image(size: 18), state: threadId == room.threadId ? .on : .off) { [weak self] _ in
        self?.openRoom(threadId)
      }
    }
    let open = threads.filter { !closed.contains($0.id) || $0.id == room.threadId }
    let shut = threads.filter { closed.contains($0.id) && $0.id != room.threadId }
    var menu: [UIMenuElement] = [
      UIMenu(options: .displayInline, children: [row(nil, .users)] + open.map { row($0.id, .messageSquareText) })
    ]
    if !shut.isEmpty {
      menu.append(UIMenu(
        title: String(localized: "bots.groups.closedThreads", defaultValue: "Closed threads"), image: Lucide.archive.image(size: 18),
        children: shut.map { row($0.id, .messageSquareText) }))
    }
    return menu + [UIMenu(options: .displayInline, children: [newThread])]
  }

  private func groupMenu() -> [UIMenuElement] {
    var menu: [UIMenuElement] = [newThread]
    if let threadId = room.threadId {
      menu.append(UIAction(
        title: String(localized: "bots.groups.closeThread", defaultValue: "Close thread"), image: Lucide.x.image(size: 18)
      ) { [weak self] _ in
        guard let self else { return }
        // On this phone only; the desktop keeps the thread.
        BotGroupClosedThreads.set(threadId, closed: true, hostId: session.host.id.uuidString, groupId: room.groupId)
        openRoom(nil)
      })
    }
    return menu + BotGroupActions.menu(
      for: group, session: session, from: self, onSaved: { [weak self] saved in self?.apply(saved) },
      onDeleted: { [weak self] in self?.closePage() })
  }

  /// Takes this room's place, so Back still leaves the group.
  private func openRoom(_ threadId: String?) {
    guard threadId != room.threadId, let navigationController else { return }
    if let threadId { BotGroupClosedThreads.set(threadId, closed: false, hostId: session.host.id.uuidString, groupId: room.groupId) }
    var stack = navigationController.viewControllers
    guard let at = stack.firstIndex(of: self) else { return }
    stack[at] = BotGroupViewController(session: session, group: group, threadId: threadId)
    navigationController.setViewControllers(stack, animated: false)
  }

  private func openItems() {
    let items = BotGroupItemsViewController(session: session, group: group)
    items.onOpenRoom = { [weak self] threadId in
      guard let self, let navigationController else { return }
      if threadId == room.threadId {
        navigationController.popToViewController(self, animated: true)
      } else {
        navigationController.popToViewController(self, animated: false)
        openRoom(threadId)
      }
    }
    navigationController?.pushViewController(items, animated: true)
  }

  private func startThread() {
    guard !saving else { return }
    saving = true
    Task { [weak self, api = session.api, groupId = room.groupId] in
      do {
        let made = try await api.newBotGroupThread(groupId: groupId)
        self?.group = made.group
        self?.openRoom(made.threadId)
      } catch {
        self?.sendError = BotFailureText.text(error)
      }
      self?.saving = false
      self?.updateControls()
    }
  }

  private func apply(_ saved: BotGroup) {
    // Its seats are the room's own, which only a read of this room names.
    group = saved
    updateControls()
    load()
  }

  // MARK: Who answers

  private func updateReplies() {
    guard history != nil, session.connectionState == .connected else {
      if repliesTitle != nil {
        repliesTitle = nil
        composer.setModel(title: nil, menu: nil)
      }
      return
    }
    let bots = session.bots.bots
    let audience =
      switch BotGroupAudience.words(composer.draftText, group: group, bots: bots, runsCompact: runsCompact) {
      case .correctMention: String(localized: "bots.groups.correctMention", defaultValue: "Correct mention")
      case .all: String(localized: "bots.groups.allBots", defaultValue: "All bots")
      case .allCount(let count): String(localized: "bots.groups.allBotsCount", defaultValue: "All bots · \(count)")
      case .onlyMentioned: String(localized: "bots.groups.onlyWhenMentioned", defaultValue: "Only when mentioned")
      case .one(let name): name
      case .left: String(localized: "bots.groups.unavailableBot", defaultValue: "Unavailable bot")
      case .mentioned(let count): String(localized: "bots.groups.mentionedCount", defaultValue: "\(count) mentioned")
      }
    let title = String(localized: "bots.groups.repliesValue", defaultValue: "Replies: \(audience)")
    let members = group.members.compactMap { session.bot(id: $0.botId) }
    let facts = members.map(\.name) + ["\(String(describing: group.replyMode))"]
    guard title != repliesTitle || facts != repliesMenu else { return }
    repliesTitle = title
    repliesMenu = facts
    func choice(_ title: String, _ image: UIImage?, _ mode: BotGroup.ReplyMode) -> UIAction {
      UIAction(title: title, image: image, state: group.replyMode == mode ? .on : .off) { [weak self] _ in self?.setReplies(mode) }
    }
    let menu = UIMenu(
      title: String(localized: "bots.groups.whoAnswers", defaultValue: "Who answers your messages"),
      children: members.map { choice($0.name, nil, .bot($0.id)) } + [
        choice(String(localized: "bots.groups.allBots", defaultValue: "All bots"), Lucide.users.image(size: 18), .all),
        choice(
          String(localized: "bots.groups.onlyWhenMentioned", defaultValue: "Only when mentioned"), Lucide.atSign.image(size: 18),
          .mentions),
      ])
    composer.setModel(title: title, menu: menu)
  }

  private func setReplies(_ mode: BotGroup.ReplyMode) {
    Task { [weak self, api = session.api, group] in
      do {
        let saved = try await api.updateBotGroup(group, replyMode: mode)
        self?.apply(saved)
      } catch {
        self?.sendError = BotFailureText.text(error)
        self?.updateControls()
      }
    }
  }

  private func reply(to botId: String) {
    composer.setText(BotGroupAudience.replying(to: botId, draft: composer.draftText, group: group, bots: session.bots.bots))
    composer.focus()
  }

  // MARK: Stop, and what a member asks

  /// The whole room, or one bot in it.
  private func stop(_ botId: String? = nil) {
    Task { [weak self, api = session.api, room] in
      do {
        if let refusal = try await api.stopBotGroup(room, botId: botId) {
          self?.sendError = refusal.code.isEmpty
            ? String(localized: "bots.groups.stopCouldNotBeConfirmed", defaultValue: "Stop could not be confirmed.")
            : ChatViewController.words(for: refusal, agent: nil)
        }
      } catch {
        self?.sendError = BotFailureText.text(error)
      }
      // The button waits on the members' own chats; this lets it be tapped again.
      self?.composer.setWorking(self?.composer.isWorking ?? false)
      self?.updateControls()
    }
  }

  private func answer(_ seat: String) {
    guard presentedViewController == nil, let (model, item) = readers.prompt(seat) else { return }
    present(prompt: item, in: model)
  }

  private func present(prompt item: TranscriptItem, in model: ChatSessionModel) {
    guard let sheet = PromptSheetController.sheet(item: item, onAnswer: { response in
      let refusal = switch response {
      case .option(let id): await model.respond(to: item, optionId: id)
      case .answers(let answers): await model.answer(item, with: answers)
      }
      return refusal.map { ChatViewController.words(for: $0, agent: model.agent) }
    }) else { return }
    present(sheet, animated: true)
  }

  /// Opens a settled turn's work, reading it once when its bot's chat no longer has it.
  private func toggleTurn(_ operationId: String) {
    if reading.expanded.remove(operationId) != nil {
      turnReads.removeValue(forKey: operationId)?.cancel()
      return render(followTail: false)
    }
    reading.expanded.insert(operationId)
    render(followTail: false)
    guard reading.live[operationId]?.items.contains(where: { if case .turn = $0.body { true } else { false } }) != true,
      reading.fetched[operationId] == nil, turnReads[operationId] == nil, session.connectionState == .connected else { return }
    turnReads[operationId] = Task { [weak self, api = session.api, room] in
      let items = try? await api.botGroupTurnRows(room, operationId: operationId)
      guard let self, !Task.isCancelled else { return }
      turnReads[operationId] = nil
      if let items { reading.fetched[operationId] = items } else { reading.expanded.remove(operationId) }
      render(followTail: false)
    }
  }

  private var canSend: Bool {
    guard let historyConnection else { return false }
    return session.canReadBotGroups && session.isBotGroupRoomAvailable(room) && session.lastConnectedAt == historyConnection
  }

  private func updateAttachmentAvailability() {
    let member = history?.attachmentSessionId
    let notice: String?
    if !canSend {
      notice = String(localized: "bots.groups.attachmentsWaitForDesktop", defaultValue: "Connect to the desktop and open the group to attach files.")
    } else if !BotGroupHistory.supportsAttachments(on: session.status) {
      notice = String(localized: "bots.groups.attachmentsHostTooOld", defaultValue: "Update the desktop to attach files in group chats.")
    } else if member == nil {
      notice = String(localized: "bots.groups.attachmentsNeedLocalBot", defaultValue: "Add a Bot from this desktop to attach files in this room.")
    } else {
      notice = nil
    }
    attachmentSessionId = notice == nil ? member : nil
    composer.setGroupAttachmentNotice(notice)
  }

  private var mentionChoices: [ChatSuggestionPanel.Row] {
    let memberIDs = Set(group.members.map(\.botId))
    let local = renderedBots.filter { memberIDs.contains($0.id) }.map { ($0.name, nil as String?) }
    let remote = (group.remoteMembers ?? []).map { ($0.name, Optional($0.computer)) }
    let members = (local + remote).sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
    guard !memberIDs.isEmpty || !members.isEmpty else { return [] }
    return members.map { name, computer in
      ChatSuggestionPanel.Row(icon: .bot, title: name, detail: computer, insert: "@" + name)
    } + [ChatSuggestionPanel.Row(icon: .users, title: "@everyone", detail: nil, insert: "@everyone")]
  }

  private var runsCompact: Bool {
    composer.attachments.isEmpty && session.status?.supports(HostCapability.botGroupCompact) == true
  }

  /// `/word` at the start or right after the names that address it, with the commands of the one bot that would answer.
  private func commandSuggestions() -> (token: ComposerToken, rows: [ChatSuggestionPanel.Row])? {
    let text = composer.draftText as NSString
    let cursor = composer.textView.selectedRange.location
    guard cursor <= text.length, composer.textView.isFirstResponder else { return nil }
    let slash = text.range(of: "/", options: .backwards, range: NSRange(location: 0, length: cursor)).location
    guard slash != NSNotFound else { return nil }
    let before = text.substring(to: slash)
    let query = text.substring(with: NSRange(location: slash + 1, length: cursor - slash - 1))
    guard !query.contains(where: \.isWhitespace), before.isEmpty || before.hasPrefix("@") && before.last?.isWhitespace == true,
      let id = BotGroupAudience.recipient(before, group: group, bots: session.bots.bots),
      let model = group.members.first(where: { $0.botId == id })?.seat.flatMap({ readers.models[$0] })
    else { return nil }
    // Orca's side questions fork a chat, which a room has no place for.
    var commands = model.commands.filter { !ChatCommand.sideChatCommands.contains($0.name) && $0.name != "compact" }
    if runsCompact {
      commands.insert(
        ChatCommand(
          name: "compact",
          description: String(
            localized: "components.native-chat.slashCommandDescriptions.compactContext", defaultValue: "Compact conversation context"),
          argumentHint: nil), at: 0)
    }
    let rows = ChatCommand.matching(query, in: commands).prefix(30).map {
      ChatSuggestionPanel.Row(
        icon: $0.kind == "skill" ? .sparkles : .squareChevronRight,
        title: "/" + $0.name + ($0.argumentHint.map { " " + $0 } ?? ""), detail: $0.description, insert: "/" + $0.name)
    }
    return (.command(query: query, range: NSRange(location: slash, length: cursor - slash)), Array(rows))
  }

  private func updateMentionSuggestions(_ token: ComposerToken?) {
    if !outgoing.isSending, let commands = commandSuggestions() {
      mentionToken = commands.token
      return suggestions.show(commands.rows)
    }
    mentionToken = token
    guard !outgoing.isSending, session.botGroupListingState != .unavailable, composer.textView.isFirstResponder,
      case let .file(query, _)? = token
    else { return suggestions.show([]) }
    suggestions.show(mentionChoices.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) })
  }

  private func threadTitle(_ thread: BotGroup.Thread) -> String {
    thread.title ?? String(localized: "bots.groups.items.thread", defaultValue: "Thread")
  }

  private func load(earlier: Bool = false) {
    guard let connectedAt = session.lastConnectedAt, session.canReadBotGroups, session.isBotGroupRoomAvailable(room) else {
      table.refreshControl?.endRefreshing()
      return
    }
    guard readTask == nil else {
      if !earlier { refreshQueued = true }
      return
    }
    let id = UUID()
    readId = id
    let previous = history
    let api = session.api
    let room = room
    readTask = Task { [weak self] in
      do {
        let next: BotGroupHistory
        if earlier, let previous {
          next = try await api.earlierBotGroupHistory(room, history: previous)
        } else {
          next = try await api.botGroupHistory(room, retaining: previous)
        }
        if let self, readId == id, session.connectionState == .connected, session.lastConnectedAt == connectedAt,
          session.isBotGroupRoomAvailable(room)
        {
          readError = nil
          history = next
          historyConnection = connectedAt
          session.rememberBotGroupHistory(next, room: room)
          group = next.group
          if let post = outgoing.reconcile(next) {
            clearSentDraft(post)
          }
          render(followTail: !earlier)
        }
      } catch {
        if let self, readId == id, session.lastConnectedAt == connectedAt {
          if let error = error as? RPCError, Self.roomUnavailable(error) { clearHistory() }
          readError = BotFailureText.text(error)
        }
      }
      guard let self, readId == id else { return }
      readTask = nil
      readId = nil
      table.refreshControl?.endRefreshing()
      updateControls()
      if refreshQueued {
        refreshQueued = false
        load()
      }
    }
  }

  private static func roomUnavailable(_ error: RPCError) -> Bool {
    if ["forbidden", "method_not_found", "not_found"].contains(error.code) { return true }
    // The desktop currently sends these missing group and thread errors as runtime_error.
    return error.code == "runtime_error" && ["Group not found.", "This thread is no longer in the group."].contains(error.message)
  }

  private func clearHistory() {
    session.forgetBotGroupHistory(room)
    history = nil
    historyConnection = nil
    outgoing = BotGroupOutgoing()
    sendError = nil
    attachmentError = nil
    attachmentSessionId = nil
    composer.restore(text: "", attachments: [])
    suggestions.show([])
    reloadRows([], earlier: false, followTail: false)
  }

  private func send(_ text: String, attachments: [OutgoingAttachment]) {
    guard let history, canSend else { return }
    if !attachments.isEmpty && attachmentSessionId == nil {
      attachmentError = String(localized: "bots.failures.groupAttachmentsUnavailable", defaultValue: "This computer can't take attachments right now. Try sending again in a moment.")
      updateControls()
      return
    }
    let post: BotGroupPost
    do {
      post = try BotGroupPost(text: text.trimmingCharacters(in: .whitespacesAndNewlines), attachments: attachments)
    } catch {
      attachmentError = ChatViewController.uploadWords(error)
      updateControls()
      return
    }
    guard let send = outgoing.begin(post) else { return }
    followsTail = true
    sendError = nil
    attachmentError = nil
    render(followTail: true)
    updateControls()
    let api = session.api
    let room = room
    let revision = history.group.revision
    Task { [weak self] in
      do {
        let message = try await api.sendToBotGroup(room, revision: revision, messageId: send.id, text: post.text, images: post.imagePaths)
        guard let self, let accepted = outgoing.acknowledge(message) else { return }
        clearSentDraft(accepted)
      } catch {
        guard let self, outgoing.fail(send.id) else { return }
        switch error {
        case ConnectionError.interrupted, ConnectionError.timedOut:
          sendError = String(localized: "bots.groups.unconfirmed", defaultValue: "Send unconfirmed. Tap Send to retry.")
        case let error as RPCError where Self.roomUnavailable(error):
          clearHistory()
          sendError = BotFailureText.text(error)
        default:
          sendError = BotFailureText.text(error)
        }
      }
      guard let self else { return }
      render(followTail: true)
      updateControls()
      if updates != nil { load() }
    }
  }

  private func clearSentDraft(_ post: BotGroupPost) {
    sendError = nil
    let draft = try? BotGroupPost(text: composer.draftText.trimmingCharacters(in: .whitespacesAndNewlines), attachments: composer.attachments)
    if draft == post {
      composer.restore(text: "", attachments: [])
      updateMentionSuggestions(nil)
    }
  }

  private func render(followTail: Bool) {
    guard let history else { return }
    let next = outgoing.rows(in: history, reading: reading)
    guard next != lines || history.hasEarlier != showsEarlier else { return }
    // A turn being written changes its last rows many times a second; the others keep their cells.
    if history.hasEarlier == showsEarlier, next.map(\.id) == lines.map(\.id), !updatingRows {
      let first = showsEarlier ? 1 : 0
      let changed = next.indices.filter { next[$0] != lines[$0] }
      lines = next
      for index in changed { measuredHeights[next[index].id] = nil }
      updatingRows = true
      UIView.performWithoutAnimation {
        table.reconfigureRows(at: changed.map { IndexPath(row: first + $0, section: 0) })
        table.layoutIfNeeded()
      }
      updatingRows = false
      if followTail, followsTail { scrollToBottom(animated: false) }
      return updateBottomControl()
    }
    reloadRows(next, earlier: history.hasEarlier, followTail: followTail)
  }

  private func reloadRows(_ next: [BotGroupTranscriptRow]? = nil, earlier: Bool? = nil, followTail: Bool) {
    guard !updatingRows else { return }
    updatingRows = true
    defer {
      updatingRows = false
      updateBottomControl()
    }
    let visible = table.indexPathsForVisibleRows?.sorted().first { $0.row >= (showsEarlier ? 1 : 0) }
    let anchor = visible.flatMap { path -> String? in
      let index = path.row - (showsEarlier ? 1 : 0)
      return lines.indices.contains(index) ? lines[index].id : nil
    }
    let anchorY = visible.map { table.rectForRow(at: $0).minY - table.contentOffset.y }
    if let next {
      let previous = Dictionary(lines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      // A row's name can come and go with the row above it, so only a whole match keeps its height.
      let heads = Dictionary(zip(lines.dropFirst(), lines).map { ($0.id, $0.continues($1)) }, uniquingKeysWith: { first, _ in first })
      for (index, row) in next.enumerated()
      where previous[row.id] != row || heads[row.id] != (index > 0 ? row.continues(next[index - 1]) : nil) {
        measuredHeights[row.id] = nil
      }
      lines = next
    } else {
      measuredHeights.removeAll()
    }
    if let earlier { showsEarlier = earlier }
    table.reloadData()
    table.layoutIfNeeded()
    let first = showsEarlier ? 1 : 0
    if followTail, followsTail {
      scrollToBottom(animated: false)
    } else if let anchor, let anchorY, let index = lines.firstIndex(where: { $0.id == anchor }) {
      let y = table.rectForRow(at: IndexPath(row: first + index, section: 0)).minY - anchorY
      table.contentOffset.y = min(max(y, -table.adjustedContentInset.top), bottomOffset)
    }
  }

  private var bottomOffset: CGFloat {
    max(-table.adjustedContentInset.top, table.contentSize.height - table.bounds.height + table.adjustedContentInset.bottom)
  }

  private func scrollToBottom(animated: Bool) {
    guard !lines.isEmpty, table.bounds.height > 0 else { return }
    guard animated || (!table.isDragging && !table.isDecelerating) else { return }
    table.layoutIfNeeded()
    let target = bottomOffset
    guard abs(table.contentOffset.y - target) > 0.5 else { return }
    table.setContentOffset(CGPoint(x: table.contentOffset.x, y: target), animated: animated)
  }

  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    guard !updatingRows else { return }
    if table.isDragging || table.isDecelerating { followsTail = bottomOffset - table.contentOffset.y <= 48 }
    updateBottomControl()
  }

  private func updateBottomControl() {
    toBottom.isHidden = bottomOffset - table.contentOffset.y <= 48
  }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    lines.count + (showsEarlier ? 1 : 0)
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    if showsEarlier, indexPath.row == 0 {
      let cell = tableView.dequeueReusableCell(withIdentifier: "earlier", for: indexPath)
      var content = UIListContentConfiguration.cell()
      content.text = String(localized: "bots.groups.loadEarlierMessages", defaultValue: "Load earlier messages")
      content.textProperties.color = Palette.accentBlue
      content.textProperties.numberOfLines = 0
      cell.selectionStyle = .default
      cell.contentConfiguration = content
      cell.backgroundColor = .clear
      return cell
    }
    let index = indexPath.row - (showsEarlier ? 1 : 0)
    let row = lines[index]
    let kind = BotGroupTranscriptCell.Kind(row.content)
    let cell = tableView.dequeueReusableCell(withIdentifier: kind.rawValue, for: indexPath) as! BotGroupTranscriptCell
    configure(cell, row: row, index: index, measuring: false)
    return cell
  }

  func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
    if showsEarlier, indexPath.row == 0 { return UITableView.automaticDimension }
    let index = indexPath.row - (showsEarlier ? 1 : 0)
    let row = lines[index]
    guard table.bounds.width > 0 else { return 44 }
    if let height = measuredHeights[row.id] { return height }
    let kind = BotGroupTranscriptCell.Kind(row.content)
    let sizing = sizingCells[kind] ?? BotGroupTranscriptCell(style: .default, reuseIdentifier: kind.rawValue)
    sizingCells[kind] = sizing
    configure(sizing, row: row, index: index, measuring: true)
    let width = table.bounds.width
    let height = ceil(sizing.contentView.systemLayoutSizeFitting(
      CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height)
    measuredHeights[row.id] = max(1, height)
    return max(1, height)
  }

  private func configure(_ cell: BotGroupTranscriptCell, row: BotGroupTranscriptRow, index: Int, measuring: Bool) {
    var bot: Bot?
    var remote = false
    var actions = BotGroupTranscriptCell.Actions()
    var pictures: [ImageViewerController.Source] = []
    switch row.content {
    case let .reply(_, _, botId, _, fromRemote):
      remote = fromRemote
      if !remote, let botId {
        bot = renderedBots.first { $0.id == botId }
        actions.reply = { [weak self] in self?.reply(to: botId) }
      }
    case .head(let head):
      if let botId = head.botId {
        bot = renderedBots.first { $0.id == botId }
        actions.stop = { [weak self] in self?.stop(botId) }
        actions.reply = { [weak self] in self?.reply(to: botId) }
      }
    case .owner(_, let sent, _):
      pictures = measuring ? sent.map { _ in .image(UIImage()) } : sent.compactMap(\.path).map { [images] path in
        images.cached(path).map { .image($0) } ?? .load { again in await images.image(path, again: again) }
      }
      actions.openImage = { [weak self] index in
        self?.present(ImageViewerController(sources: pictures, index: index), animated: true)
      }
    default: break
    }
    let previous = index > 0 ? lines[index - 1] : nil
    let scale = UIFontMetrics(forTextStyle: .body).scaledValue(for: 17, compatibleWith: traitCollection) / 17
    if !measuring {
      let senderWorktree = bot?.homeWorktreeId
      actions.openURL = { [weak self, weak cell] url in
        guard let self else { return }
        links.open(url, from: self, anchor: cell, onItem: { [weak self] reference in
          guard let self else { return }
          if remote || session.connectionState != .connected { ChatLinkHandler.showUnavailable(from: self) }
          else { ChatLinkHandler.openBotItem(reference, session: session, from: self) }
        })
      }
      actions.openPath = { [weak self] path in
        guard let self else { return }
        if remote { ChatLinkHandler.showUnavailable(from: self) }
        else { openPath(path, from: senderWorktree) }
      }
      actions.scrollToTop = { [weak self] in
        guard let self, let current = lines.firstIndex(where: { $0.id == row.id }) else { return }
        followsTail = false
        table.scrollToRow(at: IndexPath(row: current + (showsEarlier ? 1 : 0), section: 0), at: .top, animated: !UIAccessibility.isReduceMotionEnabled)
      }
    }
    cell.configure(
      row, width: table.bounds.width, showsAuthor: !row.continues(previous), bot: bot, session: session, scale: scale, images: pictures,
      measuring: measuring, actions: actions)
  }

  private func openPath(_ path: String, from sender: String?) {
    guard !resolvingPath, session.connectionState == .connected else { return }
    let worktree = sender ?? group.folderWorkspaceId.map { "folder:\($0)" }
    guard let worktree else { return ChatLinkHandler.showUnavailable(from: self) }
    resolvingPath = true
    let session = session
    Task { [weak self] in
      let found = try? await session.api.resolvePath(worktreeId: worktree, pathText: path)
      guard let self else { return }
      resolvingPath = false
      guard viewIfLoaded?.window != nil else { return }
      switch found {
      case let .worktree(id, relative, false):
        navigationController?.pushViewController(FilePreviewViewController(session: session, worktreeId: id, path: relative), animated: true)
      case let .worktree(id, _, true):
        navigationController?.pushViewController(FileExplorerViewController(session: session, worktreeId: id), animated: true)
      case .absolute(let grant):
        navigationController?.pushViewController(
          FilePreviewViewController(session: session, worktreeId: worktree, path: grant.absolutePath, artifact: grant), animated: true)
      case nil: ChatLinkHandler.showUnavailable(from: self)
      }
    }
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    if showsEarlier, indexPath.row == 0 { return load(earlier: true) }
    let row = lines[indexPath.row - (showsEarlier ? 1 : 0)]
    switch row.content {
    case .head(let head) where head.canExpand:
      followsTail = false
      toggleTurn(head.operationId)
    case .tools, .thoughts:
      followsTail = false
      if reading.open.remove(row.id) == nil { reading.open.insert(row.id) }
      render(followTail: false)
    case .prompt(let item) where ChatProjection.isWaiting(item):
      if let model = readers.models.values.first(where: { $0.transcript.isActionable(item) && $0.transcript.items.contains { $0.id == item.id } }) {
        present(prompt: item, in: model)
      }
    default: break
    }
  }
}

extension BotGroupViewController: PHPickerViewControllerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate,
  UIDocumentPickerDelegate
{
  private func pickPhotos() {
    var configuration = ChatPhotoPanel.configuration()
    configuration.filter = .images
    let picker = PHPickerViewController(configuration: configuration)
    picker.delegate = self
    present(picker, animated: true)
  }

  private func takePhoto() {
    guard UIImagePickerController.isSourceTypeAvailable(.camera) else { return }
    let picker = UIImagePickerController()
    picker.sourceType = .camera
    picker.delegate = self
    present(picker, animated: true)
  }

  private func pickFiles() {
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
    picker.allowsMultipleSelection = true
    picker.delegate = self
    present(picker, animated: true)
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    guard !results.isEmpty else { return }
    let providers = results.map(\.itemProvider)
    composer.adding(expectedCount: providers.count) { await AttachmentIntake.load(providers).attachments }
  }

  func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
    picker.dismiss(animated: true)
    guard let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.9),
      let attachment = AttachmentIntake.image(data, name: "Photo.jpg") else {
      composer.onError?(ChatComposerView.unreadableAttachment)
      return
    }
    composer.add([attachment])
  }

  func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { picker.dismiss(animated: true) }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard !urls.isEmpty else { return }
    composer.adding(expectedCount: urls.count) {
      await Task.detached { AttachmentIntake.read(files: urls).attachments }.value
    }
  }
}

extension BotGroupViewController: LaunchPlaceProviding {
  var launchPlace: URL? { openLink(session, ["group": group.id]) }
}
