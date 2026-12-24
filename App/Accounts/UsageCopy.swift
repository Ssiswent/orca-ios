import Foundation
import OrcaCore

/// The words around a provider's usage, shared by Accounts and the Home Usage tab.
enum UsageCopy {
  /// Desktop's names for usage providers (usage-provider-windows.ts); a newer host's provider reads as its id.
  static func providerName(_ provider: String) -> String {
    [
      "claude": "Claude", "codex": "Codex", "gemini": "Gemini", "opencode-go": "OpenCode Go", "kimi": "Kimi",
      "antigravity": "Antigravity", "minimax": "MiniMax", "grok": "Grok", "zcode": "ZCode", "cursor": "Cursor", "muse": "Muse",
      "copilot": "Copilot", "deepseek": "DeepSeek", "mistral-vibe": "Mistral Vibe",
    ][provider] ?? provider
  }

  static func label(_ label: UsageSection.Label) -> String {
    switch label {
    case .minutes(let minutes): return length(minutes)
    case .fable: return String(localized: "accounts.screen.fableWindow", defaultValue: "Fable")
    case .mcp: return String(localized: "accounts.screen.mcpWindow", defaultValue: "MCP")
    case .name(let name): return name
    case .pool(let group, let minutes, let windowName):
      // agy names its windows "… Limit Remaining", which contradicts a percentage of what is used.
      let window =
        minutes > 0
        ? length(minutes)
        : (windowName ?? "").replacingOccurrences(of: "\\s*limit remaining$", with: "", options: [.regularExpression, .caseInsensitive])
          .trimmingCharacters(in: .whitespaces)
      return window.isEmpty ? group : "\(group) · \(window)"
    }
  }

  /// 5h and 7d as the usage tab writes them; other lengths as desktop does (formatWindowLabel).
  static func length(_ minutes: Int) -> String {
    switch minutes {
    case 300: "5h"
    case 10_080: "7d"
    case ..<60: "\(minutes)m"
    case let value where value % 10_080 == 0: "\(value / 10_080)wk"
    case let value where value % 1_440 == 0: "\(value / 1_440)d"
    case let value where value % 60 == 0: "\(value / 60)h"
    default: "\(minutes)m"
    }
  }

  static func currency(_ amount: Double, _ code: String) -> String {
    amount.formatted(.currency(code: code.isEmpty ? "USD" : code))
  }

  /// Why a reading didn't refresh (usage-error-copy.ts): what it is called, then what it means.
  static func note(for usage: ProviderUsage) -> (label: String?, message: String)? {
    guard let error = usage.error, !error.isEmpty else { return nil }
    // One that can't report usage says only its own reason.
    if usage.status == "unavailable" { return (nil, known(error)) }
    let label = statusLabel(usage, error)
    let message = message(usage, error)
    return message == label ? (nil, label) : (label, message)
  }

  /// When a figure kept from an earlier window was read (earlier-reading-copy.ts).
  static func earlierReading(_ usage: ProviderUsage) -> String? {
    guard usage.provider == "muse", usage.metadata.failureKind == "usage-not-reported", usage.weekly != nil, let at = usage.updatedAt
    else { return nil }
    let time = Date(timeIntervalSince1970: at / 1000).formatted(.dateTime.month(.abbreviated).day().hour().minute())
    return String(
      format: String(localized: "auto.components.status.bar.UsageRosterPanel.earlierReading", defaultValue: "Earlier reading from %1$@"), time)
  }

  /// The desktop's sentence in this phone's language, when it is one both know.
  static func known(_ raw: String) -> String {
    let message = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    for entry in UsageErrorCatalog.entries {
      switch entry.match {
      case .text(let text):
        if message == text { return entry.copy() }
        // A hint can follow the sentence.
        if message.hasPrefix(text + " ") { return entry.copy() + message.dropFirst(text.count) }
      case .pattern(let pattern):
        guard let expression = try? NSRegularExpression(pattern: pattern),
          let match = expression.firstMatch(in: message, range: NSRange(message.startIndex..., in: message))
        else { continue }
        let values = (1..<max(1, match.numberOfRanges)).map { index in
          Range(match.range(at: index), in: message).map { String(message[$0]) } ?? ""
        }
        return values.isEmpty ? entry.copy() : String(format: entry.copy(), arguments: values)
      }
    }
    return message
  }

  private static let unavailable = { String(localized: "auto.components.status.bar.tooltip.f8b8dbed85", defaultValue: "Usage unavailable") }

  private static func statusLabel(_ usage: ProviderUsage, _ error: String) -> String {
    let kind = usage.metadata.failureKind
    if let owner = usage.metadata.ownerLabel {
      return usage.metadata.ownerIsClaudeUnknown
        ? String(
          format: String(localized: "auto.components.status.bar.tooltip.claudeNoUsageFromHost", defaultValue: "No usage from %1$@"), owner)
        : String(localized: "auto.components.status.bar.tooltip.remoteOwnerNotConfigured", defaultValue: "Not configured")
    }
    if usage.metadata.unverifiableOwner || usage.provider == "codex" && kind == "usage-unavailable" { return unavailable() }
    if usage.metadata.refreshNeedsGhSetup {
      return String(localized: "orcaios.usage.cached", defaultValue: "Cached usage")
    }
    switch (usage.provider, kind) {
    case ("grok", "delegated-refresh-required"):
      return String(localized: "auto.components.status.bar.tooltip.e2c6a4f917", defaultValue: "Run Grok to refresh")
    case ("kimi", "delegated-refresh-required"):
      return String(localized: "auto.components.status.bar.tooltip.f90b3d7a16", defaultValue: "Run Kimi to refresh")
    case ("mistral-vibe", "delegated-refresh-required"):
      return String(localized: "auto.components.status.bar.tooltip.mistralVibe.refresh.label", defaultValue: "Run Vibe to refresh")
    case ("codex", "delegated-refresh-required"):
      return String(localized: "auto.components.status.bar.tooltip.codex.waiting.label", defaultValue: "Updates when Codex runs")
    case ("claude", "deferred-by-live-session"):
      return String(localized: "auto.components.status.bar.tooltip.0d8d7cfe15", defaultValue: "Waiting for Claude session")
    case ("claude", "stale-token"):
      return String(localized: "auto.components.status.bar.tooltip.claude.waiting.label", defaultValue: "Updates when Claude runs")
    case ("claude", "refreshable-credentials-without-token"), ("claude", "delegated-refresh-required"):
      return String(localized: "auto.components.status.bar.tooltip.1804cd8c3f", defaultValue: "Refreshing sign-in")
    case ("claude", "keychain-unavailable"):
      return String(localized: "auto.components.status.bar.tooltip.bf2e739f18", defaultValue: "Sign-in unavailable")
    case ("claude", "cli-unavailable"), ("claude", "usage-unavailable"):
      return unavailable()
    case ("muse", "usage-not-reported"):
      return String(localized: "auto.components.status.bar.tooltip.muse.notReported.label", defaultValue: "No usage in this window yet")
    case ("claude", "missing-credentials"):
      return String(localized: "accounts.claude.usageSignInLabel", defaultValue: "Sign in again")
    case (_, "network"):
      return String(localized: "auto.components.status.bar.tooltip.f8f0f9d8cc", defaultValue: "Network issue")
    default: break
    }
    if needsCodexSignIn(usage, error) { return String(localized: "accounts.codex.usageSignInLabel", defaultValue: "Signed out") }
    switch (usage.provider, kind) {
    case ("minimax", "stale-token"), ("deepseek", "stale-token"):
      return String(localized: "auto.components.status.bar.tooltip.minimax.expired.label", defaultValue: "Sign-in expired")
    case ("cursor", "stale-token"):
      return String(localized: "auto.components.status.bar.tooltip.cursor.expired.label", defaultValue: "Sign-in expired")
    case (_, "no-subscription"):
      return String(localized: "auto.components.status.bar.tooltip.usage.noSubscription.label", defaultValue: "No subscription")
    default: break
    }
    if isRateLimited(usage, error) { return String(localized: "auto.components.status.bar.tooltip.7ad719c4bf", defaultValue: "Limited") }
    return String(localized: "auto.components.status.bar.tooltip.e740f92596", defaultValue: "Refresh failed")
  }

  private static func message(_ usage: ProviderUsage, _ error: String) -> String {
    let kind = usage.metadata.failureKind
    if usage.metadata.ownerLabel != nil || usage.metadata.unverifiableOwner { return error }
    if usage.metadata.refreshNeedsGhSetup { return known(error) }
    switch (usage.provider, kind) {
    case ("grok", "delegated-refresh-required"):
      return String(
        localized: "auto.components.status.bar.tooltip.d1b7f509ac",
        defaultValue:
          "Run grok in a terminal on the computer running Orca and wait for it to start. If prompted, complete sign-in, then retry usage. You do not need to send a chat message."
      )
    case ("kimi", "delegated-refresh-required"):
      // Kimi's own sentence says where to run it.
      let own = known(error)
      return own != error
        ? own
        : String(
          localized: "auto.components.status.bar.tooltip.a37e8c15d4",
          defaultValue: "Run kimi in a terminal on the computer running Orca and wait for it to start, then retry usage.")
    case ("mistral-vibe", "delegated-refresh-required"):
      return String(
        localized: "auto.components.status.bar.tooltip.mistralVibe.refresh.message",
        defaultValue: "Run vibe in a terminal on the computer running Orca and wait for it to start, then retry usage.")
    case ("codex", "delegated-refresh-required"):
      return String(
        localized: "auto.components.status.bar.tooltip.codex.waiting.message",
        defaultValue: "Codex usage updates the next time Codex runs.")
    case ("cursor", "stale-token"):
      return String(
        localized: "auto.components.status.bar.tooltip.cursor.expired.message",
        defaultValue: "Run cursor-agent login in a terminal on the computer running Orca, then retry usage.")
    case ("claude", "deferred-by-live-session"):
      return String(
        localized: "auto.components.status.bar.tooltip.3d3c9c0c1f",
        defaultValue: "Claude usage will refresh after the live Claude terminal rotates its credentials.")
    case ("claude", "stale-token"):
      return String(
        localized: "auto.components.status.bar.tooltip.claude.waiting.message",
        defaultValue: "Claude usage updates the next time Claude runs.")
    case ("claude", "refreshable-credentials-without-token"), ("claude", "delegated-refresh-required"):
      return String(
        localized: "auto.components.status.bar.tooltip.42fdd4da1d",
        defaultValue: "Claude sign-in is being refreshed. Agent sessions may still be signed in.")
    case ("claude", "missing-scope"):
      return known(error)
    case ("claude", "network"):
      return String(
        localized: "auto.components.status.bar.tooltip.c06c1d215d",
        defaultValue: "Claude usage could not be refreshed because the network request failed.")
    case ("claude", "keychain-unavailable"):
      return String(
        localized: "auto.components.status.bar.tooltip.cabdc2a9e0", defaultValue: "Claude sign-in credentials could not be read.")
    case ("claude", "missing-credentials"):
      return String(localized: "accounts.claude.usageSignInMessage", defaultValue: "This account needs you to sign in again.")
    case ("claude", "server"), ("claude", "parse"), ("claude", "usage-unavailable"), ("claude", "cli-unavailable"):
      return String(localized: "auto.components.status.bar.tooltip.a7517cccb6", defaultValue: "Claude usage is unavailable right now.")
    default: break
    }
    if needsCodexSignIn(usage, error) || usage.provider == "codex" && kind == "usage-unavailable" { return statusLabel(usage, error) }
    if isRateLimited(usage, error) || kind == "no-subscription" { return known(error) }
    switch (usage.provider, kind) {
    case ("deepseek", "stale-token"):
      return String(
        localized: "auto.components.status.bar.tooltip.deepseek.expired.apiKey",
        defaultValue: "DeepSeek API key was rejected. Replace it in Settings.")
    case ("minimax", "stale-token"):
      return usage.metadata.credentialSource == "api-key"
        ? String(
          localized: "auto.components.status.bar.tooltip.minimax.expired.apiKey",
          defaultValue: "MiniMax API key expired. Replace it in Settings.")
        : String(
          localized: "auto.components.status.bar.tooltip.minimax.expired.cookie",
          defaultValue: "MiniMax session cookie expired. Replace it in Settings.")
    default: break
    }
    if usage.isAuthenticationError {
      return String(
        format: String(
          localized: "auto.components.status.bar.tooltip.8418ec448d",
          defaultValue: "%1$@ usage could not be refreshed. Agent sessions may still be signed in."), providerName(usage.provider))
    }
    return known(error)
  }

  private static func needsCodexSignIn(_ usage: ProviderUsage, _ error: String) -> Bool {
    usage.provider == "codex" && usage.needsCodexSignIn
  }

  private static func isRateLimited(_ usage: ProviderUsage, _ error: String) -> Bool {
    if let kind = usage.metadata.failureKind, kind != "unknown" { return kind == "rate-limited" }
    guard error.range(of: "authentication required", options: .caseInsensitive) == nil else { return false }
    return error.range(of: #"\brate[- ]?limit(?:s|ed)?\b"#, options: [.regularExpression, .caseInsensitive]) != nil
  }
}
