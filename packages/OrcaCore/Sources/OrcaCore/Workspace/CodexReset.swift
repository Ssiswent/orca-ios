import Foundation

/// The account and offer a reset is spent on. The desktop spends it only if both still stand
/// (codex-reset-credit-scope.ts).
public struct CodexResetScope: Sendable, Equatable {
  public var target: RateLimitTarget
  public var accountId: String
  var accountRevision: Double
  var offerRevision: String

  /// nil when there is nothing to spend, or the shown limits aren't a saved account's.
  public init?(_ snapshot: AccountsSnapshot) {
    let codex = snapshot.codex
    // Without a selection per runtime the host can't say whose limits these are.
    guard codex.activeByRuntime?.objectValue != nil, let id = codex.selectedAccountId,
      let account = codex.accounts.first(where: { $0.id == id }), id.utf16.count <= 512, let revision = account.updatedAt, revision >= 0,
      let usage = codex.usage, usage.provider == "codex", usage.resetCredits != nil, usage.updatedAt != nil,
      let offer = usage.offerRevision, offer.utf16.count <= 4096, codex.target.runtime == account.runtime
    else { return nil }
    var target = codex.target
    if target.runtime == "wsl" {
      target.wslDistro = target.wslDistro?.trimmingCharacters(in: .whitespaces)
      guard let distro = target.wslDistro, !distro.isEmpty, distro.utf16.count <= 255,
        account.wslDistro?.trimmingCharacters(in: .whitespaces) == distro
      else { return nil }
    } else if target.wslDistro != nil {
      return nil
    }
    self.target = target
    accountId = id
    accountRevision = revision
    offerRevision = offer
  }

  var json: JSONValue {
    [
      "target": target.json, "accountId": .string(accountId), "accountRevision": .number(accountRevision),
      "offerRevision": .string(offerRevision),
    ]
  }

  /// The offer may differ: the host can answer with an earlier attempt's.
  fileprivate func isSameAccount(_ json: JSONValue?) -> Bool {
    json?["target"].map(RateLimitTarget.init) == target && json?["accountId"]?.stringValue == accountId
      && json?["accountRevision"]?.doubleValue == accountRevision
  }
}

public enum CodexResetOutcome: String, Sendable {
  case reset, nothingToReset, noCredit, alreadyRedeemed
  /// The account or the offer had changed, so the desktop spent nothing.
  case changed
}

public struct CodexResetResult: Sendable {
  public var outcome: CodexResetOutcome
  public var snapshot: AccountsSnapshot
}

public struct InvalidCodexResetReply: Error, Sendable {}

extension HostAPI {
  /// Spends one earned reset. One key per confirmed attempt keeps a replayed request from spending a second.
  public func useCodexReset(_ scope: CodexResetScope) async throws -> CodexResetResult {
    let reply = try await connection.request(
      "accounts.consumeCodexResetCredit",
      ["idempotencyKey": .string(UUID().uuidString.lowercased()), "expectedScope": scope.json], timeout: .seconds(90))
    return try Self.codexResetResult(reply, scope: scope)
  }

  static func codexResetResult(_ reply: JSONValue, scope: CodexResetScope) throws -> CodexResetResult {
    guard scope.isSameAccount(reply["scope"]), let raw = reply["snapshot"], raw["codex"]?.objectValue != nil else {
      throw InvalidCodexResetReply()
    }
    let snapshot = AccountsSnapshot(raw)
    if reply["status"]?.stringValue == "rejectedBeforeProvider" { return CodexResetResult(outcome: .changed, snapshot: snapshot) }
    guard let outcome = reply["outcome"]?.stringValue.flatMap(CodexResetOutcome.init), outcome != .changed,
      snapshot.codex.target == scope.target, snapshot.codex.selectedAccountId == scope.accountId,
      snapshot.codex.accounts.first(where: { $0.id == scope.accountId })?.updatedAt == scope.accountRevision
    else { throw InvalidCodexResetReply() }
    return CodexResetResult(outcome: outcome, snapshot: snapshot)
  }
}
