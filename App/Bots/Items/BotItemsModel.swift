import Observation
import OrcaCore
import UIKit

/// One bot's items and what Orca itself asks for it, read again whenever its desktop says they moved
/// (items/use-phone-bot-items.ts).
@MainActor
@Observable
final class BotItemsModel {
  enum Group: String, CaseIterable {
    case needsYou = "needs_you", working, waiting, planned, snoozed, stale, closed

    var title: String {
      switch self {
      case .needsYou: BotItemStatusText.name(.needsYou)
      case .working: BotItemStatusText.name(.working)
      case .waiting: BotItemStatusText.name(.waiting)
      case .planned: BotItemStatusText.name(.planned)
      case .snoozed: String(localized: "bots.items.group.snoozed", defaultValue: "Snoozed")
      case .stale: String(localized: "bots.items.group.stale", defaultValue: "Stale")
      case .closed: String(localized: "bots.items.group.closed", defaultValue: "Closed")
      }
    }

    var foldedByDefault: Bool { self == .planned || self == .snoozed || self == .stale || self == .closed }
  }

  @ObservationIgnored let route: BotRoute
  /// Only what these chats took on; nil for everything.
  @ObservationIgnored let chatIds: [String]?
  @ObservationIgnored var marksSeen = true
  private(set) var listing: BotItemsListing?
  private(set) var closedCursor: String?
  /// The last read failed; what it read before stays up.
  private(set) var error: String?
  /// Its chats, for the ones waiting on an approval or an answer.
  private(set) var tree: BotChatTree?
  /// What its chats and workers wait on, for the answers their rows take.
  let prompts: BotAskPrompts
  /// Paired servers' agents waiting to message it; their cards are in its Home Chat.
  private var pairedAsks: [PairedServerAsk] = []
  private var closedPages: [BotItem] = []
  /// The seen mark as the page opened: rows changed since keep their dot while it stays open.
  private var seenEventId: String?
  @ObservationIgnored private var updates: Task<Void, Never>?
  @ObservationIgnored private var reading = false
  @ObservationIgnored private var queued = false

  /// The last read of each bot, so opening its items again shows them at once.
  private static var lastRead: [String: BotItemsListing] = [:]

  init(route: BotRoute, chatIds: [String]? = nil) {
    self.route = route
    self.chatIds = chatIds
    prompts = BotAskPrompts(session: route.session)
    listing = Self.lastRead[key]
    closedCursor = listing?.nextClosedCursor
    guard listing == nil, let kept = session.api.kept(page) else { return }
    Task {
      let chats = try? await kept.botChatTree(botId: route.botId)
      if listing == nil, let saved = try? await kept.botItems(botId: route.botId, chatIds: chatIds) { listing = saved }
      if tree == nil { tree = chats }
    }
  }

  /// The name its answers are kept under on the phone.
  private var page: String { (["bot-items", route.botId] + (chatIds ?? [])).joined(separator: "-") }

  private var session: HostSession { route.session }
  private var key: String { ([session.host.id.uuidString, route.botId] + (chatIds ?? [])).joined(separator: "|") }

  func start() {
    guard updates == nil else { return }
    read()
    let stream = session.botUpdates(botId: route.botId, kinds: BotChangeScope.all)
    updates = Task { [weak self] in
      for await _ in stream { self?.read() }
    }
  }

  func stop() {
    updates?.cancel()
    updates = nil
    prompts.stop()
  }

  /// One read at a time; a change during a read queues exactly one more.
  func read() {
    queued = true
    guard !reading else { return }
    reading = true
    let api = session.api.keeping(page)
    let botId = route.botId
    Task {
      while queued {
        queued = false
        async let chats = try? api.botChatTree(botId: botId)
        async let paired = session.status?.supports(HostCapability.agentAsks) == true ? api.pairedServerAsks() : []
        do {
          let next = try await api.botItems(botId: botId, chatIds: chatIds)
          if seenEventId == nil { seenEventId = next.seenEventId }
          // Closed pages already read stay; the first page's own rows win over them.
          if closedPages.isEmpty { closedCursor = next.nextClosedCursor }
          if listing != next { listing = next }
          Self.lastRead[key] = next
          error = nil
          // A room's list shows only some of them, so it marks none seen.
          if marksSeen { await api.markBotItemsOpened(botId: botId) }
        } catch {
          self.error = TasksViewController.message(error)
        }
        if let chats = await chats, chats != tree { tree = chats }
        if let paired = await paired, paired != pairedAsks { pairedAsks = paired }
      }
      reading = false
    }
  }

  /// Reads the next page of closed items; false when it couldn't.
  func readMoreClosed() async -> Bool {
    guard let cursor = closedCursor else { return true }
    do {
      let page = try await session.api.botItems(botId: route.botId, chatIds: chatIds, closedCursor: cursor)
      closedPages += page.items.filter { !$0.status.isOpen }
      closedCursor = page.nextClosedCursor
      return true
    } catch {
      return false
    }
  }

  var staleDays: Double? { route.bot?.itemsStale.days }

  func unseen(_ item: BotItem) -> Bool {
    BotItem.eventNumber(item.othersLastEventId) > BotItem.eventNumber(seenEventId ?? listing?.seenEventId ?? "")
  }

  var all: [BotItem] {
    let first = listing?.items ?? []
    let known = Set(first.map(\.uid))
    let read = first + closedPages.filter { !known.contains($0.uid) }
    guard let chatIds else { return read }
    let chats = Set(chatIds)
    return read.filter { $0.isIn(chats: chats) }
  }

  func item(_ uid: String) -> BotItem? { all.first { $0.uid == uid } }

  /// The items by group, each in the order its section lists them; an item answered here is left out.
  func groups(now: Double) -> [Group: [BotItem]] { Self.groups([self], now: now) }

  /// Several bots' items in one set of groups, each by its own bot's stale days and seen mark.
  static func groups(_ models: [BotItemsModel], now: Double) -> [Group: [BotItem]] {
    var groups: [Group: [BotItem]] = [:]
    var fresh = Set<String>()
    for model in models {
      let staleDays = model.staleDays
      for item in model.all {
        let group: Group =
          !item.status.isOpen
          ? .closed
          : item.isSnoozed(now: now)
            ? .snoozed : item.isStale(days: staleDays, now: now) ? .stale : Group(rawValue: item.status.rawValue) ?? .planned
        if group == .needsYou, BotNeedsYouAnswers.shared.hides(BotNeedsYouAnswers.key(item)) { continue }
        groups[group, default: []].append(item)
        if model.unseen(item) { fresh.insert(item.uid) }
      }
    }
    for (group, rows) in groups {
      groups[group] = rows.sorted { a, b in
        if group == .snoozed { return (a.snoozedUntil ?? 0, -a.number) < (b.snoozedUntil ?? 0, -b.number) }
        let left = (fresh.contains(a.uid) ? 1 : 0, a.activityAt(now: now), a.number)
        return left > (fresh.contains(b.uid) ? 1 : 0, b.activityAt(now: now), b.number)
      }
    }
    return groups
  }

  var closedTotal: Int { (listing?.counts[.done] ?? 0) + (listing?.counts[.canceled] ?? 0) }

  /// Orca's own asks: chats and workers waiting on the owner and agents that want to message the bot, approvals first.
  var asks: [BotAsk] {
    let asks = waiting.compactMap { ask -> BotAsk? in
      var ask = ask
      ask.prompt = prompts.prompt(for: ask)
      if let prompt = ask.prompt, BotNeedsYouAnswers.shared.holds(request: prompt.id) { ask.prompt = nil }
      // Answered here: gone until its next request.
      return ask.prompt == nil && BotNeedsYouAnswers.shared.hides(ask.key) ? nil : ask
    }
    return asks.filter(\.approval) + asks.filter { !$0.approval }
  }

  /// A teammate's waiting chat or worker: listed, but not counted as needing this person.
  func isOthers(_ ask: BotAsk) -> Bool {
    let reads = session.botReads
    switch ask.target {
    case .chat(let chat): return reads.othersChats[route.botId]?.contains(chat.id) == true
    case .worker(let worker): return worker.dispatchId.map { reads.othersDispatches[route.botId]?.contains($0) == true } ?? false
    case nil: return false
    }
  }

  /// Reads what the asks wait on, while they are on screen.
  func followPrompts() { prompts.follow(updates == nil ? [] : waiting) }

  private var waiting: [BotAsk] {
    var byDispatch: [String: BotItem] = [:]
    for item in all { for link in item.links where link.kind == "dispatch" { byDispatch[link.latest ?? link.ref] = item } }
    let workers = Dictionary((route.activity?.workers ?? []).map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    var asks: [BotAsk] = []
    let chats = tree?.chats ?? []
    let ids = Set(chats.map { $0.liveSessionId ?? $0.id })
    let paired = pairedAsks.filter { $0.chatSessionId.map(ids.contains) == true }
    for chat in chats where !chat.closed {
      let sessionId = chat.liveSessionId ?? chat.id
      let status = session.chatStatuses[sessionId]
      // Home counts as waiting while a paired server's card waits there: that card is its row, unless Home's own
      // agent waits too.
      if chat.live == "needs-you", !(chat.isHome && !paired.isEmpty && status?.waitsOnPerson != true) {
        let row = session.worktree(id: route.bot?.homeWorktreeId ?? "")?.agents.first { $0.paneKey == ChatPane.key(sessionId) }
        let said = status?.awaitsApproval.map { $0.input ?? $0.tool } ?? status?.awaitsQuestion
        asks.append(
          BotAsk(
            id: "chat:\(chat.id)", approval: status?.awaitsApproval != nil || row?.state == "blocked",
            title: chat.isHome ? String(localized: "bots.chats.home", defaultValue: "Home Chat") : chat.title,
            line: said ?? row?.compactLine.map(MarkdownPreview.plain), worker: nil, at: chat.lastActiveAt,
            chatId: chat.id, sessionId: sessionId, target: .chat(chat)))
      }
      for worker in chat.running where worker.state == .needsYou {
        let activity = worker.dispatchId.flatMap { workers["worker:\($0)"] }
        let item = worker.dispatchId.flatMap { byDispatch[$0] }
        asks.append(
          BotAsk(
            id: "worker:\(worker.id)", approval: activity?.dot == "permission",
            title: item.map { "#\($0.number) \($0.title)" } ?? worker.title, line: nil,
            worker: item == nil ? nil : worker.title, at: worker.startedAt, chatId: item?.originChatId ?? chat.id, sessionId: sessionId,
            target: worker.worktreeId == nil ? nil : .worker(worker)))
      }
    }
    for ask in paired {
      guard let chat = chats.first(where: { ($0.liveSessionId ?? $0.id) == ask.chatSessionId }) else { continue }
      asks.append(
        BotAsk(
          id: "paired-ask:\(ask.id)", approval: true, title: ask.from, line: nil, worker: nil, at: 0, chatId: chat.id,
          sessionId: chat.liveSessionId ?? chat.id, target: .chat(chat)))
    }
    if let chatIds { asks.removeAll { !chatIds.contains($0.chatId) } }
    return asks
  }

  var accessRequests: [BotAccessRequest] {
    guard let bot = route.bot else { return [] }
    return session.rowFacts(of: bot).access.filter { !BotNeedsYouAnswers.shared.hides("access:\($0.id)") }
  }
}

/// A chat or a worker waiting on the owner.
struct BotAsk: Equatable {
  enum Target: Equatable {
    case chat(BotChat)
    case worker(BotChatWorker)
  }

  var id: String
  var approval: Bool
  var title: String
  /// What it says while it waits, when its status carries it.
  var line: String?
  /// The worker that asks, when the row takes its item's title.
  var worker: String?
  var at: Double
  /// The chat it came from: its worker's item's, else the one it runs under.
  var chatId: String
  /// The chat whose stream carries the request: its own, or the one a worker works for.
  var sessionId: String
  /// What a tap opens; nil when the phone can't reach it.
  var target: Target?
  /// The request itself, once read.
  var prompt: BotAskPrompt?

  /// A later ask of the same chat or worker begins at another time, so it shows again.
  var key: String { "\(id)@\(Int(at))" }

  var text: String {
    var need = prompt?.line ?? line
      ?? (approval
        ? String(localized: "bots.needs.permission", defaultValue: "Permission needed")
        : String(localized: "bots.needs.waiting", defaultValue: "Waiting for you"))
    if target == nil {
      need = String(localized: "bots.needs.whereItRuns", defaultValue: "\(need) · open it where it runs")
    }
    return [worker, need].compactMap { $0 }.joined(separator: " · ")
  }
}
