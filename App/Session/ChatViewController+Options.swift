import OrcaCore
import UIKit

/// The options beside the model: permissions, plan and goal modes, and the commands Orca runs itself.
extension ChatViewController {
  // MARK: Permissions

  /// `target`: the choice for the agent the chat switches to, which has none of its own yet.
  func permissionMenu(_ set: @escaping (String, String) -> Void) -> UIMenuElement? {
    let title = String(localized: "chat.sessionOptionPickers.permissions", defaultValue: "Permissions")
    let image = Lucide.shieldCheck.image(size: 18)
    if let target = model.pendingSwitch {
      guard let modes = ChatPermissionMode.offered(by: target.agent), model.offersPermissions
      else { return nil }
      return UIMenu(title: title, image: image, children: modes.map { mode in
        permissionAction(mode, agent: target.agent, isOn: target.permissionMode == mode.rawValue, set)
      })
    }
    guard let permissions = model.permissions else { return nil }
    guard !permissions.isFixedByHost else {
      return UIAction(
        title: title,
        subtitle: String(
          localized: "chat.sessionOptionRows.permissionModesNeedNewerOrca",
          defaultValue: "Every chat here uses the same permissions. Choosing a mode per chat needs a newer version."),
        image: image, attributes: .disabled) { _ in }
    }
    var rows: [UIMenuElement] = permissions.modes.map { mode in
      permissionAction(mode, agent: permissions.agent, isOn: permissions.saved == mode.rawValue, set)
    }
    let isOwn = permissions.saved == ChatPermissions.own
    if isOwn || model.offersOwnPermissions {
      rows.insert(
        UIAction(title: Self.permissionName(ChatPermissions.own, agent: permissions.agent), state: isOwn ? .on : .off) { _ in
          set("permissionMode", ChatPermissions.own)
        }, at: 0)
    }
    let menu = UIMenu(title: title, image: image, children: rows)
    menu.subtitle = Self.permissionSummary(permissions)
    return menu
  }

  private func permissionAction(
    _ mode: ChatPermissionMode, agent: String, isOn: Bool, _ set: @escaping (String, String) -> Void
  ) -> UIAction {
    UIAction(
      title: Self.permissionName(mode.rawValue, agent: agent), subtitle: Self.permissionDetail(mode, agent: agent),
      image: mode == .fullAccess
        ? Lucide.shieldAlert.image(size: 18).withTintColor(Palette.statusAmber, renderingMode: .alwaysOriginal) : nil,
      state: isOn ? .on : .off
    ) { _ in set("permissionMode", mode.rawValue) }
  }

  private static func permissionSummary(_ permissions: ChatPermissions) -> String? {
    guard let saved = permissions.saved else { return nil }
    if let running = permissions.running {
      return String(
        format: String(
          localized: "chat.sessionOptionCopy.permissionAppliesNextMessage",
          defaultValue: "%1$@ applies to your next message; running %2$@"),
        permissionName(saved, agent: permissions.agent), permissionName(running, agent: permissions.agent))
    }
    if saved == ChatPermissions.own, let reported = permissions.reported {
      return String(
        format: String(localized: "components.native-chat.composer.permissionFromAgentSettings", defaultValue: "%1$@, from %2$@ settings"),
        permissionName(reported, agent: permissions.agent), settingsName(permissions.agent))
    }
    return permissionName(saved, agent: permissions.agent)
  }

  private static func settingsName(_ agent: String) -> String { agent == "claude" ? "Claude Code" : agentName(agent) }

  static func permissionName(_ mode: String, agent: String) -> String {
    switch mode {
    case "ask": String(localized: "components.native-chat.composer.permissionAsk", defaultValue: "Ask for approval")
    case "accept-edits": String(localized: "components.native-chat.composer.permissionAcceptEdits", defaultValue: "Accept edits")
    case "auto": String(localized: "components.native-chat.composer.permissionAuto", defaultValue: "Approve for me")
    case "full-access": String(localized: "components.native-chat.composer.permissionFullAccess", defaultValue: "Full access")
    case "plan": String(localized: "components.native-chat.composer.planMode", defaultValue: "Plan")
    case ChatPermissions.own:
      String(
        format: String(localized: "components.native-chat.composer.permissionAgentSettings", defaultValue: "%1$@ settings"),
        settingsName(agent))
    default: mode
    }
  }

  private static func permissionDetail(_ mode: ChatPermissionMode, agent: String) -> String {
    switch mode {
    case .ask where agent == "claude":
      String(
        localized: "components.native-chat.composer.permissionAskDescription",
        defaultValue: "Asks before edits and commands your settings don't allow")
    case .ask:
      String(
        localized: "components.native-chat.composer.permissionAskSharedDescription",
        defaultValue: "Asks before edits or commands it isn't already allowed to make")
    case .acceptEdits where agent == "antigravity":
      String(
        localized: "components.native-chat.composer.permissionAcceptEditsAntigravityDescription",
        defaultValue: "Approves file edits; asks for the rest")
    case .acceptEdits:
      String(
        localized: "components.native-chat.composer.permissionAcceptEditsDescription",
        defaultValue: "Approves file edits and file commands; asks for the rest")
    case .auto:
      String(localized: "components.native-chat.composer.permissionAutoDescription", defaultValue: "Reviews approval requests for you")
    case .fullAccess where agent == "codex":
      String(
        localized: "components.native-chat.composer.permissionFullAccessCodexDescription",
        defaultValue: "Never asks; can edit any file and use the network")
    case .fullAccess where agent == "claude":
      String(
        localized: "components.native-chat.composer.permissionFullAccessDescription",
        defaultValue: "Never asks; in chats, not even for your ask rules and hooks")
    case .fullAccess:
      String(
        localized: "components.native-chat.composer.permissionFullAccessSharedDescription",
        defaultValue: "Never asks before edits or commands")
    }
  }

  /// The search sheet, once the list is longer than a menu reads well.
  func modelSearch(_ options: ChatOptions, set: @escaping (String, String) -> Void) -> UIAction? {
    let models = options.models.filter { !$0.id.isEmpty }
    guard models.count >= 11 else { return nil }
    let title = String(localized: "chat.sessionOptionPickers.searchModels", defaultValue: "Search models")
    return UIAction(title: title, image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in
      let sheet = ChatModelSearchController.sheet(
        groups: ChatModelGroups(models, agent: self?.model.pendingSwitch?.agent ?? self?.model.agent, selected: options.currentModel?.id), current: options.currentModel?.id) { set("model", $0) }
      self?.present(sheet, animated: true)
    }
  }

  // MARK: Bars over the composer

  func setUpBars() {
    let parts = composerParts
    for bar in [parts.outage, parts.plan, parts.pills, parts.hidden, parts.slack, parts.modes] as [UIView] { trays.addArrangedSubview(bar) }
    parts.plan.onChange = { [weak self] in self?.traysChanged() }
    parts.context.onAction = { [weak self] in self?.compact() }
    parts.outage.onAction = { [weak self] in self?.hostSession?.nudge(retryRelay: true) }
    parts.hidden.onClose = { [weak self] in
      self?.composerParts.removed = nil
      self?.updateBars()
      self?.traysChanged()
    }
    parts.slack.onOpen = { [weak self] in self?.showSlackMirror() }
    parts.modes.onExit = { [weak self] mode in
      switch mode {
      case .goal: self?.setGoalMode(false)
      case .plan: self?.change("interactionMode", "default")
      }
    }
    composer.onOpenText = { [weak self] name, text in
      self?.present(UINavigationController(rootViewController: TextAttachmentPreview(name: name, text: text)), animated: true)
    }
    composer.moreAttachChoices = { [weak self] in self?.attachExtras() ?? [] }
    composer.onHiddenCharacters = { [weak self] removed in
      guard let self else { return }
      var all = self.composerParts.removed ?? HiddenCharacters()
      all.add(removed)
      self.composerParts.removed = all
      self.updateBars()
      self.traysChanged()
    }
  }

  func updateBars() {
    let parts = composerParts
    let hasPrompt = !parts.prompt.isHidden
    parts.plan.show(hasPrompt ? nil : model.dockedTasks)
    let outage = hostSession.flatMap { ChatOutage($0, savedAt: model.savedAt) }
    parts.outage.show(
      outage?.text, action: outage?.canReconnect == true ? String(localized: "common.offline.reconnect", defaultValue: "Reconnect") : nil)
    let usage = model.options?.contextUsage
    let nearLimit = usage?.isNearLimit == true && model.queueEdit == nil
    parts.context.show(
      nearLimit ? usage.map(Self.contextLeft) : nil, color: usage?.isCritical == true ? Palette.statusRed : Palette.statusAmber,
      action: canCompact ? String(localized: "chat.contextUsage.compact", defaultValue: "Compact") : nil, enabled: !parts.isCompacting)
    parts.pills.update()
    if composer.draftText.isEmpty, composer.attachments.isEmpty { parts.removed = nil }
    parts.hidden.show(parts.removed.map(Self.words(for:)))
    var modes: [ChatModeBar.Mode] = []
    if model.queueEdit == nil {
      if parts.isSettingGoal { modes.append(.goal) }
      if model.options?.planModeSupported == true, model.options?.interactionMode == "plan" { modes.append(.plan) }
    }
    parts.modes.show(modes)
    parts.slack.show(model.queueEdit == nil ? model.slackMirror : nil, bot: slackBotName)
    composer.hint = parts.isSettingGoal && model.queueEdit == nil
      ? String(localized: "chat.goal.placeholder", defaultValue: "Describe your goal, define measurable outcomes for best results")
      : parts.question != nil ? String(localized: "chat.question.typeAnswer", defaultValue: "Type your answer") : nil
    composer.suggestion = hasPrompt || parts.isSettingGoal || model.isWorking || !model.offline.isEmpty || model.queueEdit != nil || parts.question != nil
      ? nil : model.transcript.promptSuggestion
    composer.isStopping = model.isStopRequested
      || (model.isStopping && !model.stopsAgain)
  }

  static func contextLeft(_ usage: ChatOptions.ContextUsage) -> String {
    String(format: String(localized: "chat.contextUsage.left", defaultValue: "%1$@%% context left"), "\(usage.percentLeft)")
  }

  static func words(for removed: HiddenCharacters) -> String {
    let kinds = removed.kinds.map { kind in
      switch kind {
      case .tag: String(localized: "nativeChat.hiddenCharacters.kind.tag", defaultValue: "Unicode tags")
      case .zeroWidth: String(localized: "nativeChat.hiddenCharacters.kind.zeroWidth", defaultValue: "zero-width characters")
      case .direction: String(localized: "nativeChat.hiddenCharacters.kind.direction", defaultValue: "text direction controls")
      case .variationSelector:
        String(localized: "nativeChat.hiddenCharacters.kind.variationSelector", defaultValue: "stray variation selectors")
      case .control: String(localized: "nativeChat.hiddenCharacters.kind.control", defaultValue: "control characters")
      case .other: String(localized: "nativeChat.hiddenCharacters.kind.other", defaultValue: "other invisible characters")
      }
    }.joined(separator: String(localized: "nativeChat.hiddenCharacters.listSeparator", defaultValue: ", "))
    guard removed.count > 1 else {
      return String(
        format: String(
          localized: "nativeChat.hiddenCharacters.removedOne",
          defaultValue: "1 hidden character removed (%1$@). Hidden characters can carry instructions you can't see."), kinds)
    }
    return String(
      format: String(
        localized: "nativeChat.hiddenCharacters.removedMany",
        defaultValue: "%1$lld hidden characters removed (%2$@). Hidden characters can carry instructions you can't see."),
      removed.count, kinds)
  }

  /// The host runs `/compact`, or the agent has its own.
  var canCompact: Bool {
    guard model.queueEdit == nil, !readOnly else { return false }
    guard let commands = model.options?.conversationCommands else { return true }
    return commands.contains("compact") || model.commands.contains { $0.name == "compact" }
  }

  func compact() {
    guard !composerParts.isCompacting else { return }
    composerParts.isCompacting = true
    updateBars()
    Task {
      let refusal = await run(.compact(instructions: nil))
      composerParts.isCompacting = false
      updateBars()
      if let refusal { say(refusal) }
    }
  }

  // MARK: The + menu's other rows

  private func attachExtras() -> [UIMenuElement] {
    var rows: [UIMenuElement] = []
    if searchFiles != nil {
      rows.append(
        UIAction(
          title: String(localized: "session.nativeChatAttachActions.workspaceFile", defaultValue: "Workspace file"),
          image: Lucide.fileText.image(size: 18)) { [weak self] _ in self?.startFile() })
    }
    if !model.skills.isEmpty || model.findsSkills {
      rows.append(
        UIAction(
          title: String(localized: "session.nativeChatAttachActions.skills", defaultValue: "Skills"), image: Lucide.sparkles.image(size: 18)
        ) { [weak self] _ in self?.startSkill() })
    }
    rows.append(
      UIAction(
        title: String(localized: "session.nativeChatAttachActions.commands", defaultValue: "Commands"),
        image: Lucide.squareChevronRight.image(size: 18)) { [weak self] _ in self?.composer.start("/") })
    var modes: [UIMenuElement] = []
    if model.options?.planModeSupported == true {
      let planning = model.options?.interactionMode == "plan"
      modes.append(
        UIAction(
          title: String(localized: "session.nativeChatAttachActions.plan", defaultValue: "Plan first"),
          image: Lucide.pencilRuler.image(size: 18), state: planning ? .on : .off
        ) { [weak self] _ in self?.change("interactionMode", planning ? "default" : "plan") })
    }
    if model.takesGoals {
      let isOn = composerParts.isSettingGoal
      modes.append(
        UIAction(
          title: String(localized: "session.nativeChatAttachActions.goal", defaultValue: "Set a goal"), image: Lucide.goal.image(size: 18),
          state: isOn ? .on : .off
        ) { [weak self] _ in self?.setGoalMode(!isOn) })
    }
    if !modes.isEmpty { rows.append(UIMenu(options: .displayInline, children: modes)) }
    return rows
  }

  func setGoalMode(_ on: Bool) {
    composerParts.isSettingGoal = on
    updateBars()
    traysChanged()
    if on { composer.focus() }
  }

  func change(_ key: String, _ value: String) {
    Haptics.select()
    Task { if let refusal = await model.setOption(key, value) { say(refusal) } }
  }

  // MARK: Commands Orca runs

  var hostOffers: ChatHostCommand.Offers {
    var offers = model.offers
    offers.forks = onFork != nil && model.options?.forkSupport != "unsupported"
    return offers
  }

  /// Runs what was typed when it is Orca's to run, or takes it as the goal. False leaves it for the agent.
  func runCommand(_ typed: String, _ attachments: [OutgoingAttachment]) -> Bool {
    let giveBack = { (reason: String?) in
      self.composer.restore(text: typed, attachments: attachments)
      self.saveDraft()
      if let reason { self.say(reason) }
    }
    let offers = hostOffers
    let latest = projection.finalAnswers.compactMap { projection.items[$0] }.max { $0.observedAt < $1.observedAt }?.id
    let command = ChatHostCommand(typed, offers: offers)
    if composerParts.isSettingGoal, command != .mcp {
      let objective = ChatHostCommand.objective(typed)
      guard attachments.isEmpty else {
        giveBack(String(localized: "chat.goal.attachmentsUnsupported", defaultValue: "Remove attachments before setting a goal."))
        return true
      }
      guard !objective.isEmpty else { return true }
      Task {
        if let refusal = await model.changeGoal(.set(ChatQuote.wrap(quoteBar.quoted, around: objective))) {
          giveBack(words(for: refusal))
        } else {
          setQuote(nil)
          setGoalMode(false)
        }
      }
      return true
    }
    guard let command else { return false }
    guard attachments.isEmpty else {
      giveBack(
        String(
          localized: "session.structuredComposerCommand.removeAttachments",
          defaultValue: "Remove attachments before using a chat-session command."))
      return true
    }
    switch command {
    case .goalMode: setGoalMode(true)
    case .picker: composer.modelChip.performPrimaryAction()
    case .usage: openAccountUsage()
    case .mcp: openMCP()
    case .desktopOnly: giveBack(String(localized: "session.orcaCommands.desktopOnly", defaultValue: "Available in the desktop app"))
    case .takesNoText(let name):
      giveBack(
        name == "fork"
          ? String(
            localized: "components.native-chat.fork.commandTakesNoText",
            defaultValue: "Send /fork on its own, then write in the new chat.")
          : String(
            format: String(localized: "orcaios.chat.commandTakesNoText", defaultValue: "/%1$@ takes no text after it."), name))
    case .fork:
      if model.isWorking {
        giveBack(
          String(
            format: String(
              localized: "components.native-chat.fork.commandWorking",
              defaultValue: "Can’t fork while %1$@ is replying. Run /fork again when it finishes."),
            model.agent.map(Self.agentName) ?? ChatDockView.unnamedAgent))
      } else if let latest, model.forkOffer(latest) == true {
        onFork?(latest)
      } else {
        giveBack(String(localized: "components.native-chat.fork.commandNothing", defaultValue: "There’s no response to fork yet."))
      }
    case .clear, .compact, .goal, .option, .plan:
      Task { if let refusal = await run(command) { giveBack(words(for: refusal)) } }
    }
    return true
  }

  private func run(_ command: ChatHostCommand) async -> ChatWriteRefusal? {
    switch command {
    case .clear: await model.runConversationCommand("clear", instructions: nil)
    case .compact(let instructions):
      if model.options?.conversationCommands?.contains("compact") == false {
        await model.submit(text: "/compact", attachments: [])
      } else {
        await model.runConversationCommand("compact", instructions: instructions)
      }
    case .goal(let change): await model.changeGoal(change)
    case .option(let key, let value): await model.setOption(key, model.modelOrEffort(key, named: value))
    case .plan(let on): await model.setOption("interactionMode", on ? "plan" : "default")
    default: nil
    }
  }
}
