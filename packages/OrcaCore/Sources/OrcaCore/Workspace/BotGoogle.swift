import Foundation

/// The host's Google app and accounts (`google.status`).
public struct GoogleStatus: Sendable, Equatable {
  public struct Service: Sendable, Equatable {
    /// `gmail`, `calendar`, `drive`, `docs`, `sheets` or `contacts`.
    public var service: String
    /// `ready`, `api-disabled`, `needs-permission`, `blocked-by-admin` or `error`.
    public var state: String
    public var detail: String?
    public var detailCode: String?
    public var enableUrl: String?

    public var ready: Bool { state == "ready" }

    /// Google Cloud's page that turns the service's API on.
    public var turnOnPage: String? {
      if let enableUrl { return enableUrl }
      let apis = [
        "gmail": "gmail", "calendar": "calendar-json", "drive": "drive", "docs": "docs", "sheets": "sheets", "contacts": "people",
      ]
      return apis[service].map { "https://console.cloud.google.com/apis/library/\($0).googleapis.com" }
    }
  }

  /// One thing the person picked, at its worst: Drive, Docs and Sheets together are `files`.
  public struct Use: Sendable, Equatable {
    /// `gmail`, `calendar`, `files` or `contacts`.
    public var key: String
    public var service: Service
  }

  public struct Account: Sendable, Equatable {
    public var email: String
    /// Google ended this sign-in.
    public var ended: Bool
    /// Google's own words for why.
    public var reason: String?
    public var services: [Service]

    public init(email: String, ended: Bool = false, reason: String? = nil, services: [Service] = []) {
      self.email = email
      self.ended = ended
      self.reason = reason
      self.services = services
    }

    /// A row per thing picked. Name lookup comes with every service; it is listed only when it needs something.
    public var uses: [Use] {
      var rows: [Use] = []
      for service in services {
        let key: String
        switch service.service {
        case "drive", "docs", "sheets": key = "files"
        case "gmail", "calendar", "contacts": key = service.service
        default: continue
        }
        if let index = rows.firstIndex(where: { $0.key == key }) {
          if rows[index].service.ready, !service.ready { rows[index].service = service }
        } else {
          rows.append(Use(key: key, service: service))
        }
      }
      return rows.filter { $0.key != "contacts" || !$0.service.ready }
    }

    public var problems: Int { uses.count { !$0.service.ready } }

    /// What another account asks for: what this one has.
    public var choices: [String] {
      ["gmail", "calendar", "files"].filter { choice in services.contains { Self.choice(of: $0.service) == choice } }
    }

    private static func choice(of service: String) -> String { ["drive", "docs", "sheets"].contains(service) ? "files" : service }
  }

  public enum Default: Sendable, Equatable {
    /// A host too old to keep one.
    case unsupported
    /// Several accounts and none picked.
    case unset
    case account(String)
  }

  public enum HostState: Sendable, Equatable { case noApp, signedOut, ended, connected }

  public var clientId: String?
  public var projectId: String?
  public var defaultAccount: Default
  public var accounts: [Account]

  public init(clientId: String? = nil, projectId: String? = nil, defaultAccount: Default = .unsupported, accounts: [Account] = []) {
    self.clientId = clientId
    self.projectId = projectId
    self.defaultAccount = defaultAccount
    self.accounts = accounts
  }

  init(_ json: JSONValue) {
    clientId = json["client"]?["clientId"]?.stringValue
    projectId = json["client"]?["projectId"]?.stringValue
    defaultAccount = json["defaultAccount"].map { $0.stringValue.map(Default.account) ?? .unset } ?? .unsupported
    accounts = (json["accounts"]?.arrayValue ?? []).compactMap { entry in
      guard let email = entry["email"]?.stringValue else { return nil }
      return Account(
        email: email, ended: entry["status"] == "reconnect", reason: entry["googleError"]?.stringValue,
        services: (entry["services"]?.arrayValue ?? []).compactMap { service in
          guard let name = service["service"]?.stringValue, let state = service["state"]?.stringValue else { return nil }
          return Service(
            service: name, state: state, detail: service["detail"]?.stringValue, detailCode: service["detailCode"]?.stringValue,
            enableUrl: service["enableUrl"]?.stringValue)
        })
    }
  }

  public var hostState: HostState {
    accounts.contains { !$0.ended } ? .connected : !accounts.isEmpty ? .ended : clientId != nil ? .signedOut : .noApp
  }

  /// The account a bot uses: the default, or the only one. With several and none picked, the person picks first.
  public var used: Account? {
    if case .account(let email) = defaultAccount, let account = accounts.first(where: { $0.email == email }) { return account }
    return accounts.count > 1 && defaultAccount == .unset ? nil : accounts.first
  }

  public var exportFileName: String { "\(projectId ?? "team")-google-app.orca.json" }
}

/// What Google's sign-in asks for; no services: what the account has, else all.
public struct GoogleSignInAsk: Sendable, Equatable {
  public var account: String?
  public var services: [String]?
  /// A saved account signs in through the computer's own app too: a setup that just made it.
  public var currentApp = false

  public init(account: String? = nil, services: [String]? = nil, currentApp: Bool = false) {
    self.account = account
    self.services = services
    self.currentApp = currentApp
  }
}

/// A Google sign-in the host runs.
public struct GoogleSignInFlow: Sendable, Equatable {
  public enum Phase: Sendable, Equatable {
    case starting
    case waiting(page: String)
    case signedIn, cancelled
    case failed(message: String?, code: String?)
  }

  public var flowId: String
  public var revision: Int
  public var phase: Phase

  init?(_ json: JSONValue) {
    guard let flowId = json["flowId"]?.stringValue, let revision = json["revision"]?.intValue, let phase = json["phase"]?.stringValue else { return nil }
    self.flowId = flowId
    self.revision = revision
    switch phase {
    case "signedIn": self.phase = .signedIn
    case "cancelled": self.phase = .cancelled
    case "failed": self.phase = .failed(message: json["error"]?.stringValue, code: json["errorCode"]?.stringValue)
    default: self.phase = json["prompt"]?["authorizeUrl"]?.stringValue.map { phase == "waiting" ? .waiting(page: $0) : .starting } ?? .starting
    }
  }
}

extension Bot {
  /// One stable key per person who can ask, so two people sharing a name are told apart.
  var askerKeys: [String] { members.map { "\($0.source):\($0.workspaceId ?? ""):\($0.userId)" } }

  /// The people other than the owner who can ask it, by name, once each.
  public var otherAskers: [String] {
    var seen = Set<String>()
    return members.map { $0.name.isEmpty ? $0.userId : $0.name }.filter { seen.insert($0).inserted }
  }
}

extension HostAPI {
  /// `check` asks Google again first.
  public func googleStatus(check: Bool = false) async throws -> GoogleStatus {
    GoogleStatus(try await connection.request("google.status", check ? ["check": true] : [:], timeout: check ? .seconds(60) : nil))
  }

  /// Turning it on names everyone who can ask, as they were when the warning was read.
  public func setBotGoogle(_ bot: Bot, on: Bool) async throws {
    var params: [String: JSONValue] = ["botId": .string(bot.id), "on": .bool(on)]
    if on { params["confirmedAskers"] = .array(bot.askerKeys.map(JSONValue.string)) }
    _ = try await connection.request("google.bot.set", .object(params))
  }

  public func setGoogleDefault(account: String) async throws {
    _ = try await connection.request("google.default.set", ["account": .string(account)])
  }

  public func disconnectGoogle(account: String, revoke: Bool) async throws {
    _ = try await connection.request("google.disconnect", ["account": .string(account), "revoke": .bool(revoke)], timeout: .seconds(60))
  }

  /// The team's Google app file.
  public func exportGoogleClient() async throws -> String {
    guard let file = try await connection.request("google.client.export", [:])["file"]?.stringValue else { throw Self.invalidBotReply }
    return file
  }

  public func importGoogleClient(file: String) async throws {
    _ = try await connection.request("google.client.import", ["file": .string(file)])
  }

  /// Starts the setup in the bot's chat, where its cards carry on. `atSignIn`: the app is here already, so it starts at
  /// its own sign-in card.
  public func startGoogleSetup(botId: String, atSignIn: Bool) async throws {
    let run = try await connection.request("bots.googleSetup.start", ["botId": .string(botId), "from": "add-connector"])["run"]
    let client = run?["steps"]?["client"]?["status"]?.stringValue
    guard atSignIn, let id = run?["id"], run?["state"] == "running", client != "done", client != "skipped" else { return }
    _ = try await connection.request(
      "bots.googleSetup.answer", ["botId": .string(botId), "card": "path", "values": ["import"], "runId": id])
  }

  public func startGoogleSignIn(_ ask: GoogleSignInAsk) async throws -> GoogleSignInFlow {
    var params: [String: JSONValue] = [:]
    if let account = ask.account { params["account"] = .string(account) }
    if let services = ask.services { params["services"] = .array(services.map(JSONValue.string)) }
    if ask.currentApp { params["currentApp"] = true }
    return try Self.flow(try await connection.request("google.signIn.start", .object(params), timeout: .seconds(60)))
  }

  public func waitGoogleSignIn(_ flow: GoogleSignInFlow) async throws -> GoogleSignInFlow {
    try Self.flow(
      try await connection.request(
        "google.signIn.wait", ["flowId": .string(flow.flowId), "afterRevision": .number(Double(flow.revision))], timeout: .seconds(60)))
  }

  public func cancelGoogleSignIn(flowId: String) async {
    _ = try? await connection.request("google.signIn.cancel", ["flowId": .string(flowId)])
  }

  /// The address this phone's browser ended on, which the host checks and finishes with.
  public func finishGoogleSignIn(flowId: String, address: String) async throws {
    _ = try await connection.request("google.finishSignIn", ["flowId": .string(flowId), "address": .string(address)], timeout: .seconds(60))
  }

  private static func flow(_ json: JSONValue) throws -> GoogleSignInFlow {
    guard let flow = GoogleSignInFlow(json) else { throw invalidBotReply }
    return flow
  }
}
