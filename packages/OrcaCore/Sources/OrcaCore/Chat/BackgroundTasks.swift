import Foundation

/// Work a chat's agent left running: a subagent, a shell, a monitor (background-task-roster.ts).
public struct BackgroundTask: Sendable, Equatable, Identifiable {
  /// What it is doing now, beside its name.
  public enum Detail: Sendable, Equatable {
    case tool(name: String, input: String?)
    case message(String)
    case role(String)
    /// Its own work is over; only what it started still runs.
    case monitoring
    /// Silent since its last word.
    case noUpdate
    /// A host that says only the state.
    case needsApproval, failed
  }

  /// What a stop names.
  public var id: String
  /// `agent`, `workflow`, `command`, `monitor`, `unknown`.
  public var kind: String
  /// Empty when it said no name of its own.
  public var label: String
  /// `working`, `monitoring`, `waiting`, `blocked`, `idle`, `unverifiable`.
  public var state: String?
  /// Host epoch milliseconds.
  public var startedAt: Double?
  /// Its last sign of life, host epoch milliseconds.
  public var observedAt: Double?
  public var totalTokens: Int?
  public var stoppable: Bool
  public var detail: Detail?
  /// How many tasks it runs under.
  public var depth = 0
}

/// Everything running in a chat's background, as one frame says it.
struct BackgroundTaskRoster {
  /// Owners before what they own, in the order the strip groups them. Finished work is the transcript's to tell.
  var tasks: [BackgroundTask] = []
  /// Some running work isn't listed.
  var isIncomplete = false
  /// One Stop for all of it.
  var stopsAll = false

  init(_ json: JSONValue) {
    guard json["state"]?.stringValue == "monitoring" else { return }
    let targeted = json["supportsTaskStop"]?.boolValue == true
    isIncomplete = json["incomplete"]?.boolValue == true
    if let children = json["children"]?.arrayValue {
      tasks = Self.sorted(
        LineageBranch.build(children.compactMap(Child.init), id: \.id, parent: \.parent).flatMap(Self.running)
      ).flatMap { Self.flat($0, depth: 0, targeted: targeted) }
    } else {
      let listed = (json["tasks"]?.arrayValue ?? []).compactMap { Self.legacy($0, targeted: targeted) }
      tasks = Self.order(listed, kind: \.kind, startedAt: { $0.startedAt ?? 0 }, id: \.id)
    }
    stopsAll = (!tasks.isEmpty || isIncomplete) && (json["supportsStopAll"]?.boolValue ?? !targeted)
  }

  // MARK: The host's own records

  private struct Child: Sendable {
    let json: JSONValue
    let id: String

    init?(_ json: JSONValue) {
      guard let id = json["id"]?.stringValue else { return nil }
      self.id = id
      self.json = json
    }

    var parent: String? { json["parentChildWorkId"]?.stringValue }
    var kind: String { json["kind"]?.stringValue ?? "unknown" }
    var startedAt: Double { json["firstObservedAt"]?.doubleValue ?? 0 }
    var isSettled: Bool { json["membership"]?.stringValue == "settled" }
    var state: String { json["state"]?.stringValue ?? "unverifiable" }
    var handle: String? { json["providerId"]?.stringValue }
  }

  private typealias Branch = LineageBranch<Child>

  /// A finished task gives its place to what it left running.
  private static func running(_ branch: Branch) -> [Branch] {
    branch.entry.isSettled ? branch.children.flatMap(running) : [branch]
  }

  private static func sorted(_ branches: [Branch]) -> [Branch] {
    order(branches, kind: \.entry.kind, startedAt: \.entry.startedAt, id: \.entry.id)
  }

  private static func order<Row>(
    _ rows: [Row], kind: (Row) -> String, startedAt: (Row) -> Double, id: (Row) -> String
  ) -> [Row] {
    let kinds = ["agent", "command", "monitor", "workflow"]
    func key(_ row: Row) -> (Int, Double, String) { (kinds.firstIndex(of: kind(row)) ?? kinds.count, startedAt(row), id(row)) }
    return rows.sorted { key($0) < key($1) }
  }

  private static func flat(_ branch: Branch, depth: Int, targeted: Bool) -> [BackgroundTask] {
    let child = branch.entry
    let state = displayState(branch)
    let label = name(
      child.json, role: child.json["agentType"]?.stringValue, kind: child.kind, id: child.handle ?? child.id)
    let task = BackgroundTask(
      id: child.handle ?? child.id, kind: child.kind, label: label, state: state,
      startedAt: child.startedAt, observedAt: child.json["observedAt"]?.doubleValue,
      totalTokens: child.json["totalTokens"]?.intValue,
      stoppable: targeted && !child.isSettled && child.handle != nil && child.json["stoppable"]?.boolValue == true,
      detail: detail(child, state: state, label: label), depth: depth)
    return [task] + branch.children.flatMap { flat($0, depth: depth + 1, targeted: targeted) }
  }

  /// An agent that has finished its own part goes on while something it started does.
  private static func displayState(_ branch: Branch) -> String {
    let own = branch.entry.state
    guard branch.entry.isSettled || own == "done" || own == "idle" else { return own }
    let below = live(under: branch)
    if below.contains(where: { $0.state == "waiting" }) { return "waiting" }
    if below.contains(where: { $0.kind == "agent" }) { return "working" }
    return below.isEmpty ? "idle" : "monitoring"
  }

  private static func live(under branch: Branch) -> [Child] {
    branch.children.flatMap { child in
      (child.entry.isSettled || ["done", "idle"].contains(child.entry.state) ? [] : [child.entry]) + live(under: child)
    }
  }

  private static func detail(_ child: Child, state: String, label: String) -> BackgroundTask.Detail? {
    func messageOrRole() -> BackgroundTask.Detail? {
      if let text = child.json["lastMessage"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
        return .message(text)
      }
      return role()
    }
    func role() -> BackgroundTask.Detail? {
      guard child.kind == "agent" else { return nil }
      let type = child.json["agentType"]?.stringValue?.trimmingCharacters(in: .whitespaces) ?? ""
      return type.isEmpty || type == "unknown" || type == "default" || label.hasPrefix(type) ? nil : .role(type)
    }
    switch state {
    case "unverifiable": return .noUpdate
    case "monitoring": return child.kind == "agent" ? .monitoring : nil
    case "working", "waiting":
      guard let tool = child.json["operation"]?["toolName"]?.stringValue else { return messageOrRole() }
      return .tool(name: tool, input: child.json["operation"]?["input"]?.stringValue)
    case "blocked": return messageOrRole()
    default: return role()
    }
  }

  // MARK: A host that lists only tasks

  private static func legacy(_ json: JSONValue, targeted: Bool) -> BackgroundTask? {
    guard let id = json["id"]?.stringValue else { return nil }
    let state = json["state"]?.stringValue
    let kind = json["kind"]?.stringValue ?? "unknown"
    return BackgroundTask(
      id: id, kind: kind, label: usable(json["description"]) ?? usable(json["name"]) ?? "", state: state,
      startedAt: json["startedAt"]?.doubleValue, observedAt: nil, totalTokens: json["totalTokens"]?.intValue,
      stoppable: targeted && json["stoppable"]?.boolValue != false,
      detail: state == "waiting" ? .needsApproval : state == "blocked" ? .failed : state == "unverifiable" ? .noUpdate : nil)
  }

  // MARK: Names

  private static func usable(_ value: JSONValue?) -> String? {
    guard let text = value?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
      !["unknown", "untitled", "task", "subagent"].contains(text.lowercased())
    else { return nil }
    return text
  }

  /// A nameless agent goes by its role and the end of its id, so two of them stay apart.
  private static func name(_ json: JSONValue, role: String?, kind: String, id: String) -> String {
    let own = json["name"]?.stringValue == role ? nil : usable(json["name"])
    if let label = usable(json["description"]) ?? own { return label }
    let fallback = role.flatMap { usable(.string($0)) } ?? ""
    guard kind == "agent", !fallback.isEmpty, let tail = id.split(separator: "-").last?.suffix(12) else { return fallback }
    return "\(fallback) (\(tail))"
  }
}
