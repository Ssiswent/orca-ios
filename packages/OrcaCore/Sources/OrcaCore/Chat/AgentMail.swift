import Foundation

/// A message between agents: a worker started or handed work, its report, another agent's mail
/// (agent-session-message-source.ts, agent-message-presentation.ts).
public struct AgentMail: Sendable, Equatable {
  public struct Sender: Sendable, Equatable {
    public var address: String
    public var terminal: String?
    public var sessionId: String?
    /// What Orca called it when it wrote; nil when it had no name.
    public var name: String?
    public var agent: String?
    public var relation: String?
    public var isBot = false
    public var computer: String?

    init(address: String) {
      self.address = address
      sessionId = address.hasPrefix(AgentMail.sessionPrefix) ? String(address.dropFirst(AgentMail.sessionPrefix.count)) : nil
    }

    init?(_ json: JSONValue?) {
      guard let party = json?["party"], let address = party["address"]?.stringValue, !address.isEmpty else {
        // A worker recorded before senders carried an address still has its name.
        guard let name = json?["name"]?.stringValue ?? json?["agent"]?.stringValue else { return nil }
        self.init(address: "")
        self.name = name
        agent = json?["agent"]?.stringValue
        return
      }
      self.init(address: address)
      terminal = party["terminalHandle"]?.stringValue
      sessionId = party["orcaSessionId"]?.stringValue ?? sessionId
      name = json?["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
      agent = json?["agent"]?.stringValue.flatMap { $0 == "unknown" ? nil : $0 }
      relation = json?["relation"]?.stringValue
      isBot = json?["bot"]?.boolValue ?? false
      computer = json?["host"]?.stringValue
    }

    /// Its name, or what its address calls it: a script's own name, a dispatch's id, a chat's short id.
    public var shownName: String? {
      if let name { return name }
      guard !address.isEmpty, address != "unknown" else { return nil }
      let parts = Self.parts(address)
      if parts.own.hasPrefix(AgentMail.sessionPrefix) {
        return String(parts.own.dropFirst(AgentMail.sessionPrefix.count).prefix(8)) + parts.suffix
      }
      for lead in ["dispatch:", "run:"] where parts.own.hasPrefix(lead) { return String(parts.own.dropFirst(lead.count)) + parts.suffix }
      return address
    }

    /// Equal for senders a card draws alike: a terminal's address alone can stand for the agents that used it in turn.
    public var key: String {
      [address, terminal, sessionId, name, agent, isBot ? "bot" : nil, computer].map { $0 ?? "" }.joined(separator: "\u{0}")
    }

    /// The dispatch its address names.
    public var dispatchId: String? { address.hasPrefix("dispatch:") ? String(address.dropFirst("dispatch:".count)) : nil }

    /// What ties its messages together (agent-sender-resolution.ts).
    public var identities: [String] {
      [address, sessionId.map { AgentMail.sessionPrefix + $0 }, terminal].compactMap { $0 }.filter { !$0.isEmpty }
    }

    /// A script or tool that named itself, not one of Orca's agents.
    public var isScript: Bool {
      let own = Self.parts(address).own
      return !isBot && computer == nil && agent == nil && sessionId == nil && !own.isEmpty && !own.contains(" ")
        && !["orca:items", "orca:background-wake", "unknown"].contains(own)
        && !["term_", "structured_", "dispatch:", "run:", AgentMail.sessionPrefix].contains(where: own.hasPrefix)
    }

    /// `<address> on <computer>` names a paired computer's sender.
    private static func parts(_ address: String) -> (own: String, suffix: String) {
      guard let at = address.range(of: " on "), at.lowerBound > address.startIndex else { return (address, "") }
      return (String(address[..<at.lowerBound]), String(address[at.lowerBound...]))
    }
  }

  public enum Heading: Sendable, Equatable {
    case started, reopened, followedUp, handedOff, startedAgent, task, coordinator, worker, message
    /// Orca's word that a bot's items changed.
    case itemUpdate(owner: String?)

    /// It names who received it rather than who sent it.
    public var namesRecipient: Bool { self == .followedUp || self == .handedOff }
    public var isWorker: Bool { [.worker, .started, .reopened, .followedUp].contains(self) }
  }

  /// One message of several that came together.
  public struct Letter: Sendable, Equatable, Identifiable {
    public var id: String
    public var sender: Sender
    /// `worker_done`, `question`…, as its header names it.
    public var type: String?
    public var subject: String
    public var body: String
  }

  public var heading: Heading
  public var senders: [Sender]
  /// The dispatch a start or a report is about.
  public var dispatchId: String?
  /// What it says, without Orca's instructions to the receiving agent.
  public var text: String
  /// Set when several messages came as one.
  public var letters: [Letter] = []

  static let sessionPrefix = "orca_session_id:"

  init?(_ body: JSONValue) {
    switch body["kind"]?.stringValue {
    case "agent-start":
      var worker = Sender(body["worker"])
      if worker?.agent == nil { worker?.agent = body["agent"]?.stringValue }
      senders = worker.map { [$0] } ?? []
      dispatchId = body["dispatchId"]?.stringValue
      text = body["task"]?.stringValue ?? ""
      let followUp = body["followUp"].flatMap { $0 == .null ? nil : $0 }
      heading = followUp.map { $0["reopened"]?.boolValue == true ? .reopened : .followedUp } ?? .started
    case "agent-handoff":
      senders = Sender(body["agent"]).map { [$0] } ?? []
      text = body["task"]?.stringValue ?? ""
      heading = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .startedAgent : .handedOff
    case "message":
      guard let from = body["from"], from["kind"]?.stringValue == "agent" else { return nil }
      // A letter names its sender by place, so an unreadable one keeps its own.
      let listed = (from["senders"]?.arrayValue ?? []).map(Sender.init)
      senders = listed.compactMap { $0 }
      let texts = (body["blocks"]?.arrayValue ?? []).filter { $0["type"]?.stringValue == "text" }.compactMap { $0["text"]?.stringValue }
      let whole = texts.joined(separator: "\n\n")
      let source = from["orchestration"]
      let kind = source?["message"]?.stringValue
      let mail = kind == "mail-notice" ? source?["messages"]?.arrayValue ?? [] : []
      dispatchId = kind == "task" ? nil : source?["dispatchId"]?.stringValue
      text = whole
      heading = .message
      if kind == "task" {
        heading = .task
        text = Self.taskBody(whole) ?? whole
      } else if !mail.isEmpty {
        if mail.allSatisfy({ $0["from"]?.stringValue == "orca:items" }) {
          heading = .itemUpdate(owner: source?["itemOwner"]?["name"]?.stringValue)
        } else if !senders.isEmpty, senders.allSatisfy({ $0.relation == "coordinator" }) {
          heading = .coordinator
        } else if !senders.isEmpty, senders.allSatisfy({ $0.relation == "worker" }) {
          heading = .worker
        }
        let read = mail.map { member -> Letter in
          let from = member["from"]?.stringValue ?? ""
          let fields = texts.count == 1 ? Self.fields(member["content"], in: texts[0]) : nil
          // The place counts only while a sender at the letter's own address is there; older mail has none.
          let placed = member["senderIndex"]?.intValue.flatMap { listed.indices.contains($0) ? listed[$0] : nil }
          let sender = placed?.address == from ? placed : senders.first { $0.address == from }
          return Letter(
            id: member["messageId"]?.stringValue ?? UUID().uuidString, sender: sender ?? Sender(address: from),
            type: fields?.type, subject: fields?.subject ?? "", body: fields?.body ?? "")
        }
        let parts = read.map { [$0.subject, $0.body].filter { !$0.isEmpty }.joined(separator: "\n\n") }
        if !parts.contains("") {
          let named = Set(read.map(\.sender.key)).count > 1
          text = zip(read, parts).map { letter, part in
            named ? "**\(letter.sender.shownName ?? letter.sender.address)**\n\n\(part)" : part
          }.joined(separator: "\n\n---\n\n")
        }
        if read.count > 1 { letters = read }
      }
    default: return nil
    }
  }

  /// The first line with words, Markdown marks dropped (agent-message-preview-line.ts).
  public var preview: String {
    if let first = letters.first, !first.subject.isEmpty { return first.subject }
    return Self.firstLine(text)
  }

  public static func firstLine(_ text: String) -> String {
    var fence: String?
    for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
      let line = raw.trimmingCharacters(in: .whitespaces)
      if let open = fence {
        if line.hasPrefix(open) { fence = nil }
        continue
      }
      if line.hasPrefix("```") || line.hasPrefix("~~~") {
        fence = String(line.prefix(3))
        continue
      }
      let plain = plainLine(line)
      if plain.contains(where: { $0.isLetter || $0.isNumber }) {
        return plain.count > 200 ? String(plain.prefix(200)).trimmingCharacters(in: .whitespaces) + "…" : plain
      }
    }
    return ""
  }

  static func plainLine(_ line: String) -> String {
    var line = line
    for (pattern, with) in [
      (#"^(?:#{1,6}|>+|[-*+]|\d+[.)])\s+"#, ""), (#"^\[!\w+\]\s*"#, ""), (#"^\[[ xX]\]\s+"#, ""),
      (#"!?\[([^\]]*)\]\((?:[^()]|\([^()]*\))*\)"#, "$1"), (#"\[\^[^\]]+\]"#, ""),
      (#"(\*\*|~~|__)(?=[^\s*/_])(.+?)(?<=[^\s*/_])\1"#, "$2"), (#"`+([^`]+)`+"#, "$1"),
      (#"(^|[^\w*])\*(?=[\p{L}\p{N}])([^*]*?[\p{L}\p{N}])\*(?![\w*])"#, "$1$2"), (#"\s+"#, " "),
    ] {
      line = line.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
    }
    return line.trimmingCharacters(in: .whitespaces)
  }

  /// A dispatched task's own words follow Orca's brief to the worker.
  static func taskBody(_ text: String) -> String? {
    guard text.prefix(400).contains("You are working inside Orca, a multi-agent IDE."),
      let marker = text.range(of: #"(?m)^=== TASK ===\r?$\n?"#, options: .regularExpression)
    else { return nil }
    return String(text[marker.upperBound...])
      .replacingOccurrences(of: #"\n</pasted_content[^>]*>\s*$"#, with: "", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// A message's parts by the host's own offsets, which count UTF-16 units.
  private static func fields(_ content: JSONValue?, in text: String) -> (type: String?, subject: String, body: String)? {
    func field(_ key: String) -> String? {
      guard let bounds = content?[key]?.arrayValue, bounds.count == 2, let start = bounds[0].intValue, let end = bounds[1].intValue,
        start >= 0, end >= start, end <= text.utf16.count, let range = Range(NSRange(location: start, length: end - start), in: text)
      else { return nil }
      return String(text[range])
    }
    guard let subject = field("subject") else { return nil }
    var parts: [String] = []
    if let body = field("body"), !body.isEmpty { parts.append(body) }
    // Orca's instructions to the receiving agent travel as the payload; they are not for people.
    if let payload = field("payload"), !payload.isEmpty, !payload.hasPrefix(#"{"botRequest":"#) {
      parts.append("~~~~~~\n\(payload)\n~~~~~~")
    }
    var type: String?
    if let start = content?["subject"]?.arrayValue?.first?.intValue, let range = Range(NSRange(location: 0, length: start), in: text) {
      let lead = text[range].split(separator: "\n", omittingEmptySubsequences: false)
      if lead.count >= 2, let match = lead[lead.count - 2].firstMatch(of: /\(([a-z_]+)\) ────$/) { type = String(match.1) }
    }
    return (
      type,
      subject.replacingOccurrences(of: #"^(?:[ \t]*re:(?=\s|$)){2,}[ \t]?"#, with: "Re: ", options: [.regularExpression, .caseInsensitive])
        .trimmingCharacters(in: .whitespaces), parts.joined(separator: "\n\n")
    )
  }
}

extension ChatWorker {
  /// The chat's own worker a message is about: the dispatch it names, else the newest its sender had started by
  /// then. Matched by id or address, never by name (agent-message-dispatch.ts).
  public static func about(_ mail: AgentMail, at time: Double, in workers: [ChatWorker]) -> ChatWorker? {
    if [.started, .reopened, .followedUp].contains(mail.heading) { return workers.first { $0.id == mail.dispatchId } }
    var found: ChatWorker?
    for sender in mail.senders {
      let exact = sender.address.hasPrefix("dispatch:") ? workers.first { "dispatch:\($0.id)" == sender.address } : nil
      let own = workers.filter { ($0.address != nil && $0.address == sender.address) || ($0.sessionId != nil && $0.sessionId == sender.sessionId) }
        .filter { ($0.startedAt ?? 0) <= time }.max { ($0.startedAt ?? 0) < ($1.startedAt ?? 0) }
      guard let worker = exact ?? own, found == nil || found?.id == worker.id else { return nil }
      found = worker
    }
    return found
  }
}
