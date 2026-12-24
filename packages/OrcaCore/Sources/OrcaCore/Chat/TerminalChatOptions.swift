import Foundation

/// The model and options a terminal agent runs with, as far as the phone knows: what the agent reported, what was sent
/// to it, and what it was launched with (native-chat-pty-session-options.ts). Options are kept per model.
public struct TerminalChatOptions: Sendable, Equatable {
  /// Where a value comes from.
  public enum Source: Sendable, Equatable {
    /// The agent said so.
    case reported
    /// Sent to the agent, which hasn't confirmed it.
    case sent
    /// Launched with, or flipped from a known value.
    case applied
  }

  struct Held: Sendable, Equatable {
    var value: String
    var source: Source
    /// Tells a value from an equal one set later.
    var stamp: Int
  }

  /// How an option changes while the agent runs.
  public enum Change: Sendable, Equatable {
    /// A command, which can carry any value.
    case command
    /// The agent's own list, in its terminal.
    case agentList
    /// Only as the agent starts.
    case atStart
  }

  public let agent: String
  /// OMP switches models through an extension it says it has.
  var switchesModels = true
  private(set) var listed: [ChatOptions.Model]
  private var modelHeld: Held?
  private var held: [String: [String: Held]] = [:]
  /// Values of a session whose model isn't known yet.
  private var heldWithoutModel: [String: Held] = [:]
  private var stamps = 0
  private var report: Report?

  private struct Report: Sendable, Equatable {
    var session: String?
    var raw: String
    var model: String
    var effort: String?
    var effortApplied: Bool
  }

  /// Nil for an agent whose options can't be changed from here.
  public init?(agent: String) {
    guard let seeds = Self.seeds[agent] else { return nil }
    self.agent = agent
    listed = seeds
  }

  // MARK: What it shows

  /// The models to pick from, with the one in use when the list leaves it out.
  public var models: [ChatOptions.Model] {
    guard let id = modelHeld?.value, !listed.contains(where: { $0.id == id }) else { return listed }
    let seed = Self.seeds[agent]?.first { $0.id == id }
    return listed + [
      seed ?? ChatOptions.Model(id: id, label: Self.label(id, agent: agent), description: id, isDefault: false, efforts: [], supportsFastMode: false)
    ]
  }

  /// The model in use: a known one, or Grok's own default.
  public var modelId: String? {
    modelHeld?.value ?? (agent == "grok" ? listed.first(where: \.isDefault)?.id : nil)
  }

  public var model: ChatOptions.Model? { modelId.flatMap { id in models.first { $0.id == id } } }

  public var effort: String? { current("effort")?.value }

  public var fastMode: Bool? { current("fastMode").map { $0.value == "true" } }

  /// The levels to pick from. With the model unknown, they show only beside a known level.
  public var efforts: [ChatOptions.Choice] {
    var levels = offeredEfforts(modelId)
    if modelId == nil, effort == nil, !hasOwnEfforts { levels = [] }
    if let effort, !levels.isEmpty, !levels.contains(where: { $0.id == effort }) { levels.append(.init(id: effort, label: effort)) }
    return levels.count > 1 ? levels : []
  }

  /// Its effort doesn't depend on its model, which the computer can't list.
  private var hasOwnEfforts: Bool { agent == "muse" }

  private func offeredEfforts(_ id: String?) -> [ChatOptions.Choice] {
    guard let id, !hasOwnEfforts else { return Self.unknownModelEfforts[agent] ?? [] }
    return (models.first { $0.id == id } ?? Self.seeds[agent]?.first { $0.id == id })?.efforts ?? []
  }

  public var offersFastMode: Bool { modelId == nil ? fastMode != nil : model?.supportsFastMode == true }

  public var modelChange: Change {
    agent == "codex" ? .agentList : agent == "muse" || agent == "omp" && !switchesModels ? .atStart : .command
  }

  public var effortChange: Change { agent == "codex" ? .agentList : agent == "omp" ? .atStart : .command }

  public func source(of option: String) -> Source? { option == "model" ? modelHeld?.source : current(option)?.source }

  /// The chat's options in the shape its menu reads.
  public var options: ChatOptions {
    var options = ChatOptions(.object([:]))
    options.models = models
    options.defaultRuns = agent == "grok"
    options.model = modelId
    options.effort = effort
    options.fastMode = fastMode
    options.fastModeSupported = offersFastMode
    return options
  }

  private func current(_ option: String) -> Held? {
    guard let id = modelHeld?.value else { return heldWithoutModel[option] }
    return held[id]?[option]
  }

  // MARK: Changing it

  /// What to type so the option takes the value; nil when nothing needs typing or nothing can be.
  func command(for option: String, _ value: String) -> String? {
    switch option {
    case "model" where modelChange == .command: agent == "omp" ? "/orca-model \(value)" : "/model \(value)"
    case "effort" where effortChange == .command: "/effort \(value)"
    // `/fast` flips it, so sending it again would undo it.
    case "fastMode" where fastMode != (value == "true"): "/fast"
    default: nil
    }
  }

  /// What a pick was made against, so a report arriving while it is typed keeps the last word.
  struct Ground: Equatable {
    var model: String?
    var shown: String?
    var stamp: Int?
    var target: [String: Held]?
  }

  func ground(for option: String, _ value: String) -> Ground {
    Ground(
      model: modelHeld?.value, shown: modelId, stamp: option == "model" ? nil : current(option)?.stamp,
      target: option == "model" ? held[value] : nil)
  }

  /// The agent took the command for a pick.
  mutating func took(_ option: String, _ value: String, from ground: Ground) {
    if option == "model" {
      if ground.shown != value {
        // A switch can reset the level and the toggles; what was heard meanwhile is newer.
        if held[value] == ground.target { held[value] = nil }
        heldWithoutModel = [:]
      } else {
        held[value] = (held[value] ?? [:]).merging(heldWithoutModel) { $1 }
        heldWithoutModel = [:]
      }
      modelHeld = hold(value, .sent)
      return
    }
    let nowNamed = ground.model == nil && ground.stamp != nil
    guard modelHeld?.value == ground.model || nowNamed, current(option)?.stamp == ground.stamp else { return }
    // A flip was made from a known value, so what it left is known as well.
    if option == "fastMode", fastMode == nil { return }
    set(option, value, option == "fastMode" ? .applied : .sent)
  }

  /// Whether the words open the agent's own list of models, which only its terminal shows.
  static func opensAgentList(_ command: String, agent: String?) -> Bool { command == "/model" && (agent == "claude" || agent == "codex") }

  /// Something typed into the chat may be one of these commands.
  mutating func record(_ typed: String) {
    let command = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    // What is picked there is known once the agent says.
    if Self.opensAgentList(command, agent: agent) { return forgetModel() }
    if command == "/fast", modelId == nil ? agent == "claude" : model?.supportsFastMode == true {
      if let id = modelHeld?.value { held[id]?["fastMode"] = nil } else { heldWithoutModel["fastMode"] = nil }
      return
    }
    let parts = command.split(separator: " ", maxSplits: 1).map(String.init)
    guard parts.count == 2, let value = parts.last?.trimmingCharacters(in: .whitespaces), !value.isEmpty, !value.contains(where: \.isWhitespace)
    else { return }
    switch parts[0] {
    case "/model" where agent == "claude" || agent == "grok", "/orca-model" where agent == "omp" && switchesModels:
      let route = agent == "claude"
      guard let id = Self.match(value, in: models, unlistedRoute: route) ?? Self.match(value, in: Self.seeds[agent] ?? [], unlistedRoute: route)
      else { return }
      took("model", id, from: ground(for: "model", id))
    case "/effort" where effortChange == .command:
      guard offeredEfforts(modelId).contains(where: { $0.id == value }) else { return }
      set("effort", value, .sent)
    default: break
    }
  }

  /// The options Orca launched the agent with, for what nothing newer is known of.
  mutating func fill(_ launch: [String: String]) {
    // A toggle flips from what the chat believes, which a launch value doesn't prove.
    var values = launch.filter { ["model", "effort"].contains($0.key) && !$0.value.isEmpty }
    let named = values.removeValue(forKey: "model")
    if modelHeld == nil, let named { modelHeld = hold(named, .applied) }
    adoptWithoutModel()
    for (option, value) in values {
      if let id = named ?? modelHeld?.value {
        if held[id]?[option] == nil { held[id, default: [:]][option] = hold(value, .applied) }
      } else if heldWithoutModel[option] == nil {
        heldWithoutModel[option] = hold(value, .applied)
      }
    }
  }

  /// The models the computer's agent lists.
  mutating func replace(_ models: [ChatOptions.Model]) {
    switch agent {
    case "grok":
      let seeds = Self.seeds["grok"] ?? []
      listed = models.map { model in
        let seed = seeds.first { $0.id == model.id } ?? seeds.first(where: \.isDefault)
        var model = model
        model.efforts = seed?.efforts ?? []
        return model
      }
    default: listed = models
    }
  }

  // MARK: Reports

  /// What the agent's status says it runs. The same words again are no news, and must not undo a newer pick: the model
  /// is named as a session starts, the level with every tool.
  mutating func heard(model raw: String?, effort: String?, session: String?, isPending: (String) -> Bool = { _ in false }) {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      return heard(effort: effort, session: session)
    }
    let sameSession = report.map { $0.session == session || ($0.session == nil && session != nil) } ?? true
    func resolve(selected: String?) -> String? {
      agent == "omp" ? raw : Self.match(raw, in: listed, unlisted: agent == "codex", unlistedRoute: agent == "claude", selected: selected)
    }
    guard let id = resolve(selected: sameSession ? modelHeld?.value : nil) else { return }
    let last = report
    let sameModel = last.map { last in
      sameSession && ((last.raw == raw && last.session == session) || resolve(selected: last.model) == last.model)
    } ?? false
    let stillOnReport = last != nil && modelHeld?.value == last?.model
    let modelIsNew = !sameModel || (last?.model != id && stillOnReport)
    let effective = modelIsNew ? id : last?.model ?? id
    let offered = effort.map { level in offers("effort", level, on: effective) } ?? false
    let effortIsNew = last == nil || last?.effort != effort || last?.session != session
    let nowOffered = !modelIsNew && !effortIsNew && stillOnReport && last?.effortApplied == false && offered
    guard modelIsNew || effortIsNew || nowOffered else { return }
    report = Report(session: session, raw: raw, model: effective, effort: effort, effortApplied: effort == nil || offered)

    let before = modelHeld?.value
    if modelIsNew {
      if before != id { held[id] = [:] }
      modelHeld = hold(id, .reported)
    }
    if let effort, let target = modelHeld?.value, offers("effort", effort, on: target) {
      // One already known only describes the model it switches to, never a level picked since.
      let picked = held[target]?["effort"].map { $0.source != .reported } ?? false
      if effortIsNew || before != target || (!picked && !isPending("effort")) { set("effort", effort, .reported) }
    }
    if modelIsNew { adoptWithoutModel() }
  }

  /// An effort that needs no model comes on its own.
  private mutating func heard(effort: String?, session: String?) {
    guard hasOwnEfforts, let effort, offeredEfforts(nil).contains(where: { $0.id == effort }),
      report?.effort != effort || report?.session != session
    else { return }
    report = Report(session: session, raw: "", model: "", effort: effort, effortApplied: true)
    set("effort", effort, .reported)
  }

  private func offers(_ option: String, _ value: String, on id: String) -> Bool {
    offeredEfforts(id).contains { $0.id == value }
  }

  /// Values known before the model was move onto it.
  private mutating func adoptWithoutModel() {
    guard let id = modelHeld?.value, !heldWithoutModel.isEmpty else { return }
    let model = models.first { $0.id == id }
    for (option, value) in heldWithoutModel where held[id]?[option] == nil {
      let offered = option == "fastMode" ? model?.supportsFastMode == true : offers(option, value.value, on: id)
      if offered { held[id, default: [:]][option] = value }
    }
    heldWithoutModel = [:]
  }

  private mutating func forgetModel() {
    if let id = modelHeld?.value { held[id] = nil }
    modelHeld = nil
    heldWithoutModel = [:]
  }

  private mutating func set(_ option: String, _ value: String, _ source: Source) {
    let value = hold(value, source)
    if let id = modelHeld?.value { held[id, default: [:]][option] = value } else { heldWithoutModel[option] = value }
  }

  private mutating func hold(_ value: String, _ source: Source) -> Held {
    stamps += 1
    return Held(value: value, source: source, stamp: stamps)
  }
}

// MARK: Names

extension TerminalChatOptions {
  /// Exact id, then label, then the longest listed id inside the words. A route picked here (`openrouter/…`) stays when
  /// the agent names only the model behind it.
  static func match(
    _ words: String, in models: [ChatOptions.Model], unlisted: Bool = false, unlistedRoute: Bool = false, selected: String? = nil
  ) -> String? {
    let folded = words.lowercased()
    guard !folded.isEmpty else { return nil }
    if models.isEmpty, !unlisted, !unlistedRoute { return words }
    let exact = models.first { $0.id == words } ?? models.first { $0.id.lowercased() == folded }
    let isArn = folded.hasPrefix("arn:")
    let isRoute = words.contains("/") && !isArn
    if isRoute, let exact { return exact.id }
    if !isRoute, !isArn, let selected, selected.contains("/"), !selected.lowercased().hasPrefix("arn:") {
      let upstream = models.first { $0.id == selected }?.resolvedModel ?? selected
      if undated(upstream) == undated(words) || undated(upstream).hasSuffix("/" + undated(words)) { return selected }
    }
    if let exact { return exact.id }
    let named = models.filter { $0.label.lowercased() == folded }
    if named.count == 1 { return named[0].id }
    if unlisted || (unlistedRoute && isRoute), !words.contains(where: \.isWhitespace) { return words }
    return models.filter { folded.contains($0.id.lowercased()) }.max { $0.id.count < $1.id.count }?.id
  }

  /// `claude-sonnet-5-5-20260901[1m]` as `claude-sonnet-5-5`.
  private static func undated(_ id: String) -> String {
    id.lowercased().replacing(/\[[^\]]*\]$/, with: "").replacing(/-\d{8}$/, with: "")
  }

  /// A name for a model its agent didn't list: `claude-opus-5-5[1m]` as Opus 5.5 (1M context) (model-id-label.ts).
  public static func label(_ id: String, agent: String) -> String {
    let versioned = id.replacing(/(^|[\/\-])([A-Za-z]+-)((?:[1-9]\d|\d)(?:-(?:[1-9]\d|\d))+)(?=$|[\/\-\[])/) { match in
      let version = String(match.3)
      // Only two-digit parts are a date.
      guard version.wholeMatch(of: /\d\d(?:-\d\d)+/) == nil else { return String(match.0) }
      return "\(match.1)\(match.2)\(version.replacingOccurrences(of: "-", with: "."))"
    }
    let sized = versioned.replacing(/\[(\d+[kKmM])\]$/) { " (\($0.1.uppercased()) context)" }
    let label = sized.split(whereSeparator: { $0 == "/" || $0 == "-" }).map { part -> String in
      switch part.lowercased() {
      case "gpt": "GPT"
      case "deepseek": "DeepSeek"
      default: part.count <= 3 && part.first?.isNumber == true ? part.uppercased() : part.prefix(1).uppercased() + part.dropFirst()
      }
    }.joined(separator: " ")
    return agent == "claude" ? label.replacing(/^Claude (?=[A-Za-z])/, with: "") : label
  }
}

// MARK: Catalogs

extension TerminalChatOptions {
  private static let levels: [ChatOptions.Choice] = [
    ("minimal", "Minimal"), ("low", "Low"), ("medium", "Medium"), ("high", "High"), ("xhigh", "Extra high"), ("max", "Max"), ("ultra", "Ultra"),
    ("persistent", "Persistent"),
  ].map { .init(id: $0.0, label: $0.1) }

  private static func levels(from first: String, to last: String) -> [ChatOptions.Choice] {
    guard let start = levels.firstIndex(where: { $0.id == first }), let end = levels.firstIndex(where: { $0.id == last }) else { return [] }
    return Array(levels[start...end])
  }

  private static func model(
    _ id: String, _ label: String, _ description: String? = nil, efforts: [ChatOptions.Choice], fast: Bool = false, isDefault: Bool = false
  ) -> ChatOptions.Model {
    .init(id: id, label: label, description: description, isDefault: isDefault, efforts: efforts, supportsFastMode: fast)
  }

  /// What each agent runs until the computer lists its own models.
  private static let seeds: [String: [ChatOptions.Model]] = [
    "claude": [
      model("fable", "Fable", "Most capable for the hardest, longest-running tasks", efforts: levels(from: "low", to: "max")),
      model("opus", "Opus", "Best for everyday, complex tasks", efforts: levels(from: "low", to: "max"), fast: true),
      model("sonnet", "Sonnet", "Efficient for routine tasks", efforts: levels(from: "low", to: "max")),
      model("haiku", "Haiku", "Fastest for quick answers", efforts: levels(from: "low", to: "max")),
    ],
    "codex": [
      model("gpt-5.6-sol", "GPT-5.6 Sol", efforts: levels(from: "minimal", to: "ultra")),
      model("gpt-5.6-terra", "GPT-5.6 Terra", efforts: levels(from: "minimal", to: "ultra")),
      model("gpt-5.6-luna", "GPT-5.6 Luna", efforts: levels(from: "minimal", to: "max")),
      model("gpt-5.5", "GPT-5.5", efforts: levels(from: "minimal", to: "xhigh")),
      model("gpt-5.2-codex", "GPT-5.2 Codex", efforts: levels(from: "minimal", to: "xhigh")),
    ],
    "grok": [
      model("grok-4.7", "Grok 4.7", "xAI's latest frontier model", efforts: levels(from: "low", to: "xhigh"), isDefault: true),
      model("grok-4.6", "Grok 4.6", "xAI's previous frontier model", efforts: levels(from: "low", to: "xhigh")),
      model("grok-4.5", "Grok 4.5", "An earlier xAI frontier model", efforts: levels(from: "low", to: "high")),
    ],
    // Their models depend on the keys they have.
    "muse": [], "omp": [],
  ]

  private static let unknownModelEfforts: [String: [ChatOptions.Choice]] = [
    "claude": levels(from: "low", to: "max"),
    "codex": levels(from: "minimal", to: "persistent"),
    "grok": levels(from: "low", to: "xhigh"),
    "muse": levels(from: "minimal", to: "ultra"),
    "omp": [.init(id: "off", label: "Off")] + levels(from: "minimal", to: "max") + [.init(id: "auto", label: "Auto")],
  ]

  /// The computer's own list, or nil when it only stands in for one (native-chat-discovered-catalog-models.ts).
  static func models(discovered json: JSONValue) -> [ChatOptions.Model]? {
    guard json["success"]?.boolValue == true, json["catalogOrigin"]?.stringValue == "probe" else { return nil }
    let known = Set(levels(from: "low", to: "max").map(\.id))
    let models = (json["models"]?.arrayValue ?? []).compactMap { row -> ChatOptions.Model? in
      guard let id = row["id"]?.stringValue, !id.isEmpty, row["hidden"]?.boolValue != true else { return nil }
      let offered = Set((row["thinkingLevels"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue })
      return .init(
        id: id, label: row["label"]?.stringValue ?? id, description: row["description"]?.stringValue,
        isDefault: row["isDefault"]?.boolValue ?? false, efforts: levels.filter { known.contains($0.id) && offered.contains($0.id) },
        supportsFastMode: row["supportsFastMode"]?.boolValue ?? false, resolvedModel: row["resolvedModel"]?.stringValue)
    }
    return models.isEmpty ? nil : models
  }

  /// Codex and Muse offer no list; Claude's is asked for as its menu opens, since listing runs the agent; the others are wrong without it.
  public var listsUpFront: Bool { agent == "grok" || agent == "omp" }
  public var canList: Bool { agent != "codex" && agent != "muse" }
}
