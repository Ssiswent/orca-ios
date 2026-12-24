import Foundation
import Observation

/// The model and options of one terminal's agent. It outlives the chat showing them, so a pick still on its way lands
/// where the chat finds it again (use-mobile-native-chat-session-options.ts).
@MainActor @Observable public final class TerminalChatSettings {
  private static var kept: [(handle: String, settings: TerminalChatSettings)] = []

  public private(set) var state: TerminalChatOptions
  /// The option being changed.
  public private(set) var pending: String?
  /// The launch options already taken in; read again they would bring back what has changed since.
  @ObservationIgnored private var launchedWith: [String: String] = [:]
  @ObservationIgnored private var status: Worktree.Agent?
  @ObservationIgnored private var listedAt: Date?
  @ObservationIgnored private var failedAt: Date?
  @ObservationIgnored private var listing: Task<Void, Never>?

  private init(_ state: TerminalChatOptions) { self.state = state }

  /// A terminal that runs another agent starts over.
  static func of(_ source: TerminalChatSource) -> TerminalChatSettings? {
    if let index = kept.firstIndex(where: { $0.handle == source.handle }) {
      let entry = kept.remove(at: index)
      if entry.settings.state.agent == source.agent {
        kept.append(entry)
        return entry.settings
      }
    }
    guard let state = TerminalChatOptions(agent: source.agent) else { return nil }
    let settings = TerminalChatSettings(state)
    kept = kept.suffix(63) + [(source.handle, settings)]
    return settings
  }

  func follow(_ status: Worktree.Agent?, launch: [String: String]) {
    self.status = status
    var next = state
    next.switchesModels = next.agent != "omp" || status?.modelSwitchCommand == "orca-model"
    let pending = pending
    next.heard(
      model: status?.model, effort: status?.effort, session: status?.providerSessionId, isPending: { $0 == pending })
    if !launch.isEmpty, launch != launchedWith {
      launchedWith = launch
      next.fill(launch)
    }
    if next != state { state = next }
  }

  /// A command typed into the chat, which may change what the agent runs.
  func record(_ command: String) { state.record(command) }

  /// Nil once the agent has the command.
  func set(_ option: String, _ value: String, type: (String) async -> TerminalWriteFailure?) async -> TerminalWriteFailure? {
    guard pending == nil, let command = state.command(for: option, value) else { return nil }
    pending = option
    defer { pending = nil }
    let ground = state.ground(for: option, value)
    if let failure = await type(command) { return failure }
    state.took(option, value, from: ground)
    return nil
  }

  /// `/fast` with no known value: it changes, and to what stays unknown.
  func flip(_ option: String, type: (String) async -> TerminalWriteFailure?) async -> TerminalWriteFailure? {
    guard pending == nil, option == "fastMode" else { return nil }
    pending = option
    defer { pending = nil }
    return await type("/fast")
  }

  /// Reads the models the computer's agent lists: kept for a minute, and not asked for again right after failing.
  public func list(from api: HostAPI, worktreeId: String?) async {
    guard state.canList, let worktreeId else { return }
    if let listing { return await listing.value }
    if let failedAt, -failedAt.timeIntervalSinceNow < 30 { return }
    if let listedAt, -listedAt.timeIntervalSinceNow < 60 { return }
    let agent = state.agent
    let task = Task {
      let reply = try? await api.connection.request(
        "git.discoverCommitMessageModels", ["worktree": .string("id:\(worktreeId)"), "agentId": .string(agent)], timeout: .seconds(35))
      if let models = reply.flatMap(TerminalChatOptions.models(discovered:)) {
        state.replace(models)
        // The list may name what the agent reported more closely.
        follow(status, launch: [:])
        (listedAt, failedAt) = (.now, nil)
      } else {
        failedAt = .now
      }
    }
    listing = task
    await task.value
    listing = nil
  }
}
