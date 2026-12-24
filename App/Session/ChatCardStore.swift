import Observation
import OrcaCore
import UIKit

/// What a chat's cards read from their host, and the presses still on their way. A card draws from here, so it moves
/// on whichever device answered it.
@MainActor
@Observable
final class ChatCardStore {
  enum HookReading: Equatable { case here(BotWebhook), failed(String) }
  enum ToolReading: Equatable { case here(BotOwnTool), gone }

  @ObservationIgnored let model: ChatSessionModel
  var requests: [String: BotRequestOutcome] = [:]
  var questions: [String: BotQuestionState] = [:]
  var google: [String: GoogleSetupReading] = [:]
  var googleAccounts: GoogleStatus?
  var composio: [String: ComposioState] = [:]
  var composioEvents: [String: ComposioEvents] = [:]
  /// Apps the owner has to set up at Composio before they can sign in, by bot and app.
  var ownerSetUps: [String: Bool] = [:]
  var tools: [String: [BotOwnTool]] = [:]
  var hooks: [String: HookReading] = [:]
  var agents: BotAgentChoices?
  var github: BotGitHubState?
  var signIns: [String: ToolSignInAttempt] = [:]
  /// The press each card waits on, and why its last one failed.
  private(set) var busy: [String: String] = [:]
  var problems: [String: String] = [:]
  /// What a press said when it worked: a sample sent, a request copied.
  var notes: [String: String] = [:]
  var picks: [String: Set<String>] = [:]
  /// Cards put away for later, and those opened further.
  var folded: Set<String> = []
  var opened: Set<String> = []
  var changing: [String: GoogleSetupRun.Choice] = [:]
  var resentRuns: Set<String> = []
  var copiedHooks: Set<String> = []
  @ObservationIgnored private var reads: [String: () async -> Void] = [:]
  @ObservationIgnored private var listening = false
  @ObservationIgnored private var refreshing: Task<Void, Never>?

  init(model: ChatSessionModel) { self.model = model }

  var host: HostSession? { model.host }
  var api: HostAPI { model.api }
  func bot(_ id: String?) -> Bot? { id.flatMap { id in host?.bots.bots.first { $0.id == id } } }
  func supports(_ capability: String) -> Bool { model.capabilities.contains(capability) }
  func words(_ error: Error) -> String { ChatCardFailure.words(error, host) }

  /// Reads once now, then again whenever the host says its bots changed.
  func want(_ key: String, _ read: @escaping () async -> Void) {
    guard reads[key] == nil else { return }
    reads[key] = read
    listen()
    Task { await read() }
  }

  func reread(_ key: String) { if let read = reads[key] { Task { await read() } } }

  private func listen() {
    guard !listening, let host else { return }
    listening = true
    let events = host.hostEvents()
    Task { [weak self] in
      for await event in events {
        guard let self else { return }
        if ["ready", "botsChanged", "peerMailReturned"].contains(event["type"]?.stringValue ?? "") { self.refresh() }
      }
    }
    NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.refresh() }
    }
  }

  /// Several changes in a row read once.
  private func refresh() {
    refreshing?.cancel()
    refreshing = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(250))
      guard !Task.isCancelled, let self else { return }
      for read in self.reads.values { Task { await read() } }
    }
  }

  func isBusy(_ key: String, _ action: String? = nil) -> Bool { action.map { busy[key] == $0 } ?? (busy[key] != nil) }

  /// One press at a time on a card; why it failed shows on it.
  func press(_ key: String, _ action: String, words: ((Error) -> String)? = nil, _ work: @escaping () async throws -> Void) {
    guard busy[key] == nil else { return }
    busy[key] = action
    problems[key] = nil
    notes[key] = nil
    Task {
      do { try await work() } catch {
        problems[key] = (error as? ChatCardRefusal)?.words ?? words?(error) ?? self.words(error)
        UINotificationFeedbackGenerator().notificationOccurred(.error)
      }
      busy[key] = nil
    }
  }

  // MARK: Reads

  func request(_ request: BotRequest, at: Double) -> BotRequestOutcome? {
    guard let id = request.messageId else { return nil }
    want("request:\(id)") { [weak self] in
      guard let self else { return }
      let known = self.requests[id]
      guard known?.outcome == nil || (!request.isOnClient && known?.outcome == "answered" && known?.answer == nil) else { return }
      // An older one that never ended isn't asked about again.
      if known != nil, Date().timeIntervalSince1970 * 1000 - at > 24 * 3_600_000 { return }
      if let outcome = try? await self.api.botRequestOutcome(messageId: id, onClient: request.isOnClient) { self.requests[id] = outcome }
    }
    return requests[id]
  }

  func question(_ uid: String, _ questionId: String?) -> BotQuestionState? {
    let key = "\(uid)#\(questionId ?? "")"
    want("question:\(key)") { [weak self] in
      guard let self, self.questions[key]?.kind ?? .open == .open else { return }
      if let state = try? await self.api.botQuestion(uid: uid, questionId: questionId) { self.questions[key] = state }
    }
    return questions[key]
  }

  func hook(_ id: String) -> HookReading? {
    want("hook:\(id)") { [weak self] in
      for _ in 0..<40 {
        guard let self else { return }
        do {
          let hook = try await self.api.botWebhook(hookId: id)
          self.hooks[id] = .here(hook)
          guard hook.state == "pending" else { return }
        } catch {
          self.hooks[id] = .failed(self.hookWords(error))
          return
        }
        // Its address comes from Orca Cloud a moment after it is made.
        try? await Task.sleep(for: .seconds(3))
      }
    }
    return hooks[id]
  }

  func hookWords(_ error: Error) -> String {
    switch (error as? RPCError)?.code {
    case "webhook_not_found": String(localized: "bots.webhooks.errors.notFound", defaultValue: "This webhook was deleted.")
    case "webhooks_unavailable":
      String(localized: "bots.webhooks.errors.unavailable", defaultValue: "Webhooks aren’t available right now.")
    case "host_offline":
      String(localized: "bots.webhooks.hostOffline", defaultValue: "\(host?.name ?? "Orca")’s computer is offline")
    default: words(error)
    }
  }

  func tool(_ added: BotToolAdded) -> ToolReading? {
    let botId = added.botId
    want("tools:\(botId)") { [weak self] in
      if let self, let listed = try? await self.api.botOwnTools(botId: botId) { self.tools[botId] = listed }
    }
    return tools[botId].map { $0.first { $0.name == added.name }.map(ToolReading.here) ?? .gone }
  }

  func googleSetup(_ botId: String) -> GoogleSetupReading? {
    want("google:\(botId)") { [weak self] in
      if let self, let reading = try? await self.api.googleSetup(botId: botId) { self.google[botId] = reading }
    }
    return google[botId]
  }

  /// What each signed-in Google account can use.
  func googleStatus() -> GoogleStatus? {
    want("googleStatus") { [weak self] in
      if let self, let status = try? await self.api.googleStatus() { self.googleAccounts = status }
    }
    return googleAccounts
  }

  func composioState(_ botId: String) -> ComposioState? {
    want("composio:\(botId)") { [weak self] in
      guard let self else { return }
      if let state = try? await self.api.composioState(botId: botId, known: self.composio[botId]) { self.composio[botId] = state }
    }
    return composio[botId]
  }

  /// The owner has to set the app up at Composio before it can sign in.
  func needsOwnerSetUp(_ card: ComposioSetupCard) -> Bool {
    guard let app = card.app, composio[card.botId]?.key == "ok" else { return false }
    let key = "\(card.botId)#\(app.slug)"
    // Unread, the card offers Connect; Composio's answer to it says what's missing.
    want("composioApp:\(key)") { [weak self] in
      guard let self, self.ownerSetUps[key] != false else { return }
      if let signIn = try? await self.api.composioSignIn(botId: card.botId, app: app.slug) { self.ownerSetUps[key] = signIn == "own" }
    }
    return ownerSetUps[key] == true
  }

  func composioEvents(_ card: ComposioSetupCard) -> ComposioEvents? {
    guard let hook = card.hookId else { return nil }
    want("composioEvents:\(hook)") { [weak self] in
      guard let self else { return }
      do { self.composioEvents[hook] = try await self.api.composioEvents(card) } catch {
        if self.composioEvents[hook] == nil { self.problems["composioEvents:\(hook)"] = self.words(error) }
      }
    }
    return composioEvents[hook]
  }

  /// Whether the computer's own GitHub sign-in is gone, which a linked bot works through.
  func isGitHubSignedOut() -> Bool {
    want("github") { [weak self] in
      if let self, let state = try? await self.api.botGitHub() { self.github = state }
    }
    return github?.gh == "signed-out"
  }

  func agentChoices() -> BotAgentChoices? {
    want("agents") { [weak self] in
      guard let self else { return }
      self.agents = await self.api.botAgentChoices()
    }
    return agents
  }
}

/// Why a press was refused, already in words.
struct ChatCardRefusal: Error { var words: String }
