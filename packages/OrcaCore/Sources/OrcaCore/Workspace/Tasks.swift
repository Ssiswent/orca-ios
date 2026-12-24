import Foundation

/// A project the Tasks screen can read work items from: a `repo.list` row that is a git repository, not a folder.
public struct TaskRepo: Sendable, Equatable, Identifiable {
  public var id: String
  public var displayName: String
  /// The same project on another host (an SSH twin) shares this key, so one read covers both.
  public var projectKey: String
  /// The SSH connection of a remote project; nil for a local one.
  public var connectionId: String?
  /// `runtime:<id>` of the server behind the desktop it is on.
  public var server: String?
  public var addedAt: Double
  /// Where GitHub issues are read and filed for a fork: `upstream`, `origin` or `auto` (nil reads as upstream).
  public var issueSourcePreference: String?

  /// Stands for a repository the host doesn't have, named `owner/repo`.
  static func elsewhere(_ slug: String) -> TaskRepo { TaskRepo(["id": "", "displayName": .string(slug)])! }

  private var isLocal: Bool { connectionId == nil && server == nil }

  /// Each project once, on the desktop itself where it is there.
  public static func onePerProject(_ repos: [TaskRepo]) -> [TaskRepo] {
    var byProject: [String: TaskRepo] = [:]
    var order: [String] = []
    for repo in repos {
      guard let current = byProject[repo.projectKey] else {
        byProject[repo.projectKey] = repo
        order.append(repo.projectKey)
        continue
      }
      let local = repo.isLocal, currentLocal = current.isLocal
      if (local && !currentLocal) || (local == currentLocal && repo.addedAt < current.addedAt) {
        byProject[repo.projectKey] = repo
      }
    }
    return order.compactMap { byProject[$0] }
  }

  init?(_ json: JSONValue) {
    guard let id = json["id"]?.stringValue, let displayName = json["displayName"]?.stringValue,
      json["kind"]?.stringValue != "folder"
    else { return nil }
    self.id = id
    self.displayName = displayName
    connectionId = json["connectionId"]?.stringValue
    addedAt = json["addedAt"]?.doubleValue ?? 0
    issueSourcePreference = json["issueSourcePreference"]?.stringValue
    projectKey = json["gitRemoteIdentity"]?["canonicalKey"]?.stringValue.map { "remote:\($0)" } ?? "repo:\(id)"
  }
}

/// A GitHub issue or pull request as `github.listWorkItems` lists it.
public struct GitHubWorkItem: Sendable, Equatable, Identifiable {
  public enum Kind: String, Sendable { case issue, pr }

  public var id: String
  public var kind: Kind
  public var number: Int
  public var title: String
  /// `open`, `closed`, `merged` or `draft`.
  public var state: String
  public var url: String
  /// ISO 8601.
  public var updatedAt: String?
  public var labels: [String]
  public var author: String?
  public var repoId: String
  public var repoName: String
  /// A pull or merge request's own branch and the one it merges into, when the list carries them.
  public var headBranch: String?
  public var baseBranch: String?
  public var isCrossRepository: Bool?
  /// ISO 8601; nil from a host that doesn't send it.
  public var createdAt: String?
  /// A pull or merge request's review, checks and merge state, as far as the list says; nil for an issue.
  public var review: PullRequestInfo?
  /// The list read said whether it can be merged; without it `review`'s merge state is a guess.
  public var hasMergeStatus = false
  /// The GitLab project it lives in, sent back as the host gave it.
  var gitLabProject: JSONValue?

  /// False for a GitHub Project's item whose repository isn't a project on the host.
  public var isInOrca: Bool { !repoId.isEmpty }

  /// Where its repository can be cloned from.
  public var cloneURL: String? {
    guard let slug = repositorySlug else { return nil }
    return "https://\(slug.host ?? "github.com")/\(slug.owner)/\(slug.repo).git"
  }

  /// The item once its repository is a project on the host.
  public func placed(inRepo id: String, named name: String) -> GitHubWorkItem {
    var next = self
    (next.repoId, next.repoName) = (id, name)
    next.id = "\(id):\(kind.rawValue):\(number)"
    return next
  }

  /// The repository it lives in, which for a fork's upstream issue is not the project's own.
  public var repositorySlug: GitHubRepoSlug? {
    if let repo = review?.prRepo { return repo }
    guard let components = URLComponents(string: url), let host = components.host else { return nil }
    let parts = components.path.split(separator: "/").map(String.init)
    guard parts.count >= 4, parts[2] == "issues" || parts[2] == "pull" else { return nil }
    return GitHubRepoSlug(["owner": .string(parts[0]), "repo": .string(parts[1]), "host": .string(host)])
  }

  init?(_ json: JSONValue, repo: TaskRepo) {
    guard let number = json["number"]?.intValue, let title = json["title"]?.stringValue else { return nil }
    kind = json["type"]?.stringValue == "pr" ? .pr : .issue
    self.number = number
    self.title = title
    id = json["id"]?.stringValue ?? "\(repo.id):\(kind.rawValue):\(number)"
    state = json["state"]?.stringValue ?? "open"
    url = json["url"]?.stringValue ?? ""
    updatedAt = json["updatedAt"]?.stringValue
    labels = (json["labels"]?.arrayValue ?? []).compactMap(\.stringValue)
    author = json["author"]?.stringValue
    repoId = repo.id
    repoName = repo.displayName
    headBranch = json["branchName"]?.stringValue
    baseBranch = json["baseRefName"]?.stringValue
    isCrossRepository = json["isCrossRepository"]?.boolValue
    createdAt = json["createdAt"]?.stringValue
    gitLabProject = json["projectRef"].flatMap { $0.isNull ? nil : $0 }
    if kind == .pr {
      review = PullRequestInfo(json)
      if gitLabProject != nil { review?.provider = "gitlab" }
      hasMergeStatus = json["mergeable"]?.stringValue != nil || json["mergeStateStatus"]?.stringValue != nil
    }
  }

  public var updatedDate: Date? {
    guard let updatedAt else { return nil }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: updatedAt) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: updatedAt)
  }
}

/// The work-item lists the official Tasks screen offers for GitHub, with the search each sends.
public enum GitHubTaskPreset: String, Sendable, CaseIterable {
  case issues
  case myIssues = "my-issues"
  case prs
  case myPRs = "my-prs"
  case review

  public var query: String {
    switch self {
    case .issues: "is:issue is:open"
    case .myIssues: "assignee:@me is:issue is:open"
    case .prs: "is:pr is:open"
    case .myPRs: "author:@me is:pr is:open"
    case .review: "review-requested:@me is:pr is:open"
    }
  }

  public var isPullRequests: Bool { self == .prs || self == .myPRs || self == .review }

  /// The search sent for typed text: kept as written when it names its own scope, else scoped to this kind.
  public func scoped(_ text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return query }
    let lowered = trimmed.lowercased()
    if lowered.contains("is:issue") || lowered.contains("is:pr") || lowered.contains("type:issue")
      || lowered.contains("type:pr")
    {
      return trimmed
    }
    return "\(isPullRequests ? "is:pr" : "is:issue") \(trimmed)"
  }
}

extension HostAPI {
  /// The projects Tasks reads, one per project: a local checkout is preferred over its SSH twin.
  public func taskRepos() async throws -> [TaskRepo] {
    let reply = try await connection.request("repo.list", [:])
    return TaskRepo.onePerProject((reply["repos"]?.arrayValue ?? []).compactMap(TaskRepo.init))
  }

  /// One repository's issues or pull requests matching a GitHub search (`github.listWorkItems`). `page` starts at 1.
  public func githubWorkItems(in repo: TaskRepo, query: String, limit: Int, page: Int = 1) async throws
    -> [GitHubWorkItem]
  {
    let reply = try await connection.request(
      "github.listWorkItems",
      [
        "repo": .string("id:\(repo.id)"), "limit": .number(Double(limit)), "query": .string(query),
        "page": .number(Double(page)),
      ])
    return (reply["items"]?.arrayValue ?? []).compactMap { GitHubWorkItem($0, repo: repo) }
  }
}
