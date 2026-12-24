import OrcaCore
import UIKit

/// What picking a row of the `@` list's bots does.
enum BotMentionPick: Equatable {
  /// Names the bot, or its own row opens its chats.
  case bot(String)
  case chats(of: String)
  case back
  case chat(botId: String, chat: BotMentionChat)
  case retry(String)
}

/// The bots half of the `@` list (use-mobile-native-chat-mention-bot-menu.ts): the bots above the files, or one bot's
/// chats in place of both.
@MainActor
final class ChatMentionMenu {
  enum Chats: Equatable { case loading, failed, ready([BotMentionChat]) }

  /// The box the list is over: a chat's, or a comment's on a bot's item.
  struct Place {
    var host: () -> HostSession?
    var api: () -> HostAPI?
    var capabilities: () -> Set<String>
    /// The bot whose chat or item it is.
    var botId: () -> String?
    /// The bot's chat it writes in.
    var sessionId: () -> String?
  }

  private let place: Place
  private var purposes: [String: String] = [:]
  private var readPurposes = false
  private var chats: [String: Chats] = [:]
  /// The bot whose chats show, under the `@` it was opened from, past what had been typed.
  private var open: (botId: String, start: Int, query: String)?
  /// The list was opened for files alone, from the + menu.
  var picksFile = false
  /// Files already found, kept while the next search runs.
  var files: [ChatSuggestionPanel.Row] = []

  /// The bots of other computers and servers, by the key their rows carry.
  private var remote: [String: (bot: Bot, place: MentionHosts.Place)] = [:]
  private var remoteOrder: [String] = []

  init(_ place: Place) { self.place = place }

  private var host: HostSession? { place.host() }
  private var botId: String? { place.botId() }
  private var lists: Bool { host != nil && place.capabilities().contains(HostCapability.botsOnPhone) }
  private var picksChats: Bool { place.capabilities().contains(HostCapability.botChatMentions) }

  /// The chat's own bot leads, for its other chats, where chats can be picked.
  private var bots: [Bot] {
    guard lists, !picksFile, let all = host?.bots.bots else { return [] }
    let own = all.filter { $0.id == botId }
    return (picksChats ? own : []) + all.filter { $0.id != botId }
  }

  private var ranking: MentionRanking {
    MentionRanking(
      bots.map { .init(key: $0.id, name: $0.name, detail: $0.id == botId ? nil : purposes[$0.id], isAvailable: !$0.paused) }
        + remoteOrder.compactMap { key in
          remote[key].map { .init(key: key, name: $0.bot.name, detail: $0.place.purposes[$0.bot.id], isAvailable: !$0.bot.paused) }
        })
  }

  private func readRemote(_ changed: @escaping () -> Void) {
    remote = [:]
    remoteOrder = []
    guard lists, !picksFile, let host else { return }
    for place in MentionHosts.shared.places(for: host, changed: changed) {
      for bot in place.bots {
        let key = "\(place.session.host.id)|\(bot.id)"
        remote[key] = (bot, place)
        remoteOrder.append(key)
      }
    }
  }

  func keepsOpen(_ query: String, _ start: Int) -> Bool {
    if let open, open.start == start { return query.hasPrefix(open.query) }
    return ranking.keepsOpen(query)
  }

  func close() {
    open = nil
    picksFile = false
    files = []
  }

  /// What the files are searched by: nothing while a bot's chats show, or for words that name a bot.
  func fileQuery(_ query: String, start: Int) -> String? {
    openBot(query, start) != nil || query.contains(where: \.isWhitespace) ? nil : query
  }

  private func openBot(_ query: String, _ start: Int) -> Bot? {
    guard let open, open.start == start, query.hasPrefix(open.query), !MentionRanking.isPath(query) else { return nil }
    return bots.first { $0.id == open.botId }
  }

  /// `changed` draws the list again once something it waits on is read.
  func groups(_ query: String, start: Int, changed: @escaping () -> Void) -> [ChatSuggestionPanel.Group] {
    readPurposesOnce(changed)
    readRemote(changed)
    if let bot = openBot(query, start) {
      return [.init(rows: [back(bot)] + chatRows(bot, String(query.dropFirst(open?.query.count ?? 0))))]
    }
    open = nil
    let bots = bots
    let found = ranking.matches(query, recent: RecentMentions.keys(host: host.map { "\($0.host.id)" }))
    let rows = found.keys.compactMap { key in bots.first { $0.id == key }.map(row) ?? remote[key].map { row($0.bot, key: key, on: $0.place) } }
    let shownFiles = fileQuery(query, start: start) == nil ? [] : files
    return [
      .init(title: String(localized: "components.native-chat.composer.recent", defaultValue: "Recent"), rows: Array(rows.prefix(found.recentCount))),
      .init(title: String(localized: "components.native-chat.composer.bots", defaultValue: "Bots"), rows: Array(rows.dropFirst(found.recentCount))),
      .init(title: String(localized: "components.native-chat.composer.files", defaultValue: "Files"), rows: shownFiles),
    ]
  }

  /// What a row writes; nil when it only changes the list.
  func pick(_ pick: BotMentionPick, query: String, start: Int, changed: @escaping () -> Void) -> BotMention? {
    switch pick {
    case .bot(let key) where remote[key] != nil:
      guard let (bot, place) = remote[key], !bot.paused else { return nil }
      RecentMentions.add(key, host: host.map { "\($0.host.id)" })
      switch place.scope {
      case .server(let id): return BotMention(name: bot.name, id: bot.id, server: id)
      case .client(let id): return BotMention(name: bot.name, id: bot.id, client: id)
      }
    case .bot(let id):
      guard let bot = bots.first(where: { $0.id == id }), !bot.paused else { return nil }
      // The chat's own bot alone is this chat.
      guard id != botId else {
        openChats(id, query, start, changed)
        return nil
      }
      RecentMentions.add(id, host: host.map { "\($0.host.id)" })
      return BotMention(name: bot.name, id: id)
    case .chats(let id): openChats(id, query, start, changed)
    case .back:
      open = nil
      changed()
    case .chat(let botId, let picked):
      guard let bot = bots.first(where: { $0.id == botId }), !bot.paused else { return nil }
      // Another bot's Home Chat is the bot alone.
      return BotMention(name: bot.name, id: botId, chatId: picked.isHome && botId != botId ? nil : picked.id)
    case .retry(let id): readChats(id, changed)
    }
    return nil
  }

  private func openChats(_ id: String, _ query: String, _ start: Int, _ changed: @escaping () -> Void) {
    open = (id, start, query)
    readChats(id, changed)
  }

  /// Rows already read stay while they are read again.
  private func readChats(_ id: String, _ changed: @escaping () -> Void) {
    if case .ready? = chats[id] {} else { chats[id] = .loading }
    changed()
    guard let api = place.api() else { return }
    let from = place.sessionId()
    Task {
      do { chats[id] = .ready(try await api.botMentionChats(botId: id, from: from)) } catch { chats[id] = .failed }
      changed()
    }
  }

  private func readPurposesOnce(_ changed: @escaping () -> Void) {
    guard !readPurposes, !bots.isEmpty, let api = place.api() else { return }
    readPurposes = true
    Task {
      purposes = await api.botPurposes()
      if purposes.isEmpty { readPurposes = false } else { changed() }
    }
  }

  // MARK: Rows

  private func row(_ bot: Bot) -> ChatSuggestionPanel.Row {
    let note =
      if bot.paused { String(localized: "bots.chat.mentionPaused", defaultValue: "Paused") } else if bot.id == botId {
        String(localized: "bots.chat.mentionOwnChats", defaultValue: "Your other chats")
      } else { nil as String? }
    return .init(
      icon: .bot, bot: bot, title: bot.name, detail: note, insert: "", mention: .bot(bot.id),
      trailing: picksChats && !bot.paused
        ? .button(String(localized: "components.native-chat.composer.botChats", defaultValue: "Chats"), .chevronRight) : nil,
      isEnabled: !bot.paused)
  }

  /// One away can still be named: the message reaches it when it is back.
  private func row(_ bot: Bot, key: String, on place: MentionHosts.Place) -> ChatSuggestionPanel.Row {
    let note =
      if bot.paused { String(localized: "bots.chat.mentionPaused", defaultValue: "Paused") } else if place.isAway {
        String(localized: "bots.list.offline", defaultValue: "Offline")
      } else { nil as String? }
    return .init(
      icon: .bot, bot: bot, title: bot.name, detail: note, insert: "", mention: .bot(key), place: place.name, home: place.session.host.id,
      isDimmed: place.isAway, isEnabled: !bot.paused)
  }

  private func back(_ bot: Bot) -> ChatSuggestionPanel.Row {
    .init(icon: .chevronLeft, title: bot.name, insert: "", mention: .back)
  }

  private func chatRows(_ bot: Bot, _ filter: String) -> [ChatSuggestionPanel.Row] {
    func note(_ words: String, retries: Bool = false) -> [ChatSuggestionPanel.Row] {
      [
        .init(
          icon: .messageSquare, title: words, insert: "", mention: retries ? .retry(bot.id) : nil,
          trailing: retries
            ? .button(String(localized: "components.native-chat.composer.retryChats", defaultValue: "Retry"), .rotateCcw) : nil,
          isEnabled: retries)
      ]
    }
    switch chats[bot.id] {
    case .loading?, nil:
      return note(String(localized: "components.native-chat.composer.loadingBotChats", defaultValue: "Loading \(bot.name)'s chats…"))
    case .failed?: return note(String(localized: "bots.chat.mentionChatsLoadFailed", defaultValue: "Couldn't load chats"), retries: true)
    case .ready(let all)?:
      if all.isEmpty { return note(String(localized: "components.native-chat.composer.noOtherChats", defaultValue: "No other chats")) }
      func title(_ chat: BotMentionChat) -> String {
        chat.isHome
          ? String(localized: "bots.chats.home", defaultValue: "Home Chat")
          : chat.title ?? String(localized: "bots.chats.untitled", defaultValue: "New chat")
      }
      let found = BotMentionChat.matching(filter, in: all, text: title)
      if found.isEmpty { return note(String(localized: "components.native-chat.composer.noMatchingChats", defaultValue: "No matching chats")) }
      return found.prefix(10).map { chat in
        .init(
          icon: chat.isHome ? .house : .messageSquare, title: title(chat), detail: chat.line, insert: "",
          mention: .chat(botId: bot.id, chat: chat), trailing: RelativeTime.short(chat.lastActivityAt).map { .words($0) })
      }
    }
  }
}

/// The last few bots picked from `@` on this phone, newest first.
enum RecentMentions {
  private static let key = "orca.recentMentions"
  private static let limit = 5

  private static func prefix(_ host: String?) -> String { (host ?? "") + "|" }

  static func keys(host: String?) -> [String] {
    (UserDefaults.standard.stringArray(forKey: key) ?? []).filter { $0.hasPrefix(prefix(host)) }.map { String($0.dropFirst(prefix(host).count)) }
  }

  static func add(_ id: String, host: String?) {
    let entry = prefix(host) + id
    let rest = (UserDefaults.standard.stringArray(forKey: key) ?? []).filter { $0 != entry }
    UserDefaults.standard.set(Array(([entry] + rest).prefix(limit)), forKey: key)
  }
}
