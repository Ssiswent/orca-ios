import Observation
import OrcaCore
import UIKit

/// The comments this phone sent on one item, until the desktop's own copy shows, and the box's draft
/// (items/use-phone-bot-item-pending-comments.ts). Kept while the app runs, so leaving the page loses neither.
@MainActor
@Observable
final class BotItemOutbox {
  struct Entry: Identifiable, Equatable {
    enum State: Equatable {
      case sending
      case sent(eventId: String)
      /// `maybe`: it may have arrived, and the desktop couldn't tell a second copy apart.
      case failed(maybe: Bool)
    }

    var comment: BotItemComment
    /// The phone's own copies, shown until the desktop's are read.
    var images: [UIImage]
    /// Epoch milliseconds.
    var at: Double
    var state = State.sending
    var id: String { comment.requestId }
  }

  private(set) var entries: [Entry] = []
  @ObservationIgnored var draft: (text: String, attachments: [OutgoingAttachment]) = ("", [])
  @ObservationIgnored var skills: [PickedSkill] = []
  /// The question whose sheet opened by itself already.
  @ObservationIgnored var offeredAsk: String?
  /// Words of a reply whose question was replaced, back for the box.
  var returned: String?
  @ObservationIgnored private var running = false

  private static var kept: [String: BotItemOutbox] = [:]

  static func of(_ session: HostSession, uid: String) -> BotItemOutbox {
    let key = "\(session.host.id)|\(uid)"
    if let outbox = kept[key] { return outbox }
    let outbox = BotItemOutbox()
    kept[key] = outbox
    return outbox
  }

  /// What the page still draws itself.
  func shown(beside events: [BotItemEvent]) -> [Entry] {
    entries.filter { entry in
      if case .sent(let id) = entry.state { !events.contains { $0.id == id } } else { true }
    }
  }

  /// A reply on its way, or on the desktop but not read back yet, answers its question already.
  func answers(_ askId: String?) -> Bool {
    guard let askId else { return false }
    return entries.contains { entry in
      if case .failed = entry.state { return false }
      return entry.comment.questionId == askId
    }
  }

  func drop(readIn events: [BotItemEvent]) {
    let left = shown(beside: events)
    if left.count != entries.count { entries = left }
  }

  func send(_ comment: BotItemComment, images: [UIImage], uid: String, session: HostSession, sent: @escaping () -> Void) {
    entries.append(Entry(comment: comment, images: images, at: Date().timeIntervalSince1970 * 1000))
    run(uid, session, sent)
  }

  func retry(_ id: String, uid: String, session: HostSession, sent: @escaping () -> Void) {
    set(id, .sending)
    run(uid, session, sent)
  }

  func discard(_ id: String) { entries.removeAll { $0.id == id } }

  private func set(_ id: String, _ state: Entry.State) {
    if let index = entries.firstIndex(where: { $0.id == id }) { entries[index].state = state }
  }

  /// One at a time, so they land in the order they were written.
  private func run(_ uid: String, _ session: HostSession, _ sent: @escaping () -> Void) {
    guard !running else { return }
    running = true
    Task {
      while let next = entries.first(where: { $0.state == .sending }) {
        do throws(BotItemWriteFailure) {
          if let event = try await session.api.commentOnBotItem(uid: uid, next.comment, status: session.status) {
            set(next.id, .sent(eventId: event))
          } else {
            discard(next.id)
          }
        } catch {
          fail(next, error, session)
        }
        sent()
      }
      running = false
    }
  }

  private func fail(_ entry: Entry, _ failure: BotItemWriteFailure, _ session: HostSession) {
    if case .refused(let code, _) = failure, code == "item_changed" || code == "question_closed", entry.comment.questionId != nil {
      discard(entry.id)
      returned = entry.comment.text
      Toast.shared.show(
        String(
          localized: "bots.items.ask.replaced", defaultValue: "The agent asked a new question. Read it, then reply."), kind: .error)
      return
    }
    Toast.shared.show(BotItemMoves(session: session) { _ in }.why(failure), kind: .error)
    // A desktop that knows the comment by its request id takes a second send as the first.
    let deduped = session.status?.supports(HostCapability.botItemRequestId) == true
    set(entry.id, .failed(maybe: failure == .unknown && !deduped))
  }
}

/// One item as its page reads it: the newest Activity first, then only what is new (items/use-phone-bot-item-view.ts).
@MainActor
@Observable
final class BotItemPageModel {
  enum Missing: Equatable { case notFound, noAnswer }

  let session: HostSession
  let uid: String
  let outbox: BotItemOutbox
  private(set) var item: BotItem?
  private(set) var events: [BotItemEvent] = []
  private(set) var activity: BotItemActivity?
  private(set) var ask: BotItemOpenAsk?
  private(set) var hasEarlier = false
  private(set) var loaded = false
  /// The last read failed; what it read before stays up.
  private(set) var failure: Missing?
  @ObservationIgnored private var earlierCursor: String?
  @ObservationIgnored private var updates: Task<Void, Never>?
  @ObservationIgnored private var reading = false
  @ObservationIgnored private var queued = false
  @ObservationIgnored private var loadingEarlier = false

  init(session: HostSession, item: BotItem?, uid: String) {
    self.session = session
    self.item = item
    self.uid = uid
    outbox = .of(session, uid: uid)
  }

  func start(botId: String?) {
    session.watchChatStatuses()
    read()
    guard updates == nil, let botId = botId ?? item?.ownerBotId else { return }
    let stream = session.botUpdates(botId: botId, kinds: BotChangeScope.all)
    updates = Task { [weak self] in
      for await _ in stream { self?.read() }
    }
  }

  func stop() {
    updates?.cancel()
    updates = nil
  }

  /// One read at a time; a change during a read queues exactly one more.
  func read() {
    queued = true
    guard !reading else { return }
    reading = true
    Task {
      while queued {
        queued = false
        await readOnce()
      }
      reading = false
    }
  }

  private func readOnce() async {
    do {
      if let last = events.last?.id {
        var after = last
        while let page = try await session.api.botItem(uid: uid, after: after) {
          take(page.item, events + page.events.filter { event in !events.contains { $0.id == event.id } })
          guard page.nextCursor != nil, let next = page.events.last?.id, next != after else { break }
          after = next
        }
      } else if let page = try await session.api.botItem(uid: uid) {
        earlierCursor = page.earlierCursor
        hasEarlier = earlierCursor != nil
        take(page.item, page.events)
      } else {
        failure = .notFound
        return
      }
      failure = nil
    } catch let error as RPCError where error.code == "not_found" || error.code == "item_not_found" {
      failure = .notFound
    } catch {
      failure = .noAnswer
    }
    if !loaded, failure == nil { loaded = true }
  }

  private func take(_ item: BotItem, _ events: [BotItemEvent]) {
    if self.item != item { self.item = item }
    if self.events != events { self.events = events }
    activity = BotItemActivity(item: item, events: events)
    let asks = activity?.asks ?? BotItemAsks(status: item.status, events: events)
    ask = BotItemOpenAsk(item, events: events, asks: asks)
    outbox.drop(readIn: events)
    loaded = true
  }

  func loadEarlier() {
    guard let cursor = earlierCursor, !loadingEarlier else { return }
    loadingEarlier = true
    Task {
      if let page = try? await session.api.botItem(uid: uid, before: cursor) {
        let known = Set(events.map(\.id))
        earlierCursor = page.earlierCursor
        hasEarlier = earlierCursor != nil
        take(item ?? page.item, page.events.filter { !known.contains($0.id) } + events)
      } else {
        Toast.shared.show(String(localized: "bots.items.readFailedShort", defaultValue: "Couldn’t load items."), kind: .error)
      }
      loadingEarlier = false
    }
  }

  func send(_ comment: BotItemComment, images: [UIImage] = []) {
    outbox.send(comment, images: images, uid: uid, session: session) { [weak self] in self?.read() }
  }

  func retry(_ id: String) {
    outbox.retry(id, uid: uid, session: session) { [weak self] in self?.read() }
  }
}
