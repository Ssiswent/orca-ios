import Foundation

/// One finding of the safety check (shared/bots/bot-package.ts BotShareFlag).
public struct BotShareFlag: Sendable, Equatable {
  public enum Kind: String, Sendable, CaseIterable {
    case secret
    case pipeToShell = "pipe-to-shell"
    case sudo
    case sendsFile = "sends-file"
    case hiddenUnicode = "hidden-unicode"
    case runnable
  }

  /// A package path, or a field of its manifest: `bot.json#schedules.0.prompt`.
  public var place: String
  public var line: Int?
  public var kind: Kind

  /// A kind this app doesn't know is dropped, not the rest.
  init?(_ json: JSONValue) {
    guard let place = json["where"]?.stringValue, let kind = json["kind"]?.stringValue.flatMap(Kind.init) else { return nil }
    self.place = place
    self.kind = kind
    line = json["line"]?.intValue
  }
}

/// A file of a shared bot, exactly as it goes out; no text when it isn't text.
public struct BotShareFile: Sendable, Equatable {
  public struct Flag: Sendable, Equatable {
    public var kind: BotShareFlag.Kind
    public var line: Int
  }

  public var path: String
  public var text: String?
  public var flags: [Flag]

  init(path: String, text: String?, flags: [Flag]) {
    self.path = path
    self.text = text
    self.flags = flags
  }

  init?(_ json: JSONValue) {
    guard let path = json["path"]?.stringValue else { return nil }
    self.path = path
    text = json["text"]?.stringValue
    flags = (json["flags"]?.arrayValue ?? []).compactMap { flag in
      guard let kind = flag["kind"]?.stringValue.flatMap(BotShareFlag.Kind.init), let line = flag["line"]?.intValue else { return nil }
      return Flag(kind: kind, line: line)
    }
  }

  /// Its lines, without the empty one a closing newline would add.
  public var lines: [String] {
    guard let text else { return [] }
    return (text.hasSuffix("\n") ? String(text.dropLast()) : text).components(separatedBy: "\n")
  }
}

/// What placing a flag reads of a package.
struct BotShareFlagSource {
  var tools: [String]
  var schedules: [(id: String, name: String)]
  var events: [(id: String, name: String)]
  var skills: Set<String>
}

/// A flag placed: the page part that shows it and how its row names where it is (bot-share-flag-spots.ts).
public struct BotShareFlagSpot: Sendable, Equatable {
  public var flag: BotShareFlag
  /// A `bots.share.view` part; nil when no page shows it.
  public var part: String?
  public var place: String

  init(_ flag: BotShareFlag, in source: BotShareFlagSource) {
    self.flag = flag
    let place = flag.place
    self.place = place
    if place.hasPrefix("bot.json#") {
      let field = String(place.dropFirst("bot.json#".count))
      self.place = field
      let parts = field.split(separator: ".").map(String.init)
      guard parts.count > 2, let index = Int(parts[1]), index >= 0 else { return }
      switch parts[0] {
      case "tools" where index < source.tools.count:
        part = "tool:" + source.tools[index]
        self.place = source.tools[index]
      case "schedules" where index < source.schedules.count:
        part = "schedule:" + source.schedules[index].id
        self.place = source.schedules[index].name
      case "eventSuggestions" where index < source.events.count:
        part = "event:" + source.events[index].id
        self.place = source.events[index].name
      default: break
      }
    } else if place == "SOUL.md" {
      part = "soul"
    } else if place.hasPrefix("memory/"), place.hasSuffix(".md"), place.count > "memory/.md".count {
      let topic = String(place.dropFirst("memory/".count).dropLast(".md".count))
      part = "memory:" + topic
      self.place = topic
    } else if place.hasPrefix("skills/") {
      let parts = place.split(separator: "/", maxSplits: 2).map(String.init)
      guard parts.count == 3, source.skills.contains(parts[1]) else { return }
      part = "skill:" + parts[1]
      self.place = "\(parts[1]) › \(parts[2])"
    }
  }
}

/// What the owner ticked: an absent list shares all of that part, except memory, which is off unless named.
public struct BotShareSelection: Sendable, Equatable {
  /// A tick on a skill linked into a project from outside it, with a key for the folder it was in.
  public struct Outside: Sendable, Equatable {
    public var name: String
    public var key: String
  }

  public var skills: [String]?
  public var tools: [String]?
  public var schedules: [String]?
  public var events: [String]?
  public var memory: [String]?
  public var outside: [Outside]?

  /// The most names one part can pick (BOT_SHARE_MAX_PICKS).
  public static let maxPicks = 64

  public init() {}

  init(_ json: JSONValue?) {
    func names(_ key: String) -> [String]? { json?[key]?.arrayValue?.compactMap(\.stringValue) }
    skills = names("skills")
    tools = names("tools")
    schedules = names("schedules")
    events = names("eventSuggestions")
    memory = names("memory")
    outside = json?["outsideSkills"]?.arrayValue?.compactMap { pick in
      guard let name = pick["name"]?.stringValue, let key = pick["key"]?.stringValue else { return nil }
      return Outside(name: name, key: key)
    }
  }

  var fields: [String: JSONValue] {
    var fields: [String: JSONValue] = [:]
    for (key, names) in [
      ("skills", skills), ("tools", tools), ("schedules", schedules), ("eventSuggestions", events), ("memory", memory),
    ] {
      if let names { fields[key] = .array(names.map(JSONValue.string)) }
    }
    if let outside { fields["outsideSkills"] = .array(outside.map { ["name": .string($0.name), "key": .string($0.key)] }) }
    return fields
  }

  /// The picked names of a part, in the bot's order.
  public static func picked(_ names: [String]?, of all: [String]) -> [String] {
    names.map { names in all.filter(names.contains) } ?? all
  }

  public static func toggled(_ picked: [String], _ name: String, on: Bool) -> [String] {
    on ? picked + [name] : picked.filter { $0 != name }
  }
}

/// What a Publish or Update link would send, built on the bot's desktop (`bots.share.prepare`).
public struct BotShareCandidate: Sendable, Equatable {
  public struct LeftOut: Sendable, Equatable {
    public var kind: String
    public var name: String
    public var why: String
    /// The folder a second skill of the same name is in.
    public var from: String?
  }

  public struct Skill: Sendable, Equatable {
    public var name: String
    public var description: String
    /// The project that links it in from outside itself, and the key its tick carries.
    public var optInFrom: String?
    public var optInKey: String?
  }

  public struct Schedule: Sendable, Equatable {
    public var id: String
    public var name: String
    public var rrule: String
  }

  public struct Event: Sendable, Equatable {
    public var id: String
    public var name: String
    public var source: String
    public var event: String
  }

  public struct Tool: Sendable, Equatable {
    public var name: String
    public var url: String
  }

  public struct Note: Sendable, Equatable {
    public var topic: String
    public var lines: Int
  }

  public var id: String
  public var digest: String
  /// A secret was found, so it can't be published.
  public var blocked: Bool
  public var purpose: String
  public var setupNote: String
  public var leftOut: [LeftOut]
  public var notIncluded: [String]
  public var soulLines: Int
  public var skills: [Skill]
  public var schedules: [Schedule]
  /// One automation can start on several events; it is ticked and shown once.
  public var events: [Event]
  public var tools: [Tool]
  public var memory: [Note]
  public var spots: [BotShareFlagSpot]

  init?(_ json: JSONValue) {
    guard let id = json["candidateId"]?.stringValue, !id.isEmpty, let digest = json["botDigest"]?.stringValue,
      let bot = json["bot"], let available = json["available"]
    else { return nil }
    func list<T>(_ key: String, _ read: (JSONValue) -> T?) -> [T] { (available[key]?.arrayValue ?? []).compactMap(read) }
    self.id = id
    self.digest = digest
    // A host that doesn't say is not trusted to have found nothing.
    blocked = json["blocked"]?.boolValue ?? true
    purpose = bot["purpose"]?.stringValue ?? ""
    setupNote = bot["setupNote"]?.stringValue ?? ""
    leftOut = (json["leftOut"]?.arrayValue ?? []).compactMap { entry in
      guard let kind = entry["kind"]?.stringValue, let name = entry["name"]?.stringValue else { return nil }
      return LeftOut(kind: kind, name: name, why: entry["why"]?.stringValue ?? "", from: entry["from"]?.stringValue)
    }
    notIncluded = (json["notIncluded"]?.arrayValue ?? []).compactMap(\.stringValue)
    soulLines = available["soulLines"]?.intValue ?? 0
    skills = list("skills") { skill in
      skill["name"]?.stringValue.map {
        Skill(
          name: $0, description: skill["description"]?.stringValue ?? "", optInFrom: skill["optInFrom"]?.stringValue,
          optInKey: skill["optInKey"]?.stringValue)
      }
    }
    schedules = list("schedules") { entry in
      guard let id = entry["automationId"]?.stringValue, let name = entry["name"]?.stringValue else { return nil }
      return Schedule(id: id, name: name, rrule: entry["rrule"]?.stringValue ?? "")
    }
    var seen = Set<String>()
    events = list("eventSuggestions") { entry in
      guard let id = entry["automationId"]?.stringValue, let name = entry["name"]?.stringValue, seen.insert(id).inserted else { return nil }
      return Event(id: id, name: name, source: entry["source"]?.stringValue ?? "", event: entry["event"]?.stringValue ?? "")
    }
    tools = list("tools") { tool in tool["name"]?.stringValue.map { Tool(name: $0, url: tool["url"]?.stringValue ?? "") } }
    memory = list("memory") { note in note["topic"]?.stringValue.map { Note(topic: $0, lines: note["lines"]?.intValue ?? 0) } }

    func placed(_ key: String) -> [(id: String, name: String)] {
      let ids = (json["automationIds"]?[key]?.arrayValue ?? []).map { $0.stringValue ?? "" }
      let names = (bot[key]?.arrayValue ?? []).map { $0["name"]?.stringValue ?? "" }
      return zip(ids, names).map { ($0, $1) }
    }
    let source = BotShareFlagSource(
      tools: (bot["tools"]?.arrayValue ?? []).map { $0["name"]?.stringValue ?? "" }, schedules: placed("schedules"),
      events: placed("eventSuggestions"), skills: Set(skills.map(\.name)))
    spots = (json["flags"]?.arrayValue ?? []).compactMap(BotShareFlag.init).map { BotShareFlagSpot($0, in: source) }
  }

  /// The picked skills: one a project links in from outside itself goes only with the owner's tick on it in that folder.
  public func pickedSkills(_ selection: BotShareSelection) -> [String] {
    skills.filter { skill in
      guard selection.skills?.contains(skill.name) ?? true else { return false }
      guard skill.optInFrom != nil else { return true }
      return selection.outside?.contains { $0.name == skill.name && $0.key == skill.optInKey } == true
    }.map(\.name)
  }

  /// The picks with this skill's ticked or cleared.
  public func toggling(_ skill: Skill, on: Bool, in selection: BotShareSelection) -> BotShareSelection {
    var next = selection
    next.skills = BotShareSelection.toggled(pickedSkills(selection), skill.name, on: on)
    if let key = skill.optInKey {
      let others = (selection.outside ?? []).filter { $0.name != skill.name }
      next.outside = on ? others + [.init(name: skill.name, key: key)] : others
    }
    return next
  }

  /// Every memory file a link can carry: all, or the first ones when there are too many.
  public var allMemory: [String] { memory.prefix(BotShareSelection.maxPicks).map(\.topic) }

  /// Skills the packager can't read, shown off so the owner sees why.
  public var unpackableSkills: [LeftOut] {
    leftOut.filter { $0.kind == "skill" && ["link", "size", "unreadable", "limit"].contains($0.why) }
  }

  public var duplicateSkills: [LeftOut] { leftOut.filter { $0.kind == "skill" && $0.why == "duplicate" } }
  /// Automations that start from a webhook stay out.
  public var webhooks: [LeftOut] { leftOut.filter { $0.kind == "automation" } }
  /// Tools that run a command stay out.
  public var commandTools: [LeftOut] { leftOut.filter { $0.kind == "tool" && $0.why == "command" } }
}

/// What `bots.share.prepare` builds from: the picks a bot was last published with, or picks and a note given.
public enum BotShareSource: Sendable, Equatable {
  case last
  /// `localOnly` while the link isn't read yet; `reuseSkills` keeps the skills this sheet last listed.
  case picks(BotShareSelection, setupNote: String, localOnly: Bool = false, reuseSkills: Bool = false)
}

public struct BotSharePrepared: Sendable, Equatable {
  public var candidate: BotShareCandidate
  /// The picks and note it was last published with, when it was built from them.
  public var last: (selection: BotShareSelection, setupNote: String)? {
    lastSelection.map { ($0, lastNote) }
  }
  var lastSelection: BotShareSelection?
  var lastNote = ""

  init?(_ json: JSONValue) {
    guard let candidate = json["candidate"].flatMap(BotShareCandidate.init) else { return nil }
    self.candidate = candidate
    if let last = json["last"], last.objectValue != nil {
      lastSelection = BotShareSelection(last["selection"])
      lastNote = last["setupNote"]?.stringValue ?? ""
    }
  }
}

extension HostAPI {
  /// `session` names this sheet's skill listing on the bot's desktop, never shared with another.
  public func prepareBotShare(botId: String, from source: BotShareSource, session: UUID) async throws -> BotSharePrepared {
    let reply = try await connection.request("bots.share.prepare", Self.prepareParams(botId: botId, from: source, session: session))
    guard let prepared = BotSharePrepared(reply) else { throw Self.invalidBotReply }
    return prepared
  }

  static func prepareParams(botId: String, from source: BotShareSource, session: UUID) -> JSONValue {
    var params: [String: JSONValue] = [:]
    switch source {
    case .last: params["last"] = true
    case .picks(let selection, let note, let localOnly, let reuseSkills):
      params = selection.fields
      params["setupNote"] = .string(note)
      if localOnly { params["localOnly"] = true }
      if reuseSkills { params["reuseSkills"] = true }
    }
    params["botId"] = .string(botId)
    params["skillsSession"] = .string(session.uuidString.lowercased())
    return .object(params)
  }

  /// A part's files, read from what the candidate was built from.
  public func botSharePart(botId: String, candidateId: String, part: String) async throws -> [BotShareFile] {
    let reply = try await connection.request(
      "bots.share.view", ["botId": .string(botId), "candidateId": .string(candidateId), "part": .string(part)])
    guard let files = reply["files"]?.arrayValue else { throw Self.invalidBotReply }
    return files.compactMap(BotShareFile.init)
  }

  /// Publishes what was shown; over `link` when the bot is already shared, refused when that link moved meanwhile.
  public func publishBotShare(botId: String, candidateId: String, setupNote: String, over link: BotShareLink?) async throws -> BotShareLink {
    var params: [String: JSONValue] = [
      "botId": .string(botId), "candidateId": .string(candidateId), "setupNote": .string(setupNote),
    ]
    if let link { params["link"] = ["shareId": .string(link.shareId), "expectedVersionId": .string(link.versionId)] }
    let value = try Self.cloudValue(try await connection.request("bots.share.publish", .object(params)))
    guard let share = value["share"], let id = share["id"]?.stringValue, let url = share["url"]?.stringValue,
      let version = share["pinnedVersionId"]?.stringValue
    else { throw Self.invalidBotReply }
    return BotShareLink(
      shareId: id, url: url, versionId: version, updatedAt: Date(), digest: value["version"]?["packageDigest"]?.stringValue)
  }
}

/// The desktop's own Orca sign-in, approved in this phone's browser (`orcaAccount.signIn.*`).
public struct OrcaSignInFlow: Sendable, Equatable {
  public enum Phase: Sendable, Equatable {
    /// `approve` is the page to open once the desktop has one.
    case waiting(approve: URL?)
    case signedIn
    case cancelled
    case failed(String, code: String?)
  }

  public enum Refusal: Sendable, Equatable {
    /// An older desktop wants a code pasted back, which only its own window can take.
    case needsCode
    /// Only Orca Cloud's own page is ever opened.
    case otherSite
  }

  public var id: String
  public var revision: Int
  public var phase: Phase
  /// Why this phone won't go on with it.
  public var refusal: Refusal?

  init?(_ json: JSONValue) {
    guard let id = json["flowId"]?.stringValue, let revision = json["revision"]?.intValue, let phase = json["phase"]?.stringValue else {
      return nil
    }
    self.id = id
    self.revision = revision
    switch phase {
    case "signedIn": self.phase = .signedIn
    case "cancelled": self.phase = .cancelled
    case "failed": self.phase = .failed(json["error"]?.stringValue ?? "", code: json["errorCode"]?.stringValue)
    default:
      let prompt = json["prompt"]
      let url = prompt?["kind"]?.stringValue == "approve-in-browser" ? prompt?["verificationUrl"]?.stringValue : nil
      self.phase = .waiting(approve: url.flatMap(URL.init))
      if let url, !url.isEmpty {
        if !url.hasPrefix("https://login.onorca.dev/") { refusal = .otherSite }
      } else if phase == "waiting", prompt?.objectValue != nil {
        refusal = .needsCode
      }
    }
  }
}

extension HostAPI {
  public func startOrcaSignIn() async throws -> OrcaSignInFlow {
    guard let flow = OrcaSignInFlow(try await connection.request("orcaAccount.signIn.start", ["approveInBrowser": true])) else {
      throw Self.invalidBotReply
    }
    return flow
  }

  /// Answers when the flow changes.
  public func awaitOrcaSignIn(_ flow: OrcaSignInFlow) async throws -> OrcaSignInFlow {
    let reply = try await connection.request(
      "orcaAccount.signIn.wait", ["flowId": .string(flow.id), "afterRevision": .number(Double(flow.revision))], timeout: .seconds(60))
    guard let next = OrcaSignInFlow(reply) else { throw Self.invalidBotReply }
    return next
  }

  public func cancelOrcaSignIn(_ id: String) async {
    _ = try? await connection.request("orcaAccount.signIn.cancel", ["flowId": .string(id)])
  }
}
