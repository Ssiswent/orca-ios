import Foundation

/// What the chat runs with and what it runs itself: permissions, goals, Orca's own commands.
extension ChatSessionModel {
  /// Nil for an agent without a choice, or before the host has said.
  public var permissions: ChatPermissions? {
    var status = host?.chatStatuses[sessionId]
    if let picked = pickedOptions["permissionMode"], status?.permissionMode != nil { status?.permissionMode = picked }
    return ChatPermissions(
      agent: agent, options: shownOptions, status: status, fence: transcript.fence,
      hostHasModes: capabilities.contains(HostCapability.permissionModes))
  }

  public struct RefusedPick: Sendable, Equatable {
    public var key: String
    public var picked: String
  }

  /// The options with what was picked laid over them, the model before what depends on it.
  public var shownOptions: ChatOptions? {
    guard var shown = options, !pickedOptions.isEmpty else { return options }
    for (key, value) in pickedOptions.sorted(by: { ($0.key == "model" ? 0 : 1, $0.key) < ($1.key == "model" ? 0 : 1, $1.key) }) {
      shown = shown.setting(key, to: value)
    }
    return shown
  }

  /// What was picked waits for the computer.
  public var holdsPicks: Bool { !pickedOptions.isEmpty && !isReachable }

  /// Picks made while the computer was away, before the messages written after them.
  func sendHeldPicks() {
    guard !pickedOptions.isEmpty, !sendingPicks, isReachable else { return }
    sendingPicks = true
    let held = pickedOptions.sorted { ($0.key == "model" ? 0 : 1, $0.key) < ($1.key == "model" ? 0 : 1, $1.key) }
    Task {
      for (key, value) in held where pickedOptions[key] == value {
        let refusal = await sendOption(key, value)
        // Losing the connection again is no answer.
        guard isReachable else { break }
        if pickedOptions[key] == value { pickedOptions[key] = nil }
        if refusal != nil { refusedPick = RefusedPick(key: key, picked: value) }
      }
      sendingPicks = false
      sendOffline()
    }
  }

  public func clearRefusedPick() { refusedPick = nil }

  public var offersPermissions: Bool { capabilities.contains(HostCapability.permissionModes) }

  /// Pressing Stop again while the agent is stopping reaches it.
  public var stopsAgain: Bool { capabilities.contains(HostCapability.repeatedStop) }

  /// The agent's own settings can be followed again once left.
  public var offersOwnPermissions: Bool { capabilities.contains(HostCapability.permissionOwn) }

  public enum GoalOwner: Sendable { case host, agent }

  /// Who changes this chat's goal: the host, or the agent's own `/goal`. Nil where an older host refuses the phone.
  public var goalChanges: GoalOwner? {
    guard options?.goalsChangeable == true else { return .agent }
    return capabilities.contains(HostCapability.phoneThreadGoal) ? .host : nil
  }

  /// A goal can be written here: by the host, or by an agent that has `/goal`.
  public var takesGoals: Bool { goalChanges == .host || (goalChanges == .agent && commands.contains { $0.name == "goal" }) }

  /// The agent's plan as of now: the latest list, until a finished one is followed by another message.
  public var dockedTasks: ChatTasks? { transcript.dockedTasks }

  public var offers: ChatHostCommand.Offers {
    var offers = ChatHostCommand.Offers(agent: agent)
    offers.setsGoals = goalChanges == .host
    offers.showsMCP = capabilities.contains(HostCapability.chatMCP)
    offers.showsUsage = options?.showsAccountUsage == true && capabilities.contains(HostCapability.accountUsage)
    offers.plans = options?.planModeSupported == true
    offers.conversation = options?.conversationCommands
    offers.compactInstructions = options?.compactInstructions == true
    offers.agentCommands = commands.map { $0.name.lowercased() }
    return offers
  }

  /// `/model Opus 5.5` by id or by name.
  public func modelOrEffort(_ key: String, named value: String) -> String {
    let wanted = value.lowercased()
    let choices: [(id: String, label: String)] =
      key == "model" ? (options?.models ?? []).map { ($0.id, $0.label) } : (options?.currentModel?.efforts ?? []).map { ($0.id, $0.label) }
    let bare = wanted.hasPrefix("claude ") ? String(wanted.dropFirst(7)) : wanted
    return choices.first { $0.id.lowercased() == wanted || [wanted, bare].contains($0.label.lowercased()) }?.id ?? value
  }
}

extension ChatTranscript {
  var dockedTasks: ChatTasks? {
    var followed = false
    for item in items.reversed() where item.agentId == nil {
      if case .message(let message) = item.body, message.role == "user", item.turnItemId == nil { followed = true }
      let call: TranscriptItem.ToolCall? =
        switch item.body {
        case .toolCall(let call): call
        case .diff(let diff): diff.call
        default: nil
        }
      guard let call, let tasks = ChatTasks(call), !(tasks.entries.isEmpty && call.outcome == .running) else { continue }
      return tasks.entries.isEmpty || (followed && tasks.isFinished) ? nil : tasks
    }
    return nil
  }
}
