import Foundation

extension AutomationSetup {
  /// The project setup a draft names, across reads of the list.
  public var key: String { [hostId, id, repoId, path].joined(separator: "\n") }
}

// MARK: Unsaved edits

extension AutomationDraft {
  func moved(from original: AutomationDraft) -> Bool {
    setup?.key != original.setup?.key || workspaceMode != original.workspaceMode || workspaceId != original.workspaceId
  }

  /// The save decides setup again, so its choice and pin replace the saved approval (automation-setup-redecision.ts).
  public func setupRedecided(from original: AutomationDraft) -> Bool {
    targetEdited || setupDecisionEdited || moved(from: original) || baseBranch != original.baseBranch
      || setupDecision != original.setupDecision
  }

  private var fields: [String: String] {
    [
      "name": name, "prompt": prompt, "agentId": agentId, "rrule": rrule, "timezone": timezone, "setup": setup?.key ?? "",
      "workspaceMode": workspaceMode, "workspaceId": workspaceId ?? "", "baseBranch": baseBranch, "setupDecision": setupDecision,
      "reuseSession": String(reuseSession), "extraAgentArgs": extraAgentArgs, "precheckCommand": precheckCommand,
      "precheckTimeout": precheckTimeout, "grace": grace,
    ]
  }

  /// The changed fields; empty when nothing the person would lose did. Only these are kept, so a field edited
  /// elsewhere since then isn't put back.
  public func edits(from original: AutomationDraft) -> [String: String] {
    let before = original.fields
    return fields.filter { before[$0.key] != $0.value }
  }

  /// Lays kept edits over the form, except a project the computer no longer has.
  public mutating func lay(_ edits: [String: String], targets: AutomationTargets) {
    if let key = edits["setup"] {
      guard let found = targets.setups.first(where: { $0.key == key }) else {
        var rest = edits
        for field in ["setup", "workspaceMode", "workspaceId", "agentId"] { rest[field] = nil }
        return lay(rest, targets: targets)
      }
      setup = found
    }
    if let value = edits["name"] { name = value }
    if let value = edits["prompt"] { prompt = value }
    if let value = edits["agentId"] { agentId = value }
    if let value = edits["rrule"] { rrule = value }
    if let value = edits["timezone"] { timezone = value }
    if let value = edits["workspaceMode"] { workspaceMode = value }
    if let value = edits["workspaceId"] { workspaceId = value.isEmpty ? nil : value }
    if let value = edits["baseBranch"] { baseBranch = value }
    if let value = edits["setupDecision"] { setupDecision = value }
    if let value = edits["reuseSession"] { reuseSession = value == "true" }
    if let value = edits["extraAgentArgs"] { extraAgentArgs = value }
    if let value = edits["precheckCommand"] { precheckCommand = value }
    if let value = edits["precheckTimeout"] { precheckTimeout = value }
    if let value = edits["grace"] { grace = value }
    targetEdited = targetEdited || !Set(edits.keys).isDisjoint(with: ["setup", "workspaceMode", "workspaceId"])
    setupDecisionEdited = setupDecisionEdited || edits["setupDecision"] != nil
  }
}

// MARK: Where it runs

/// What was chosen under each target, so going back to one brings its choices back (use-automation-target-drafts.ts).
public struct AutomationTargetMemory: Sendable {
  public enum Pick: Sendable {
    case project(AutomationSetup)
    case newEachRun
    /// `agentId`: the saved automation's, which an existing workspace starts from.
    case workspace(String, agentId: String?)
  }

  private struct Choices {
    var setup: AutomationSetup?
    var mode: String
    var workspaceId: String?
    var agentId: String
    var reuseSession: Bool
  }

  private var kept: [[String]: Choices] = [:]

  public init() {}

  private static func key(_ draft: AutomationDraft, _ depth: Int) -> [String] {
    Array([draft.setup?.key ?? "", draft.workspaceMode, draft.workspaceId ?? ""].prefix(depth))
  }

  public mutating func select(_ pick: Pick, in draft: inout AutomationDraft) {
    switch pick {
    case .project(let setup):
      apply(to: &draft, depth: 1) {
        $0.setup = setup
        $0.workspaceId = nil
        if setup.isFolder { $0.workspaceMode = "existing" }
        $0.reuseSession = false
        $0.agentId = ""
      }
    case .newEachRun:
      apply(to: &draft, depth: 2) {
        $0.workspaceMode = "new_per_run"
        $0.workspaceId = nil
        $0.reuseSession = false
      }
    case .workspace(let id, let agentId):
      // The mode, then the workspace, as two picks: each restores what was set under it.
      if draft.workspaceMode != "existing" {
        apply(to: &draft, depth: 2) {
          $0.workspaceMode = "existing"
          $0.reuseSession = false
        }
      }
      apply(to: &draft, depth: 3) {
        $0.workspaceId = id
        $0.agentId = agentId ?? ""
      }
    }
  }

  private mutating func apply(to draft: inout AutomationDraft, depth: Int, _ change: (inout AutomationDraft) -> Void) {
    let now = Choices(
      setup: draft.setup, mode: draft.workspaceMode, workspaceId: draft.workspaceId, agentId: draft.agentId, reuseSession: draft.reuseSession)
    for depth in 1...3 { kept[Self.key(draft, depth)] = now }
    var next = draft
    change(&next)
    draft.targetEdited = true
    guard Self.key(next, 3) != Self.key(draft, 3) else { return }
    if let back = kept[Self.key(next, depth)] {
      draft.setup = back.setup
      draft.workspaceMode = back.mode
      draft.workspaceId = back.workspaceId
      draft.agentId = back.agentId
      draft.reuseSession = back.reuseSession
    } else {
      next.targetEdited = true
      draft = next
    }
  }
}

// MARK: Setup script

/// Whether an automation's workspaces may run the project's setup, settled when it is saved as nobody can be asked
/// at a run (automation-setup-preparation.ts).
public enum AutomationSetupApproval: Sendable, Equatable {
  /// The choice to save, and the only setup content it may run; nil when the repository is trusted.
  case settled(decision: String, hash: String?)
  case ask(SetupHookScript, previouslyApproved: Bool, versionOnly: Bool)

  /// `hosts`: how many computers have the repository's id, where trusting one could run another's.
  public static func decide(_ asked: String, hooks: RepoSetupHooks, trust: OrcaHookTrust, repoId: String, hosts: Int) -> Self {
    let decision = asked == "inherit" ? (hooks.runPolicy == "run-by-default" ? "run" : "skip") : asked
    let versionOnly = hosts > 1
    guard decision == "run", hooks.trust != nil || hooks.readsSetupConfig else {
      return .settled(decision: hooks.command == nil ? "inherit" : decision, hash: nil)
    }
    let trusted = !versionOnly && trust.entries[repoId]?["all"]?.objectValue != nil
    guard let script = hooks.trust else {
      if trusted { return .settled(decision: hooks.command == nil ? "inherit" : "run", hash: nil) }
      // Approving no shared setup pins empty content, so setup the branch adds later waits for a review.
      return .settled(decision: "run", hash: OrcaHookTrust.emptyContentHash)
    }
    if trusted { return .settled(decision: "run", hash: nil) }
    if trust.isApproved(repoId: repoId, contentHash: script.contentHash) { return .settled(decision: "run", hash: script.contentHash) }
    return .ask(script, previouslyApproved: trust.wasPreviouslyApproved(repoId: repoId), versionOnly: versionOnly)
  }
}
