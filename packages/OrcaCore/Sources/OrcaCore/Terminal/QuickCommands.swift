import Foundation

extension HostCapability {
  public static let quickCommands = "terminal.quick-commands.v1"
  /// The host takes prompts past the 6000 characters older ones stop at.
  public static let quickCommandLongPrompts = "terminal.quick-commands.long-prompts.v1"
}

/// A saved shell command or agent prompt, kept by the desktop and shared by its clients.
/// Mirrors `src/shared/terminal/quick-commands` in stablyai/orca.
public struct QuickCommand: Sendable, Equatable, Identifiable {
  public enum Action: Sendable, Equatable {
    /// Without `appendEnter` the text is put at the prompt and waits for the person.
    case shell(command: String, appendEnter: Bool)
    case agent(id: String, prompt: String)
  }

  public static let labelLimit = 80
  public static let commandLimit = 4000
  static let legacyPromptLimit = 6000
  static let promptBytesLimit = 256 * 1024

  public var id: String
  public var label: String
  public var action: Action
  /// Nil for a command offered in every project.
  public var repoId: String?

  /// `id` is new unless given; a save that is tried again must keep the one it had, or it saves twice.
  public init(id: String? = nil, label: String, action: Action, repoId: String?) {
    self.id = id ?? "quick-command-\(String(Int(Date.now.timeIntervalSince1970 * 1000), radix: 36))-\(Self.randomSuffix())"
    self.label = String(label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.labelLimit))
    switch action {
    case .shell(let command, let appendEnter):
      self.action = .shell(command: String(Self.trimmedEnd(command).prefix(Self.commandLimit)), appendEnter: appendEnter)
    case .agent(let agent, let prompt):
      self.action = .agent(id: agent, prompt: Self.trimmedEnd(prompt))
    }
    self.repoId = repoId
  }

  private static func randomSuffix() -> String {
    String((0..<8).map { _ in "abcdefghijklmnopqrstuvwxyz0123456789".randomElement()! })
  }

  private static func trimmedEnd(_ text: String) -> String {
    String(text.reversed().drop(while: \.isWhitespace).reversed())
  }

  init?(_ json: JSONValue) {
    guard let id = json["id"]?.stringValue, !id.isEmpty, let label = json["label"]?.stringValue else { return nil }
    self.id = id
    self.label = label
    if json["action"]?.stringValue == "agent-prompt" {
      guard let agent = json["agent"]?.stringValue, let prompt = json["prompt"]?.stringValue else { return nil }
      action = .agent(id: agent, prompt: prompt)
    } else {
      guard let command = json["command"]?.stringValue else { return nil }
      action = .shell(command: command, appendEnter: json["appendEnter"]?.boolValue != false)
    }
    repoId = json["scope"]?["type"]?.stringValue == "repo" ? json["scope"]?["repoId"]?.stringValue : nil
  }

  var json: JSONValue {
    var fields: [String: JSONValue] = ["id": .string(id), "label": .string(label)]
    fields["scope"] = repoId.map { ["type": "repo", "repoId": .string($0)] } ?? ["type": "global"]
    switch action {
    case .shell(let command, let appendEnter):
      fields["action"] = "terminal-command"
      fields["command"] = .string(command)
      fields["appendEnter"] = .bool(appendEnter)
    case .agent(let agent, let prompt):
      fields["action"] = "agent-prompt"
      fields["agent"] = .string(agent)
      fields["prompt"] = .string(prompt)
    }
    return .object(fields)
  }

  public var body: String {
    switch action {
    case .shell(let command, _): command
    case .agent(_, let prompt): prompt
    }
  }

  /// Something to run, by an agent that takes its prompt as it starts.
  public var isRunnable: Bool {
    guard body.contains(where: { !$0.isWhitespace }) else { return false }
    if case .agent(let id, _) = action { return Self.promptAgents.contains(id) }
    return true
  }

  /// The lines as one shell list: a typed line break would run an insert-only command's lines, and a program in
  /// the foreground would read the later ones as its input.
  public static func flattened(_ command: String) -> String {
    guard command.contains(where: \.isNewline) else { return command }
    return command.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }.joined(separator: "; ")
  }

  // MARK: Prompt size

  public struct PromptSize: Sendable, Equatable {
    public let used: Int
    public let max: Int
    /// Measured in characters, and only because the host is old.
    public let isOlderHostLimit: Bool

    public var isTooLong: Bool { used > max }
  }

  /// `capabilities` is nil while the host's are unknown, which must not refuse a save.
  public static func promptSize(_ prompt: String, capabilities: Set<String>?) -> PromptSize {
    let text = trimmedEnd(prompt)
    if let capabilities, !capabilities.contains(HostCapability.quickCommandLongPrompts) {
      return PromptSize(used: text.utf16.count, max: legacyPromptLimit, isOlderHostLimit: true)
    }
    // As the chat message it is sent in, after JSON escapes.
    let message: JSONValue = [["type": "text", "text": .string(text)]]
    return PromptSize(used: (try? JSONEncoder().encode(message).count) ?? text.utf8.count, max: promptBytesLimit, isOlderHostLimit: false)
  }

  /// Agents that take their first prompt as they start; the others would only get it typed, which the host does
  /// not do for a saved command.
  public static let promptAgents: Set<String> = [
    "claude", "codebuddy", "openclaude", "codex", "trae", "opencode", "opencode2", "mimo-code", "minimax-code", "pi", "omp",
    "prime-agent", "qoder", "qoder-cn", "gemini", "antigravity", "command-code", "cursor", "droid", "hermes", "copilot", "grok", "devin",
  ]
}

/// The desktop's saved commands and which of them belong to a project.
public struct QuickCommandList: Sendable, Equatable {
  public private(set) var commands: [QuickCommand]
  /// The project each repo belongs to, so a command saved in one checkout shows in its siblings.
  private var projects: [String: Set<String>] = [:]

  /// Nil for anything this cannot read whole: taking part of a list for all of it would lose commands.
  init?(_ json: JSONValue) {
    guard let rows = json["terminalQuickCommands"]?.arrayValue else { return nil }
    commands = rows.compactMap(QuickCommand.init)
    guard commands.count == rows.count else { return nil }
  }

  mutating func adoptProjects(_ json: JSONValue) {
    projects = [:]
    for setup in json["setups"]?.arrayValue ?? [] {
      if let repo = setup["repoId"]?.stringValue, let project = setup["projectId"]?.stringValue {
        projects[repo, default: []].insert(project)
      }
    }
  }

  mutating func adopt(_ other: QuickCommandList) {
    commands = other.commands
  }

  public mutating func upsert(_ command: QuickCommand) {
    if let index = commands.firstIndex(where: { $0.id == command.id }) {
      commands[index] = command
    } else {
      commands.append(command)
    }
  }

  public mutating func remove(_ id: QuickCommand.ID) {
    commands.removeAll { $0.id == id }
  }

  func belongs(_ command: QuickCommand, to repoId: String?) -> Bool {
    guard let scope = command.repoId, let repoId else { return false }
    if scope == repoId { return true }
    // A repo in two projects says nothing about which one the command is for.
    guard let ours = projects[repoId], let theirs = projects[scope], ours.count == 1, theirs.count == 1 else { return false }
    return ours == theirs
  }

  public func search(_ query: String, repoId: String?) -> (project: [QuickCommand], global: [QuickCommand]) {
    (Self.ranked(commands.filter { belongs($0, to: repoId) }, query), Self.ranked(commands.filter { $0.repoId == nil }, query))
  }

  public func visibleCount(repoId: String?) -> Int {
    commands.count { $0.repoId == nil || belongs($0, to: repoId) }
  }

  /// The label counts most, then the agent, then the text.
  private static func ranked(_ commands: [QuickCommand], _ rawQuery: String) -> [QuickCommand] {
    let query = normalized(rawQuery)
    guard !query.isEmpty else { return commands }
    return commands.enumerated().compactMap { index, command -> (Int, Int, QuickCommand)? in
      var scores = [score(query, command.label, 0), score(query, command.body, 400)]
      if case .agent(let id, _) = command.action { scores.append(score(query, id, 200)) }
      return scores.compactMap { $0 }.min().map { ($0, index, command) }
    }
    .sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
  }

  private static func score(_ query: String, _ text: String, _ base: Int) -> Int? {
    let text = normalized(text)
    if text == query { return base }
    if text.hasPrefix(query) { return base + 50 }
    if let range = text.range(of: " " + query) { return base + 100 + text.distance(from: text.startIndex, to: range.lowerBound) }
    if let range = text.range(of: query) { return base + 200 + text.distance(from: text.startIndex, to: range.lowerBound) }
    return nil
  }

  private static func normalized(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
  }
}

/// Reads and edits the list. An edit shows at once; one the host refuses is taken back, and edits go one after
/// another so an answer never undoes a later one.
@MainActor
public final class QuickCommandStore {
  public enum Failure: Sendable, Equatable {
    /// The host's own words, when it gave any.
    case load(String?)
    case save(String?)
  }

  private enum Mutation: Sendable {
    case upsert(QuickCommand)
    case delete(QuickCommand.ID)

    var json: JSONValue {
      switch self {
      case .upsert(let command): ["type": "upsert", "command": command.json]
      case .delete(let id): ["type": "delete", "id": .string(id)]
      }
    }
  }

  public private(set) var list: QuickCommandList?
  public private(set) var isLoading = false
  public private(set) var failure: Failure?
  public var onChange: (() -> Void)?

  private let api: HostAPI
  private var confirmed: QuickCommandList?
  private var pending: [(id: Int, mutation: Mutation)] = []
  private var nextId = 0
  private var queue: Task<Bool, Never>?

  public init(api: HostAPI) {
    self.api = api
  }

  public func load() async {
    guard !isLoading else { return }
    isLoading = true
    failure = nil
    onChange?()
    _ = await queue?.value
    do {
      async let setups = try? api.connection.request("projectHostSetup.list", [:])
      guard var next = QuickCommandList(try await api.connection.request("settings.getTerminalQuickCommands", [:])) else {
        throw ConnectionError.streamEndedBeforeReady
      }
      if let setups = await setups { next.adoptProjects(setups) }
      confirmed = next
      list = next
    } catch {
      failure = .load(Self.message(error))
    }
    isLoading = false
    onChange?()
  }

  /// Whether the host kept it.
  public func save(_ command: QuickCommand) async -> Bool {
    await persist(.upsert(command))
  }

  public func delete(_ id: QuickCommand.ID) async -> Bool {
    await persist(.delete(id))
  }

  private func persist(_ mutation: Mutation) async -> Bool {
    // Without the host's list there is nothing to go back to.
    guard confirmed != nil else { return false }
    nextId += 1
    let id = nextId
    pending.append((id, mutation))
    failure = nil
    rebuild()
    let previous = queue
    let task = Task { () -> Bool in
      _ = await previous?.value
      var saved = false
      var refusal: Failure?
      do {
        let reply = try await api.connection.request("settings.updateTerminalQuickCommands", ["mutation": mutation.json])
        if let next = QuickCommandList(reply) {
          confirmed?.adopt(next)
          saved = true
        } else {
          refusal = .save(nil)
        }
      } catch {
        refusal = .save(Self.message(error))
      }
      pending.removeAll { $0.id == id }
      if pending.isEmpty { failure = refusal }
      rebuild()
      return saved
    }
    queue = task
    return await task.value
  }

  private func rebuild() {
    var next = confirmed
    for (_, mutation) in pending {
      switch mutation {
      case .upsert(let command): next?.upsert(command)
      case .delete(let id): next?.remove(id)
      }
    }
    list = next
    onChange?()
  }

  private static func message(_ error: Error) -> String? {
    guard let error = error as? RPCError, !error.message.isEmpty else { return nil }
    return error.message
  }
}
