import Foundation

/// One commit of `git.history`.
public struct GitHistoryItem: Sendable, Equatable, Identifiable {
  public var id: String
  public var parentIds: [String]
  /// Empty for a commit without a message.
  public var subject: String
  /// The whole message, subject included.
  public var message: String?
  public var shortId: String
  public var author: String
  /// Milliseconds since 1970; nil for an undated commit.
  public var timestamp: Double?
  public var insertions: Int
  public var deletions: Int
  /// On a branch-only page: whether origin has it. Nil when the host can't say.
  public var pushed: Bool?

  init?(_ json: JSONValue) {
    guard let id = json["id"]?.stringValue, let parents = json["parentIds"]?.arrayValue else { return nil }
    self.id = id
    parentIds = parents.compactMap(\.stringValue)
    subject = json["subject"]?.stringValue ?? ""
    message = json["message"]?.stringValue
    shortId = json["displayId"]?.stringValue ?? String(id.prefix(7))
    author = json["author"]?.stringValue ?? ""
    timestamp = json["timestamp"]?.doubleValue
    insertions = json["statistics"]?["insertions"]?.intValue ?? 0
    deletions = json["statistics"]?["deletions"]?.intValue ?? 0
    pushed = json["pushed"]?.boolValue
  }

  /// The message below the subject without Co-authored-by trailers, and who co-authored it
  /// (mobile-git-history.ts buildMobileCommitDetail).
  public var bodyAndCoAuthors: (body: String, coAuthors: [String]) {
    let lines = (message ?? subject).components(separatedBy: .newlines).dropFirst()
    var coAuthors: [String] = []
    let body = lines.filter { line in
      guard let match = line.range(of: "^co-authored-by:\\s*", options: [.regularExpression, .caseInsensitive]) else {
        return true
      }
      let name = line[match.upperBound...]
        .replacingOccurrences(of: "\\s*<[^>]*>\\s*$", with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespaces)
      if !name.isEmpty { coAuthors.append(name) }
      return name.isEmpty
    }
    return (body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), coAuthors)
  }
}

/// A page of `git.history`. With a base, the host lists the branch's own commits and how it stands.
public struct GitHistoryPage: Sendable, Equatable {
  public struct BranchRange: Sendable, Equatable {
    public var baseRef: String
    /// `remote branches` for a base that can be rebased onto; a local base has nothing to fetch from.
    public var baseRefCategory: String?
    /// The commit the base was at: pages read against different ones don't line up.
    public var baseRevision: String?
    public var ahead: Int
    public var behind: Int
    public var unpushed: Int

    public var canUpdateFromBase: Bool { baseRefCategory == "remote branches" }
  }

  public var items: [GitHistoryItem]
  public var hasMore: Bool
  public var branch: BranchRange?
  /// The offset the host applied; nil from an older host that ignores paging and repeats page one.
  public var skip: Int?

  init(_ json: JSONValue) {
    items = (json["items"]?.arrayValue ?? []).compactMap(GitHistoryItem.init)
    hasMore = json["hasMore"]?.boolValue ?? false
    if let range = json["branch"], let base = range["baseRef"]?["name"]?.stringValue {
      branch = BranchRange(
        baseRef: base, baseRefCategory: range["baseRef"]?["category"]?.stringValue,
        baseRevision: range["baseRef"]?["revision"]?.stringValue,
        ahead: range["ahead"]?.intValue ?? 0, behind: range["behind"]?.intValue ?? 0,
        unpushed: range["unpushed"]?.intValue ?? 0)
    }
    skip = json["skip"]?.intValue
  }

  /// Whether another page can be asked for: only a host that echoed `skip` pages.
  public var canPage: Bool { skip != nil && hasMore }
}

/// One file a commit changed (`git.commitCompare`).
public struct GitChangedFile: Sendable, Equatable, Hashable {
  public var path: String
  public var status: String
  public var oldPath: String?
  public var added: Int?
  public var removed: Int?

  init?(_ json: JSONValue) {
    guard let path = json["path"]?.stringValue else { return nil }
    self.path = path
    status = json["status"]?.stringValue ?? "modified"
    oldPath = json["oldPath"]?.stringValue
    added = json["added"]?.intValue
    removed = json["removed"]?.intValue
  }
}

/// A commit's files and the parent they are compared with.
public struct GitCommitChanges: Sendable, Equatable {
  public var parentId: String?
  public var files: [GitChangedFile]
}

/// `git.branchCompare`: how the branch stands against its base, and the files it changed.
public struct GitBranchCompareSummary: Sendable, Equatable {
  public var baseRef: String
  /// `ready`, `invalid-base`, `unborn-head`, `no-merge-base`, `loading` or `error`.
  public var status: String
  public var commitsAhead: Int?
  public var baseOid: String?
  public var headOid: String?
  public var mergeBase: String?
  public var errorMessage: String?
  /// Sorted by file name, as the official list.
  public var files: [GitChangedFile]

  init?(_ reply: JSONValue) {
    guard let json = reply["summary"], let baseRef = json["baseRef"]?.stringValue else { return nil }
    self.baseRef = baseRef
    status = json["status"]?.stringValue ?? "error"
    commitsAhead = json["commitsAhead"]?.intValue
    baseOid = json["baseOid"]?.stringValue
    headOid = json["headOid"]?.stringValue
    mergeBase = json["mergeBase"]?.stringValue
    errorMessage = json["errorMessage"]?.stringValue
    files = (reply["entries"]?.arrayValue ?? []).compactMap(GitChangedFile.init).sorted {
      let (left, right) = (($0.path as NSString).lastPathComponent, ($1.path as NSString).lastPathComponent)
      let order = left.localizedStandardCompare(right)
      return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
    }
  }

  /// Whether a file's diff can be read: the host names both ends of the comparison.
  public var canOpenFiles: Bool { status == "ready" && headOid != nil && mergeBase != nil }

  /// The base without its `origin/`.
  public var baseName: String {
    let name = ["refs/remotes/", "refs/heads/"].reduce(baseRef) { $0.hasPrefix($1) ? String($0.dropFirst($1.count)) : $0 }
    return name.hasPrefix("origin/") ? String(name.dropFirst("origin/".count)) : name
  }
}

extension HostAPI {
  public static let historyPageSize = 50

  private func worktreeParams(_ worktreeId: String, _ extra: [String: JSONValue] = [:]) -> JSONValue {
    .object(extra.merging(["worktree": .string("id:\(worktreeId)")]) { $1 })
  }

  /// `git.history`; with a base, only the branch's commits since it (`branchOnly`), `skip` rows in.
  public func gitHistory(worktreeId: String, baseRef: String?, skip: Int = 0) async throws -> GitHistoryPage {
    var params: [String: JSONValue] = [
      "limit": .number(Double(Self.historyPageSize)), "skip": .number(Double(skip)),
    ]
    if let baseRef {
      params["baseRef"] = .string(baseRef)
      params["branchOnly"] = true
    }
    return GitHistoryPage(
      try await connection.request("git.history", worktreeParams(worktreeId, params), timeout: .seconds(60)))
  }

  /// The files one commit changed against its first parent.
  public func gitCommitFiles(worktreeId: String, commitId: String) async throws -> GitCommitChanges {
    let reply = try await connection.request(
      "git.commitCompare", worktreeParams(worktreeId, ["commitId": .string(commitId)]), timeout: .seconds(60))
    if reply["summary"]?["status"]?.stringValue == "error" {
      throw PullRequestReplyError.refused(reply["summary"]?["errorMessage"]?.stringValue ?? "Failed to load commit files")
    }
    return GitCommitChanges(
      parentId: reply["summary"]?["parentOid"]?.stringValue,
      files: (reply["entries"]?.arrayValue ?? []).compactMap(GitChangedFile.init))
  }

  public func gitBranchCompare(worktreeId: String, baseRef: String) async throws -> GitBranchCompareSummary? {
    GitBranchCompareSummary(
      try await connection.request(
        "git.branchCompare", worktreeParams(worktreeId, ["baseRef": .string(baseRef)]), timeout: .seconds(60)))
  }

  /// The branch's bases, and what else the same two reads tell.
  public struct BranchSetup: Sendable, Equatable {
    public var base: BranchBase
    /// The branch's pull request pushes somewhere this app doesn't know to aim a force push at.
    public var hasPushTarget: Bool
    /// The project's own word on writing messages with AI, over the desktop's.
    public var writesWithAI: Bool?
  }

  /// `upstream` is the branch's upstream, used when the desktop compares with it. `review` is its PR or MR, once known.
  public func branchSetup(
    worktreeId: String, repoId: String, review: ReviewBase?, upstream: String? = nil, comparesUpstream: Bool = false
  ) async -> BranchSetup {
    async let worktree = try? connection.request("worktree.show", ["worktree": .string("id:\(worktreeId)")])
    async let repos = try? connection.request("repo.list", [:])
    let (shown, list) = await (worktree?["worktree"], repos)
    let repo = (list?["repos"]?.arrayValue ?? []).first { $0["id"]?.stringValue == repoId }
    var saved = BranchBase.Saved(worktree: shown?["baseRef"]?.stringValue, repo: repo?["worktreeBaseRef"]?.stringValue)
    if BranchBase.needsDefault(saved, review: review) {
      let reply = try? await connection.request("repo.baseRefDefault", ["repo": .string("id:\(repoId)")])
      saved.fallback = BranchBase.Saved.clean(reply?["defaultBaseRef"]?.stringValue)
    }
    return BranchSetup(
      base: BranchBase(saved, review: review, upstream: upstream, comparesUpstream: comparesUpstream),
      hasPushTarget: shown?["pushTarget"]?.objectValue != nil,
      writesWithAI: repo?["sourceControlAi"]?["enabled"]?.boolValue)
  }

  /// The compare for these bases; a review's base the host has never fetched gives way to the one before it.
  public func gitBranchCompare(worktreeId: String, base: BranchBase) async throws -> GitBranchCompareSummary? {
    guard let compare = base.compare else { return nil }
    let summary = try await gitBranchCompare(worktreeId: worktreeId, baseRef: compare)
    guard summary?.status == "invalid-base", let fallback = base.compareFallback else { return summary }
    return try await gitBranchCompare(worktreeId: worktreeId, baseRef: fallback)
  }

  /// A commit's page on its host (`git.remoteCommitUrl`); nil without a remote this host can link to.
  public func gitRemoteCommitURL(worktreeId: String, sha: String) async -> URL? {
    let reply = try? await connection.request("git.remoteCommitUrl", worktreeParams(worktreeId, ["sha": .string(sha)]))
    return reply?.stringValue.flatMap(URL.init(string:))
  }

  /// The branch's commits since its base, from the top. The host names no range for a base it lacks, such as a
  /// PR base never fetched, and the one before it is read instead.
  public func branchHistory(worktreeId: String, repoId: String, review: ReviewBase?) async throws -> (base: String?, page: GitHistoryPage)
  {
    let base = await branchSetup(worktreeId: worktreeId, repoId: repoId, review: review).base
    let page = try await gitHistory(worktreeId: worktreeId, baseRef: base.base)
    guard page.branch == nil, let fallback = base.compareFallback else { return (base.base, page) }
    return (fallback, try await gitHistory(worktreeId: worktreeId, baseRef: fallback))
  }

  /// Rebases the branch onto its remote base (`git.rebaseFromBase`).
  public func gitRebaseFromBase(worktreeId: String, baseRef: String) async throws {
    _ = try await connection.request(
      "git.rebaseFromBase", worktreeParams(worktreeId, ["baseRef": .string(baseRef)]), timeout: Self.gitWriteTimeout)
  }

  /// `git.generateCommitMessage` from what is staged, written by the host's agent; nil when cancelled.
  public func generateCommitMessage(worktreeId: String) async throws -> String? {
    let reply = try await connection.request(
      "git.generateCommitMessage", worktreeParams(worktreeId), timeout: .seconds(300))
    if reply["success"]?.boolValue == true, let message = reply["message"]?.stringValue, !message.isEmpty {
      return message
    }
    if reply["canceled"]?.boolValue == true { return nil }
    throw TextGenerationFailure(reply, fallback: "No commit message generated")
  }

  public func cancelGenerateCommitMessage(worktreeId: String) async {
    _ = try? await connection.request("git.cancelGenerateCommitMessage", worktreeParams(worktreeId))
  }
}

/// Why the host's agent wrote nothing: its own English, and the code and values other languages are written from.
public struct TextGenerationFailure: LocalizedError, Equatable {
  public var message: String
  public var code: String?
  public var params: [String: String]
  public var detail: String?

  public init(_ reply: JSONValue, fallback: String) {
    message = reply["error"]?.stringValue ?? fallback
    code = reply["errorCode"]?.stringValue
    params = (reply["errorParams"]?.objectValue ?? [:]).compactMapValues { value in
      value.stringValue ?? value.doubleValue.map { $0 == $0.rounded() ? String(Int($0)) : String($0) }
    }
    detail = reply["errorDetail"]?.stringValue
  }

  public var errorDescription: String? { message }
}
