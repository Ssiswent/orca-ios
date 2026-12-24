import OrcaCore
import UIKit

/// A tab asked for that the host hasn't listed yet.
enum PendingTab {
  case tab(String)
  case page(String)
  case document(String)
  /// `terminalView`: the CLI was picked, so it shows as a terminal even where this phone shows chats.
  case launch(AgentLaunchReservation, terminalView: Bool)

  func find(in tabs: SessionTabs) -> SessionTab? {
    switch self {
    case .tab(let id): return tabs.tabs.first { $0.id == id }
    case .page(let id): return tabs.tabs.first { $0.browser?.pageId == id }
    case .document(let path):
      return tabs.tabs.first {
        switch $0.kind {
        case .markdown(path), .file(path, _): true
        default: false
        }
      }
    case .launch(let reservation, _): return reservation.tab(in: tabs)
    }
  }
}

// MARK: New tabs

extension SessionViewController {
  private var hostCapabilities: Set<String> { session.status?.capabilities ?? [] }

  func prefetchNewTabAgents() {
    guard newTabAgents == nil, !askedNewTabAgents, let status = session.status else { return }
    askedNewTabAgents = true
    let repo = session.worktree(id: worktreeId).flatMap { session.repo(id: $0.repoId) }
    Task { [weak self, api = session.api, worktreeId] in
      let agents = try? await api.newTabAgents(worktree: worktreeId, repo: repo, capabilities: status.capabilities)
      if let agents, self?.newTabAgents == nil { self?.newTabAgents = agents }
    }
  }

  func openNewTab() {
    guard !creating else { return }
    let sheet = NewTabSheet(
      session: session, worktreeId: worktreeId, bot: bot, workspaceName: title, agents: newTabAgents,
      rescans: !rescannedNewTabAgents,
      onLoaded: { [weak self] agents, rescanned in
        self?.newTabAgents = agents
        if rescanned { self?.rescannedNewTabAgents = true }
      }
    ) { [weak self] choice in self?.create(choice) }
    (presentedViewController ?? self).present(sheet.sheet(), animated: true)
  }

  func create(_ choice: NewTabSheet.Choice) {
    let api = session.api
    let selector = selector
    switch choice {
    case .agent(let agent, let asChat, let chatOnly, let terminalView):
      launch(agent, asChat: asChat, chatOnly: chatOnly, terminalView: terminalView)
    case .terminal(let shell):
      let after = shownTabId
      createTab { try await api.createTerminalTab(worktree: selector, shell: shell?.rawValue, after: after).id.map(PendingTab.tab) }
    case .homeChat(let bot): confirmNewHomeChat(bot)
    case .sideChat(let bot, let agent):
      let id = UUID().uuidString.lowercased()
      openBotChat { try await api.startBotChat(botId: bot.id, agent: agent, newChatId: id) }
    case .browser(let profileId): openBrowser(profileId: profileId)
    case .note:
      createTab { try await api.createMarkdownNote(worktree: selector).map(PendingTab.document) }
    }
  }

  /// One at a time; the new tab shows as soon as the host lists it.
  func createTab(_ make: @escaping () async throws -> PendingTab?) {
    guard !creating else { return }
    creating = true
    createFailure = nil
    refreshBodyState()
    Task { [weak self] in
      do {
        let made = try await make()
        guard let self else { return }
        self.creating = false
        if let made { self.expect(made) }
      } catch {
        guard let self else { return }
        self.creating = false
        self.failCreate(Self.words(error))
      }
      self?.refreshBodyState()
    }
  }

  private func failCreate(_ message: String) {
    let message = HostText.localized(message)
    createFailure = message
    refreshBodyState()
    // An empty workspace says it in place of the tab.
    if !(current is SessionStateViewController) { tell(message) }
  }

  static func words(_ error: Error) -> String {
    if let failure = error as? ChatCreateFailure { return ConversationMoves.message(failure) }
    if let words = HostText.start(ChatWriteRefusal(named: error), agent: nil) { return words }
    if let error = error as? RPCError { return error.message.isEmpty ? error.code : error.message }
    return HostSession.describe(error)
  }

  func tell(_ message: String) {
    let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default))
    var top: UIViewController = self
    while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
    top.present(alert, animated: true)
  }

  /// Starts an agent through the host, which places the tab and opens a chat or the CLI. Its tab is recognised by
  /// the ids it was asked to take, so it shows before the host has answered.
  private func launch(_ agent: String, asChat: Bool?, chatOnly: Bool, terminalView: Bool) {
    let capabilities = hostCapabilities
    guard capabilities.contains(HostCapability.agentLaunch), capabilities.contains(HostCapability.agentLaunchReplay) else {
      launchOnOlderHost(agent, asChat: asChat != false)
      return
    }
    guard !creating else { return }
    creating = true
    createFailure = nil
    refreshBodyState()
    let reservation = AgentLaunchReservation(agent: agent, capabilities: capabilities)
    let after = capabilities.contains(HostCapability.launchPlacement)
      ? tabs.tabs.first { $0.id == shownTabId }?.desktopKey : nil
    pending = .launch(reservation, terminalView: terminalView)
    var choices = AgentLaunchChoices()
    if asChat != false { choices.options = session.newChatOptions(agent) }
    Task { [weak self, api = session.api, selector] in
      do {
        let launched = try await api.launchAgent(
          agent, worktree: selector, asChat: asChat, chatOnly: chatOnly, choices: choices, reservation: reservation, after: after)
        guard let self else { return }
        self.creating = false
        // A host that ignored the ids names the tab itself.
        if case .launch(reservation, _)? = self.pending, reservation.tab(in: self.tabs) == nil {
          self.pending = nil
          self.focus(sessionId: launched.sessionId, paneKey: launched.paneKey)
        }
        if let notice = launched.notice { Toast.shared.show(notice, seconds: 6) }
      } catch let failure as AgentLaunchFailure {
        guard let self else { return }
        self.creating = false
        self.settle(failure, reservation: reservation, agent: agent, asChat: asChat != false, chatOnly: chatOnly)
      } catch {
        self?.creating = false
      }
      self?.refreshBodyState()
    }
  }

  private func settle(
    _ failure: AgentLaunchFailure, reservation: AgentLaunchReservation, agent: String, asChat: Bool, chatOnly: Bool
  ) {
    let listed = reservation.tab(in: tabs).map { $0.terminalHandle != nil || $0.chatSessionId != nil } ?? false
    if !listed, case .launch(reservation, _)? = pending { pending = nil }
    switch failure {
    case .tabClosed: break
    case .unsupported:
      if chatOnly {
        failCreate(
          String(localized: "session.agentLaunch.startFailed", defaultValue: "Couldn't start the agent."))
      } else {
        launchOnOlderHost(agent, asChat: asChat)
      }
    case .unconfirmed(let words):
      // Its tab is there, so it started; never start a second one on a guess.
      guard !listed else { return }
      failCreate(
        words
          ?? String(
            localized: "session.agentLaunch.unconfirmed",
            defaultValue: "Couldn't confirm the agent started. Check the workspace before trying again."))
    case .refused(let words):
      failCreate(
        words.isEmpty ? String(localized: "session.agentLaunch.startFailed", defaultValue: "Couldn't start the agent.") : words)
    }
  }

  private func launchOnOlderHost(_ agent: String, asChat: Bool) {
    let api = session.api
    let selector = selector
    let after = shownTabId
    let chatOptions = session.newChatOptions(agent)
    if asChat, newTabAgents?.hostsChats == true, newTabAgents?.canChat(agent) == true {
      createTab { [weak self] in
        self?.focus(sessionId: try await api.createChat(agent: agent, worktree: selector, options: chatOptions), paneKey: nil)
        return nil
      }
    } else {
      createTab { try await api.createTerminalTab(worktree: selector, agent: agent, after: after).id.map(PendingTab.tab) }
    }
  }
}

// MARK: Closing

extension SessionViewController {
  private var now: Double { Date().timeIntervalSince1970 * 1000 }

  /// A bot's Home chat, which stays.
  var homeTabId: String? { bot == nil ? nil : tabs.tabs.first { $0.title == "Home" && $0.chatSessionId != nil }?.id }

  /// Closes a tab, asking first when that would stop its agent. `source` is what was tapped.
  func close(_ tab: SessionTab, asking source: any UIPopoverPresentationControllerSourceItem, from presenter: UIViewController? = nil) {
    guard let stop = tab.stop(now: now), bot == nil || tab.chatSessionId == nil,
      tab.chatSessionId.map({ session.chatStatuses[$0]?.keepsRunningOnClose == true }) != true
    else {
      close([tab])
      return
    }
    let format =
      stop == .waiting
      ? String(
        localized: "session.tabsSheet.stopWaiting", defaultValue: "%1$@ is waiting for you. Closing the tab stops it.")
      : String(localized: "session.tabsSheet.stopWorking", defaultValue: "%1$@ is still working. Closing the tab stops it.")
    confirm(
      title: String(localized: "session.tabsSheet.stopTitle", defaultValue: "Stop and close?"),
      message: String(format: format, tab.label),
      action: String(localized: "session.tabsSheet.stopConfirm", defaultValue: "Stop and close"), at: source, from: presenter
    ) { [weak self] in
      guard let self, let tab = self.tabs.tabs.first(where: { $0.id == tab.id }) else { return }
      self.close([tab])
    }
  }

  func closeOthers(than tab: SessionTab, asking source: any UIPopoverPresentationControllerSourceItem, from presenter: UIViewController? = nil) {
    let named = tabs.tabs.closableOthers(than: tab.id).filter { $0.id != homeTabId }
    guard !named.isEmpty else { return }
    let count = named.desktopCount
    confirm(title: TabCloseWords.others(count), message: nil, action: TabCloseWords.confirm(count), at: source, from: presenter) {
      [weak self] in
      guard let self else { return }
      if named.contains(where: { $0.id == self.shownTabId }) { self.pick(tab) }
      self.closeOneByOne(named.map(\.id)) { $0.closableOthers(than: tab.id) }
    }
  }

  func closeFinished(_ named: [SessionTab], asking source: any UIPopoverPresentationControllerSourceItem, from presenter: UIViewController? = nil) {
    confirm(
      title: TabCloseWords.finished(named.count), message: nil, action: TabCloseWords.confirm(named.count), at: source,
      from: presenter
    ) { [weak self] in
      guard let self else { return }
      let now = self.now
      self.closeOneByOne(named.map(\.id)) { [weak self] in $0.finished(now: now, shown: self?.shownTabId) }
    }
  }

  /// Each is looked at again just before it goes: it may have been pinned, edited or put back to work meanwhile.
  private func closeOneByOne(_ ids: [String], allowed: @escaping ([SessionTab]) -> [SessionTab]) {
    Task { [weak self] in
      for id in ids {
        guard let self else { return }
        guard let tab = allowed(self.tabs.tabs).first(where: { $0.id == id }) else { continue }
        self.close([tab])
        for _ in 0..<50 where self.isSendingClose(id) { try? await Task.sleep(for: .milliseconds(100)) }
      }
    }
  }

  private func confirm(
    title: String, message: String?, action: String, at source: any UIPopoverPresentationControllerSourceItem, from presenter: UIViewController?, then: @escaping () -> Void
  ) {
    let sheet = UIAlertController(title: title, message: message, preferredStyle: .actionSheet)
    sheet.addAction(UIAlertAction(title: action, style: .destructive) { _ in then() })
    sheet.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    sheet.popoverPresentationController?.sourceItem = source
    (presenter ?? self).present(sheet, animated: true)
  }
}

// MARK: Renaming

extension SessionViewController {
  func canRename(_ tab: SessionTab) -> Bool {
    switch tab.kind {
    case .terminal(let handle): handle != nil
    case .agentSession: tab.id != homeTabId && hostCapabilities.contains(HostCapability.renameChat)
    default: false
    }
  }

  func rename(_ tab: SessionTab) {
    let chat = tab.chatSessionId
    let was = chat.flatMap { session.chatStatuses[$0] }
    let api = session.api
    let selector = selector
    let capabilities = hostCapabilities
    NamePrompt(
      session: session, draftKey: "tab:\(session.host.id):\(tab.id)",
      title: chat != nil
        ? String(localized: "session.sheets.renameChat", defaultValue: "Rename chat")
        : String(localized: "session.sheets.renameTerminal", defaultValue: "Rename terminal"),
      current: tab.title,
      field: { field in
        field.placeholder =
          chat != nil
          ? String(localized: "session.sheets.chatName", defaultValue: "Chat name")
          : String(localized: "session.sheets.terminalName", defaultValue: "Terminal name")
        field.clearButtonMode = .always
        field.autocapitalizationType = .sentences
      },
      isTaken: { [weak self] name in self?.tabs.tabs.first { $0.id == tab.id }?.title == name },
      failure: { Self.renameFailure($0, chat: chat != nil) },
      write: { text in
        if let chat {
          guard let name = normalizedChatName(text) else { throw ChatRenameFailure.empty }
          try await api.renameTab(chat: chat, to: name, was: was, capabilities: capabilities, worktree: selector)
        } else if let handle = tab.terminalHandle {
          try await api.renameTab(terminal: handle, to: text)
        }
      }
    ).present(from: self)
  }

  private static func renameFailure(_ error: Error, chat: Bool) -> String {
    let reason: String
    switch error as? ChatRenameFailure {
    case .empty: return String(localized: "session.useCloseActions.chatNameEmpty", defaultValue: "A chat name can't be empty")
    case .changedElsewhere:
      reason = String(
        localized: "session.useCloseActions.chatRenameChangedElsewhere", defaultValue: "The chat was renamed elsewhere.")
    case .notConfirmed:
      reason = String(localized: "session.useCloseActions.chatRenameNotConfirmed", defaultValue: "Try again.")
    case .refused(let words): reason = HostText.localized(words)
    case nil: reason = HostText.localized(words(error))
    }
    return String(
      format: chat
        ? String(localized: "session.sheets.renameChatFailed", defaultValue: "Couldn't rename the chat. %1$@")
        : String(localized: "session.sheets.renameTerminalFailed", defaultValue: "Couldn't rename the terminal. %1$@"), reason)
  }
}

// MARK: The tabs sheet

extension SessionViewController {
  func openTabs() {
    let sheet = SessionTabsSheet(workspaceName: title, places: places()) { [weak self] in
      SessionTabsSheet.Content(tabs: self?.listedTabs ?? [], shownId: self?.split.front.shownTabId, homeId: self?.homeTabId, marks: self?.tabMarks ?? [:])
    } workspaces: { [weak self] in
      guard let self else { return [] }
      return OtherWorkspace.rows(self.session.worktrees, current: self.worktreeId, now: self.now)
    }
    sheet.onSelect = { [weak self] in self?.pick($0) }
    sheet.onClose = { [weak self, weak sheet] tab, source in self?.close(tab, asking: source, from: sheet) }
    sheet.onCloseFinished = { [weak self, weak sheet] tabs, source in self?.closeFinished(tabs, asking: source, from: sheet) }
    sheet.menu = { [weak self, weak sheet] tab, source in self?.menu(for: tab, at: source, from: sheet) }
    sheet.onNewTab = { [weak self] in self?.openNewTab() }
    sheet.onWorkspace = { [weak self] in self?.open($0) }
    tabsSheet = sheet
    present(sheet.sheet(), animated: true)
  }

  /// Pictures for the tabs that have one of their own.
  var tabMarks: [String: UIImage] {
    var pictures = listedTabs.reduce(into: [String: UIImage]()) { $0[$1.id] = marks.image(for: $1) }
    if let bot, let homeTabId { pictures[homeTabId] = marks.image(for: bot, session: session) }
    return pictures
  }

  private func places() -> [SessionTabsSheet.Place] {
    guard worktreeId != Worktree.floatingId else { return [] }
    if let bot {
      return [
        .init(
          title: String(localized: "session.header.items", defaultValue: "Items"), icon: .listChecks,
          badge: session.bots.needsYou[bot.id] ?? 0, open: { [weak self] in self?.openPanel() })
      ]
    }
    let state = session.worktree(id: worktreeId)?.linkedPR?.state
    let (icon, color): (Lucide, UIColor?) =
      switch state {
      case "open": (.gitPullRequest, Palette.statusGreen)
      case "merged": (.gitMerge, Palette.statusPurple)
      case "closed": (.gitPullRequestClosed, Palette.statusRed)
      case "draft": (.gitPullRequestDraft, Palette.textMuted)
      case nil: (.gitBranch, nil)
      default: (.gitPullRequest, nil)
      }
    return [
      .init(
        title: String(localized: "session.header.sourceControl", defaultValue: "Source control"), icon: icon, color: color,
        open: { [weak self] in self?.openSourceControl() }),
      .init(
        title: String(localized: "session.sidebar.files", defaultValue: "Files"), icon: .folder,
        open: { [weak self] in self?.openFiles() }),
    ]
      + (hasChecks
        ? [
          .init(
            title: String(localized: "session.headerMoreActionsSheet.checks", defaultValue: "Checks"), icon: .listChecks,
            open: { [weak self] in self?.openChecks() })
        ] : [])
  }

  /// Another workspace on this computer, on the agent that waits there; one already under this page comes back up.
  private func open(_ workspace: OtherWorkspace) {
    guard let navigation = navigationController else { return }
    if let open = navigation.viewControllers.compactMap({ $0 as? SessionViewController }).last(where: {
      $0.worktreeId == workspace.id
    }) {
      navigation.popToViewController(open, animated: true)
      if let agent = workspace.waiting { open.focus(sessionId: agent.orcaSessionId, paneKey: agent.paneKey) }
      return
    }
    navigation.pushViewController(
      SessionViewController(
        session: session, worktreeId: workspace.id, sessionId: workspace.waiting?.orcaSessionId,
        paneKey: workspace.waiting?.paneKey), animated: true)
  }
}

// MARK: Menus

extension SessionViewController {
  /// What a tab can do, for its long press and for "…" while it is shown.
  func menu(for tab: SessionTab, at source: any UIPopoverPresentationControllerSourceItem, from presenter: UIViewController? = nil) -> UIMenu {
    let shown = tab.id == shownTabId
    var actions: [UIMenuElement] = []
    // What moves a chat elsewhere asks from the page, so not from over it.
    if shown, presenter == nil {
      if let toggle = chatToggle(tab) { actions.append(toggle) }
      actions += moves.menu(for: tab)
    }
    if canRename(tab) {
      actions.append(
        UIAction(
          title: String(localized: "session.terminalActionSheetActions.rename", defaultValue: "Rename"),
          image: Lucide.pencil.image(size: 18)
        ) { [weak self, weak presenter] _ in
          guard let presenter else {
            self?.rename(tab)
            return
          }
          presenter.dismiss(animated: true) { self?.rename(tab) }
        })
    }
    actions += pageActions(tab)
    if presenter == nil { actions += splitActions(tab) }
    if shown, let worker = workerStrip.state { actions.append(workerAction(worker)) }
    return UIMenu(children: [
      UIMenu(options: .displayInline, children: actions), closeMenu(tab, at: source, from: presenter),
    ])
  }

  func closeMenu(_ tab: SessionTab, at source: any UIPopoverPresentationControllerSourceItem, from presenter: UIViewController? = nil) -> UIMenu {
    var actions: [UIMenuElement] = []
    if tab.id != homeTabId {
      actions.append(
        UIAction(
          title: String(localized: "session.tabMenu.closeTab", defaultValue: "Close tab"), image: Lucide.x.image(size: 18),
          attributes: .destructive
        ) { [weak self] _ in self?.close(tab, asking: source, from: presenter) })
    }
    if tabs.tabs.closableOthers(than: tab.id).contains(where: { $0.id != homeTabId }) {
      actions.append(
        UIAction(
          title: String(localized: "session.bulkCloseSheetActions.closeOtherTabs", defaultValue: "Close other tabs"),
          image: Lucide.copyX.image(size: 18), attributes: .destructive
        ) { [weak self] _ in self?.closeOthers(than: tab, asking: source, from: presenter) })
    }
    return UIMenu(options: .displayInline, children: actions)
  }

  private func chatToggle(_ tab: SessionTab) -> UIMenuElement? {
    guard readableTerminalChat(tab) != nil else { return nil }
    let chat = showsAsChat(tab)
    return UIAction(
      title: chat
        ? String(localized: "session.nativeChatToggleAction.switchToTerminalView", defaultValue: "Switch to terminal")
        : String(localized: "session.nativeChatToggleAction.switchToChatView", defaultValue: "Switch to chat"),
      image: (chat ? Lucide.squareTerminal : Lucide.messageSquare).image(size: 18)
    ) { [weak self] _ in
      self?.tabViews[tab.id] = !chat
      self?.pick(tab)
    }
  }

  private func pageActions(_ tab: SessionTab) -> [UIMenuElement] {
    let refresh = String(localized: "common.refresh", defaultValue: "Refresh")
    switch tab.kind {
    case .markdown(let path), .file(let path, _):
      var actions: [UIMenuElement] = [
        UIAction(
          title: String(localized: "session.sheets.copyPath", defaultValue: "Copy path"), image: Lucide.copy.image(size: 18)
        ) { _ in
          UIPasteboard.general.string = path
          Toast.shared.show(String(localized: "session.useMarkdownActions.pathCopied", defaultValue: "Path copied"))
        }
      ]
      if tab.id == shownTabId {
        actions.append(
          UIAction(title: refresh, image: Lucide.refreshCw.image(size: 18)) { [weak self] _ in self?.showAgain() })
      }
      return actions
    case .browser(let page?):
      guard hostCapabilities.contains(HostCapability.hardReload) else { return [] }
      return [
        UIAction(
          title: String(localized: "session.browserTabActionSheet.hardReload", defaultValue: "Hard reload"),
          image: Lucide.rotateCw.image(size: 18)
        ) { [weak self] _ in
          guard let self else { return }
          let api = self.session.api
          let selector = self.selector
          Task { [weak self] in
            do { try await api.hardReload(page: page, worktree: selector) } catch { self?.tell(Self.words(error)) }
          }
        }
      ]
    default: return []
    }
  }

  /// The same as dragging the tab to a side.
  private func splitActions(_ tab: SessionTab) -> [UIMenuElement] {
    let split = page.split
    var actions: [UIMenuElement] = []
    if split.canOpen(tab) {
      actions += [true, false].map { leading in
        UIAction(
          title: leading
            ? String(localized: "orcaios.split.dropLeft", defaultValue: "Open on the left")
            : String(localized: "orcaios.split.dropRight", defaultValue: "Open on the right"),
          image: UIImage(systemName: leading ? "rectangle.lefthalf.filled" : "rectangle.righthalf.filled")
        ) { _ in split.open(tab, leading: leading) }
      }
    }
    if let pane = split.second.flatMap({ _ in split.shows(tab) }) {
      actions.append(
        UIAction(
          title: String(localized: "orcaios.split.close", defaultValue: "Close split"), image: UIImage(systemName: "rectangle")
        ) { [weak pane] _ in split.close([split.page, split.second].compactMap { $0 }.first { $0 !== pane }) })
    }
    return actions
  }

  private func workerAction(_ worker: WorkerAutoClose) -> UIMenuElement {
    UIAction(
      title: worker.kept
        ? String(localized: "session.sheets.allowAutoClose", defaultValue: "Allow auto-close")
        : String(localized: "session.workerAutoClose.keepOpen", defaultValue: "Keep open"), image: Lucide.timer.image(size: 18)
    ) { [weak self] _ in self?.workerStrip.setKept(!worker.kept) }
  }
}

// MARK: Reading and swiping

extension SessionViewController: UIGestureRecognizerDelegate {
  /// The tab on screen has been read, once a turn: the desktop may mark it unread again on purpose.
  func markShownRead() {
    guard workspaceVisible, UIApplication.shared.applicationState == .active,
      let tab = tabs.tabs.first(where: { $0.id == shownTabId }), tab.unread, let paneKey = tab.paneKey, let at = tab.unreadAt,
      readTurns[paneKey] != at
    else { return }
    readTurns[paneKey] = at
    Task { [api = session.api] in try? await api.setAgentsRead([paneKey], read: true, upToTimestamp: at) }
  }

  func watchTitleSwipes(_ on: Bool) {
    guard let bar = navigationController?.navigationBar else { return }
    titleSwipes.forEach { $0.view?.removeGestureRecognizer($0) }
    titleSwipes = []
    guard on else { return }
    titleSwipes = [UISwipeGestureRecognizer.Direction.left, .right].map { direction in
      let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped(_:)))
      swipe.direction = direction
      swipe.delegate = self
      bar.addGestureRecognizer(swipe)
      return swipe
    }
  }

  @objc private func swiped(_ swipe: UISwipeGestureRecognizer) {
    let forward = (swipe.direction == .left) != (view.effectiveUserInterfaceLayoutDirection == .rightToLeft)
    guard let next = listedTabs.neighbor(of: split.front.shownTabId, step: forward ? 1 : -1, lastPane: &lastPane) else { return }
    Haptics.select()
    pick(next)
  }

  /// A swipe along the bar changes tabs, so going back by dragging the content waits for it there.
  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
    titleSwipes.contains { $0 === gestureRecognizer } && other === navigationController?.interactiveContentPopGestureRecognizer
  }
}
