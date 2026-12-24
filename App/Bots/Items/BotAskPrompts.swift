import Observation
import OrcaCore
import UIKit

/// The request a Needs you row can answer from where it is (MobileBotNeedsYouAnswers.tsx).
struct BotAskPrompt: Equatable {
  struct Choice: Equatable {
    var id: String
    var label: String
    var quiet = false
  }

  enum Source: Equatable {
    case chat(WaitingRequest)
    case worker(WorkerApproval)
  }

  var id: String
  var line: String
  var choices: [Choice]
  /// It also takes words, or more than one answer: the chat has the whole card.
  var opens = false
  var source: Source
  /// What is being approved, which is never left out of the row.
  var consent: TranscriptItem.Prompt?

  /// Nil when the full card is needed: a plan, a page to sign in on, or what only a newer app can show.
  init?(_ request: WaitingRequest) {
    guard let item = request.item, let prompt = item.prompt else { return nil }
    id = "\(item.id)#\(item.revision)"
    source = .chat(request)
    guard item.isApproval else {
      let questions = prompt.questions
      let only = questions.count == 1 ? questions[0] : nil
      line =
        only?.text
        ?? (questions.isEmpty
          ? prompt.title : String(localized: "bots.needs.questions", defaultValue: "\(questions.count) questions"))
      let options = questions.isEmpty ? prompt.options : only?.multiSelect == false ? only?.options ?? [] : []
      choices = options.map { Choice(id: $0.id, label: $0.bareLabel) }
      opens = true
      return
    }
    guard prompt.subject == .none, !prompt.options.isEmpty else { return nil }
    line = ChatPromptCard.title(of: prompt)
    choices = Self.choices(prompt)
    consent = prompt
  }

  init(_ approval: WorkerApproval) {
    let prompt = approval.prompt
    id = approval.id
    source = .worker(approval)
    line = prompt.title
    choices = Self.choices(prompt)
    consent = prompt
  }

  /// What turns it down goes last, as text alone.
  private static func choices(_ prompt: TranscriptItem.Prompt) -> [Choice] {
    let all = prompt.options.map {
      Choice(
        id: $0.id, label: ChatPromptCard.localized(option: $0),
        quiet: $0.isRejection || ($0.intent == nil && $0.id == "cancel"))
    }
    return all.filter { !$0.quiet } + all.filter(\.quiet)
  }
}

/// Reads what the waiting chats and workers of one bot ask, for as long as their rows show.
@MainActor
@Observable
final class BotAskPrompts {
  @ObservationIgnored private let session: HostSession
  private var chats: [String: BotAskPrompt] = [:]
  private var workers: [String: [WorkerApproval]] = [:]
  /// Requests whose command is shown whole.
  private var opened: Set<String> = []
  /// The status each chat was last read for: a new one may mean another request.
  @ObservationIgnored private var readFor: [String: String] = [:]
  @ObservationIgnored private var reads: [String: Task<Void, Never>] = [:]
  @ObservationIgnored private var streams: [String: Task<Void, Never>] = [:]

  init(session: HostSession) { self.session = session }

  func prompt(for ask: BotAsk) -> BotAskPrompt? {
    switch ask.target {
    case .chat: ask.id.hasPrefix("chat:") ? chats[ask.sessionId] : nil
    case .worker(let worker):
      workers[ask.sessionId]?.first {
        $0.dispatchId == worker.dispatchId && !BotNeedsYouAnswers.shared.holds(request: $0.id)
      }.map(BotAskPrompt.init)
    case nil: nil
    }
  }

  func isOpened(_ prompt: BotAskPrompt) -> Bool { opened.contains(prompt.id) }
  func toggle(_ prompt: BotAskPrompt) { opened.formSymmetricDifference([prompt.id]) }

  func follow(_ asks: [BotAsk]) {
    let online = session.connectionState == .connected
    var asking: Set<String> = []
    var working: Set<String> = []
    for ask in asks where online {
      switch ask.target {
      case .chat where ask.id.hasPrefix("chat:") && session.status?.supports(HostCapability.currentRequests) == true:
        asking.insert(ask.sessionId)
      case .worker(let worker) where worker.dispatchId != nil && session.status?.supports(HostCapability.workerApprovals) == true:
        working.insert(ask.sessionId)
      default: break
      }
    }
    for id in readFor.keys where !asking.contains(id) {
      readFor[id] = nil
      reads.removeValue(forKey: id)?.cancel()
      if chats[id] != nil { chats[id] = nil }
    }
    for id in asking { read(id) }
    for id in streams.keys where !working.contains(id) {
      streams.removeValue(forKey: id)?.cancel()
      if workers[id] != nil { workers[id] = nil }
    }
    let api = session.api
    for id in working where streams[id] == nil {
      streams[id] = Task { [weak self] in
        await api.followWorkerApprovals(sessionId: id) { list in
          guard !Task.isCancelled, let self, self.workers[id] != list else { return }
          self.workers[id] = list
        }
      }
    }
  }

  private func read(_ id: String) {
    let key = session.chatStatuses[id]?.waitKey ?? ""
    guard readFor[id] != key else { return }
    readFor[id] = key
    // What it asked before must not be answered in its place.
    if chats[id] != nil { chats[id] = nil }
    reads[id]?.cancel()
    let api = session.api
    reads[id] = Task { [weak self] in
      let request = try? await api.waitingRequest(sessionId: id)
      guard !Task.isCancelled, let prompt = request.flatMap(BotAskPrompt.init) else { return }
      self?.chats[id] = prompt
    }
  }

  func stop() { follow([]) }

  func answer(_ ask: BotAsk, _ prompt: BotAskPrompt, _ choice: BotAskPrompt.Choice) {
    let session = session
    BotNeedsYouAnswers.shared.hold(
      ask.key, request: prompt.id, toast: String(localized: "bots.needs.sent", defaultValue: "Sent “\(choice.label)”")
    ) { [weak self] in
      let failure: String?
      switch prompt.source {
      case .worker(let approval):
        guard let decision = WorkerApproval.Decision(rawValue: choice.id) else { return nil }
        failure = await session.api.answer(approval, decision)
      case .chat(let request): failure = await Self.send(choice.id, to: request, sessionId: ask.sessionId, session: session)
      }
      // The row comes back with what the chat asks by then.
      if failure != nil { self?.readFor[ask.sessionId] = nil }
      return failure
    }
  }

  private static func send(_ option: String, to request: WaitingRequest, sessionId: String, session: HostSession) async -> String? {
    guard let now = try? await session.api.waitingRequest(sessionId: sessionId) else {
      return String(localized: "common.loadError.generic", defaultValue: "Something went wrong. Try again.")
    }
    guard now.isSame(as: request) else {
      return String(localized: "bots.needs.changed", defaultValue: "It changed before your answer went. Check it again.")
    }
    guard
      let refusal = await session.api.answer(
        now, sessionId: sessionId, optionId: option, capabilities: session.status?.capabilities ?? [])
    else { return nil }
    guard refusal.code == ChatWriteRefusal.unknownOutcome else {
      return ChatViewController.words(for: refusal, agent: session.chatStatuses[sessionId]?.agent)
    }
    return String(localized: "chat.promptSend.responseUnconfirmed", defaultValue: "Response unconfirmed — check chat before retrying")
  }
}
