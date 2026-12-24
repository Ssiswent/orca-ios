import Foundation

/// One changed file in `git.status` (source-control/git/git-status-reply-schema.ts).
public struct GitStatusEntry: Sendable, Equatable, Hashable {
  /// `staged`, `unstaged` or `untracked`; a row whose area this build doesn't know is dropped.
  public enum Area: String, Sendable {
    case staged, unstaged, untracked
  }

  public var path: String
  /// `modified`, `added`, `deleted`, `renamed`, `untracked`, `copied`; unknown values read as `modified`.
  public var status: String
  public var area: Area
  public var oldPath: String?
  /// `both_modified`, `added_by_us` …
  public var conflictKind: String?
  /// `unresolved` or `resolved_locally`.
  public var conflictStatus: String?
  public var submoduleRoot: String?
  public var submodule: Submodule?
  public var added: Int?
  public var removed: Int?
  /// The staged blob; restaging changes it even when the line counts stay.
  public var indexOid: String?

  /// What changed in a submodule's row: its commit, or only files inside it.
  public struct Submodule: Sendable, Equatable, Hashable {
    public var commitChanged: Bool
    public var restoreRecurses: Bool
  }

  /// How one unresolved conflict can be settled (`git.resolveConflict`).
  public enum ConflictResolution: String, Sendable, CaseIterable {
    case markResolved = "mark_resolved"
    case keepFile = "keep_file"
    case keepDeletion = "keep_deletion"
  }

  init?(_ json: JSONValue) {
    guard let path = json["path"]?.stringValue, !path.isEmpty,
      let area = json["area"]?.stringValue.flatMap(Area.init(rawValue:))
    else { return nil }
    self.path = path
    self.area = area
    let status = json["status"]?.stringValue ?? "modified"
    self.status =
      ["modified", "added", "deleted", "renamed", "untracked", "copied"].contains(status) ? status : "modified"
    oldPath = json["oldPath"]?.stringValue
    conflictKind = json["conflictKind"]?.stringValue
    conflictStatus = json["conflictStatus"]?.stringValue
    submoduleRoot = json["submoduleRoot"]?.stringValue
    submodule = json["submodule"].flatMap { value in
      guard let commitChanged = value["commitChanged"]?.boolValue else { return nil }
      return Submodule(commitChanged: commitChanged, restoreRecurses: value["restoreRecurses"]?.boolValue ?? false)
    }
    added = json["added"]?.intValue
    removed = json["removed"]?.intValue
    indexOid = json["indexOid"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
  }

  /// Pinned to the Conflicts section, as desktop pins them.
  public var isConflict: Bool { conflictStatus == "unresolved" || conflictStatus == "resolved_locally" }
  /// A submodule row whose commit didn't move has nothing the parent repo can stage.
  public var canStage: Bool {
    guard area != .staged, submoduleRoot == nil, conflictStatus != "unresolved" else { return false }
    return !(area == .unstaged && status != "deleted" && submodule?.commitChanged == false)
  }
  public var canUnstage: Bool { area == .staged && submoduleRoot == nil }
  public var canDiscard: Bool {
    guard !isConflict, submoduleRoot == nil, area != .staged else { return false }
    return submodule == nil || status == "deleted" || submodule?.restoreRecurses == true
  }
  /// What unstaging this row sends: a staged rename's old path is its own staged deletion.
  public var unstagePaths: [String] {
    guard status == "renamed", let oldPath else { return [path] }
    return [path, oldPath]
  }
  /// source-control-entry-actions.ts getConflictResolutions.
  public var conflictResolutions: [ConflictResolution] {
    guard conflictStatus == "unresolved", let conflictKind, submoduleRoot == nil else { return [] }
    if status == "deleted" { return [.keepDeletion] }
    if conflictKind == "deleted_by_us" || conflictKind == "deleted_by_them" { return [.keepFile, .keepDeletion] }
    return [.markResolved]
  }
  /// Unresolved conflicts cannot open as stable files.
  public var canOpen: Bool { conflictStatus != "unresolved" }
}

/// `upstreamStatus` in `git.status`.
public struct GitUpstreamStatus: Sendable, Equatable {
  public var hasUpstream: Bool
  public var ahead: Int
  public var behind: Int
  public var upstreamName: String?
  /// What the remote has over the branch is only older copies of its commits, as after a rebase.
  public var behindIsOlderCopies: Bool

  /// Replacing the remote is the next step; a pull would bring the old copies back (git-upstream-status.ts).
  public var needsForcePush: Bool { hasUpstream && ahead > 0 && behind > 0 && behindIsOlderCopies }

  /// Nothing of its own to push, only commits to catch up on.
  public var isBehindOnly: Bool { hasUpstream && ahead == 0 && behind > 0 }

  init?(_ json: JSONValue?) {
    guard let json, let hasUpstream = json["hasUpstream"]?.boolValue else { return nil }
    self.hasUpstream = hasUpstream
    ahead = json["ahead"]?.intValue ?? 0
    behind = json["behind"]?.intValue ?? 0
    upstreamName = json["upstreamName"]?.stringValue
    behindIsOlderCopies = json["behindCommitsArePatchEquivalent"]?.boolValue == true
  }
}

/// `git.status` for one worktree.
public struct GitStatus: Sendable, Equatable {
  public var entries: [GitStatusEntry]
  /// The checked-out branch without `refs/heads/`; nil on a detached HEAD.
  public var branch: String?
  public var head: String?
  public var upstream: GitUpstreamStatus?
  /// `merge`, `rebase`, `cherry-pick`, `unknown`, or nil when none is in progress.
  public var conflictOperation: String?
  /// The host's own failure reading status, sent with whatever entries it got.
  public var readError: String?
  /// The tree has more changes than the host lists.
  public var isCapped: Bool

  /// The branch as the header names it: a detached HEAD goes by its commit.
  public var headLabel: String? { branch ?? head.map { String($0.prefix(7)) } }

  init(_ json: JSONValue) {
    entries = (json["entries"]?.arrayValue ?? []).compactMap(GitStatusEntry.init)
    let branch = json["branch"]?.stringValue
    self.branch = branch.map { $0.hasPrefix("refs/heads/") ? String($0.dropFirst("refs/heads/".count)) : $0 }
      .flatMap { $0.isEmpty ? nil : $0 }
    head = json["head"]?.stringValue
    upstream = GitUpstreamStatus(json["upstreamStatus"])
    let operation = json["conflictOperation"]?.stringValue
    conflictOperation = operation == nil || operation == "none" ? nil : operation
    readError = json["readError"]?.stringValue
    isCapped = json["didHitLimit"]?.boolValue == true
  }
}

/// `git.localBranches`: branch names, and the checked-out one (nil on a detached HEAD).
public struct GitLocalBranches: Sendable, Equatable {
  public var current: String?
  public var branches: [String]

  init(_ json: JSONValue) {
    current = json["current"]?.stringValue
    branches = (json["branches"]?.arrayValue ?? []).compactMap(\.stringValue)
  }
}

/// `git.diff` for one file: both sides, or why there is no text to show.
public enum GitFileDiff: Sendable, Equatable {
  case text(original: String, modified: String)
  case image(Data)
  case binary
  case tooLarge
  /// Deleted, and nothing left to read.
  case deleted

  init(_ result: JSONValue) {
    switch result["kind"]?.stringValue {
    case "text" where result["largeDiffRenderLimit"]?["limited"]?.boolValue == true:
      self = .tooLarge
    case "text":
      self = .text(
        original: result["originalContent"]?.stringValue ?? "", modified: result["modifiedContent"]?.stringValue ?? "")
    case "too-large":
      self = .tooLarge
    default:
      if result["tooLarge"]?.boolValue == true {
        self = .tooLarge
        return
      }
      // A deleted image has only its original side.
      let content = [result["modifiedContent"], result["originalContent"]].compactMap { $0?.stringValue }.first { !$0.isEmpty }
      if result["isImage"]?.boolValue == true, let data = content.flatMap({ Data(base64Encoded: $0) }) {
        self = .image(data)
      } else {
        self = .binary
      }
    }
  }
}

/// A git action the host accepted and then refused in its reply.
public struct GitActionFailure: LocalizedError, Sendable, Equatable {
  /// Nil when the host gave no reason.
  public var message: String?
  public var errorDescription: String? { message }

  public init(message: String?) {
    self.message = message
  }
}

/// `git.commit`: the host can accept the call and still fail the commit (a hook, nothing staged).
public struct GitCommitOutcome: Sendable, Equatable {
  public var success: Bool
  public var error: String?
}

/// What the desktop's settings say about Source Control (mobile-source-control-settings.ts).
public struct SourceControlSettings: Sendable, Equatable {
  public var stagedFirst = false
  /// "On this branch" compares with the branch's own upstream when nothing pins a base.
  public var comparesUpstream = false
  public var showsWhitespace = false
  public var writesWithAI = true
  /// Logins the user marked as bots on the desktop, lowercased.
  public var botAuthors: Set<String> = []
  /// How often open reviews are read again: `default`, `reduced`, `minimal` or `off`.
  public var prAutoRefresh = "default"

  public init() {}

  init(_ settings: JSONValue?) {
    stagedFirst = settings?["sourceControlGroupOrder"]?.stringValue == "staged-first"
    comparesUpstream = settings?["sourceControlCompareAgainstUpstream"]?.boolValue == true
    showsWhitespace = settings?["diffShowWhitespace"]?.boolValue == true
    botAuthors = Set((settings?["prBotAuthorOverrides"]?.arrayValue ?? []).compactMap { $0.stringValue?.lowercased() })
    prAutoRefresh = settings?["prAutoRefresh"]?.stringValue ?? "default"
    writesWithAI = settings?["sourceControlAi"]?["enabled"]?.boolValue ?? true
  }
}

/// The host is too old to stage changes it didn't list; nothing was staged.
public struct StageAllNeedsNewerHost: Error {}

extension HostAPI {
  /// `settings.get`'s Source Control fields; nil when it can't be read.
  public func sourceControlSettings() async -> SourceControlSettings? {
    guard let reply = try? await connection.request("settings.get", [:]) else { return nil }
    return SourceControlSettings(reply["settings"])
  }

  /// Hooks and large pushes routinely run past two minutes (git-write-rpc-timeout.ts).
  static let gitWriteTimeout: Duration = .seconds(600)

  private func gitParams(_ worktreeId: String, _ extra: [String: JSONValue] = [:]) -> JSONValue {
    .object(extra.merging(["worktree": .string("id:\(worktreeId)")]) { $1 })
  }

  /// `git.status` with per-file line counts. A `background` read is one nobody asked for: the host may reuse its
  /// line counts and run it after other work.
  public func gitStatus(worktreeId: String, background: Bool = false) async throws -> GitStatus {
    let extra: [String: JSONValue] = background ? ["reuseLineStats": true, "admissionTier": "background"] : [:]
    return GitStatus(try await connection.request("git.status", gitParams(worktreeId, extra)))
  }

  /// `git.diff`: the staged side compares HEAD with the index, otherwise the index with the working tree.
  public func gitDiff(worktreeId: String, entry: GitStatusEntry) async throws -> GitFileDiff {
    let staged = entry.area == .staged
    var params: [String: JSONValue] = ["filePath": .string(entry.path), "staged": .bool(staged)]
    if staged, let oldPath = entry.oldPath { params["oldPath"] = .string(oldPath) }
    do {
      return try await readDiff("git.diff", gitParams(worktreeId, params))
    } catch let error as RPCError where entry.status == "deleted" && !error.isUnsupportedMethod {
      return .deleted
    }
  }

  /// One file as the branch changed it, from the merge base to its head (`git.branchDiff`).
  public func gitBranchDiff(worktreeId: String, file: GitChangedFile, compare: GitBranchCompareSummary) async throws
    -> GitFileDiff
  {
    var range: [String: JSONValue] = ["baseRef": .string(compare.baseRef)]
    if let oid = compare.baseOid { range["baseOid"] = .string(oid) }
    if let oid = compare.headOid { range["headOid"] = .string(oid) }
    if let oid = compare.mergeBase { range["mergeBase"] = .string(oid) }
    var params: [String: JSONValue] = ["filePath": .string(file.path), "compare": .object(range)]
    if let oldPath = file.oldPath { params["oldPath"] = .string(oldPath) }
    return try await readDiff("git.branchDiff", gitParams(worktreeId, params))
  }

  private func readDiff(_ method: String, _ params: JSONValue) async throws -> GitFileDiff {
    do {
      return GitFileDiff(try await connection.request(method, params, timeout: .seconds(60)))
    } catch let error as RPCError where error.code == "diff_too_large" {
      return .tooLarge
    }
  }

  /// One file as a commit changed it (`git.commitDiff`).
  public func gitCommitDiff(worktreeId: String, file: GitChangedFile, commitId: String, parentId: String?) async throws
    -> GitFileDiff
  {
    var params: [String: JSONValue] = [
      "filePath": .string(file.path), "commitOid": .string(commitId),
      "parentOid": parentId.map(JSONValue.string) ?? .null,
    ]
    if let oldPath = file.oldPath { params["oldPath"] = .string(oldPath) }
    return try await readDiff("git.commitDiff", gitParams(worktreeId, params))
  }

  /// Settles one conflicted file (`git.resolveConflict`).
  public func gitResolveConflict(worktreeId: String, path: String, resolution: GitStatusEntry.ConflictResolution)
    async throws
  {
    _ = try await connection.request(
      "git.resolveConflict",
      gitParams(worktreeId, ["filePath": .string(path), "resolution": .string(resolution.rawValue)]),
      timeout: .seconds(60))
  }

  /// Fetch, pull, then push only what the pull left ahead (use-mobile-git-requests.ts runMobileGitSyncSteps).
  public func gitSync(worktreeId: String) async throws {
    try await gitFetch(worktreeId: worktreeId)
    try await gitPull(worktreeId: worktreeId)
    let upstream: GitUpstreamStatus?
    do {
      upstream = GitUpstreamStatus(
        try await connection.request("git.upstreamStatus", gitParams(worktreeId, ["divergedProbeMode": "fast"])))
    } catch let error as RPCError where error.code == "method_not_found" {
      upstream = try await gitStatus(worktreeId: worktreeId).upstream
    }
    if let upstream, upstream.ahead > 0 { try await gitPush(worktreeId: worktreeId) }
  }

  public func gitStage(worktreeId: String, path: String) async throws {
    _ = try await connection.request("git.stage", gitParams(worktreeId, ["filePath": .string(path)]))
  }

  public func gitStage(worktreeId: String, paths: [String]) async throws {
    _ = try await connection.request(
      "git.bulkStage", gitParams(worktreeId, ["filePaths": .array(paths.map(JSONValue.string))]))
  }

  /// Stages everything, listed or not. An older host would stage the empty list and call it done, so its receipt is
  /// required (git-stage-worktree-scope.ts).
  public func gitStageEverything(worktreeId: String) async throws {
    let reply = try await connection.request(
      "git.bulkStage", gitParams(worktreeId, ["filePaths": [], "scope": "all"]), timeout: .seconds(60))
    guard reply["stagedScope"]?.stringValue == "all" else { throw StageAllNeedsNewerHost() }
  }

  public func gitUnstage(worktreeId: String, paths: [String]) async throws {
    _ = try await connection.request(
      "git.bulkUnstage", gitParams(worktreeId, ["filePaths": .array(paths.map(JSONValue.string))]))
  }

  /// `git.discard`: throws away the file's working-tree changes (deletes it when untracked).
  public func gitDiscard(worktreeId: String, path: String) async throws {
    _ = try await connection.request("git.discard", gitParams(worktreeId, ["filePath": .string(path)]))
  }

  /// `git.commit` of what is staged.
  public func gitCommit(worktreeId: String, message: String) async throws -> GitCommitOutcome {
    let result = try await connection.request(
      "git.commit", gitParams(worktreeId, ["message": .string(message)]), timeout: Self.gitWriteTimeout)
    // A missing or null outcome is a failed commit, as the official client reads it.
    return GitCommitOutcome(
      success: result["success"]?.boolValue ?? false,
      error: result["error"]?.stringValue ?? result["error"]?["message"]?.stringValue)
  }

  /// `git.push`; `publish` pushes a branch that has no upstream yet and sets one, `forceWithLease` replaces the
  /// remote branch unless it moved since the last fetch.
  public func gitPush(worktreeId: String, publish: Bool = false, forceWithLease: Bool = false) async throws {
    var extra: [String: JSONValue] = [:]
    if publish { extra["publish"] = true }
    if forceWithLease { extra["forceWithLease"] = true }
    _ = try await connection.request("git.push", gitParams(worktreeId, extra), timeout: Self.gitWriteTimeout)
  }

  /// Pulls only when the branch can move forward without a merge.
  public func gitFastForward(worktreeId: String) async throws {
    _ = try await connection.request("git.fastForward", gitParams(worktreeId), timeout: Self.gitWriteTimeout)
  }

  /// The worktree's local branches and the one checked out (`git.localBranches`).
  public func gitLocalBranches(worktreeId: String) async throws -> GitLocalBranches {
    GitLocalBranches(try await connection.request("git.localBranches", gitParams(worktreeId)))
  }

  public func gitCheckout(worktreeId: String, branch: String) async throws {
    _ = try await connection.request("git.checkout", gitParams(worktreeId, ["branch": .string(branch)]), timeout: .seconds(60))
  }

  /// Ends a paused merge or rebase: `git.abortMerge`, `git.abortRebase`, or `git.completeMerge` to commit it.
  public func gitConflictOperation(_ method: String, worktreeId: String) async throws {
    let reply = try await connection.request(method, gitParams(worktreeId), timeout: Self.gitWriteTimeout)
    // The merge commit can fail (a hook, a file still in conflict) inside a reply that arrived fine.
    if method == "git.completeMerge", reply["success"]?.boolValue != true {
      throw GitActionFailure(message: reply["error"]?.stringValue)
    }
  }

  public func gitPull(worktreeId: String) async throws {
    _ = try await connection.request("git.pull", gitParams(worktreeId), timeout: Self.gitWriteTimeout)
  }

  public func gitFetch(worktreeId: String) async throws {
    _ = try await connection.request("git.fetch", gitParams(worktreeId), timeout: Self.gitWriteTimeout)
  }
}
