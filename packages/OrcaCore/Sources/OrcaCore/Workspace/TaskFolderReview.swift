import Foundation

/// The checkouts of a multi-repo workspace and what changed in each (`git.taskFolderStatus`).
public struct TaskFolderReview: Sendable, Equatable {
  public struct Change: Sendable, Equatable {
    public enum Status: Sendable, Equatable { case conflict, untracked, stagedAndUnstaged, staged, unstaged }

    public var path: String
    public var oldPath: String?
    public var status: Status

    init?(_ json: JSONValue) {
      guard let path = json["path"]?.stringValue else { return nil }
      func flag(_ key: String) -> Bool { json[key]?.boolValue == true }
      self.path = path
      oldPath = json["oldPath"]?.stringValue
      status =
        flag("unmerged") ? .conflict
        : flag("untracked") ? .untracked
        : flag("staged") ? (flag("unstaged") ? .stagedAndUnstaged : .staged) : .unstaged
    }
  }

  public struct Checkout: Sendable, Equatable, Identifiable {
    public var id: String { rootPath }
    public var rootPath: String
    public var name: String
    public var relativePath: String
    public var branch: String?
    public var error: String?
    /// Changes whenever the checkout does; nil from a host that can't tell.
    public var token: String?
    public var changes: [Change]

    init?(_ json: JSONValue) {
      guard let rootPath = json["rootPath"]?.stringValue else { return nil }
      self.rootPath = rootPath
      name = json["displayName"]?.stringValue ?? rootPath
      relativePath = json["relativePath"]?.stringValue ?? ""
      branch = json["branch"]?.stringValue
      error = json["error"]?.stringValue
      token = json["statusToken"]?.stringValue
      changes = (json["changes"]?.arrayValue ?? []).compactMap(Change.init)
    }
  }

  public var checkouts: [Checkout]
  /// The checkout the workspace itself stands for, whose full Source Control the app has.
  public var anchor: String?
  /// The repositories whose changes the review follows.
  public var repoIds: Set<String>

  /// Nil for an ordinary workspace, and for a task folder with the one checkout.
  init?(worktree: JSONValue, status: JSONValue) {
    guard let path = worktree["path"]?.stringValue else { return nil }
    let own = AgentHistoryScope.comparable(path)
    let members = (worktree["taskFolderMembers"]?.arrayValue ?? []).filter { $0["kind"]?.stringValue == "git" }
    checkouts = (status["repositories"]?.arrayValue ?? []).compactMap(Checkout.init)
    anchor = checkouts.first { AgentHistoryScope.comparable($0.rootPath) == own }?.rootPath
    repoIds = Set(members.compactMap { $0["repoId"]?.stringValue })
    // A companion that is unavailable for now is missing from the status, yet still a member.
    let hasCompanion = members.contains { member in
      member["checkoutPath"]?.stringValue.map { AgentHistoryScope.comparable($0) != own } ?? false
    }
    if anchor != nil, checkouts.count == 1, !hasCompanion { return nil }
  }

  public var changeCount: Int { checkouts.reduce(0) { $0 + $1.changes.count } }
}

extension HostAPI {
  /// Nil when the workspace isn't a task folder of several repositories. `wake`: a read the user asked for, which may
  /// start a stopped WSL distribution.
  public func taskFolderReview(worktreeId: String, wake: Bool = false) async throws -> TaskFolderReview? {
    let shown = try await connection.request("worktree.show", ["worktree": .string("id:\(worktreeId)")])
    guard let worktree = shown["worktree"], worktree["taskFolderRoot"]?.stringValue?.isEmpty == false else { return nil }
    var params: [String: JSONValue] = ["worktree": .string("id:\(worktreeId)")]
    if wake { params["wakeWslDistro"] = true }
    return TaskFolderReview(
      worktree: worktree, status: try await connection.request("git.taskFolderStatus", .object(params), timeout: .seconds(60)))
  }

  /// One file's unified patch in a checkout of the task folder; empty when there is no text to show.
  public func taskFolderDiff(
    worktreeId: String, checkout: String, change: TaskFolderReview.Change, wake: Bool = false
  ) async throws -> String {
    var params: [String: JSONValue] = [
      "worktree": .string("id:\(worktreeId)"), "memberRootPath": .string(checkout), "filePath": .string(change.path),
      "untracked": .bool(change.status == .untracked),
    ]
    if let oldPath = change.oldPath { params["oldPath"] = .string(oldPath) }
    if wake { params["wakeWslDistro"] = true }
    return try await connection.request("git.taskFolderMemberDiff", .object(params), timeout: .seconds(60))["diff"]?.stringValue ?? ""
  }
}
