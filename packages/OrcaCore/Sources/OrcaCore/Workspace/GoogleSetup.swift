import Foundation

/// One card of a bot's Google setup (shared/google/google-setup-card.ts): the run it belongs to and what it asked.
public struct GoogleSetupCard: Sendable, Equatable {
  /// `path`, `account`, `services`, `progress`, `step`, `connect`, `connected`.
  public var card: String
  public var botId: String
  public var runId: String

  init?(_ json: JSONValue) {
    guard let botId = json["botId"]?.stringValue, let runId = json["runId"]?.stringValue, let card = json["card"]?.stringValue,
      ["path", "account", "services", "progress", "step", "connect", "connected"].contains(card),
      json["step"].map({ $0.stringValue.flatMap(GoogleSetupRun.Step.init) != nil }) ?? true
    else { return nil }
    self.botId = botId
    self.runId = runId
    self.card = card
  }

  /// A setup draws as one card, its newest row.
  public var key: String { "\(botId):\(runId)" }
}

/// A bot's Google setup as its host records it (shared/google/google-setup-run.ts).
public struct GoogleSetupRun: Sendable, Equatable {
  public enum Step: String, Sendable, CaseIterable {
    case account, project, apis, branding, links, publish, client, connect
  }
  public enum Service: String, Sendable, CaseIterable {
    case gmail, calendar, files

    var apis: [String] { self == .files ? ["drive", "docs", "sheets"] : [rawValue] }
  }

  public struct StepState: Sendable, Equatable {
    /// `pending`, `active`, `needs-user`, `done`, `failed`, `skipped`.
    public var status: String
    public var note: String?
  }

  public var id: String
  public var botId: String
  /// `running`, `done`, `failed`, `cancelled`.
  public var state: String
  /// `do-it-for-me`, `guide-here`, `guide-browser`, `unchosen`.
  public var mode: String
  public var personStep: Step?
  public var steps: [Step: StepState]
  public var account: String?
  public var accounts: [String]
  /// `work`, `personal`.
  public var kind: String?
  public var services: [Service]
  public var answers: [String: [String]]
  public var keyMissed: Bool
  public var cardCopies: [String: Int]

  init?(_ json: JSONValue) {
    guard let id = json["id"]?.stringValue, let botId = json["botId"]?.stringValue, let state = json["state"]?.stringValue,
      let mode = json["mode"]?.stringValue
    else { return nil }
    self.id = id
    self.botId = botId
    self.state = state
    self.mode = mode
    personStep = json["personStep"]?.stringValue.flatMap(Step.init)
    steps = [:]
    for step in Step.allCases {
      guard let entry = json["steps"]?[step.rawValue], let status = entry["status"]?.stringValue else { continue }
      steps[step] = StepState(status: status, note: entry["note"]?.stringValue?.nonEmpty)
    }
    account = json["account"]?.stringValue
    accounts = (json["accounts"]?.arrayValue ?? []).compactMap(\.stringValue)
    kind = json["kind"]?.stringValue
    services = Self.services(json["services"])
    answers = (json["answers"]?.objectValue ?? [:]).compactMapValues { answer in
      answer["values"]?.arrayValue.map { $0.compactMap(\.stringValue) }
    }
    keyMissed = json["keyMissed"]?.objectValue != nil
    cardCopies = (json["cardCopies"]?.objectValue ?? [:]).compactMapValues(\.intValue)
  }

  static func services(_ json: JSONValue?) -> [Service] {
    let names = Set((json?.arrayValue ?? []).compactMap(\.stringValue))
    return Service.allCases.filter { names.contains($0.rawValue) }
  }

  public func status(_ step: Step) -> String { steps[step]?.status ?? "pending" }
  func isOver(_ step: Step) -> Bool { ["done", "skipped"].contains(status(step)) }

  public var isActive: Bool { state == "running" }
  public var current: Step? { Step.allCases.first { !isOver($0) } }
  /// Every step not skipped.
  public var shownSteps: [Step] { Step.allCases.filter { status($0) != "skipped" } }

  /// A stopped run waits on nobody, so its open step reads as not started.
  public func shownStatus(_ step: Step) -> String {
    let status = status(step)
    return state == "cancelled" && (status == "active" || status == "needs-user") ? "pending" : status
  }

  /// The person, not the bot, does this step.
  public func isPersons(_ step: Step) -> Bool { mode != "do-it-for-me" || personStep == step }
  private func isPersonsTurn(_ step: Step) -> Bool {
    status(step) == "needs-user" || (status(step) == "active" && isPersons(step))
  }

  /// A choice made before the bot started in Google Cloud can still change.
  public var isChangeable: Bool { isActive && status(.project) == "pending" }
  public var answeredServices: [Service]? { answers["services"].map { values in Service.allCases.filter { values.contains($0.rawValue) } } }

  /// The client isn't made yet, so a key could still arrive.
  private var awaitsKey: Bool { isActive && !isOver(.client) }
  private var awaitsPath: Bool {
    awaitsKey && !keyMissed && answers["path"] == nil && mode != "do-it-for-me"
      && !Step.allCases.contains { $0 != .connect && isPersonsTurn($0) }
  }

  /// The card that holds what the owner must press now (google-setup-waiting-card.ts).
  private var waiting: (card: String, step: Step?)? {
    guard isActive else { return nil }
    let clientDone = isOver(.client)
    if keyMissed, !clientDone { return ("progress", nil) }
    let handed = Step.allCases.first { $0 != .connect && isPersonsTurn($0) }
    if handed == nil || handed == .account, !clientDone, !awaitsPath, account == nil, answers["account"] == nil, accounts.count > 1 {
      return ("account", nil)
    }
    if let handed { return ("step", handed) }
    if clientDone { return ("connect", nil) }
    if awaitsPath { return ("path", nil) }
    return answers["services"] == nil && cardCopies["services"] != nil ? ("services", nil) : nil
  }

  /// The step the bot does now, which the owner may take.
  public var takeable: Step? {
    guard isActive, let current, current != .connect, status(current) != "needs-user", !isPersons(current) else { return nil }
    return current
  }

  /// One signed-in account is used without asking; this switches it.
  public var canSwitchAccount: Bool { status(.account) == "done" && accounts.count <= 1 && isChangeable }

  // MARK: The one card

  public enum Choice: Sendable, Equatable { case account, services }

  public enum Face: Sendable, Equatable {
    case path, account, services, progress, connected, stopped
    case step(Step, GoogleSetupBlocker?)
    case stuck(GoogleSetupBlocker)
    case connect(GoogleSetupBlocker?)
  }

  /// What the setup's card shows now (mobile-google-setup-face.ts). `changing` is a choice opened again.
  public func face(_ card: GoogleSetupCard, blocker: GoogleSetupBlocker?, changing: Choice? = nil) -> Face {
    if card.card == "connected" { return .connected }
    if let blocker, blocker.kind == "stopped" || blocker.kind == "paused" || (awaitsKey && blocker.isConnect) { return .stuck(blocker) }
    let waiting = waiting
    let signIn = blocker.flatMap { $0.isConnect ? $0 : nil }
    if (waiting?.card ?? card.card) == "connect", signIn != nil || (status(.connect) != "done" && isActive) { return .connect(signIn) }
    guard isActive else { return state == "done" ? .connected : .stopped }
    if let changing, isChangeable { return changing == .account ? .account : .services }
    if waiting?.card == "path" || (card.card == "path" && answers["path"] == nil) { return .path }
    if waiting?.card == "account" { return .account }
    if waiting?.card == "step", let step = waiting?.step { return .step(step, signIn) }
    if waiting?.card == "services" || (card.card == "services" && answeredServices == nil) { return .services }
    return .progress
  }

  /// Which copy of the card an answer is about, so a stale one is refused.
  func copy(of card: String, _ values: [String]) -> Int {
    guard card == "step" else { return cardCopies[card] ?? 0 }
    guard values.count > 1, values[0] == "take-over" || values[0] == "done" else { return cardCopies["progress"] ?? 0 }
    return cardCopies[values[1] == "connect" ? "connect" : "step:\(values[1])"] ?? 0
  }
}

/// Where the setup is stuck, and what gets it going (shared/google/google-setup-blocker.ts).
public struct GoogleSetupBlocker: Sendable, Equatable {
  public struct Action: Sendable, Equatable {
    public var id: String
    public var services: [GoogleSetupRun.Service]
    public var email: String?
    public var step: GoogleSetupRun.Step?

    /// The answer it records, or nil when it acts on the computer or a sign-in.
    public func answer(_ run: GoogleSetupRun) -> (card: String, values: [String])? {
      switch id {
      case "make-new-key": return ("step", ["redo", "client"])
      case "continue-without":
        let left = run.services.filter { !services.contains($0) }
        return left.isEmpty ? nil : ("services", left.map(\.rawValue))
      case "keep-account": return email.map { ("account", [$0]) }
      case "continue": return ("step", ["resume"])
      case "start-over": return ("step", ["start-over"])
      case "let-me": return step.map { ("step", ["let-me", $0.rawValue]) }
      case "done": return step.map { ("step", ["done", $0.rawValue]) }
      default: return nil
      }
    }
  }

  public var kind: String
  public var step: GoogleSetupRun.Step?
  public var reason: String?
  public var note: String?
  public var keyProject: String?
  public var project: String?
  public var signedIn: String?
  public var wanted: String?
  public var email: String?
  public var services: [GoogleSetupRun.Service]
  public var actions: [Action]

  private static let kinds: Set<String> = [
    "stopped", "paused", "needs-user", "no-key", "key-gone", "key-other-project", "other-account", "signed-out", "needs-permission",
    "api-off", "admin-blocked", "check-failed",
  ]
  private static let actionIds: Set<String> = [
    "make-new-key", "import-key", "allow", "continue-without", "keep-account", "sign-in-again", "turn-on", "copy-for-admin",
    "check-again", "continue", "start-over", "let-me", "done",
  ]

  /// One a newer host words reads as none; its unknown buttons are left off.
  init?(_ json: JSONValue) {
    guard let kind = json["kind"]?.stringValue, Self.kinds.contains(kind), let actions = json["actions"]?.arrayValue else { return nil }
    self.kind = kind
    step = json["step"]?.stringValue.flatMap(GoogleSetupRun.Step.init)
    reason = json["reason"]?.stringValue?.nonEmpty
    note = json["note"]?.stringValue?.nonEmpty
    keyProject = json["keyProjectId"]?.stringValue
    project = json["projectId"]?.stringValue
    signedIn = json["signedIn"]?.stringValue
    wanted = json["wanted"]?.stringValue
    email = json["email"]?.stringValue
    services = GoogleSetupRun.services(json["services"])
    self.actions = actions.compactMap { action in
      guard let id = action["id"]?.stringValue, Self.actionIds.contains(id) else { return nil }
      return Action(
        id: id, services: GoogleSetupRun.services(action["services"]), email: action["email"]?.stringValue,
        step: action["step"]?.stringValue.flatMap(GoogleSetupRun.Step.init))
    }
  }

  /// Shown on the sign-in card: the key, and the account once signed in.
  var isConnect: Bool { !["stopped", "paused", "needs-user"].contains(kind) }
  /// Waits on something outside the owner; the rest failed.
  public var isAmber: Bool { ["paused", "needs-user", "other-account", "signed-out", "needs-permission", "api-off"].contains(kind) }
}

public struct GoogleSetupReading: Sendable, Equatable {
  public var run: GoogleSetupRun?
  public var blocker: GoogleSetupBlocker?

  init(_ json: JSONValue) {
    run = json["run"].flatMap(GoogleSetupRun.init)
    blocker = json["blocker"].flatMap(GoogleSetupBlocker.init)
  }
}

public struct GoogleStatus: Sendable, Equatable {
  public var clientId: String?
  public var accounts: [(email: String, ready: [GoogleSetupRun.Service])]

  public static func == (a: Self, b: Self) -> Bool {
    a.clientId == b.clientId && a.accounts.map(\.email) == b.accounts.map(\.email) && a.accounts.map(\.ready) == b.accounts.map(\.ready)
  }

  init(_ json: JSONValue) {
    clientId = json["client"]?["clientId"]?.stringValue
    accounts = (json["accounts"]?.arrayValue ?? []).compactMap { account in
      guard let email = account["email"]?.stringValue else { return nil }
      let entries = account["services"]?.arrayValue ?? []
      // A choice counts once every one of its services is ready.
      let ready = GoogleSetupRun.Service.allCases.filter { choice in
        let own = entries.filter { choice.apis.contains($0["service"]?.stringValue ?? "") }
        return !own.isEmpty && own.allSatisfy { $0["state"]?.stringValue == "ready" }
      }
      return (email, ready)
    }
  }
}

extension HostAPI {
  public func googleSetup(botId: String) async throws -> GoogleSetupReading {
    GoogleSetupReading(try await connection.request("bots.googleSetup.read", ["botId": .string(botId)]))
  }

  /// Records the owner's answer and tells the bot, with no message in the chat.
  public func answerGoogleSetup(_ run: GoogleSetupRun, card: String, values: [String], anyCopy: Bool = false) async throws -> GoogleSetupReading {
    var params: [String: JSONValue] = [
      "botId": .string(run.botId), "card": .string(card), "values": .array(values.map(JSONValue.string)), "runId": .string(run.id),
    ]
    if !anyCopy { params["copy"] = .number(Double(run.copy(of: card, values))) }
    return GoogleSetupReading(try await connection.request("bots.googleSetup.answer", .object(params)))
  }

  /// `check` asks Google again rather than reading what is known.
  public func googleStatus(check: Bool = false) async throws -> GoogleStatus {
    GoogleStatus(try await connection.request("google.status", check ? ["check": true] : [:]))
  }
}
