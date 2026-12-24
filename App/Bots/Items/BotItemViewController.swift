import OrcaCore
import PhotosUI
import UIKit

/// One item's page (items/MobileBotItemPage.tsx): its title and words, Status, Snoozed and Chat, Done means, its
/// links, and its Activity with a comment box below. The agent's question opens on a sheet of its own.
final class BotItemViewController: UIViewController, DetailPage {
  var onOpenChat: ((String) -> Void)?
  /// The section it was opened from, in order; empty for a closed item not read yet.
  var walk: [String] = []
  var findItem: ((String) -> BotItem?)?
  /// Reads the next closed page; the closed items read so far, or nil when that failed.
  var readMoreClosed: (() async -> [String]?)?

  private enum Section: Hashable { case head, fields, doneMeans, links, activity }

  private enum Row: Equatable {
    case title(String, String?)
    case failed
    case note(String)
    case status, snoozed(Double), chat
    case doneMeans(String)
    case link(BotItemLinkRow)
    case allLinks(Int)
    case unfold(Int)
    case earlier
    case entry(BotItemActivity.Entry)
    case pending(BotItemOutbox.Entry)
    case doing(String)
    case empty
  }

  private let session: HostSession
  private var model: BotItemPageModel
  private let chatLinks = ChatLinkHandler()
  private var rows: [String: Row] = [:]
  private let table = UITableView(frame: .zero, style: .insetGrouped)
  private var source: UITableViewDiffableDataSource<Section, String>!
  private let composer = ChatComposerView(
    groupPlaceholder: String(localized: "bots.items.comment.add", defaultValue: "Add a comment…"))
  private let input = UIStackView()
  private lazy var suggestions = BotItemSuggestions(composer: composer, session: session) { [weak self] in self?.bot }
  private let notice = TextLabel(size: 13, color: Palette.textSecondary, alignment: .center, lines: 0)
  private let strip = BotItemAskStrip()
  private let steps = BotItemStepRow()
  private let toBottom = UIButton(configuration: .glass())
  private let dim = UIView()

  private var expanded: Set<String> = []
  private var unfolded = false
  private var showsWholeDescription = false
  private var followsTail = true
  private var landed = false
  private var titleGone = false
  private var stepping = false
  private var attachmentError: String?
  private var attachTo: String?
  private var images: ChatImageLoader?
  /// The question's sheet, kept while its question waits so what was picked stays picked.
  private var askSheet: (askId: String, controller: UIViewController)?
  /// The question the box no longer answers: Hide was tapped.
  private var plainFor: String?
  private var visible = false

  init(session: HostSession, item: BotItem) {
    self.session = session
    model = BotItemPageModel(session: session, item: item, uid: item.uid)
    super.init(nibName: nil, bundle: nil)
    hidesBottomBarWhenPushed = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var item: BotItem? { model.item }
  private var bot: Bot? { session.bots.bots.first { $0.id == item?.ownerBotId } }
  private var botName: String { item?.ownerName ?? bot?.name ?? "" }
  private var online: Bool { session.connectionState == .connected }

  // MARK: Setup

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.largeTitleDisplayMode = .never
    view.backgroundColor = Palette.bgBase
    table.backgroundColor = Palette.bgBase
    table.delegate = self
    table.keyboardDismissMode = .interactive
    table.selfSizingInvalidation = .enabledIncludingConstraints
    table.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    table.refreshControl = UIRefreshControl(
      frame: .zero,
      primaryAction: UIAction { [weak self] _ in
        self?.model.read()
        self?.table.refreshControl?.endRefreshing()
      })
    source = UITableViewDiffableDataSource(tableView: table) { [weak self] table, path, id in
      let cell = table.dequeueReusableCell(withIdentifier: "row", for: path)
      self?.fill(cell, id)
      return cell
    }
    source.defaultRowAnimation = .fade
    dim.backgroundColor = .black
    dim.alpha = 0
    dim.isUserInteractionEnabled = false
    input.axis = .vertical
    for view in [strip, notice, composer, steps] as [UIView] { input.addArrangedSubview(view) }
    toBottom.configuration?.image = UIImage(systemName: "arrow.down")
    toBottom.configuration?.cornerStyle = .capsule
    toBottom.accessibilityLabel = String(localized: "chat.scrollToBottom", defaultValue: "Scroll to bottom")
    toBottom.isHidden = true
    toBottom.addAction(
      UIAction { [weak self] _ in
        self?.followsTail = true
        self?.scrollToBottom(animated: !UIAccessibility.isReduceMotionEnabled)
      }, for: .primaryActionTriggered)
    for child in [table, dim, toBottom, input, suggestions.panel] as [UIView] {
      child.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(child)
    }
    dim.pin(to: view)
    NSLayoutConstraint.activate([
      table.topAnchor.constraint(equalTo: view.topAnchor), table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      table.leadingAnchor.constraint(equalTo: view.leadingAnchor), table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      input.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      input.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      input.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
      input.topAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.topAnchor),
      toBottom.bottomAnchor.constraint(equalTo: input.topAnchor, constant: -Spacing.sm),
      toBottom.trailingAnchor.constraint(equalTo: input.trailingAnchor, constant: -Spacing.lg),
      suggestions.panel.leadingAnchor.constraint(equalTo: input.leadingAnchor),
      suggestions.panel.trailingAnchor.constraint(equalTo: input.trailingAnchor),
      suggestions.panel.bottomAnchor.constraint(equalTo: composer.topAnchor),
    ])
    view.keyboardLayoutGuide.usesBottomSafeArea = true
    wireComposer()
    strip.onOpen = { [weak self] in self?.openAsk() }
    strip.onHide = { [weak self] in
      guard let self else { return }
      plainFor = replyTarget?.askId
      setNeedsUpdateProperties()
    }
    steps.onStep = { [weak self] in self?.step($0) }
    restoreDraft()
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: BotItemViewController, _) in
      controller.render()
    }
  }

  private func wireComposer() {
    composer.setMentionMenu(nil)
    suggestions.wire()
    let draftKey = "item:\(session.host.id):\(model.uid)"
    composer.dictationPlace = { [weak self] in (self?.session, nil) }
    composer.dictationHome = { [weak self] in
      guard let self else { return nil }
      let item = self.item
      let link = self.bot.flatMap { bot in item.flatMap { URL(string: "orca://bot/\(bot.id)?botItem=\($0.number)") } }
      return .init(key: draftKey, title: item?.title ?? botName, link: link)
    }
    composer.onLateDictation = { [outbox = model.outbox] words in
      outbox.draft.text += (outbox.draft.text.isEmpty ? "" : " ") + words
    }
    composer.onDictationSetup = { [weak self] host in self?.present(VoiceSettingsViewController.sheet(for: host), animated: true) }
    composer.onSend = { [weak self] text, attachments, _ in self?.send(text, attachments) }
    composer.onError = { [weak self] error in
      self?.attachmentError = error
      self?.setNeedsUpdateProperties()
    }
    composer.onAttachmentEdit = { [weak self] in
      self?.attachmentError = nil
      self?.setNeedsUpdateProperties()
    }
    composer.onPickPhotos = { [weak self] in
      var configuration = ChatPhotoPanel.configuration()
      configuration.filter = .images
      let picker = PHPickerViewController(configuration: configuration)
      picker.delegate = self
      self?.present(picker, animated: true)
    }
    composer.onTakePhoto = { [weak self] in
      guard UIImagePickerController.isSourceTypeAvailable(.camera) else { return }
      let picker = UIImagePickerController()
      picker.sourceType = .camera
      picker.delegate = self
      self?.present(picker, animated: true)
    }
    composer.onPickFiles = { [weak self] in
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
      picker.allowsMultipleSelection = true
      picker.delegate = self
      self?.present(picker, animated: true)
    }
    composer.onOpenImages = { [weak self] images, index in
      self?.present(ImageViewerController(sources: images.map { .image($0) }, index: index), animated: true)
    }
    composer.upload = { [weak self] attachment, progress in
      guard let self, let target = attachTo else { throw AttachmentError.unsupportedByHost }
      return try await session.api.uploadFile(attachment.data, name: attachment.name, sessionId: target, progress: progress)
    }
    composer.fullTextHeight = { [weak self] in
      guard let self else { return 0 }
      let room = view.keyboardLayoutGuide.layoutFrame.minY - view.safeAreaInsets.top - Spacing.md
      return room - (composer.bounds.height - composer.textView.bounds.height)
    }
    composer.onFullScreen = { [weak self] progress in self?.dim.alpha = 0.22 * progress }
    composer.onHeightChange = { [weak self] in self?.view.setNeedsLayout() }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    model.start(botId: bot?.id)
    if let selected = table.indexPathForSelectedRow { table.deselectRow(at: selected, animated: animated) }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    visible = true
    composer.resumeDictation()
    offerAsk()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    composer.leaveDictation()
    visible = false
    model.stop()
    keepDraft()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let bottom = max(0, table.frame.maxY - input.frame.minY + Spacing.sm - view.safeAreaInsets.bottom)
    if abs(table.contentInset.bottom - bottom) > 0.5 {
      table.contentInset.bottom = bottom
      table.verticalScrollIndicatorInsets.bottom = bottom
      if followsTail, landed { scrollToBottom(animated: false) }
    }
    if table.bounds.width != measuredWidth {
      measuredWidth = table.bounds.width
      render()
    }
    updateBottomControl()
  }

  private var measuredWidth: CGFloat = 0
  /// A row's width between the grouped table's margins.
  private var rowWidth: CGFloat { max(1, table.bounds.width - table.layoutMargins.left - table.layoutMargins.right) }

  // MARK: Draft

  private func keepDraft() {
    model.outbox.draft = (composer.draftText, composer.attachments)
    model.outbox.skills = composer.skills
  }

  private func restoreDraft() {
    let draft = model.outbox.draft
    composer.restore(text: draft.text, attachments: draft.attachments)
    composer.skills = model.outbox.skills
  }

  // MARK: Drawing

  override func updateProperties() {
    super.updateProperties()
    _ = session.chatStatuses
    if images == nil, let home = bot?.homeWorktreeId { images = ChatImageLoader(api: session.api, worktreeId: home) }
    updateHeader()
    updateInput()
    render()
    if let words = model.outbox.returned {
      Task { [weak self] in
        guard let self else { return }
        model.outbox.returned = nil
        plainFor = replyTarget?.askId
        let draft = composer.draftText
        composer.restore(text: draft.isEmpty ? words : draft + "\n" + words, attachments: composer.attachments)
      }
    }
    offerAsk()
  }

  private var place: (index: Int, total: Int)? {
    walk.firstIndex(of: model.uid).map { ($0 + 1, walk.count) }
  }

  private func updateHeader() {
    guard let item else {
      title = String(localized: "bots.items.view.title", defaultValue: "Item")
      return
    }
    title = titleGone ? item.title : "#\(item.number)"
    var words = [BotItemStatusText.name(item.status)]
    if let place { words.append(String(localized: "bots.items.view.placeOf", defaultValue: "\(place.index) of \(place.total)")) }
    navigationItem.subtitle = words.joined(separator: " · ")
    let more = UIBarButtonItem(image: Lucide.ellipsis.image(size: 20), style: .plain, target: nil, action: nil)
    more.menu = moves.moveMenu([item])
    more.isEnabled = online
    navigationItem.rightBarButtonItem = more
  }

  /// What the box answers: the waiting question's first open line, or a question asked in plain words.
  private var replyTarget: (askId: String, line: String)? {
    if let ask = model.ask, let first = ask.open.first {
      return (ask.askId, BotItemAnswerText.line(ask.shape.decisions[first].question))
    }
    guard let item, item.status == .needsYou, let question = item.question, question.decisions.isEmpty,
      item.waitingAsk == nil || item.waitingAsk == question.eventId, BotItemCommentWait.unanswered(model.events) == nil
    else { return nil }
    let line = question.line.text
    return line.isEmpty ? nil : (question.eventId, line)
  }

  private func updateInput() {
    let target = replyTarget.flatMap { model.outbox.answers($0.askId) ? nil : $0 }
    let replies = target != nil && plainFor != target?.askId
    let canHide = session.status?.supports(HostCapability.botItemPlain) == true
    strip.isHidden = target == nil || (model.ask == nil && !replies)
    if let target { strip.show(target.line, replies: replies, opens: model.ask != nil, hides: replies && canHide) }
    composer.groupPlaceholder =
      replies && !botName.isEmpty
      ? String(localized: "bots.items.comment.replyTo", defaultValue: "Reply to \(botName)…")
      : String(localized: "bots.items.comment.add", defaultValue: "Add a comment…")
    if let status = session.status, let item {
      attachTo =
        status.supports(HostCapability.botItemStaging)
        ? "item:\(item.uid)" : status.supports(HostCapability.botItemAttachments) && !item.chatGone ? item.chatId : nil
    }
    composer.setGroupAttachmentNotice(
      !online
        ? String(
          localized: "bots.groups.attachmentsWaitForDesktop",
          defaultValue: "Connect to the desktop and open the group to attach files.")
        : attachTo == nil
          ? String(localized: "bots.groups.attachmentsHostTooOld", defaultValue: "Update the desktop to attach files in group chats.")
          : nil)
    composer.setGroupSendState(available: online && item != nil, sending: false)
    notice.text =
      attachmentError
      ?? (online
        ? nil
        : String(
          localized: "bots.items.comment.offline",
          defaultValue: "\(session.name) is offline. Your comment is kept; Comment works again when it’s back."))
    notice.isHidden = notice.text == nil
    steps.isHidden = place == nil
    if let place { steps.show(index: place.index, total: place.total, online: online && !stepping) }
    input.isHidden = item == nil
  }

  private func render() {
    guard isViewLoaded, source != nil, measuredWidth > 0 else { return }
    guard let item else { return renderMissing() }
    contentUnavailableConfiguration = nil
    let now = Date().timeIntervalSince1970 * 1000
    var snapshot = NSDiffableDataSourceSnapshot<Section, String>()
    var next: [String: Row] = [:]
    func add(_ id: String, _ row: Row, _ section: Section) {
      guard next[id] == nil else { return }
      if snapshot.indexOfSection(section) == nil { snapshot.appendSections([section]) }
      next[id] = row
      snapshot.appendItems([id], toSection: section)
    }
    add("title", .title(item.title, item.description), .head)
    if model.failure != nil, model.loaded { add("failed", .failed, .head) }
    if !item.status.isOpen, let note = item.closeNote, !note.isEmpty { add("note", .note(note), .head) }
    add("status", .status, .fields)
    if let until = item.snoozedUntil, item.isSnoozed(now: now) { add("snoozed", .snoozed(until), .fields) }
    add("chat", .chat, .fields)
    if let means = item.doneMeans, !means.isEmpty { add("means", .doneMeans(means), .doneMeans) }
    let links = BotItemLinkRow.rows(item.links)
    for link in links.prefix(BotItemLinkRow.previewCount) { add("link:\(link.id)", .link(link), .links) }
    if links.count > BotItemLinkRow.previewCount { add("links", .allLinks(links.count), .links) }
    linkCount = links.count
    let activity = model.activity
    let pending = model.outbox.shown(beside: model.events)
    if let activity {
      let folded = !unfolded && activity.liveAskId != nil && !activity.earlier.isEmpty
      if folded {
        add("unfold", .unfold(activity.earlier.count), .activity)
      } else {
        if model.hasEarlier { add("earlier", .earlier, .activity) }
        for entry in activity.earlier { add("e:\(entry.id)", .entry(entry), .activity) }
      }
      for entry in activity.recent { add("e:\(entry.id)", .entry(entry), .activity) }
      for entry in pending { add("p:\(entry.id)", .pending(entry), .activity) }
      if pending.isEmpty, let comment = BotItemCommentWait.unanswered(model.events),
        let wait = BotItemCommentWait(item, comment: comment, chats: session.chatStatuses)
      {
        add("doing", .doing(Self.words(wait)), .activity)
      }
      if snapshot.indexOfSection(.activity) == nil { add("empty", .empty, .activity) }
    }
    // A comment draws again only when it changed: its pictures would load over.
    let context = Context(
      expanded: expanded, width: rowWidth, links: item.links, bot: bot, live: activity?.liveAskId,
      size: traitCollection.preferredContentSizeCategory, answered: activity?.liveAskId.map(model.outbox.answers))
    let kept = Set(source.snapshot().itemIdentifiers)
    snapshot.reconfigureItems(
      snapshot.itemIdentifiers.filter { id in
        kept.contains(id) && (context != drawn || rows[id] != next[id] || !(id.hasPrefix("e:") || id.hasPrefix("p:")))
      })
    drawn = context
    rows = next
    let first = !landed && model.loaded
    source.apply(snapshot, animatingDifferences: landed && view.window != nil && !first) { [weak self] in
      guard let self else { return }
      if followsTail { scrollToBottom(animated: false) }
      updateBottomControl()
    }
    if first { landed = true }
  }

  private var linkCount = 0
  /// What every Activity row reads beside its own entry.
  private struct Context: Equatable {
    var expanded: Set<String>
    var width: CGFloat
    var links: [BotItem.Link]
    var bot: Bot?
    var live: String?
    var size: UIContentSizeCategory
    var answered: Bool?
  }
  private var drawn: Context?

  private func renderMissing() {
    guard let missing = model.failure else {
      var loading = UIContentUnavailableConfiguration.loading()
      loading.text = String(localized: "bots.items.loading", defaultValue: "Loading items…")
      contentUnavailableConfiguration = loading
      return
    }
    var empty = UIContentUnavailableConfiguration.empty()
    empty.text = String(localized: "bots.items.open.failed", defaultValue: "Couldn’t open this item.")
    empty.secondaryText =
      missing == .notFound
      ? String(
        localized: "bots.items.open.notFound",
        defaultValue: "\(session.name) didn’t find it. It may belong to a bot on another computer.")
      : String(localized: "bots.items.open.noAnswer", defaultValue: "\(session.name) didn’t answer.")
    empty.button = .bordered()
    empty.button.title = String(localized: "bots.items.retry", defaultValue: "Retry")
    empty.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.model.read() }
    contentUnavailableConfiguration = empty
  }

  private static func words(_ wait: BotItemCommentWait) -> String {
    switch wait {
    case .compacting: String(localized: "bots.items.commentWait.compacting", defaultValue: "Compacting the chat…")
    case .attention: String(localized: "bots.items.commentWait.attention", defaultValue: "Waiting for you in the chat")
    case .working: String(localized: "bots.items.commentWait.working", defaultValue: "Working on this…")
    case .starting: String(localized: "bots.items.commentWait.starting", defaultValue: "Starting up…")
    case .busy: String(localized: "bots.items.commentWait.busy", defaultValue: "Finishing something else…")
    case .usageLimit(let stop): BotRowText.limitText(stop, homeSessionId: stop.sessionId)
    }
  }

  private var moves: BotItemMoves {
    BotItemMoves(session: session, presenter: self) { [weak self] _ in self?.model.read() }
  }

  private var linkRows: BotItemLinkRows {
    BotItemLinkRows(session: session, botName: botName, home: bot?.homeWorktreeId, links: chatLinks, presenter: self)
  }

  // MARK: Cells

  private func fill(_ cell: UITableViewCell, _ id: String) {
    guard let row = rows[id], let item else { return }
    cell.accessoryType = .none
    cell.accessoryView = nil
    cell.accessibilityLabel = nil
    cell.accessibilityTraits = []
    cell.selectionStyle = .none
    var background = UIBackgroundConfiguration.listCell()
    background.backgroundColor = Palette.bgPanel
    let clear = UIBackgroundConfiguration.clear()
    switch row {
    case .title(let title, let description):
      background = clear
      cell.contentConfiguration = BotItemTitleConfiguration(
        title: title, description: description, whole: showsWholeDescription, width: rowWidth,
        toggle: { [weak self] in
          self?.showsWholeDescription.toggle()
          self?.followsTail = false
          self?.render()
        }, onURL: { [weak self] in self?.openURL($0) },
        onPath: { [weak self] in self?.linkRows.openFile($0, anywhere: true) })
    case .failed:
      var content = UIListContentConfiguration.subtitleCell()
      content.text = String(localized: "bots.items.readFailedShort", defaultValue: "Couldn’t load items.")
      content.textProperties.font = .systemFont(ofSize: 15)
      content.secondaryText = String(localized: "bots.items.lastRead", defaultValue: "Showing the last items read.")
      content.secondaryTextProperties.color = Palette.textSecondary
      cell.contentConfiguration = content
      let retry = TextLabel(
        String(localized: "bots.items.retry", defaultValue: "Retry"), size: 15, weight: .medium, color: Palette.accentBlue)
      retry.sizeToFit()
      cell.accessoryView = retry
      cell.accessibilityTraits = .button
      cell.selectionStyle = .default
    case .note(let note):
      let head =
        item.status == .canceled
        ? String(localized: "bots.items.view.canceledNote", defaultValue: "Canceled:")
        : String(localized: "bots.items.view.doneNote", defaultValue: "Done:")
      cell.contentConfiguration = Self.prose([(head + " ", Palette.textSecondary), (note, Palette.textPrimary)])
    case .status:
      var content = Self.field(String(localized: "bots.items.field.status", defaultValue: "Status"))
      if item.status == .waiting { content.secondaryText = item.waitText }
      cell.contentConfiguration = content
      cell.accessoryView = picker(
        BotItemStatusText.name(item.status), image: BotItemStatusText.glyph(item.status), menu: moves.moveMenu([item]))
    case .snoozed(let until):
      cell.contentConfiguration = Self.field(String(localized: "bots.items.field.snoozed", defaultValue: "Snoozed"))
      let when = BotItemStatusText.snoozeTime(until)
      let menu = UIMenu(
        children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.moves.snoozeActions([item]) ?? []) }])
      cell.accessoryView = picker(
        String(localized: "bots.items.snooze.rowUntil", defaultValue: "until \(when)"), image: nil, menu: menu)
    case .chat:
      var content = UIListContentConfiguration.valueCell()
      content.text = String(localized: "bots.items.field.chat", defaultValue: "Chat")
      content.textProperties.font = .systemFont(ofSize: 16)
      content.secondaryText = BotItemStatusText.chat(item)
      content.secondaryTextProperties.color = Palette.textSecondary
      content.secondaryTextProperties.numberOfLines = 1
      content.secondaryTextProperties.lineBreakMode = .byTruncatingTail
      cell.contentConfiguration = content
      cell.accessoryType = .disclosureIndicator
      cell.selectionStyle = .default
    case .doneMeans(let text): cell.contentConfiguration = Self.prose([(text, Palette.textPrimary)])
    case .link(let link): linkRows.fill(cell, link)
    case .allLinks(let count):
      var content = UIListContentConfiguration.cell()
      content.text = String(localized: "pullRequest.screens.allCount", defaultValue: "All \(count)")
      content.textProperties.color = Palette.accentBlue
      content.textProperties.font = .systemFont(ofSize: 15)
      cell.contentConfiguration = content
      cell.accessoryType = .disclosureIndicator
      cell.selectionStyle = .default
    case .unfold(let count):
      background = clear
      cell.contentConfiguration = Self.quiet(
        String(localized: "bots.items.view.showEarlierCount", defaultValue: "Show \(count) earlier"), .chevronDown)
      cell.accessibilityTraits = .button
    case .earlier:
      background = clear
      cell.contentConfiguration = Self.quiet(String(localized: "bots.items.view.showEarlier", defaultValue: "Show earlier"), .chevronUp)
      cell.accessibilityTraits = .button
    case .entry(let entry):
      background = clear
      fill(cell, entry, item)
    case .pending(let entry):
      background = clear
      fill(cell, entry)
    case .doing(let words):
      background = clear
      cell.contentConfiguration = BotItemCommentConfiguration(
        id: "doing", face: bot.map { .bot($0) } ?? .initial(botName), doing: words, width: rowWidth)
    case .empty:
      background = clear
      cell.contentConfiguration = Self.quiet(String(localized: "bots.items.activity.noComments", defaultValue: "No comments yet."), nil)
    }
    cell.backgroundConfiguration = background
  }

  private static func field(_ title: String) -> UIListContentConfiguration {
    var content = UIListContentConfiguration.subtitleCell()
    content.text = title
    content.textProperties.font = .systemFont(ofSize: 16)
    content.secondaryTextProperties.font = .systemFont(ofSize: 13)
    content.secondaryTextProperties.color = Palette.textSecondary
    content.secondaryTextProperties.numberOfLines = 0
    return content
  }

  private static func prose(_ runs: [(String, UIColor)]) -> UIListContentConfiguration {
    var content = UIListContentConfiguration.cell()
    let text = NSMutableAttributedString()
    for (words, color) in runs {
      text.append(NSAttributedString(string: words, attributes: [.font: UIFont.systemFont(ofSize: 15), .foregroundColor: color]))
    }
    content.attributedText = text
    content.textProperties.numberOfLines = 0
    return content
  }

  private static func quiet(_ text: String, _ icon: Lucide?) -> UIListContentConfiguration {
    var content = UIListContentConfiguration.cell()
    content.text = text
    content.textProperties.font = .systemFont(ofSize: 14)
    content.textProperties.color = Palette.textMuted
    content.image = icon?.image(size: 14)
    content.imageProperties.tintColor = Palette.textMuted
    content.imageToTextPadding = 10
    return content
  }

  /// A field's value as a button, so its menu opens from the value itself.
  private func picker(_ title: String, image: UIImage?, menu: UIMenu) -> UIView {
    var style = UIButton.Configuration.plain()
    style.title = title
    style.image = image
    style.imagePadding = 6
    style.baseForegroundColor = Palette.textSecondary
    style.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 0)
    style.indicator = .popup
    style.titleLineBreakMode = .byTruncatingTail
    let button = UIButton(configuration: style)
    button.menu = menu
    button.showsMenuAsPrimaryAction = true
    button.isEnabled = online && model.failure == nil
    button.sizeToFit()
    return button
  }

  // MARK: Activity

  /// Who is looking, on a teammate's shared bot.
  private var viewer: Bot.Viewer? { item.flatMap { session.bot(id: $0.ownerBotId)?.viewer } }

  private func name(of event: BotItemEvent) -> String {
    switch event.actor {
    case .owner(let person):
      let you = String(localized: "bots.items.activity.you", defaultValue: "You")
      let viewer = viewer
      if let person { return person.accountId == viewer?.accountId ? you : person.name }
      return viewer.map { $0.ownerName ?? String(localized: "bots.items.filter.owner", defaultValue: "Owner") } ?? you
    case .orca: return "Orca"
    case .bot(let id):
      if id == item?.ownerBotId { return botName }
      return id == item?.madeByBotId
        ? item?.madeByName ?? "" : String(localized: "bots.items.activity.anotherAgent", defaultValue: "Another agent")
    }
  }

  private func fill(_ cell: UITableViewCell, _ entry: BotItemActivity.Entry, _ item: BotItem) {
    let time = BotRowText.clock(entry.at)
    switch entry {
    case .comment(let comment):
      if let ask = comment.ask, !expanded.contains(entry.id), !model.outbox.answers(ask.id), let folded = BotItemFoldedAsk(ask) {
        fold(cell, folded, time)
        return
      }
      fill(cell, comment, time)
    case .worker(let link, let finished, _):
      let title = link.title ?? link.ref
      var line = BotItemEventConfiguration(icon: Lucide.bot.image(size: 14), runs: [], time: time)
      if finished {
        let failed = link.state == "failed" || link.state == "stopped"
        line.icon = (failed ? Lucide.x : .check).image(size: 14)
        line.runs = [
          (
            (failed
              ? String(localized: "bots.items.activity.workerFailed", defaultValue: "Worker stopped:")
              : String(localized: "bots.items.activity.workerFinished", defaultValue: "Worker finished:")) + " ", Palette.textMuted
          ), (title, Palette.textSecondary),
        ]
        if let reason = link.reason, !reason.isEmpty { line.runs.append((" - \(reason)", Palette.textMuted)) }
        if let report = link.reportSubject, !report.isEmpty { line.details = [(report, Palette.textMuted, false)] }
      } else {
        line.lines = 1
        line.runs = [
          (botName + " ", Palette.textSecondary),
          (String(localized: "bots.items.activity.startedAfterActor", defaultValue: "started:") + " ", Palette.textMuted),
          (title, Palette.textSecondary),
        ]
      }
      cell.contentConfiguration = line
    case .event(let event):
      var line = self.line(event)
      line.time = time
      if line.expanded != nil || waitChat(event) != nil { cell.accessibilityTraits = .button }
      cell.contentConfiguration = line
    }
  }

  private func fold(_ cell: UITableViewCell, _ ask: BotItemFoldedAsk, _ time: String) {
    let ended: String? = switch ask.ended {
    case .replaced: String(localized: "bots.items.ask.replacedByNewer", defaultValue: "Replaced by a newer question")
    case .skipped: String(localized: "bots.items.ask.skipped", defaultValue: "Skipped")
    case nil: nil
    }
    var line = BotItemEventConfiguration(
      icon: (ask.answered > 0 ? Lucide.check : .minus).image(size: 14, strokeWidth: 2.2), runs: [], lines: 2, time: time)
    line.expanded = false
    var tail = [ask.answered < ask.total ? ended : nil]
    if ask.total > 1 { tail.append(String(localized: "bots.needs.questions", defaultValue: "\(ask.total) questions")) }
    let rest = tail.compactMap { $0 }.map { " · \($0)" }.joined()
    line.runs =
      ask.answer.map { [("\(ask.question) → ", Palette.textMuted), ($0, Palette.textSecondary), (rest, Palette.textMuted)] }
      ?? [(ask.question + rest, Palette.textMuted)]
    cell.contentConfiguration = line
    cell.accessibilityTraits = .button
    let spoken = line.runs.map(\.0).joined()
    cell.accessibilityLabel =
      ask.answered > 0
      ? String(localized: "bots.items.activity.expandAnsweredAsk", defaultValue: "Show answered question: \(spoken)")
      : String(localized: "bots.items.activity.expandPreviousAsk", defaultValue: "Show previous question: \(spoken)")
  }

  private func fill(_ cell: UITableViewCell, _ comment: BotItemActivity.Comment, _ time: String) {
    let event = comment.event
    let shape = BotItemQuestionShape(event.data)
    let split = BotItemCommentWords.split(comment.beside ?? shape.body, images: event.images.count)
    let name = name(of: event)
    var row = BotItemCommentConfiguration(id: event.id, name: name, time: time, text: split.words, files: split.files, width: rowWidth)
    row.face = switch event.actor {
    case .owner: .person
    case .orca: nil
    case .bot(let id): id == item?.ownerBotId ? bot.map { .bot($0) } ?? .initial(name) : .initial(name)
    }
    if row.face == nil { row.time = nil }
    if let quote = comment.replyTo {
      let known = rows["e:\(quote.eventId)"] != nil || model.activity?.earlier.contains { $0.id == quote.eventId } == true
      row.quote = (quote.text, known ? { [weak self] in self?.reveal(quote.eventId) } : nil)
    }
    let loader = images
    row.images = event.images.map { image in .load { again in await loader?.image(image.path, again: again) } }
    if !shape.decisions.isEmpty {
      let several = shape.decisions.count > 1
      row.lines = shape.decisions.indices.compactMap { index in
        let given = comment.ask.flatMap { ask in several && ask.byOrder[index] ? nil : ask.answers[index] }
        let answer = given.flatMap { BotItemAnswerText.answer(shape, index, $0.data) }
        return .init(question: shape.decisions[index].question, answer: answer, open: comment.waiting && comment.ask?.answers[index] == nil)
      }
      switch comment.ask?.ended {
      case .replaced:
        let live = model.activity?.liveAskId
        row.ended = (
          String(localized: "bots.items.ask.replacedByNewer", defaultValue: "Replaced by a newer question"),
          live.map { id in { [weak self] in self?.reveal(id) } }
        )
      case .skipped: row.ended = (String(localized: "bots.items.ask.skipped", defaultValue: "Skipped"), nil)
      case nil: break
      }
    }
    listen(&row)
    cell.contentConfiguration = row
  }

  private func fill(_ cell: UITableViewCell, _ entry: BotItemOutbox.Entry) {
    let split = BotItemCommentWords.split(entry.comment.text, images: entry.images.count)
    var row = BotItemCommentConfiguration(
      id: entry.id, face: .person, name: String(localized: "bots.items.activity.you", defaultValue: "You"),
      time: BotRowText.clock(entry.at), text: split.words, images: entry.images.map { .image($0) }, files: split.files, width: rowWidth)
    let id = entry.id
    switch entry.state {
    case .sending: row.notice = .sending
    case .sent: break
    case .failed(let maybe):
      row.notice = .failed(
        maybe
          ? String(localized: "bots.items.activity.mayHaveArrived", defaultValue: "May have arrived.")
          : String(localized: "bots.items.activity.notSent", defaultValue: "Not sent."),
        retry: maybe ? nil : { [weak self] in self?.model.retry(id) }, discard: { [weak self] in self?.model.outbox.discard(id) })
    }
    listen(&row)
    cell.contentConfiguration = row
  }

  private func listen(_ row: inout BotItemCommentConfiguration) {
    let sources = row.images
    row.onURL = { [weak self] in self?.openURL($0) }
    row.onPath = { [weak self] in self?.linkRows.openFile($0, anywhere: true) }
    row.onImage = { [weak self] in self?.present(ImageViewerController(sources: sources, index: $0), animated: true) }
  }

  /// One Activity line that isn't a comment (items/MobileBotItemActivityEventLine.tsx).
  private func line(_ event: BotItemEvent) -> BotItemEventConfiguration {
    let by = name(of: event)
    let data = event.data
    let said = { (words: String) in [(by + " ", Palette.textSecondary), (words, Palette.textMuted)] }
    func icon(_ lucide: Lucide) -> UIImage { lucide.image(size: 14) }
    switch event.kind {
    case "edited":
      let fields = (data["fields"]?.objectValue ?? [:]).sorted { $0.key < $1.key }
      let words = fields.map { field, _ in
        let name = switch field {
        case "doneMeans": String(localized: "bots.items.field.doneMeansLower", defaultValue: "done means")
        case "description": String(localized: "bots.items.field.description", defaultValue: "description")
        default: String(localized: "bots.items.field.title", defaultValue: "title")
        }
        return String(localized: "bots.items.activity.changed", defaultValue: "changed \(name)")
      }
      var line = BotItemEventConfiguration(icon: icon(.pencil), runs: said(words.joined(separator: ", ")))
      for (_, change) in fields {
        if let from = change["from"]?.stringValue, !from.isEmpty { line.details.append((from, Palette.textMuted, true)) }
        if let to = change["to"]?.stringValue, !to.isEmpty { line.details.append((to, Palette.textSecondary, false)) }
      }
      if !line.details.isEmpty { line.expanded = expanded.contains(event.id) }
      return line
    case "status":
      let from = data["from"]?.stringValue ?? "", to = data["to"]?.stringValue ?? ""
      let closed = { (status: String) in status == "done" || status == "canceled" }
      let status = BotItem.Status(rawValue: to)
      var runs: [(String, UIColor)]
      if to == "done" {
        runs = said(String(localized: "bots.items.activity.closed", defaultValue: "marked this done"))
      } else if to == "canceled" {
        runs = said(String(localized: "bots.items.activity.canceled", defaultValue: "canceled this"))
      } else if closed(from) {
        runs = said(String(localized: "bots.items.activity.reopened", defaultValue: "reopened this"))
      } else {
        runs = said(String(localized: "bots.items.activity.moved", defaultValue: "moved this to") + " ")
        runs.append((status.map(BotItemStatusText.name) ?? to, Palette.textSecondary))
      }
      if let note = data["note"]?.stringValue, !note.isEmpty { runs.append((": \(note)", Palette.textMuted)) }
      return BotItemEventConfiguration(icon: status.map { BotItemStatusText.glyph($0) }, runs: runs)
    case "made":
      return BotItemEventConfiguration(
        icon: icon(.plus),
        runs: said(
          data["status"]?.stringValue == "needs_you"
            ? String(localized: "bots.items.activity.madeNeedsYou", defaultValue: "added this item as Needs you")
            : String(localized: "bots.items.activity.made", defaultValue: "added this item")))
    case "linked":
      if let waits = BotItemWait.linked(data) {
        let label = waits.map { BotItemLinkRows.waitLabel(name: $0.name, on: $0.on, title: false) }.joined(separator: ", ")
        return BotItemEventConfiguration(
          icon: icon(.hourglass), runs: said(String(localized: "bots.items.activity.setWait", defaultValue: "set wait \(label)")))
      }
      let words = (data["links"]?.arrayValue ?? []).compactMap(\.stringValue)
      let names = zip(words, BotItemLinkName.names(words, links: item?.links ?? [])).map { word, name in
        name
          ?? (word.hasPrefix("automation:")
            ? String(localized: "bots.items.link.automation", defaultValue: "Automation")
            : String(localized: "bots.chats.untitledWorker", defaultValue: "Worker"))
      }.joined(separator: ", ")
      return BotItemEventConfiguration(
        icon: icon(.link), runs: said(String(localized: "bots.items.activity.linked", defaultValue: "linked \(names)")))
    case "wait_ended": return waitEnded(event)
    case "snoozed":
      let words =
        data["until"]?.doubleValue.map {
          let when = BotItemStatusText.snoozeTime($0)
          return String(localized: "bots.items.activity.snoozed", defaultValue: "snoozed this until \(when)")
        } ?? String(localized: "bots.items.activity.snoozedBare", defaultValue: "snoozed this")
      return BotItemEventConfiguration(icon: icon(.alarmClock), runs: said(words))
    default:
      if data["early"]?.boolValue == true {
        return BotItemEventConfiguration(
          icon: icon(.alarmClockOff),
          runs: [(String(localized: "bots.items.activity.snoozeEnded", defaultValue: "Back from snooze early"), Palette.textMuted)])
      }
      return BotItemEventConfiguration(
        icon: icon(.alarmClockOff), runs: said(String(localized: "bots.items.activity.unsnoozed", defaultValue: "unsnoozed this")))
    }
  }

  private func waitChat(_ event: BotItemEvent) -> String? {
    event.kind == "wait_ended" ? BotItemWaitEnded(event.data)?.chatId : nil
  }

  private func waitEnded(_ event: BotItemEvent) -> BotItemEventConfiguration {
    guard let ended = BotItemWaitEnded(event.data) else { return BotItemEventConfiguration(runs: []) }
    let name = BotItemLinkRows.waitLabel(name: ended.wait.name, on: ended.wait.on, title: false)
    let words =
      switch ended.ending {
      case .event(let source, let kind):
        String(localized: "bots.items.activity.waitWoke", defaultValue: "Wait \(name) woke") + " · "
          + BotAutomationText.event(source: source, event: kind)
      case .woke: String(localized: "bots.items.activity.waitWoke", defaultValue: "Wait \(name) woke")
      case .deadline: String(localized: "bots.items.activity.waitWokeAtDeadline", defaultValue: "Wait \(name) woke at its deadline")
      case .expired: String(localized: "bots.items.activity.waitExpired", defaultValue: "Wait \(name) expired without waking")
      case .cancelled: String(localized: "bots.items.activity.waitCancelled", defaultValue: "Wait \(name) was cancelled")
      }
    var line = BotItemEventConfiguration(icon: Lucide.hourglass.image(size: 14), runs: [(words, Palette.textMuted)])
    if ended.chatId != nil {
      line.runs.append((" · ", Palette.textMuted))
      line.runs.append((String(localized: "bots.items.activity.openChat", defaultValue: "Open chat"), Palette.accentBlue))
    }
    return line
  }

  /// Shows a question further up, opening whatever folds it.
  private func reveal(_ eventId: String) {
    followsTail = false
    unfolded = true
    expanded.insert(eventId)
    render()
    DispatchQueue.main.async { [weak self] in
      guard let self, let path = source.indexPath(for: "e:\(eventId)") else { return }
      table.scrollToRow(at: path, at: .middle, animated: !UIAccessibility.isReduceMotionEnabled)
      guard let cell = table.cellForRow(at: path) else { return }
      cell.contentView.alpha = 0.4
      UIView.animate(withDuration: 0.6, delay: 0.3) { cell.contentView.alpha = 1 }
    }
  }

  private func openURL(_ url: URL) {
    chatLinks.open(url, from: self, anchor: nil) { [weak self] reference in
      guard let self else { return }
      ChatLinkHandler.openBotItem(reference, session: session, from: self)
    }
  }

  // MARK: Sending

  private func send(_ text: String, _ attachments: [OutgoingAttachment]) {
    let written: BotGroupPost
    do {
      written = try BotGroupPost(text: text.trimmingCharacters(in: .whitespacesAndNewlines), attachments: attachments)
    } catch {
      attachmentError = ChatViewController.uploadWords(error)
      return setNeedsUpdateProperties()
    }
    guard written.text.utf16.count <= BotItemComment.textLimit else {
      let limit = BotItemComment.textLimit.formatted()
      attachmentError = String(
        localized: "bots.items.commentTextLimit", defaultValue: "A comment takes up to \(limit) characters. Shorten it and try again.")
      return setNeedsUpdateProperties()
    }
    var comment = BotItemComment(text: written.text)
    comment.images = written.imagePaths
    let sigil = ChatSkill.sigil(for: bot?.agent)
    comment.skills = composer.skills.filter { $0.isNamed(in: written.text, sigil: sigil) }
    composer.skills = []
    if let target = replyTarget, !model.outbox.answers(target.askId) {
      if plainFor == target.askId { comment.plain = true } else { comment.questionId = target.askId }
    }
    composer.restore(text: "", attachments: [])
    plainFor = nil
    attachmentError = nil
    post(comment, images: attachments.filter { $0.kind == .image }.compactMap { UIImage(data: $0.data) })
  }

  private func post(_ comment: BotItemComment, images: [UIImage] = []) {
    followsTail = true
    model.send(comment, images: images)
  }

  // MARK: The question's sheet

  private func offerAsk() {
    if let askSheet, askSheet.askId != model.ask?.askId || model.outbox.answers(askSheet.askId) {
      if askSheet.controller.presentingViewController != nil { askSheet.controller.dismiss(animated: true) }
      self.askSheet = nil
    }
    guard visible, model.loaded, online, let ask = model.ask, !model.outbox.answers(ask.askId), presentedViewController == nil,
      askSheet == nil, model.outbox.offeredAsk != ask.askId, composer.draftText.isEmpty, composer.attachments.isEmpty
    else { return }
    // Off this pass: presenting while the page is still drawing would draw it again.
    model.outbox.offeredAsk = ask.askId
    DispatchQueue.main.async { [weak self] in self?.openAsk() }
  }

  private func openAsk() {
    guard let ask = model.ask, presentedViewController == nil else { return }
    if let askSheet, askSheet.askId == ask.askId { return present(askSheet.controller, animated: true) }
    let skips = session.status?.supports(HostCapability.botItemSkipped) == true
    guard
      let prompt = ask.prompt(recommended: String(localized: "chat.ask.recommended", defaultValue: "Recommended"), skips: skips),
      let sheet = PromptSheetController.sheet(
        item: prompt,
        onAnswer: { [weak self] response in
          guard let self, case .answers(let answers) = response else { return nil }
          let (text, skipped) = ask.comment(answers)
          guard !text.isEmpty else {
            return String(localized: "chat.ask.answerPlaceholder", defaultValue: "Type your answer")
          }
          // The host refuses a longer comment, and every retry with it: the card keeps the answers.
          guard text.utf16.count <= BotItemComment.textLimit else {
            let limit = BotItemComment.textLimit.formatted()
            return String(
              localized: "bots.items.ask.heldTextLimit",
              defaultValue:
                "Your answers go as one comment, which takes up to \(limit) characters. Shorten an answer and try again.")
          }
          var comment = BotItemComment(text: text)
          comment.questionId = ask.askId
          comment.skipped = skipped
          post(comment)
          return nil
        })
    else { return }
    askSheet = (ask.askId, sheet)
    view.endEditing(true)
    present(sheet, animated: true)
  }

  // MARK: Walking

  private func step(_ by: Int) {
    guard let at = walk.firstIndex(of: model.uid), walk.indices.contains(at + by), !stepping else { return }
    let uid = walk[at + by]
    guard uid.isEmpty else { return show(uid) }
    stepping = true
    setNeedsUpdateProperties()
    Task {
      if let closed = await readMoreClosed?() {
        walk = walk.filter { !$0.isEmpty } + closed.filter { !walk.contains($0) }
        if walk.indices.contains(at + by) { show(walk[at + by]) }
      } else {
        Toast.shared.show(
          String(localized: "bots.items.readFailedClosedPage", defaultValue: "Couldn’t read more closed items."), kind: .error)
      }
      stepping = false
      setNeedsUpdateProperties()
    }
  }

  /// The same page on another item.
  private func show(_ uid: String) {
    Haptics.select()
    keepDraft()
    model.stop()
    model = BotItemPageModel(session: session, item: findItem?(uid), uid: uid)
    expanded = []
    unfolded = false
    showsWholeDescription = false
    followsTail = true
    landed = false
    titleGone = false
    attachmentError = nil
    askSheet = nil
    plainFor = nil
    rows = [:]
    drawn = nil
    source.applySnapshotUsingReloadData(NSDiffableDataSourceSnapshot())
    restoreDraft()
    model.start(botId: bot?.id)
    setNeedsUpdateProperties()
  }

  // MARK: Scrolling

  private var bottomOffset: CGFloat {
    max(-table.adjustedContentInset.top, table.contentSize.height - table.bounds.height + table.adjustedContentInset.bottom)
  }

  private func scrollToBottom(animated: Bool) {
    guard animated || (!table.isDragging && !table.isDecelerating),
      let last = source.snapshot().itemIdentifiers.last.flatMap(source.indexPath)
    else { return }
    // By row: heights further up are still estimates.
    table.scrollToRow(at: last, at: .bottom, animated: animated)
  }

  private func updateBottomControl() { toBottom.isHidden = bottomOffset - table.contentOffset.y <= 48 }
}

extension BotItemViewController: UITableViewDelegate {
  func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    let title: String
    switch source.sectionIdentifier(for: section) {
    case .doneMeans: title = String(localized: "bots.items.field.doneMeans", defaultValue: "Done means")
    case .links: title = String(localized: "bots.items.view.links", defaultValue: "Links") + " \(linkCount)"
    case .activity: title = String(localized: "bots.items.view.activity", defaultValue: "Activity")
    default: return nil
    }
    let header = UITableViewHeaderFooterView()
    var content = UIListContentConfiguration.header()
    content.text = title
    header.contentConfiguration = content
    return header
  }

  func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
    switch source.sectionIdentifier(for: section) {
    case .head, .fields: Spacing.sm
    default: UITableView.automaticDimension
    }
  }

  func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat { Spacing.xs }

  func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? { UIView() }

  func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
    if source.itemIdentifier(for: indexPath).map({ $0.hasPrefix("e:") || $0.hasPrefix("p:") }) == true { cell.separatorInset.left = .greatestFiniteMagnitude }
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard let id = source.itemIdentifier(for: indexPath), let row = rows[id] else { return }
    switch row {
    case .failed: model.read()
    case .chat: openChat(item?.chatId)
    case .link(let link): linkRows.open(link, from: tableView.cellForRow(at: indexPath))
    case .allLinks:
      navigationController?.pushViewController(BotItemLinksViewController(model: model, links: linkRows), animated: true)
    case .unfold:
      followsTail = false
      unfolded = true
      render()
    case .earlier:
      followsTail = false
      model.loadEarlier()
    case .entry(.event(let event)):
      if let chat = waitChat(event) { return openChat(chat) }
      if event.kind == "edited" { toggle(event.id) }
    case .entry(.comment(let comment)) where !expanded.contains(comment.event.id) && comment.ask.flatMap(BotItemFoldedAsk.init) != nil:
      toggle(comment.event.id)
    default: break
    }
  }

  private func toggle(_ id: String) {
    followsTail = false
    UISelectionFeedbackGenerator().selectionChanged()
    if expanded.remove(id) == nil { expanded.insert(id) }
    render()
  }

  private func openChat(_ sessionId: String?) {
    guard let bot, let sessionId else { return }
    if let onOpenChat { return onOpenChat(sessionId) }
    BotDirectory.open(bot, in: session, from: navigationController, paneKey: ChatPane.key(sessionId))
  }

  func tableView(
    _ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard let id = source.itemIdentifier(for: indexPath), case .link(let link)? = rows[id] else { return nil }
    return linkRows.menu(link)
  }

  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    if table.isDragging || table.isDecelerating { followsTail = bottomOffset - table.contentOffset.y <= 48 }
    updateBottomControl()
    let gone = table.contentOffset.y + table.adjustedContentInset.top > 44
    if gone != titleGone {
      titleGone = gone
      updateHeader()
    }
  }
}

extension BotItemViewController: PHPickerViewControllerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate,
  UIDocumentPickerDelegate
{
  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    guard !results.isEmpty else { return }
    let providers = results.map(\.itemProvider)
    composer.attach { await AttachmentIntake.load(providers) }
  }

  func imagePickerController(
    _ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
  ) {
    picker.dismiss(animated: true)
    guard let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.9),
      let attachment = AttachmentIntake.image(data, name: "Photo.jpg")
    else {
      composer.onError?(ChatComposerView.unreadableAttachment)
      return
    }
    composer.add([attachment])
  }

  func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { picker.dismiss(animated: true) }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard !urls.isEmpty else { return }
    composer.attach { await Task.detached { AttachmentIntake.read(files: urls) }.value }
  }
}
