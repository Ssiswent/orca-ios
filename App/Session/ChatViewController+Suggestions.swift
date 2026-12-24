import OrcaCore
import UIKit

/// The list over the composer: Orca's and the agent's commands, skills, and the workspace's files, each under its heading.
extension ChatViewController {
  /// What the token being typed could become.
  func suggest(_ token: ComposerToken?) {
    suggestionTask?.cancel()
    guard let token else {
      composerParts.picksSkill = false
      mentions.close()
      suggestions.show([])
      return
    }
    suggestions.host = model.host
    suggestions.onPick = { [weak self] row in self?.pick(row, for: token) }
    suggestions.onButton = { [weak self] row in
      guard let self, case .bot(let id)? = row.mention else { return self?.pick(row, for: token) ?? () }
      var chats = row
      chats.mention = .chats(of: id)
      self.pick(chats, for: token)
    }
    switch token {
    case .command(let query, _):
      let skills = skillGroup(model.skillSigil == "/" ? query : nil, descriptions: true)
      let commands = ChatSuggestionPanel.Group(
        title: String(localized: "components.native-chat.composer.commands", defaultValue: "Commands"), rows: commandRows(query))
      suggestions.show(groups: composerParts.picksSkill ? [skills] : [commands, skills])
      readSkills(for: token)
    case .skill(let query, _):
      guard model.skillSigil == "$" else {
        suggestions.show([])
        return
      }
      suggestions.show(groups: [skillGroup(query, descriptions: false)])
      readSkills(for: token)
    case .file(let query, let range):
      showMentions(token)
      guard let searchFiles, let query = mentions.fileQuery(query, start: range.location) else { return }
      suggestionTask = Task { [weak self] in
        // Waits for a pause in typing before asking the desktop.
        try? await Task.sleep(for: .milliseconds(query.isEmpty ? 0 : 150))
        guard !Task.isCancelled else { return }
        let paths = await searchFiles(query)
        guard !Task.isCancelled, let self else { return }
        mentions.files = paths.prefix(30).map { path in
          let name = (path as NSString).lastPathComponent
          let folder = (path as NSString).deletingLastPathComponent
          return .init(icon: .fileText, title: name, detail: folder.isEmpty ? nil : folder, insert: "@" + path)
        }
        showMentions(token)
      }
    }
  }

  private func showMentions(_ token: ComposerToken) {
    guard case .file(let query, let range) = token else { return }
    suggestions.show(groups: mentions.groups(query, start: range.location) { [weak self] in self?.redrawMentions(token) })
  }

  /// Something the list waited on was read, while the same words are still being typed.
  private func redrawMentions(_ token: ComposerToken) {
    if composer.token == token { showMentions(token) }
  }

  /// The + menu's Workspace file: the list with no bots in it.
  func startFile() {
    mentions.picksFile = true
    composer.start("@")
  }

  /// The + menu's Skills: the list with nothing else in it.
  func startSkill() {
    composerParts.picksSkill = true
    composer.start(model.skillSigil)
  }

  private func pick(_ row: ChatSuggestionPanel.Row, for token: ComposerToken) {
    if let pick = row.mention, case .file(let query, let range) = token {
      if let mention = mentions.pick(pick, query: query, start: range.location, changed: { [weak self] in self?.redrawMentions(token) }) {
        composer.complete(token, with: "", mention: mention)
      }
      return
    }
    if let skill = row.skill, !composer.skills.contains(skill) {
      guard composer.skills.count < PickedSkill.maxPerMessage else {
        say(
          String(
            format: String(
              localized: "chat.sendError.skillFileLimit",
              defaultValue: "Message not sent. Keep at most %1$@ selected skill files and try again."), "\(PickedSkill.maxPerMessage)"))
        return
      }
      // Two skills can share a name: the last one picked is the one its word means.
      composer.skills.removeAll { $0.name == skill.name }
      composer.skills.append(skill)
    }
    composer.complete(token, with: row.insert)
  }

  /// The folders are read once a list asks for them, and the list fills in when they answer.
  private func readSkills(for token: ComposerToken) {
    guard model.findsSkills, let worktreeId, worktreeId != "global-floating-terminal", !worktreeId.hasPrefix("shared:") else { return }
    let before = model.skills
    suggestionTask = Task { [weak self] in
      await self?.model.loadSkills(worktreeId: worktreeId)
      guard !Task.isCancelled, let self, self.model.skills != before else { return }
      self.suggest(token)
    }
  }

  private func skillGroup(_ query: String?, descriptions: Bool) -> ChatSuggestionPanel.Group {
    let found = query.map { ChatSkill.matching($0, in: model.skills, descriptions: descriptions) } ?? []
    let names = Dictionary(grouping: found, by: \.name)
    let rows = found.prefix(30).map { skill in
      ChatSuggestionPanel.Row(
        icon: .sparkles, title: (skill.displayName ?? skill.token) + (skill.argumentHint.map { " " + $0 } ?? ""),
        // Two of the same name are told apart by where they are.
        detail: skill.unavailableReason.map(HostText.localized) ?? ((names[skill.name]?.count ?? 0) > 1 ? skill.path : nil) ?? skill.description,
        insert: skill.token,
        skill: model.sendsSkillFiles ? skill.path.map { PickedSkill(name: skill.name, path: $0) } : nil,
        isEnabled: skill.unavailableReason == nil)
    }
    return .init(title: String(localized: "components.native-chat.composer.skills", defaultValue: "Skills"), rows: rows)
  }

  private func commandRows(_ query: String) -> [ChatSuggestionPanel.Row] {
    let own =
      model.isTerminalChat
      ? TerminalAgentCommand.all(for: model.agent).map { ChatCommand(name: $0.name, description: $0.description, argumentHint: nil) }
      : orcaCommands
    // A name Orca runs is Orca's; a skill has its own group.
    let agents = model.commands.filter { command in command.kind != "skill" && !own.contains { $0.name == command.name } }
    return ChatCommand.matching(query, in: own + agents).prefix(30).map { command in
      ChatSuggestionPanel.Row(
        icon: .squareChevronRight, title: "/" + command.name + (command.argumentHint.map { " " + $0 } ?? ""),
        detail: (command.unavailableReason ?? command.description).map(HostText.localized), insert: "/" + command.name, isEnabled: command.unavailableReason == nil)
    }
  }

  /// What Orca and the chat's host run themselves, each only where it works here.
  private var orcaCommands: [ChatCommand] {
    let offers = hostOffers
    var commands: [ChatCommand] = []
    func add(_ name: String, _ description: String, hint: String? = nil) {
      commands.append(ChatCommand(name: name, description: description, argumentHint: hint))
    }
    let conversation = offers.conversation ?? ChatCommand.conversationCommands
    if conversation.contains("clear") {
      add("clear", String(localized: "components.native-chat.composer.clearDescription", defaultValue: "Clear conversation context"))
    }
    if canCompact {
      add(
        "compact",
        String(localized: "components.native-chat.slashCommandDescriptions.compactContext", defaultValue: "Compact conversation context"))
    }
    if model.options?.models.isEmpty == false {
      add("model", String(localized: "components.native-chat.slashCommandDescriptions.model", defaultValue: "Choose the model"))
    }
    if offers.plans {
      add("plan", String(localized: "components.native-chat.slashCommandDescriptions.planSwitch", defaultValue: "Switch to Plan mode"))
    }
    if offers.setsGoals { add("goal", String(localized: "session.nativeChatAttachActions.goal", defaultValue: "Set a goal")) }
    if offers.showsMCP {
      add("mcp", String(localized: "components.native-chat.slashCommandDescriptions.mcpManage", defaultValue: "Manage MCP servers"))
    }
    if offers.showsUsage {
      add("usage", String(localized: "components.native-chat.usage.description", defaultValue: "Show account and usage for this chat"))
    }
    if offers.forks {
      add("fork", String(localized: "components.native-chat.fork.commandDescription", defaultValue: "Fork this chat from its latest response"))
    }
    if onSideQuestion != nil {
      for name in ChatCommand.sideChatCommands {
        add(
          name, String(localized: "components.native-chat.sideChat.description", defaultValue: "Ask a side question in a fork beside this chat"),
          hint: String(localized: "components.native-chat.sideChat.argumentHint", defaultValue: "<question>"))
      }
    }
    return commands
  }
}
