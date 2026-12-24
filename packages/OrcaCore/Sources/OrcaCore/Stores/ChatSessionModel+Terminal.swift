import Foundation

/// How a write to an agent's terminal ended.
public enum TerminalWriteFailure: Error, Sendable, Equatable {
  case disconnected, refused, unconfirmed
  /// Some of an answer's keys went in before the rest didn't, so sending it again could pick something else.
  case partly
  /// OMP's questions can't be worked from here.
  case needsTerminal
}

/// The chat of an agent running in a terminal: what is sent goes in as typing
/// (use-mobile-native-chat-message-send.ts, use-mobile-native-chat-answer-send.ts, use-mobile-native-chat-stop.ts).
extension ChatSessionModel {
  /// One terminal takes one write at a time, whichever screen it comes from.
  private static var busy: Set<String> = []
  private static let step: Duration = .seconds(1)
  private static let budget: Duration = .seconds(15)

  /// Clears what the prompt holds from anywhere in it, with eight lines to spare. Claude Code takes more than fifteen
  /// lines' worth of keys for a paste, so a longer draft can't be cleared; nil then (agent-tui-input-clear.ts).
  nonisolated static func clear(_ draft: String?) -> String? {
    let lines = draft.map { $0.replacingOccurrences(of: "\r\n", with: "\n").split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count }
    guard lines ?? 0 <= 15 else { return nil }
    let count = 2 * min(15, (lines ?? 15) + 8) - 1
    return String(repeating: "\u{15}", count: count) + String(repeating: "\u{b}", count: count)
  }

  /// Empties the prompt before something is put in it. The keys get a moment of their own: arriving together with
  /// words, Claude Code reads both as one paste, drops the keys and waits to be asked again.
  private func clearPrompt(by deadline: ContinuousClock.Instant) async -> Bool {
    guard let handle = terminalSource?.handle, takesTerminalInput else { return false }
    let read = try? await api.connection.requestIfConnected(
      "terminal.read", ["terminal": .string(handle), "screen": true, "limit": 1], timeout: .seconds(2))
    guard let keys = Self.clear(read?["terminal"]?["draft"]?.stringValue), await type(keys, by: deadline) == nil else { return false }
    try? await Task.sleep(for: .milliseconds(150))
    return true
  }

  /// Typing reaches the agent rather than the shell it went back to.
  public var takesTerminalInput: Bool { hasTerminalInput && terminalStatus.map { !$0.restoredUnconfirmed } ?? false }

  /// What the agent waits on. One just answered stays away until the agent asks something else.
  public var terminalPrompt: TerminalChatPrompt? {
    guard let terminalSource, let status = terminalStatus, takesTerminalInput else { return nil }
    let live = TerminalChatPrompt(json: status.interactivePrompt, tool: status.toolName, agent: terminalSource.agent)
      ?? status.reportedApproval.map(TerminalChatPrompt.init(reportedApproval:))
    let prompt = live ?? (phase == .ready ? transcript.openTerminalAsk(agent: terminalSource.agent).map(TerminalChatPrompt.questions) : nil)
    guard let prompt else { return nil }
    if let answered = answeredTerminalPrompt, answered.key == prompt.key,
      live == nil || answered.startedAt == status.stateStartedAt
    {
      return nil
    }
    return prompt
  }

  public var terminalAsksInTerminal: Bool { terminalSource.map { TerminalChatAgent($0.agent) == .omp } ?? false }

  /// Follows the agent's status, which carries what it asks.
  public func follow(_ tab: SessionTab?) {
    guard terminalSource != nil else { return }
    let status = tab.flatMap { $0.holdsAgent ? $0.status : nil }
    terminalSettings?.follow(status, launch: tab?.launchOptions ?? [:])
    if status != terminalStatus { terminalStatus = status }
  }

  /// Changes the model or an option of the agent, by the command it reads for it.
  public func setTerminalOption(_ option: String, _ value: String) async -> TerminalWriteFailure? {
    await terminalSettings?.set(option, value) { await self.typeCommand($0) }
  }

  public func flipTerminalOption(_ option: String) async -> TerminalWriteFailure? {
    await terminalSettings?.flip(option) { await self.typeCommand($0) }
  }

  /// Opens the agent's own list of models; what is picked there is known once the agent says.
  public func openAgentModelList() async -> TerminalWriteFailure? {
    if let failure = await typeCommand("/model") { return failure }
    terminalSettings?.record("/model")
    return nil
  }

  private func typeCommand(_ command: String) async -> TerminalWriteFailure? {
    guard let source = terminalSource else { return .refused }
    return await exclusively { deadline in
      guard await self.clearPrompt(by: deadline) else { return .refused }
      guard source.agent == "codex" else { return await self.type(Self.paste(command), enter: true, by: deadline) }
      // Codex reads a whole command arriving at once as words.
      for key in command {
        if let failure = await self.type(String(key), by: deadline) { return failure }
        try? await Task.sleep(for: .milliseconds(16))
      }
      return await self.type("\r", by: deadline)
    }
  }

  /// The host takes typing only from a phone that holds the terminal, which this does without its output or size.
  func holdTerminalInput(_ source: TerminalChatSource) -> Task<Void, Never> {
    let api = api
    return Task { [weak self] in
      var delay: Duration = .milliseconds(500)
      while !Task.isCancelled {
        let subscription = await api.terminal(api.terminalInputParams(handle: source.handle), handle: source.handle)
        do {
          for try await frame in subscription.frames {
            guard !Task.isCancelled, case .reply(let reply) = frame else { continue }
            if reply["type"]?.stringValue == "subscribed" {
              self?.hasTerminalInput = true
              delay = .milliseconds(500)
            }
          }
        } catch {}
        await api.connection.unsubscribe(subscription.requestId)
        guard !Task.isCancelled else { return }
        self?.hasTerminalInput = false
        guard (try? await Task.sleep(for: delay)) != nil else { return }
        delay = min(delay * 2, .seconds(10))
      }
    }
  }

  // MARK: Writes

  public func sendToTerminal(_ text: String, attachments: [OutgoingAttachment], id: String = AgentSessionMutation.newOperationId()) async {
    guard let source = terminalSource else { return }
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    // A command changes the agent rather than the conversation, so no row will ever show it.
    let isCommand = attachments.isEmpty && text.hasPrefix("/") && text.dropFirst().first?.isLetter == true
    if !isCommand { hold(PendingSend(id: id, text: text, attachments: attachments, state: .sending)) }
    var paths: [String] = []
    do {
      for attachment in attachments {
        if let path = attachment.uploadedPath { paths.append(path) } else { paths.append(try await upload(attachment) { _ in }) }
      }
    } catch {
      update(id) { $0.state = .notUploaded(Self.problem(error, name: attachments[min(paths.count, attachments.count - 1)].name)) }
      return
    }
    update(id) { $0.imagePaths = paths }
    let outcome = isCommand ? await typeCommand(text) : await exclusively { deadline in
      guard await self.clearPrompt(by: deadline) else { return .refused }
      for paste in TerminalAgent.imagePastes(paths, agent: source.agent) {
        if await self.type(paste, by: deadline) != nil { return .refused }
        // The agent takes the picture in before the words arrive.
        try? await Task.sleep(for: .milliseconds(300))
      }
      return await self.type(Self.paste(text), enter: true, by: deadline)
    }
    switch outcome {
    case nil:
      update(id) { $0.state = .sending }
      if isCommand { terminalSettings?.record(text) }
    case .unconfirmed, .partly:
      if isCommand { terminalFailure = .unconfirmed } else { update(id) { $0.state = .unconfirmed } }
    case let failure?:
      discard(id)
      terminalFailure = failure
      handedBack = PendingSend(id: id, text: text, attachments: attachments, state: .failed(reason: ""))
    }
    reconcileTerminalSends()
  }

  /// Escape, twice for the agents that ask to confirm it.
  public func stopTerminal() async -> TerminalWriteFailure? {
    guard let source = terminalSource else { return nil }
    let deadline = ContinuousClock.now + Self.budget
    let first = await type(TerminalChatPrompt.escape, by: deadline)
    guard TerminalChatAgent(source.agent) == .opencode, first != .disconnected else { return first }
    try? await Task.sleep(for: Self.step)
    let second = await type(TerminalChatPrompt.escape, by: deadline)
    return first == nil || second == nil ? nil : first == .unconfirmed ? first : second
  }

  public func respond(to approval: TerminalChatPrompt.Approval, optionId: String) async -> TerminalWriteFailure? {
    guard let keys = approval.keys[optionId] else { return .refused }
    let failure = await exclusively { await self.type(keys, dialog: approval.startupDialog, by: $0) }
    if failure == nil { noteAnswered(.approval(approval)) }
    return failure
  }

  public func answer(_ ask: TerminalChatPrompt.Ask, with answers: [TranscriptItem.Answer]) async -> TerminalWriteFailure? {
    guard let source = terminalSource else { return nil }
    let agent = TerminalChatAgent(source.agent)
    guard agent != .omp else { return .needsTerminal }
    let steps = agent.stepsThroughQuestions ? ask.steps(answers, agent: agent) : []
    let failure = await exclusively { deadline in
      guard agent.stepsThroughQuestions else { return await self.type(Self.paste(ask.text(answers)), enter: true, by: deadline) }
      var deadline = deadline
      for (index, step) in steps.enumerated() {
        if index > 0 {
          // Each step waits for the list to draw the one before; that wait isn't the network's.
          try? await Task.sleep(for: Self.step)
          deadline += Self.step
        }
        let text =
          switch step {
          case .keys(let keys): keys
          case .words(let words): Self.paste(words)
          }
        if let failure = await self.type(text, by: deadline) { return index > 0 ? .partly : failure }
      }
      return nil
    }
    if failure == nil { noteAnswered(.questions(ask)) }
    return failure
  }

  /// Leaves a question unanswered.
  public func cancelTerminalAsk(_ ask: TerminalChatPrompt.Ask) async -> TerminalWriteFailure? {
    guard !terminalAsksInTerminal else { return .needsTerminal }
    let failure = await exclusively { await self.type(TerminalChatPrompt.escape, by: $0) }
    if failure == nil { noteAnswered(.questions(ask)) }
    return failure
  }

  private func noteAnswered(_ prompt: TerminalChatPrompt) {
    answeredTerminalPrompt = (prompt.key, terminalStatus?.stateStartedAt)
  }

  private func exclusively(_ write: (ContinuousClock.Instant) async -> TerminalWriteFailure?) async -> TerminalWriteFailure? {
    guard let handle = terminalSource?.handle, Self.busy.insert(handle).inserted else { return .refused }
    defer { Self.busy.remove(handle) }
    return await write(.now + Self.budget)
  }

  private func type(
    _ text: String, enter: Bool = false, dialog: String? = nil, by deadline: ContinuousClock.Instant
  ) async -> TerminalWriteFailure? {
    guard let handle = terminalSource?.handle, takesTerminalInput else { return .refused }
    let left = deadline - .now
    // A write begun with no time to hear back would look failed after it landed.
    guard left >= .seconds(2) else { return .refused }
    return await api.typeForAgent(text, handle: handle, enter: enter, dialog: dialog, timeout: left)
  }

  /// Words as a paste would bring them: framed when they run over a line or past what a terminal reads at once.
  static func paste(_ text: String) -> String {
    let safe = text.replacingOccurrences(of: "\u{1b}", with: "\u{241b}")
    guard text.contains(where: \.isNewline) || safe.utf8.count > 512 else { return safe }
    return "\u{1b}[200~" + safe.replacingOccurrences(of: "\r?\n", with: "\r", options: .regularExpression) + "\u{1b}[201~"
  }
}

extension HostAPI {
  /// Nil once the program has the text.
  func typeForAgent(_ text: String, handle: String, enter: Bool, dialog: String?, timeout: Duration) async -> TerminalWriteFailure? {
    var params: [String: JSONValue] = [
      "terminal": .string(handle), "text": .string(text), "enter": .bool(enter), "client": client, "requireWriteSettlement": true,
    ]
    if let dialog { params["requireStartupDialog"] = .string(dialog) }
    guard await connection.state == .connected else { return .disconnected }
    do {
      return Self.failure(try await connection.requestIfConnected("terminal.send", .object(params), timeout: timeout)["send"])
    } catch is RPCError {
      return .refused
    } catch ConnectionError.notSent {
      return .disconnected
    } catch {
      return .unconfirmed
    }
  }

  /// A host from before settlements only says whether it took the whole write.
  static func failure(_ send: JSONValue?) -> TerminalWriteFailure? {
    let accepted = send?["accepted"]?.boolValue
    if let settlement = send?["writeSettlement"] {
      switch settlement["outcome"]?.stringValue {
      case "refused": return .refused
      case "accepted" where accepted == true: return nil
      default: return .unconfirmed
      }
    }
    return accepted == true ? nil : accepted == false ? .refused : .unconfirmed
  }
}
