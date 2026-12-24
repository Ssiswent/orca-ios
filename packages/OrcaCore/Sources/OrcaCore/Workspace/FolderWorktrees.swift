import Foundation

/// The worktrees attached to a folder workspace (mobile/src/source-control/folder).
extension Worktree {
  /// Worktrees made from the folder, with theirs, oldest first.
  public static func attached(to folder: Worktree, in rows: [Worktree]) -> [Worktree] {
    func find(_ branches: [LineageBranch<Worktree>]) -> LineageBranch<Worktree>? {
      for branch in branches {
        if branch.entry.id == folder.id { return branch }
        if let found = find(branch.children) { return found }
      }
      return nil
    }
    func all(_ branch: LineageBranch<Worktree>) -> [Worktree] { branch.children.flatMap { [$0.entry] + all($0) } }
    // A pin moves a row in the list, not out of its folder.
    let unpinned = rows.map { row in
      var row = row
      row.isPinned = false
      return row
    }
    guard let branch = find(lineage(unpinned)) else { return [] }
    return all(branch).sorted { ($0.createdAt ?? 0, $0.id) < ($1.createdAt ?? 0, $1.id) }
  }
}

/// How making a worktree in one of a folder's repositories went (folder-repo-worktree-create.ts).
public enum FolderWorktreeOutcome: Sendable, Equatable {
  case created(name: String, warning: String?)
  /// Refused before anything was made: the name is taken, or the repository asks whether to run setup.
  case needsForm
  /// The reply was lost, or a repeat was refused as taken.
  case maybeCreated
  /// An unconfirmed one needs a setup choice before it is asked for again.
  case needsSetupChoice
  case failed(String)
}

/// Makes worktrees named after the folder, one at a time per repository. An unconfirmed one is asked for again under
/// the same name, so it can't be made twice.
@MainActor @Observable
public final class FolderWorktreeCreator {
  private struct Pending {
    var name: String
    var sending = true
  }

  /// Shared, so leaving the page and coming back can't send a second create.
  public static let shared = FolderWorktreeCreator()

  private var pending: [String: Pending] = [:]

  public init() {}

  private static func key(_ session: HostSession, _ folder: Worktree, _ repoId: String) -> String {
    "\(session.host.id)|\(folder.id)|\(repoId)"
  }

  public func isSending(_ session: HostSession, folder: Worktree, repoId: String) -> Bool {
    pending[Self.key(session, folder, repoId)]?.sending == true
  }

  /// Forgets an unconfirmed create once the folder lists a worktree of its repository.
  public func settle(_ session: HostSession, folder: Worktree, members: [Worktree]) {
    for repoId in Set(members.map(\.repoId)) {
      let key = Self.key(session, folder, repoId)
      if pending[key]?.sending == false { pending[key] = nil }
    }
  }

  /// nil when one is already being made there.
  public func create(in repoId: String, of folder: Worktree, on session: HostSession, skippingSetup: Bool = false) async
    -> FolderWorktreeOutcome?
  {
    let key = Self.key(session, folder, repoId)
    let earlier = pending[key]
    guard earlier?.sending != true else { return nil }
    let name = earlier?.name ?? folder.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    pending[key] = Pending(name: name)
    var request = WorkspaceCreateRequest(
      repoId: repoId, name: name, displayName: name, nameWasGenerated: false, setupDecision: skippingSetup ? "skip" : "inherit")
    request.parentWorkspace = folder.id
    request.exactName = true
    let outcome: FolderWorktreeOutcome
    do {
      let result = try await session.api.createWorkspace(request, support: WorkspaceCreateSupport(session.status))
      outcome = .created(name: result.name, warning: result.warning)
    } catch {
      outcome = Self.outcome(of: error, unconfirmed: earlier != nil)
    }
    switch outcome {
    case .created, .needsForm: pending[key] = nil
    case .failed where earlier == nil: pending[key] = nil
    default: pending[key]?.sending = false
    }
    return outcome
  }

  static func outcome(of error: Error, unconfirmed: Bool) -> FolderWorktreeOutcome {
    guard case .refused(let message)? = error as? WorkspaceCreateFailure else {
      if case .busy? = error as? WorkspaceCreateFailure, !unconfirmed { return .failed("") }
      if let error = error as? ConnectionError, !error.leavesOutcomeUnknown, !unconfirmed { return .failed("") }
      return .maybeCreated
    }
    let taken = message.contains(HostAPI.exactNameTaken)
    let asksSetup = message.contains("Setup decision required for this repository")
    if unconfirmed { return taken ? .maybeCreated : asksSetup ? .needsSetupChoice : .failed(message) }
    return taken || asksSetup ? .needsForm : .failed(message)
  }
}

extension HostCapability {
  /// Honours `create-exact`: the unsuffixed new branch, or a coded refusal.
  public static let createExactName = "worktree.create.exact-name.v1"
}

extension HostAPI {
  static let exactNameTaken = "worktree_create_exact_name_taken"

  /// Branch, changes and how far it stands from its upstream, without line counts.
  public func gitStatusSummary(worktreeId: String) async throws -> GitStatus {
    GitStatus(
      try await connection.request("git.status", ["worktree": .string("id:\(worktreeId)"), "includeLineStats": false]))
  }

  /// The git repositories of a folder workspace's project group a worktree can be made in.
  public func folderRepositories(of folder: Worktree) async throws -> [Repo] {
    guard let groupId = folder.projectGroupId else { return [] }
    async let repos = reposReply()
    async let groups = connection.request("projectGroup.list", [:])
    return Self.folderRepositories(groupId: groupId, repos: try await repos.raw, groups: try await groups)
  }

  static func folderRepositories(groupId: String, repos: JSONValue, groups: JSONValue) -> [Repo] {
    let groups = groups["groups"]?.arrayValue ?? []
    guard let group = groups.first(where: { $0["id"]?.stringValue == groupId }),
      let folder = group["parentPath"]?.stringValue, !folder.isEmpty
    else { return [] }
    var ids: Set<String> = [groupId]
    var queue = [groupId]
    while let next = queue.popLast() {
      for child in groups where child["parentGroupId"]?.stringValue == next {
        if let id = child["id"]?.stringValue, ids.insert(id).inserted { queue.append(id) }
      }
    }
    func computer(_ json: JSONValue) -> String {
      if let host = json["executionHostId"]?.stringValue, !host.isEmpty { return host }
      return json["connectionId"]?.stringValue.map { "ssh:\($0)" } ?? "local"
    }
    let root = folder.hasSuffix("/") ? String(folder.dropLast()) : folder
    return (repos["repos"]?.arrayValue ?? []).compactMap { row in
      guard let repo = Repo(row), !repo.isFolder, computer(row) == computer(group), !computer(row).hasPrefix("ssh:") else { return nil }
      let path = repo.path ?? ""
      let inside = path == root || path.hasPrefix(root + "/") || path.hasPrefix(root + "\\")
      return inside || row["projectGroupId"]?.stringValue.map(ids.contains) == true ? repo : nil
    }
  }
}
