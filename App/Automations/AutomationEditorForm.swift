import Observation
import OrcaCore
import UIKit

/// The editor's draft and what it is picked from, shared by its sheet and its Advanced page
/// (use-automation-editor-draft.ts, automation-target-inventory.ts).
@Observable @MainActor
final class AutomationEditorForm {
  let model: AutomationsModel
  let automation: Automation?
  private(set) var draft: AutomationDraft
  private(set) var original: AutomationDraft
  private(set) var targets: AutomationTargets?
  private(set) var agents: [String] = []
  private(set) var agentsLoading = true
  private(set) var agentFailure: Error?
  /// Why the projects didn't load or the save failed.
  private(set) var error: String?
  private(set) var saving = false
  @ObservationIgnored private var memory = AutomationTargetMemory()
  @ObservationIgnored private var agentsOf: String?
  @ObservationIgnored private var reading = false
  @ObservationIgnored private var closed = false
  /// The create the host may already have made, sent again as it was.
  @ObservationIgnored private var attempt: (params: JSONValue, key: String?, draft: AutomationDraft)?

  init(model: AutomationsModel, automation: Automation?) {
    self.model = model
    self.automation = automation
    let saved = AutomationDraft(
      name: automation?.name ?? "", prompt: automation?.prompt ?? "", agentId: automation?.agentId ?? "",
      rrule: automation?.rrule ?? "0 9 * * 1-5", timezone: automation?.timezone ?? TimeZone.current.identifier, setup: nil,
      workspaceMode: automation?.workspaceMode ?? "new_per_run", workspaceId: automation?.workspaceId)
    draft = saved
    original = saved
  }

  private var api: HostAPI { model.session.api }
  var enabled: Bool { !saving && model.connected && targets != nil }
  var changed: Bool { !draft.edits(from: original).isEmpty }
  /// The computer takes agent arguments; an older one would drop them and run without.
  var takesArguments: Bool { model.session.status?.capabilities.contains("automations.extra-agent-args.v1") == true }

  var workspaces: [Worktree] {
    guard let setup = draft.setup else { return [] }
    return model.session.worktrees.filter { $0.repoId == setup.repoId && !$0.isArchived }
  }

  var ready: Bool {
    func filled(_ text: String) -> Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    return enabled && !agentsLoading && filled(draft.name) && filled(draft.prompt) && !draft.agentId.isEmpty
      && (draft.workspaceMode != "existing" || draft.workspaceId != nil) && (automation != nil || draft.setup != nil)
      && (automation == nil || changed)
  }

  // MARK: Reading

  /// `again`: asked for after a failure, which alone doesn't retry.
  func load(again: Bool = false) {
    guard targets == nil, !reading, model.connected, again || error == nil else { return }
    reading = true
    error = nil
    Task {
      do {
        async let read = api.automationTargets()
        let detail: AutomationDetail? = if let automation { try await api.automationDetail(automation) } else { nil }
        let targets = try await read
        start(targets, detail)
        self.targets = targets
        restore()
        loadAgents()
      } catch {
        self.error = AutomationPresentation.failure(error)
        agentsLoading = false
      }
      reading = false
    }
  }

  private func start(_ targets: AutomationTargets, _ detail: AutomationDetail?) {
    if let detail {
      original.apply(detail)
      if let setupId = detail.setupId {
        original.setup = targets.setups.first { $0.id == setupId && $0.hostId == detail.hostId && $0.path == detail.path }
      } else {
        // Saved before run contexts: the project's one setup, when it has exactly one.
        let matches = targets.setups.filter { $0.repoId == detail.projectId }
        original.setup = matches.count == 1 ? matches.first : nil
      }
    } else {
      original.setup = targets.setups.first { !$0.hostId.hasPrefix("runtime:") }
      if original.setup?.isFolder == true { original.workspaceMode = "existing" }
    }
    draft = original
  }

  func loadAgents(again: Bool = false) {
    guard let setup = draft.setup, model.connected, targets != nil else {
      agentsLoading = false
      agents = []
      agentFailure = nil
      agentsOf = nil
      return
    }
    let workspace = draft.workspaceMode == "existing" ? draft.workspaceId : nil
    let place = setup.key + "\n" + (workspace ?? "")
    guard again || place != agentsOf else { return }
    agentsOf = place
    agentsLoading = true
    agents = []
    agentFailure = nil
    Task {
      do {
        let found = try await api.automationAgents(setup, workspaceId: workspace, status: model.session.status)
        guard agentsOf == place else { return }
        agents = found
        // The default agent is part of the untouched form, not an edit to ask about.
        if original.agentId.isEmpty { original.agentId = found.first ?? "" }
        if draft.agentId.isEmpty { draft.agentId = found.first ?? "" }
      } catch {
        guard agentsOf == place else { return }
        agentFailure = error
      }
      agentsLoading = false
    }
  }

  // MARK: Editing

  func change(_ edit: (inout AutomationDraft) -> Void) {
    edit(&draft)
    if error != nil, targets != nil { error = nil }
    keep()
  }

  func select(_ pick: AutomationTargetMemory.Pick) {
    memory.select(pick, in: &draft)
    error = nil
    keep()
    loadAgents()
  }

  // MARK: Kept edits

  private var keptKey: String { "orca.automationDraft.\(model.session.host.id).\(automation?.id ?? "new")" }

  /// Unsaved edits come back when this editor opens again, even after the app was closed.
  private func keep() {
    guard !closed, targets != nil else { return }
    let edits = draft.edits(from: original)
    UserDefaults.standard.set(edits.isEmpty ? nil : edits, forKey: keptKey)
  }

  private func restore() {
    guard let targets, let kept = UserDefaults.standard.dictionary(forKey: keptKey) as? [String: String] else { return }
    draft.lay(kept, targets: targets)
  }

  /// Discarded edits, and edits the computer now holds, don't come back.
  func forget() {
    closed = true
    UserDefaults.standard.removeObject(forKey: keptKey)
  }

  // MARK: Saving

  /// `ask` shows the setup script and gives the answer; nil leaves the editor as it is.
  func save(
    ask: @escaping (SetupHookTrustViewController.Prompt) async -> (run: Bool, alwaysTrust: Bool)?, onSaved: @escaping (String) -> Void
  ) {
    guard ready, let targets else { return }
    saving = true
    error = nil
    Task {
      do {
        if let id = try await write(targets, ask) {
          UINotificationFeedbackGenerator().notificationOccurred(.success)
          forget()
          await model.read()
          saving = false
          return onSaved(id)
        }
      } catch {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        self.error = message(error)
      }
      saving = false
    }
  }

  private func message(_ error: Error) -> String {
    if (error as? RPCError)?.code == "invalid_argument", draft.extraAgentArgs != original.extraAgentArgs {
      return String(localized: "automations.mobile.checkTheExtraAgentArguments", defaultValue: "Check the extra agent arguments.")
    }
    return AutomationPresentation.failure(error)
  }

  private func write(
    _ targets: AutomationTargets, _ ask: (SetupHookTrustViewController.Prompt) async -> (run: Bool, alwaysTrust: Bool)?
  ) async throws -> String? {
    if let automation {
      guard let prepared = try await prepare(ask) else { return nil }
      try await api.updateAutomation(automation, draft: prepared, original: original, targets: targets)
      return automation.id
    }
    // Without its key the host can't tell a second create from the first.
    if let attempt, attempt.key == nil { throw ConnectionError.interrupted }
    if attempt == nil {
      guard let prepared = try await prepare(ask) else { return nil }
      let key =
        model.session.status?.capabilities.contains("automation.create-idempotency.v1") == true ? UUID().uuidString.lowercased() : nil
      attempt = (try api.automationCreateParams(prepared, targets: targets, creationKey: key), key, draft)
    }
    guard let attempt else { return nil }
    do {
      guard let id = try await api.createAutomation(attempt.params) else { throw ConnectionError.interrupted }
      // What changed since the first try goes on top of what it made.
      if !draft.edits(from: attempt.draft).isEmpty {
        await model.read()
        if let row = model.row(id) { try await api.updateAutomation(row, draft: draft, original: attempt.draft, targets: targets) }
      }
      return id
    } catch {
      // Refused outright, so nothing was made and the next try starts over.
      switch error as? ConnectionError {
      case .interrupted, .timedOut: break
      default: self.attempt = nil
      }
      throw error
    }
  }

  /// The automation a lost answer was about, once the list has it.
  var made: Automation? {
    guard automation == nil, !saving, let attempt, let key = attempt.key, draft.edits(from: attempt.draft).isEmpty else { return nil }
    return model.rows.first { $0.creationKey == key }
  }

  private func prepare(
    _ ask: (SetupHookTrustViewController.Prompt) async -> (run: Bool, alwaysTrust: Bool)?
  ) async throws -> AutomationDraft? {
    var next = draft
    func settle(_ decision: String, _ hash: String? = nil) -> AutomationDraft {
      next.setupDecision = decision
      next.setupTrustHash = hash
      return next
    }
    if automation != nil, !draft.setupRedecided(from: original) { return draft }
    guard draft.workspaceMode == "new_per_run" else { return settle("inherit") }
    guard draft.setupDecision != "skip" else { return draft }
    guard let setup = draft.setup else { throw AutomationEditError.unknownDestination }
    // Runs start from the automation's base branch, so its setup is the one to review.
    guard
      let hooks = try? await api.setupHooks(
        repoId: setup.repoId, createSource: .base(baseBranch: draft.baseBranch.isEmpty ? nil : draft.baseBranch))
    else { return settle("skip") }
    // Approvals are kept on the paired desktop alone, so a server behind it is always asked for, one version at a time.
    let behind = model.session.server != nil
    let trust = behind ? OrcaHookTrust(nil) : await api.orcaHookTrust()
    let hosts = behind ? 2 : model.session.repos.filter { $0.id == setup.repoId }.count
    switch AutomationSetupApproval.decide(draft.setupDecision, hooks: hooks, trust: trust, repoId: setup.repoId, hosts: hosts) {
    case .settled(let decision, let hash): return settle(decision, hash)
    case .ask(let script, let approved, let versionOnly):
      let prompt = SetupHookTrustViewController.Prompt(
        repoId: setup.repoId, repoName: setup.displayName, script: script, previouslyApproved: approved, versionOnly: versionOnly,
        createdBranch: false, unattended: true)
      guard let answer = await ask(prompt) else { return nil }
      guard answer.run else { return settle("skip") }
      if versionOnly, !behind { _ = try await api.approveHook(repoId: setup.repoId, contentHash: script.contentHash) }
      if answer.alwaysTrust { _ = try await api.approveHook(repoId: setup.repoId, contentHash: nil) }
      return settle("run", versionOnly ? script.contentHash : nil)
    }
  }
}
