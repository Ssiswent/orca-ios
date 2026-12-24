import Foundation

/// Look around: the bot suggests next steps on its own a few times a day (shared/bots/bot-look-around.ts).
public struct BotLookAround: Sendable, Equatable {
  public static let everyChoices = ["every-4h", "every-2h", "twice-daily", "mornings"]
  public static let focusLimit = 500

  public var on = true
  public var every = "every-4h"
  public var weekdaysOnly = true
  public var focus = ""

  init(_ json: JSONValue?) {
    guard let json else { return }
    on = json["on"]?.boolValue ?? on
    every = json["every"]?.stringValue.flatMap { Self.everyChoices.contains($0) ? $0 : nil } ?? every
    weekdaysOnly = json["weekdaysOnly"]?.boolValue ?? weekdaysOnly
    focus = json["focus"]?.stringValue ?? focus
  }
}

/// Memory upkeep: when the bot tidies its own memory (shared/bots/bot-tidy-up.ts). Times are the computer's clock.
public struct BotTidyUp: Sendable, Equatable {
  public var on = true
  /// `night` (every day) or `week`.
  public var every = "night"
  /// "HH:MM".
  public var at = "03:00"

  init(_ json: JSONValue?) {
    guard let json else { return }
    on = json["on"]?.boolValue ?? on
    every = json["every"] == "week" ? "week" : "night"
    at = json["at"]?.stringValue.flatMap { Self.clock($0) == nil ? nil : $0 } ?? at
  }

  static func clock(_ time: String) -> (hour: Int, minute: Int)? {
    let parts = time.split(separator: ":", omittingEmptySubsequences: false)
    guard time.count == 5, parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]), (0..<24).contains(hour),
      (0..<60).contains(minute)
    else { return nil }
    return (hour, minute)
  }

  /// The time of day as a date, for formatting.
  public static func date(_ time: String) -> Date {
    let (hour, minute) = clock(time) ?? (3, 0)
    return Calendar.current.date(from: DateComponents(year: 2000, month: 1, day: 1, hour: hour, minute: minute)) ?? Date()
  }

  /// Every half hour, with the saved time among them when it isn't one.
  public var timeChoices: [String] {
    let halves = (0..<48).map { String(format: "%02d:%02d", $0 / 2, $0 % 2 * 30) }
    return halves.contains(at) ? halves : (halves + [at]).sorted()
  }

  /// `bots.tidyUp.get`: what the last run did, and whether one runs now.
  public struct Status: Sendable, Equatable {
    public struct Filed: Sendable, Equatable {
      public var topic: String
      public var count: Int
    }

    public struct Run: Sendable, Equatable {
      public var at: Double
      public var tookMs: Double
      public var chats: Int
      /// Its History row, which undo names; nil when it changed nothing.
      public var rowId: String?
      public var learned: [String]
      public var replaced: [String]
      public var filed: [Filed]
      public var moved: Int
      public var merged: Int
      public var undone: Bool
    }

    public var last: Run?
    public var running: Bool
    public var turnedOff: Bool

    init(_ json: JSONValue) {
      running = json["running"]?.boolValue ?? false
      turnedOff = json["turnedOff"]?.stringValue != nil
      guard let run = json["last"], let at = run["at"]?.doubleValue else { return }
      func texts(_ key: String) -> [String] { run[key]?.arrayValue?.compactMap(\.stringValue) ?? [] }
      last = Run(
        at: at, tookMs: run["tookMs"]?.doubleValue ?? 0, chats: run["chats"]?.intValue ?? 0, rowId: run["rowId"]?.stringValue,
        learned: texts("learned"), replaced: texts("replaced"),
        filed: (run["filed"]?.arrayValue ?? []).compactMap { entry in
          entry["topic"]?.stringValue.map { Filed(topic: $0, count: entry["count"]?.intValue ?? 0) }
        }, moved: run["moved"]?.intValue ?? 0, merged: run["merged"]?.intValue ?? 0, undone: run["undone"]?.boolValue ?? false)
    }
  }
}

/// How much a bot's new sessions may do before asking (agent-chat-permission-support.ts).
public enum BotPermissionMode: String, Sendable, CaseIterable {
  case ask
  case acceptEdits = "accept-edits"
  case auto
  case fullAccess = "full-access"

  /// The modes an agent has; empty for one that never asks approvals.
  public static func modes(of agent: String) -> [BotPermissionMode] {
    switch agent {
    case "pi", "aug": []
    case "claude", "antigravity", "qwen-code", "devin", "codebuddy": [.ask, .acceptEdits, .auto, .fullAccess]
    case "codex", "copilot", "kimi", "goose", "droid": [.ask, .auto, .fullAccess]
    case "hermes": [.ask, .acceptEdits, .fullAccess]
    default: [.ask, .fullAccess]
    }
  }
}

extension Bot {
  public var lookAround: BotLookAround { BotLookAround(raw["lookAround"]) }
  public var tidyUp: BotTidyUp { BotTidyUp(raw["tidyUp"]) }
  /// Only these agents can look around on their own.
  public var looksAround: Bool { agent == "claude" || agent == "codex" }
  public var tidiesMemory: Bool { BotAgentChoices.known.contains(agent) }
  /// It keeps its own model or options rather than the chat defaults.
  public var hasLaunch: Bool { launchModel != nil || !launchOptions.isEmpty }

  /// The `launch` to save for a model or an option picked here; nil clears it to the chat defaults.
  public func launch(picking option: String, _ value: String, model current: ChatOptions.Model?, models: [ChatOptions.Model]) -> JSONValue {
    var model = launchModel ?? current?.id
    var options = launchOptions
    if option == "model" {
      if model != value {
        // An effort the new model doesn't have goes.
        let efforts = models.first { $0.id == value }?.efforts.map(\.id) ?? []
        if let effort = options["effort"], !efforts.contains(effort) { options["effort"] = nil }
      }
      model = value
    } else {
      options[option] = value
    }
    var launch: [String: JSONValue] = [:]
    if let model { launch["model"] = .string(model) }
    if !options.isEmpty { launch["options"] = .object(options.mapValues(JSONValue.string)) }
    return .object(launch)
  }
}

extension HostAPI {
  public func botTidyUp(botId: String) async throws -> BotTidyUp.Status {
    let reply = try await connection.request("bots.tidyUp.get", ["botId": .string(botId)])
    guard let status = reply["tidyUp"] else { throw Self.invalidBotReply }
    return BotTidyUp.Status(status)
  }

  public func tidyUpNow(botId: String) async throws {
    _ = try await connection.request("bots.tidyUp.now", ["botId": .string(botId)])
  }

  /// False when memory changed since, so it was left as it is.
  public func undoTidyUp(botId: String, rowId: String) async throws -> (undone: Bool, status: BotTidyUp.Status?) {
    let reply = try await connection.request("bots.tidyUp.undo", ["botId": .string(botId), "rowId": .string(rowId)])
    return (reply["undone"]?.boolValue ?? false, reply["tidyUp"].map(BotTidyUp.Status.init))
  }

  public func lookNow(botId: String) async throws {
    _ = try await connection.request("bots.lookAround.lookNow", ["botId": .string(botId)])
  }

  /// `state`: `signed-in`, `signed-out`, `unconfigured` or a newer word; nil when the host can't say.
  public func orcaAccount() async -> (state: String, email: String?)? {
    guard let status = try? await connection.request("orcaAccount.status", [:]), let state = status["state"]?.stringValue else {
      return nil
    }
    return (state, status["email"]?.stringValue)
  }
}
