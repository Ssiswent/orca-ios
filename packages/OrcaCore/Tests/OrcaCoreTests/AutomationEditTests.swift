import Foundation
import Testing

@testable import OrcaCore

@Suite struct AutomationEditTests {
  private func setup(_ id: String, folder: Bool = false) throws -> AutomationSetup {
    var json: [String: JSONValue] = [
      "id": .string(id), "projectId": "p", "hostId": "local", "repoId": .string("r-\(id)"), "path": .string("/\(id)"),
      "displayName": .string(id), "setupState": "ready",
    ]
    if folder { json["kind"] = "folder" }
    return try #require(AutomationSetup(.object(json), projects: [:]))
  }

  private func draft(_ setup: AutomationSetup?) -> AutomationDraft {
    AutomationDraft(
      name: "A", prompt: "P", agentId: "claude", rrule: "0 9 * * *", timezone: "UTC", setup: setup, workspaceMode: "new_per_run",
      workspaceId: nil)
  }

  @Test func bringsBackATargetsOwnChoices() throws {
    let (one, two) = (try setup("one"), try setup("two", folder: true))
    var memory = AutomationTargetMemory()
    var draft = draft(one)
    memory.select(.workspace("w1", agentId: nil), in: &draft)
    #expect(draft.workspaceMode == "existing" && draft.workspaceId == "w1" && draft.agentId.isEmpty)
    draft.agentId = "codex"
    draft.reuseSession = true
    memory.select(.project(two), in: &draft)
    // A plain folder has no workspace of its own to make.
    #expect(draft.setup == two && draft.workspaceMode == "existing" && draft.workspaceId == nil && !draft.reuseSession)
    memory.select(.project(one), in: &draft)
    #expect(draft.workspaceId == "w1" && draft.agentId == "codex" && draft.reuseSession)
    memory.select(.newEachRun, in: &draft)
    #expect(draft.workspaceMode == "new_per_run" && draft.agentId == "claude")
  }

  @Test func keepsOnlyTheEditedFields() throws {
    let one = try setup("one")
    let original = draft(one)
    var edited = original
    edited.prompt = "Q"
    edited.workspaceMode = "existing"
    edited.workspaceId = "w"
    let edits = edited.edits(from: original)
    #expect(Set(edits.keys) == ["prompt", "workspaceMode", "workspaceId"])
    var renamed = original
    renamed.name = "B"
    renamed.lay(edits, targets: AutomationTargets(setups: [one], sshGenerations: [:], managedSSHTargets: []))
    #expect(renamed.name == "B" && renamed.prompt == "Q" && renamed.workspaceId == "w" && renamed.targetEdited)
    // A project that is gone takes its workspace with it.
    var other = original
    other.lay(
      ["setup": "gone", "workspaceId": "w", "prompt": "Q"], targets: AutomationTargets(setups: [one], sshGenerations: [:], managedSSHTargets: []))
    #expect(other.setup == one && other.workspaceId == nil && other.prompt == "Q")
  }

  @Test func settlesSetupBeforeAnyRun() {
    func decide(_ asked: String, _ hooks: JSONValue, trust: JSONValue = [:], hosts: Int = 1) -> AutomationSetupApproval {
      .decide(asked, hooks: RepoSetupHooks(hooks), trust: OrcaHookTrust(trust), repoId: "r", hosts: hosts)
    }
    let shared: JSONValue = ["setupConfig": ["command": "make"], "setupTrust": ["contentHash": "h", "scriptContent": "make"]]
    let script = SetupHookScript(contentHash: "h", scriptContent: "make")
    #expect(decide("inherit", shared) == .ask(script, previouslyApproved: false, versionOnly: false))
    #expect(decide("inherit", ["setupRunPolicy": "ask", "setupConfig": ["command": "make"]]) == .settled(decision: "skip", hash: nil))
    #expect(decide("run", shared, trust: ["r": ["all": ["approvedAt": 1]]]) == .settled(decision: "run", hash: nil))
    // With the id on two computers, trusting the repository isn't enough.
    #expect(decide("run", shared, trust: ["r": ["all": ["approvedAt": 1]]], hosts: 2) == .ask(script, previouslyApproved: false, versionOnly: true))
    #expect(decide("run", shared, trust: ["r": ["setup": ["contentHash": "h"]]]) == .settled(decision: "run", hash: "h"))
    #expect(decide("run", ["setupConfig": .null]) == .settled(decision: "run", hash: OrcaHookTrust.emptyContentHash))
    // An SSH project's hooks can't be read here, so nothing is pinned.
    #expect(decide("run", [:]) == .settled(decision: "inherit", hash: nil))
  }
}
