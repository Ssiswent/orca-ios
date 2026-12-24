import Foundation

/// What a workspace delete does with the project's archive hook (archive-hook-run-decision.ts).
public enum ArchiveHookDecision: Sendable, Equatable {
  case run
  /// The script or its trust could not be read, so it stays unrun.
  case skip
  case ask(ArchiveHookPrompt, trust: OrcaHookTrust)
}

public struct ArchiveHookPrompt: Sendable, Equatable {
  /// The trust key: the project, or its group's host-scoped key.
  public var trustId: String
  public var repoName: String
  public var script: SetupHookScript
  public var previouslyApproved: Bool
  /// The project id is on several hosts, or that can't be ruled out: only this version can be approved.
  public var versionOnly: Bool
  /// Set when every workspace of the project shares one folder; empty when the host doesn't name it.
  public var sharedFolder: String?
}

/// How `worktree.rm` / `folderWorkspace.delete` treats the archive hook.
public struct WorkspaceRemoval: Sendable, Equatable {
  public var runHooks: Bool
  /// Delete Anyway: the hook ran and failed, and the user goes on.
  public var allowFailedArchiveHook: Bool

  public init(runHooks: Bool, allowFailedArchiveHook: Bool = false) {
    self.runHooks = runHooks
    self.allowFailedArchiveHook = allowFailedArchiveHook
  }

  public static let archiveHookFailedCode = "worktree_archive_hook_failed"
}

/// Ignored files only this worktree holds (`git.atRiskLocalFiles`).
public struct AtRiskLocalFiles: Sendable, Equatable {
  public var count: Int
  public var samplePaths: [String]
  /// False when the scan stopped early: the rest is unknown, never safe.
  public var complete: Bool
  /// The Archive script is only in this checkout, so deleting won't run it.
  public var archiveHookOnlyInCheckout = false

  public init(count: Int, samplePaths: [String], complete: Bool, archiveHookOnlyInCheckout: Bool = false) {
    self.archiveHookOnlyInCheckout = archiveHookOnlyInCheckout
    self.count = count
    self.samplePaths = samplePaths
    self.complete = complete
  }
}

/// What deleting a workspace throws away (workspace-delete-loss.ts).
public enum WorkspaceDeleteLoss: Sendable, Equatable {
  /// A folder or the project's own checkout, whose files stay.
  case none
  case checking
  case unchecked
  /// `ignored` is nil on a host that can't scan for them.
  case known(changes: Int, ignored: AtRiskLocalFiles?)
}

extension Worktree {
  public var isFolderId: Bool { id.hasPrefix("folder:") }

  /// The group id behind a project-group row, whose repo id is synthetic (`folder-workspace:<group id>`).
  var projectGroupId: String? {
    let prefix = "folder-workspace:"
    return repoId.hasPrefix(prefix) && repoId.count > prefix.count ? String(repoId.dropFirst(prefix.count)) : nil
  }

  /// Where the desktop keeps trust for this row's hooks (projectGroupHookTrustKey).
  var hookTrustId: String {
    guard let group = projectGroupId else { return repoId }
    return "group-hooks:" + JSONValue.array([.string(hostId ?? "local"), .string(group)]).serialized()
  }
}

/// Which full-page state replaces a computer's workspace list (host-workspace-list-state.ts).
public enum WorkspaceListState: Sendable, Equatable {
  case authFailed, unreachable, loading, failed(String), empty

  public static func select(
    connection: ConnectionState, loaded: Bool, rows: Int, sections: Int, error: String?
  ) -> WorkspaceListState? {
    if connection == .authFailed { return .authFailed }
    let outage: Bool
    switch connection {
    case .relayUnavailable, .disconnected: outage = true
    case .reconnecting(let attempt): outage = attempt >= 3
    default: outage = false
    }
    if rows == 0, outage { return .unreachable }
    if rows == 0, connection != .connected || (!loaded && error == nil) { return .loading }
    guard connection == .connected else { return nil }
    if let error, rows == 0 { return .failed(error) }
    return loaded && sections == 0 ? .empty : nil
  }
}

/// Which of a section's workspaces fold under its "N more" row (simple-workspace-fold.ts).
public enum WorkspaceFold {
  static let inactiveAfter: Double = 48 * 60 * 60 * 1000

  static func isInactive(_ row: Worktree, now: Double) -> Bool {
    guard !row.isActive, !row.isPinned, !row.unread, row.liveTerminalCount == 0, row.agents.isEmpty,
      let at = row.activityAt
    else { return false }
    return now - at > inactiveAfter
  }

  /// Splits by subtree: a parent folds with its children, only when every one is inactive. A section keeps at least one.
  /// The indexes of the roots that fold.
  static func folded(_ branches: [LineageBranch<Worktree>], now: Double) -> Set<Int> {
    func inactive(_ branch: LineageBranch<Worktree>) -> Bool {
      isInactive(branch.entry, now: now) && branch.children.allSatisfy(inactive)
    }
    let folded = branches.indices.filter { inactive(branches[$0]) }
    return Set(folded.count == branches.count ? folded.dropFirst() : folded[...])
  }
}

extension HostAPI {
  /// Marks a workspace read or unread. A manual read also clears its agents' alerts; opening one doesn't.
  public func setUnread(_ unread: Bool, worktree selector: String, acknowledge: Bool = false) async throws {
    var params: [String: JSONValue] = ["worktree": .string(selector), "isUnread": .bool(unread)]
    if acknowledge { params["acknowledgeAttention"] = true }
    _ = try await connection.request("worktree.set", .object(params))
  }

  /// Renames a workspace; an empty name goes back to the branch's or the folder's.
  public func rename(worktree selector: String, to name: String) async throws {
    _ = try await connection.request("worktree.set", ["worktree": .string(selector), "displayName": .string(name)])
  }

  public func setStatus(_ status: String, worktree selector: String) async throws {
    _ = try await connection.request("worktree.set", ["worktree": .string(selector), "workspaceStatus": .string(status)])
  }

  public func sleep(worktree selector: String) async throws {
    _ = try await connection.request("worktree.sleep", ["worktree": .string(selector)])
  }

  /// The workspaces whose notifications are muted on the desktop; nil when it is too old to mute one.
  public func mutedWorkspaces() async throws -> [String: Bool]? {
    let ui = try await connection.request("ui.get", [:])["ui"]
    return ui?["notificationsMutedByWorktree"]?.objectValue.map { $0.compactMapValues(\.boolValue) }
  }

  /// Hosts without the single-workspace write get the whole map back (workspace-row-menu-operations.ts).
  public func setMuted(_ muted: Bool, worktreeId: String) async throws {
    do {
      _ = try await connection.request(
        "ui.setWorkspaceNotificationMuted", ["worktreeId": .string(worktreeId), "muted": .bool(muted)])
    } catch let error as RPCError where error.isUnsupportedMethod {
      var map = try await mutedWorkspaces() ?? [:]
      map[worktreeId] = muted ? true : nil
      _ = try await connection.request("ui.set", ["notificationsMutedByWorktree": .object(map.mapValues(JSONValue.bool))])
    }
  }

  /// Deletes a workspace (worktree-remove-request.ts): a git worktree with `worktree.rm`, uncommitted work and all;
  /// a folder workspace leaves Orca and its folder stays on disk. Throws the desktop's refusal.
  public func removeWorkspace(_ worktree: Worktree, _ removal: WorkspaceRemoval) async throws {
    var params: [String: JSONValue] = ["runHooks": .bool(removal.runHooks)]
    if removal.allowFailedArchiveHook { params["allowFailedArchiveHook"] = true }
    // The host runs the hook, and a recipe's destroy step, before it answers.
    var timeout: Duration = .seconds(removal.runHooks ? 300 : 180)
    if worktree.isFolderId {
      params["folderWorkspaceId"] = .string(String(worktree.id.dropFirst("folder:".count)))
      params["requireUniqueId"] = true
      _ = try await connection.request("folderWorkspace.delete", .object(params), timeout: timeout)
    } else {
      params["worktree"] = .string(worktree.selector)
      params["force"] = true
      if worktree.recipeEnvironment != nil {
        params["destroyHost"] = true
        timeout = .seconds(1800)
      }
      _ = try await connection.request("worktree.rm", .object(params), timeout: timeout)
    }
  }

  /// Nil on a host from before phones could ask; a scan that failed reads as incomplete.
  func atRiskLocalFiles(worktree selector: String) async -> AtRiskLocalFiles? {
    do {
      let reply = try await connection.request("git.atRiskLocalFiles", ["worktree": .string(selector)])
      return AtRiskLocalFiles(
        count: reply["count"]?.intValue ?? 0,
        samplePaths: (reply["samplePaths"]?.arrayValue ?? []).compactMap(\.stringValue),
        complete: reply["complete"]?.boolValue ?? false,
        archiveHookOnlyInCheckout: reply["archiveHookOnlyInCheckout"]?.boolValue ?? false)
    } catch let error as RPCError where error.isUnsupportedMethod {
      return nil
    } catch {
      return AtRiskLocalFiles(count: 0, samplePaths: [], complete: false)
    }
  }

  public func deleteLoss(of worktree: Worktree) async -> WorkspaceDeleteLoss {
    guard !worktree.isFolderId, !worktree.isMainWorktree else { return .none }
    async let ignored = atRiskLocalFiles(worktree: worktree.selector)
    guard let status = try? await gitStatus(worktreeId: worktree.id), status.readError == nil
    else { return .unchecked }
    return .known(changes: status.entries.count, ignored: await ignored)
  }

  /// Whether a delete runs the project's archive script. One that can't be read or checked against trust doesn't run.
  /// `repoIds` are the desktop's own projects; `approvedHash` is what the user already approved for this delete.
  public func archiveHookDecision(for worktree: Worktree, repoIds: [String], approvedHash: String? = nil) async
    -> ArchiveHookDecision
  {
    guard let hooks = try? await connection.request("repo.hooks", ["repo": .string("id:\(worktree.repoId)")]),
      let archive = hooks["archiveTrust"]
    else { return .skip }
    if archive.isNull { return .run }
    guard let script = SetupHookScript(archive),
      let ui = try? await connection.request("ui.get", [:])
    else { return .skip }
    let trust = OrcaHookTrust(ui["ui"]?["trustedOrcaHooks"])
    let trustId = worktree.hookTrustId
    // Without the desktop's list a same-id project elsewhere can't be ruled out.
    let hosts = repoIds.isEmpty ? 2 : max(repoIds.filter { $0 == trustId }.count, 1)
    if script.contentHash == approvedHash || trust.isAlwaysTrusted(repoId: trustId, hostsWithRepo: hosts)
      || trust.isApproved(repoId: trustId, kind: "archive", contentHash: script.contentHash)
    {
      return .run
    }
    let shared = worktree.projectGroupId != nil || worktree.isFolderWorkspace || archive["sharedFolder"] != nil
    return .ask(
      ArchiveHookPrompt(
        trustId: trustId, repoName: worktree.repo, script: script,
        previouslyApproved: trust.wasPreviouslyApproved(repoId: trustId, kind: "archive"), versionOnly: hosts > 1,
        sharedFolder: shared ? archive["sharedFolder"]?.stringValue ?? "" : nil),
      trust: trust)
  }
}

extension RPCError {
  /// The host is from before this method, or refuses it to phones.
  public var isUnsupportedMethod: Bool { code == "method_not_found" || code == "forbidden" }
}
