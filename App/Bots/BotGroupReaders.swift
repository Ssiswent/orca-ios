import OrcaCore
import UIKit

/// Each member's own chat in an open room, whose rows draw its turns as they happen (bots/MobileBotGroupReader.tsx).
@MainActor
final class BotGroupReaders {
  private let session: HostSession
  private(set) var models: [String: ChatSessionModel] = [:]
  private var paging: [String: Task<Void, Never>] = [:]
  /// Members with a post whose rows are older than what is loaded.
  private var short: Set<String> = []

  init(session: HostSession) {
    self.session = session
  }

  func follow(_ group: BotGroup) {
    let seats = Dictionary(
      group.members.compactMap { member in member.seat.map { ($0, member.botId) } }, uniquingKeysWith: { first, _ in first })
    for id in models.keys where seats[id] == nil { drop(id) }
    for (id, botId) in seats where models[id] == nil {
      let model = ChatSessionModel(
        api: session.api, sessionId: id, capabilities: session.status?.capabilities ?? [], connectionId: nil, host: session,
        agent: session.bot(id: botId)?.agent)
      models[id] = model
      model.start()
      Task { await model.loadOptions() }
    }
  }

  func stop() {
    for id in models.keys { drop(id) }
  }

  private func drop(_ id: String) {
    models.removeValue(forKey: id)?.stop()
    paging.removeValue(forKey: id)?.cancel()
    short.remove(id)
  }

  func isWorking(_ seat: String?) -> Bool { seat.flatMap { models[$0]?.isWorking } ?? false }

  /// The first thing a member waits on the owner for.
  func prompt(_ seat: String?) -> (model: ChatSessionModel, item: TranscriptItem)? {
    guard let model = seat.flatMap({ models[$0] }), let item = model.transcript.items.first(where: { model.transcript.isActionable($0) })
    else { return nil }
    return (model, item)
  }

  func live(in history: BotGroupHistory) -> [String: BotGroupLiveTurn] {
    let persons = Set(history.messages.filter(\.isPersonPost).flatMap(\.turns).map(\.operationId))
    let turns = Dictionary(
      grouping: history.messages.flatMap(\.turns) + history.replies.map(\.turn), by: { $0.sessionId ?? "" })
    var live: [String: BotGroupLiveTurn] = [:]
    for (id, model) in models {
      guard let mine = turns[id] else { continue }
      let journal = BotGroupJournal(model.transcript)
      let operations = mine.map(\.operationId)
      for operation in operations { live[operation] = journal.turn(operation, persons: persons) }
      if model.phase == .ready, model.transcript.hasOlder, journal.misses(operations, persons: persons) {
        short.insert(id)
        page(id, model)
      } else {
        short.remove(id)
      }
    }
    return live
  }

  /// Pages back at once while pages arrive, and slower once the chat's start stands still.
  private func page(_ id: String, _ model: ChatSessionModel) {
    guard paging[id] == nil else { return }
    paging[id] = Task { [weak self] in
      var delay = Duration.milliseconds(500)
      while !Task.isCancelled, self?.short.contains(id) == true, model.transcript.hasOlder {
        let before = model.transcript.oldestCursor
        await model.loadOlder()
        let moved = model.transcript.oldestCursor != before
        // The next frame reads the page and says whether it was enough.
        guard (try? await Task.sleep(for: moved ? .milliseconds(60) : delay)) != nil else { return }
        delay = moved ? .milliseconds(500) : min(delay * 2, .seconds(4))
      }
      self?.paging[id] = nil
    }
  }
}
