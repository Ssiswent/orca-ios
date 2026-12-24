import OrcaCore
import UIKit

/// The list over an item's comment box (MobileBotItemCommentBox.tsx): `@` lists the bots and the bot folder's files, and
/// `/` its skills. Commands act on a chat, which a comment isn't.
@MainActor
final class BotItemSuggestions {
  let panel = ChatSuggestionPanel()
  private unowned let composer: ChatComposerView
  private let session: HostSession
  private let bot: () -> Bot?
  private lazy var mentions = ChatMentionMenu(
    .init(
      host: { [session] in session }, api: { [session] in session.api }, capabilities: { [session] in session.status?.capabilities ?? [] },
      botId: { [weak self] in self?.bot()?.id }, sessionId: { nil }))
  private var skills: [ChatSkill] = []
  private var skillsAt: Date?
  private var task: Task<Void, Never>?

  init(composer: ChatComposerView, session: HostSession, bot: @escaping () -> Bot?) {
    self.composer = composer
    self.session = session
    self.bot = bot
  }

  func wire() {
    composer.keepsMentionOpen = { [weak self] query, start in self?.mentions.keepsOpen(query, start) ?? false }
    composer.onToken = { [weak self] in self?.suggest($0) }
  }

  private var sigil: String { ChatSkill.sigil(for: bot()?.agent) }
  private var takesSkills: Bool { session.status?.supports(HostCapability.botItemSkills) == true }

  private func suggest(_ token: ComposerToken?) {
    task?.cancel()
    guard let token else {
      mentions.close()
      return panel.show([])
    }
    panel.host = session
    panel.onPick = { [weak self] in self?.pick($0, for: token) }
    panel.onButton = { [weak self] row in
      guard case .bot(let id)? = row.mention else { return self?.pick(row, for: token) ?? () }
      var chats = row
      chats.mention = .chats(of: id)
      self?.pick(chats, for: token)
    }
    switch token {
    case .command(let query, _) where sigil == "/" && takesSkills, .skill(let query, _) where sigil == "$" && takesSkills:
      showSkills(query)
      readSkills(for: token)
    case .command, .skill: panel.show([])
    case .file(let query, let range):
      showMentions(token)
      guard let query = mentions.fileQuery(query, start: range.location), let home = bot()?.homeWorktreeId else { return }
      let api = session.api
      task = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(query.isEmpty ? 0 : 150))
        guard !Task.isCancelled else { return }
        let paths = (try? await api.searchPaths(worktreeId: home, query: query)) ?? []
        guard !Task.isCancelled, let self else { return }
        mentions.files = ChatSuggestionPanel.fileRows(paths)
        showMentions(token)
      }
    }
  }

  private func showMentions(_ token: ComposerToken) {
    guard case .file(let query, let range) = token else { return }
    panel.show(
      groups: mentions.groups(query, start: range.location) { [weak self] in
        guard let self, composer.token == token else { return }
        showMentions(token)
      })
  }

  private func showSkills(_ query: String) {
    let rows = ChatSkill.matching(query, in: skills, descriptions: sigil == "/").prefix(30).map { skill in
      ChatSuggestionPanel.Row(
        icon: .sparkles, title: skill.token, detail: skill.description, insert: skill.token,
        skill: skill.path.map { PickedSkill(name: String(skill.token.dropFirst()), path: $0) })
    }
    panel.show(groups: [.init(title: String(localized: "components.native-chat.composer.skills", defaultValue: "Skills"), rows: Array(rows))])
  }

  private func readSkills(for token: ComposerToken) {
    guard (skillsAt?.timeIntervalSinceNow ?? -.infinity) < -60, let bot = bot() else { return }
    skillsAt = .now
    let session = session
    Task { [weak self] in
      let found = await session.api.folderSkills(
        worktreeId: bot.homeWorktreeId, agent: bot.agent, capabilities: session.status?.capabilities ?? [])
      guard let self, found != skills, !found.isEmpty else { return }
      skills = found
      if let token = composer.token { suggest(token) }
    }
  }

  private func pick(_ row: ChatSuggestionPanel.Row, for token: ComposerToken) {
    if let pick = row.mention, case .file(let query, let range) = token {
      let mention = mentions.pick(pick, query: query, start: range.location) { [weak self] in
        guard let self, composer.token == token else { return }
        showMentions(token)
      }
      if let mention { composer.complete(token, with: "", mention: mention) }
      return
    }
    if let skill = row.skill {
      guard composer.skills.contains(where: { $0.name == skill.name }) || composer.skills.count < PickedSkill.maxPerMessage else {
        let limit = "\(PickedSkill.maxPerMessage)"
        return Toast.shared.show(
          String(
            format: String(
              localized: "bots.items.skillLimit",
              defaultValue: "Message not sent. Keep at most %1$@ selected skill files and try again."), limit), kind: .error)
      }
      composer.skills.removeAll { $0.name == skill.name }
      composer.skills.append(skill)
    }
    composer.complete(token, with: row.insert)
  }
}

extension ChatSuggestionPanel {
  static func fileRows(_ paths: [String]) -> [Row] {
    paths.prefix(30).map { path in
      let name = (path as NSString).lastPathComponent
      let folder = (path as NSString).deletingLastPathComponent
      return Row(icon: .fileText, title: name, detail: folder.isEmpty ? nil : folder, insert: "@" + path)
    }
  }
}
