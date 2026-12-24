import Foundation

/// A finished CI result on a pull request the chat opened or pushed to (native-chat-pull-request-event.ts). The line
/// carries nothing but its id.
public struct CIResultEvent: Sendable, Equatable {
  public var host: String
  public var owner: String
  public var repo: String
  public var number: Int
  public var headSha: String
  public var failed: Bool
  /// Epoch ms.
  public var at: Double?

  init?(itemId: String, _ body: JSONValue) {
    guard body["presentation"]?.stringValue == "pull-request-event", itemId.hasPrefix("orca:"),
      let id = String(itemId.dropFirst(5)).removingPercentEncoding,
      let match = id.wholeMatch(of: /pr-event:([^\/]+)\/([^\/]+)\/([^\/#]+)#(\d+):([0-9a-f]{7,64}):\d+/), let number = Int(match.4)
    else { return nil }
    host = String(match.1)
    owner = String(match.2)
    repo = String(match.3)
    self.number = number
    headSha = String(match.5)
    failed = body["tone"]?.stringValue == "failure"
    at = body["ciResultAt"]?.doubleValue
  }

  public var shortSha: String { String(headSha.prefix(7)) }
  public var pullRequestURL: URL? { URL(string: "https://\(host)/\(owner)/\(repo)/pull/\(number)") }
  public var commitURL: URL? { URL(string: "https://\(host)/\(owner)/\(repo)/commit/\(headSha)") }
}

/// A step in one of Pi's goals (pi-goal-event.ts).
public struct PiGoalEvent: Sendable, Equatable {
  public enum Kind: String, Sendable {
    case active, continuation, paused, resumed, cleared, complete
    case budgetLimited = "budget_limited"
  }
  public enum Usage: Sendable, Equatable {
    case tokens(Int, budget: Int)
    case seconds(Int)
  }

  public var kind: Kind
  public var objective: String?
  public var usage: Usage?

  init?(_ body: JSONValue) {
    guard body["presentation"]?.stringValue == "pi-goal-event", let frame = ChatNotice.Frame(body["providerFrame"]),
      frame.provider == "pi", frame.kind == "custom:pi-goal-event", let value = frame.value,
      let kind = value["kind"]?.stringValue.flatMap(Kind.init)
    else { return nil }
    self.kind = kind
    objective = value["objective"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    let spent = value["usage"]
    if let budget = spent?["tokenBudget"]?.doubleValue, budget >= 1, let used = spent?["tokensUsed"]?.doubleValue, used >= 0 {
      usage = .tokens(Int(used.rounded()), budget: Int(budget.rounded()))
    } else if let seconds = spent?["timeUsedSeconds"]?.doubleValue, seconds >= 0 {
      usage = .seconds(Int(seconds))
    }
  }

  /// 1.2K, 3.4M.
  public static func tokens(_ count: Int) -> String {
    func short(_ value: Double) -> String { value == value.rounded() ? String(Int(value)) : String(value) }
    if count >= 999_950 { return short((Double(count) / 100_000).rounded() / 10) + "M" }
    if count >= 1000 { return short((Double(count) / 100).rounded() / 10) + "K" }
    return String(count)
  }
}

/// Codex says a browser task is done with a marker of its own (codex-browser-completion.ts).
func codexBrowserCompletion(itemId: String, _ body: JSONValue) -> String? {
  guard itemId.hasPrefix("codex:") || itemId.hasPrefix("legacy:codex:"), body["role"]?.stringValue == "assistant",
    let blocks = body["blocks"]?.arrayValue, blocks.count == 1, blocks[0]["type"]?.stringValue == "text",
    let match = blocks[0]["text"]?.stringValue?.wholeMatch(of: /::browser-complete\{title="([^"\r\n]*)"\}\s*/)
  else { return nil }
  return String(match.1).trimmingCharacters(in: .whitespaces).nonEmpty
}
