import Foundation

/// GitLab merge requests in the pull request model: the host answers them in its own shapes, which are read into
/// `PullRequestInfo`, `PullRequestDetails` and `PullRequestCheck` here (mobile-gitlab-mr-adapter.ts).
extension PullRequestInfo {
  init?(gitLab review: JSONValue) {
    guard review["provider"]?.stringValue == "gitlab", var json = review.objectValue else { return nil }
    json["checksStatus"] = json["status"]
    json["reviewDecision"] = json["reviewDecision"]?.stringValue.map { .string($0.uppercased()) }
    // GitLab's own default; GitHub's would be squash.
    json["mergeMethodSettings"] = [
      "defaultMethod": "merge", "allowedMethods": ["merge": true, "squash": true, "rebase": true],
    ]
    self.init(.object(json))
    provider = "gitlab"
    gitLabProject = json["gitlabProject"].flatMap { $0.isNull ? nil : $0 }
  }
}

extension PullRequestMergeState {
  /// GitLab's `detailed_merge_status` in the same words as GitHub's where they mean the same (gitlab-mr-merge-state.ts).
  static func gitLabKind(_ pr: PullRequestInfo) -> String {
    if ["merged", "closed", "draft"].contains(pr.state) { return pr.state }
    if pr.hasConflicts { return "conflicts" }
    if pr.mergeable == "MERGEABLE" {
      switch pr.checksStatus {
      case "failure": return "mergeable_checks_failed"
      case "pending": return "mergeable_checks_pending"
      default: return "mergeable"
      }
    }
    switch pr.mergeStateStatus?.lowercased() ?? "" {
    case "not_approved": return "review_required"
    case "requested_changes": return "changes_requested"
    case "discussions_not_resolved": return "unresolved_threads"
    case "ci_must_pass", "security_policy_pipeline_check": return "checks_must_pass"
    case "ci_still_running": return "checks_running"
    case "need_rebase": return "behind"
    case "draft_status": return "draft"
    case "checking", "unchecked", "preparing", "approvals_syncing": return "checking"
    case "blocked_status", "policies_denied", "external_status_checks", "security_policy_violations", "locked_paths",
      "locked_lfs_files", "jira_association_missing", "title_regex", "not_open", "merge_request_blocked",
      "status_checks_must_pass", "commits_status", "merge_time":
      return "blocked"
    default: return "unreported"
    }
  }
}

extension PullRequestCheck {
  init?(gitLabJob job: JSONValue) {
    guard let name = job["name"]?.stringValue else { return nil }
    let stage = job["stage"]?.stringValue ?? ""
    let status = job["status"]?.stringValue?.lowercased() ?? ""
    let allowed = status == "failed" && job["allowFailure"]?.boolValue == true
    self.init(
      name: stage.isEmpty ? name : "\(stage): \(name)", status: Self.gitLabStatus(status),
      conclusion: allowed ? "neutral" : Self.gitLabConclusion(status),
      url: job["webUrl"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 })
    startedAt = job["startedAt"]?.stringValue
    completedAt = job["finishedAt"]?.stringValue
    gitLabJobId = job["id"]?.intValue.flatMap { $0 > 0 ? $0 : nil }
    gitLabProject = job["projectRef"].flatMap { $0.isNull ? nil : $0 }
  }

  /// The pipeline as one check, for a host that lists no jobs.
  init?(gitLabPipeline pipeline: JSONValue) {
    guard let id = pipeline["id"]?.intValue else { return nil }
    let verdict = pipeline["checkStatus"]?.stringValue ?? "neutral"
    self.init(
      name: "Pipeline #\(id)",
      status: verdict == "pending" ? Self.gitLabStatus(pipeline["status"]?.stringValue?.lowercased() ?? "") : "completed",
      conclusion: verdict, url: pipeline["webUrl"]?.stringValue)
    startedAt = pipeline["startedAt"]?.stringValue
    completedAt = pipeline["finishedAt"]?.stringValue
  }

  private static let waiting: Set = ["created", "pending", "scheduled", "waiting_for_callback", "waiting_for_resource", "preparing"]

  private static func gitLabStatus(_ status: String) -> String {
    waiting.contains(status) ? "queued" : status == "running" ? "in_progress" : "completed"
  }

  private static func gitLabConclusion(_ status: String) -> String? {
    switch status {
    case "success", "skipped", "action_required": return status
    case "failed": return "failure"
    case "canceled", "canceling": return "cancelled"
    // A manual job waits for a person; calling it pending would look stuck.
    case "manual": return "neutral"
    case "running": return "pending"
    default: return waiting.contains(status) ? "pending" : nil
    }
  }
}

extension PullRequestDetails {
  init?(gitLab json: JSONValue) {
    guard var item = json["item"]?.objectValue else { return nil }
    let approved = json["approvalState"]?["approvedBy"]?.arrayValue ?? []
    let approvedNames = Set(approved.compactMap { $0["username"]?.stringValue?.lowercased() })
    func user(_ value: JSONValue) -> [String: JSONValue] {
      ["login": value["username"] ?? .null, "name": value["name"] ?? .null]
    }
    item["latestReviews"] = .array(approved.map { .object(user($0).merging(["state": "APPROVED"]) { $1 }) })
    item["reviewRequests"] = .array(
      (json["reviewers"]?.arrayValue ?? []).filter { !approvedNames.contains($0["username"]?.stringValue?.lowercased() ?? "") }
        .map { .object(user($0)) })
    item["reviewDecision"] = item["reviewDecision"]?.stringValue.map { .string($0.uppercased()) }
    var details = json.objectValue ?? [:]
    details["item"] = .object(item)
    details["approvalsLeft"] = json["approvalState"]?["approvalsLeft"]
    // Every note has a thread id; only the resolvable ones are threads.
    details["comments"] = .array(
      (json["comments"]?.arrayValue ?? []).map { comment in
        guard comment["isResolved"]?.boolValue == nil, var plain = comment.objectValue else { return comment }
        plain["threadId"] = nil
        return .object(plain)
      })
    self.init(.object(details))
  }

  static func gitLabChecks(_ json: JSONValue) -> [PullRequestCheck] {
    let jobs = (json["pipelineJobs"]?.arrayValue ?? []).compactMap(PullRequestCheck.init(gitLabJob:))
    if !jobs.isEmpty { return jobs }
    return json["pipeline"].flatMap(PullRequestCheck.init(gitLabPipeline:)).map { [$0] } ?? []
  }
}

/// What one check reported (`github.prCheckDetails`, or a GitLab job's log).
public struct PullRequestCheckRunDetails: Sendable, Equatable {
  public struct Annotation: Sendable, Equatable {
    public var locator: String?
    public var level: String?
    public var title: String?
    public var message: String
  }

  public struct Job: Sendable, Equatable {
    public var name: String
    public var state: String
    public var failedSteps: [String]
    public var logTail: String?
    var failed: Bool
  }

  public var conclusion: String?
  public var title: String?
  public var summary: String?
  public var annotations: [Annotation]
  /// The failed jobs where any failed, else all of them.
  public var jobs: [Job]
  public var onlyFailedJobs: Bool

  static func isFailure(_ outcome: String?) -> Bool {
    ["failure", "failed", "action_required", "cancelled", "stale", "startup_failure", "timed_out"].contains(outcome ?? "")
  }

  init(_ json: JSONValue) {
    func text(_ value: JSONValue?) -> String? {
      value?.stringValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }
    conclusion = text(json["conclusion"]) ?? text(json["status"])
    title = text(json["title"])
    summary = text(json["summary"])
    annotations = (json["annotations"]?.arrayValue ?? []).map { value in
      let path = text(value["path"])
      return Annotation(
        locator: path.map { path in value["startLine"]?.intValue.map { "\(path):\($0)" } ?? path },
        level: value["annotationLevel"]?.stringValue, title: text(value["title"]), message: text(value["message"]) ?? "")
    }
    let all = (json["jobs"]?.arrayValue ?? []).map { value in
      let outcome = value["conclusion"]?.stringValue ?? value["status"]?.stringValue
      return Job(
        name: value["name"]?.stringValue ?? "", state: outcome ?? "",
        failedSteps: (value["steps"]?.arrayValue ?? []).compactMap { step in
          Self.isFailure(step["conclusion"]?.stringValue ?? step["status"]?.stringValue) ? step["name"]?.stringValue : nil
        },
        logTail: value["logState"]?.stringValue == "error" ? nil : text(value["logTail"]), failed: Self.isFailure(outcome))
    }
    onlyFailedJobs = all.contains(where: \.failed)
    jobs = onlyFailedJobs ? all.filter(\.failed) : all
  }

  init(log: String?, name: String) {
    annotations = []
    jobs = [Job(name: name, state: "", failedSteps: [], logTail: log, failed: true)]
    onlyFailedJobs = false
  }

  /// The error to show first: a failure annotation that says more than that the process exited.
  public var failure: Annotation? {
    annotations.first { annotation in
      guard annotation.level == "failure" else { return false }
      let text = annotation.message.isEmpty ? annotation.title ?? "" : annotation.message
      return !text.isEmpty
        && text.range(
          of: #"^(Process completed with exit code -?\d+|The operation was canceled)\.$"#, options: .regularExpression) == nil
    }
  }

  /// One line on what failed when no annotation says it.
  public var failedStep: String? { jobs.lazy.flatMap(\.failedSteps).first ?? title }
}

extension HostAPI {
  /// Which service the repo's reviews live on; nil when the host can't tell or it is one this app has no page for.
  public func reviewProvider(worktreeId: String) async -> String? {
    let repo = Self.repoSelector(worktreeId: worktreeId)
    if let reply = try? await connection.request("hostedReview.detectProvider", ["repo": repo]) {
      return reply.stringValue ?? reply["provider"]?.stringValue
    }
    // Hosts before detectProvider name it in the answer to whether a review can be opened.
    let eligibility = try? await connection.request(
      "hostedReview.getCreationEligibility",
      ["repo": repo, "worktree": .string("id:\(worktreeId)"), "branch": "refs/heads/", "base": .null])
    return eligibility?["provider"]?.stringValue
  }

  /// The branch's merge request (`hostedReview.forBranch`).
  public func mergeRequestForBranch(worktreeId: String, branch: String, linkedMR: Int?, headSha: String?, intent: ReviewReadIntent) async throws
    -> PullRequestLookup
  {
    var params: [String: JSONValue] = [
      "branch": .string(branch), "linkedGitHubPR": .null, "linkedGitLabMR": linkedMR.map { .number(Double($0)) } ?? .null,
      "active": true,
    ]
    if let headSha { params["currentHeadOid"] = .string(headSha) }
    if intent == .refresh { params.merge(["force": true, "userRefresh": true, "wakeWslDistro": true]) { $1 } }
    let reply = try await connection.request("hostedReview.forBranch", prParams(worktreeId, params), timeout: .seconds(60))
    return PullRequestInfo(gitLab: reply).map(PullRequestLookup.found) ?? .none(retryAfter: nil)
  }

  private func gitLabItem(worktreeId: String, pr: PullRequestInfo, wake: Bool = false) async throws -> JSONValue {
    var params: [String: JSONValue] = ["type": "mr", "includeReviewDetails": true, "markViewerComments": false]
    if wake { params["wakeWslDistro"] = true }
    return try await connection.request("gitlab.workItemDetails", gitLabParams(worktreeId, pr, params), timeout: .seconds(60))
  }

  /// A merge request's details and its pipeline's jobs, which GitLab answers together.
  public func mergeRequestDetails(worktreeId: String, pr: PullRequestInfo, intent: ReviewReadIntent = .open) async throws
    -> (PullRequestDetails?, [PullRequestCheck])
  {
    let reply = try await gitLabItem(worktreeId: worktreeId, pr: pr, wake: intent == .refresh)
    return (PullRequestDetails(gitLab: reply), PullRequestDetails.gitLabChecks(reply))
  }

  private func gitLabParams(_ worktreeId: String, _ pr: PullRequestInfo, _ extra: [String: JSONValue]) -> JSONValue {
    var params = extra
    params["iid"] = .number(Double(pr.number))
    if let project = pr.gitLabProject { params["projectRef"] = project }
    return prParams(worktreeId, params)
  }

  func gitLabWrite(_ method: String, _ worktreeId: String, _ pr: PullRequestInfo, _ extra: [String: JSONValue]) async throws {
    try await prMutation(method, gitLabParams(worktreeId, pr, extra))
  }

  func gitLabUsers(worktreeId: String) async throws -> [JSONValue] {
    let reply = try await connection.request("gitlab.listAssignableUsers", prParams(worktreeId, [:]))
    return (reply.arrayValue ?? []).map { user in
      guard var named = user.objectValue else { return user }
      named["login"] = named["username"]
      return .object(named)
    }
  }

  /// GitLab replaces the whole list, so the current one is read first.
  func setGitLabReviewer(worktreeId: String, pr: PullRequestInfo, login: String, requested: Bool) async throws {
    let current = try await gitLabItem(worktreeId: worktreeId, pr: pr)["reviewers"]?.arrayValue ?? []
    func name(_ user: JSONValue) -> String { user["username"]?.stringValue?.lowercased() ?? "" }
    var next = current.filter { name($0) != login.lowercased() }
    if requested {
      let people = try await gitLabUsers(worktreeId: worktreeId)
      next += people.filter { name($0) == login.lowercased() }.prefix(1)
      if next.count == current.count, !current.contains(where: { name($0) == login.lowercased() }) {
        throw GitLabActionFailure.reviewerIdMissing
      }
    }
    let ids = next.compactMap { $0["id"]?.intValue }
    // A reviewer without an id would be dropped by the write.
    guard ids.count == next.count else { throw GitLabActionFailure.reviewerIdMissing }
    try await gitLabWrite(
      "gitlab.updateMRReviewers", worktreeId, pr, ["reviewerIds": .array(ids.map { .number(Double($0)) })])
  }

  func retryGitLabJobs(worktreeId: String, pr: PullRequestInfo, checks: [PullRequestCheck]) async throws {
    let jobs = checks.filter { $0.isBroken && $0.gitLabJobId != nil }
    guard !jobs.isEmpty else { throw GitLabActionFailure.noRetryableJobs }
    for job in jobs {
      var params: [String: JSONValue] = ["jobId": .number(Double(job.gitLabJobId ?? 0))]
      if let project = job.gitLabProject ?? pr.gitLabProject { params["projectRef"] = project }
      try await prMutation("gitlab.retryJob", prParams(worktreeId, params))
    }
  }

  func gitLabJobDetails(worktreeId: String, check: PullRequestCheck, pr: PullRequestInfo) async throws -> PullRequestCheckRunDetails? {
    guard let id = check.gitLabJobId else { return nil }
    var params: [String: JSONValue] = ["jobId": .number(Double(id)), "logExcerpt": true]
    if let project = check.gitLabProject ?? pr.gitLabProject { params["projectRef"] = project }
    let reply = try await connection.request("gitlab.jobTrace", prParams(worktreeId, params), timeout: .seconds(60))
    guard reply["ok"]?.boolValue != false else {
      throw PullRequestReplyError.refused(reply["error"]?.stringValue ?? reply["error"]?["message"]?.stringValue ?? "")
    }
    return PullRequestCheckRunDetails(
      log: reply["trace"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }, name: check.name)
  }
}

public enum GitLabActionFailure: Error { case reviewerIdMissing, noRetryableJobs }
