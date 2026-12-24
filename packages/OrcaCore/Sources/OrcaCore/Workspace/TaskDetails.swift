import Foundation

/// One message in a task's discussion.
public struct TaskComment: Sendable, Equatable, Identifiable {
  public var id: String
  public var author: String
  public var body: String
  /// ISO 8601.
  public var createdAt: String?
  public var path: String?
  public var line: Int?
  public var startLine: Int?
  public var threadId: String?
  public var isResolved = false
  /// Emoji with how many gave it.
  public var reactions: [(emoji: String, count: Int)] = []
  public var viewerDidAuthor = false

  public static func == (lhs: TaskComment, rhs: TaskComment) -> Bool {
    lhs.id == rhs.id && lhs.body == rhs.body && lhs.isResolved == rhs.isResolved && lhs.createdAt == rhs.createdAt
  }

  init(id: String, author: String, body: String, createdAt: String?) {
    self.id = id
    self.author = author
    self.body = body
    self.createdAt = createdAt
  }

  init?(_ json: JSONValue) {
    guard let body = json["body"]?.stringValue else { return nil }
    self.init(
      id: json["id"]?.stringValue ?? json["id"]?.doubleValue.map { String(Int($0)) } ?? UUID().uuidString,
      author: json["author"]?.stringValue ?? json["user"]?["displayName"]?.stringValue ?? "", body: body,
      createdAt: json["createdAt"]?.stringValue)
    path = json["path"]?.stringValue
    line = json["line"]?.intValue
    startLine = json["startLine"]?.intValue
    threadId = json["threadId"]?.stringValue
    isResolved = json["isResolved"]?.boolValue == true
    viewerDidAuthor = json["viewerDidAuthor"]?.boolValue == true
    let emoji = ["+1": "👍", "-1": "👎", "laugh": "😄", "hooray": "🎉", "confused": "😕", "heart": "❤️", "rocket": "🚀", "eyes": "👀"]
    reactions = (json["reactions"]?.arrayValue ?? []).compactMap { reaction in
      guard let count = reaction["count"]?.intValue, count > 0, let content = reaction["content"]?.stringValue else { return nil }
      return (emoji[content] ?? content, count)
    }
  }

  init(_ comment: TrackerComment) {
    self.init(id: comment.id, author: comment.author, body: comment.body, createdAt: comment.createdAt)
  }

  public var createdDate: Date? { TaskDates.parse(createdAt) }

  /// `src/a.ts:3-5`, for a review comment.
  public var place: String? {
    guard let path else { return nil }
    guard let line else { return path }
    return startLine.map { $0 != line ? "\(path):\($0)-\(line)" : "\(path):\(line)" } ?? "\(path):\(line)"
  }

  /// A review thread's messages follow its first one, where that one stands (groupDetailComments).
  public static func threads(_ comments: [TaskComment]) -> [[TaskComment]] {
    var threads: [[TaskComment]] = []
    var index: [String: Int] = [:]
    for comment in comments {
      if let thread = comment.threadId, let at = index[thread] {
        threads[at].append(comment)
      } else {
        if let thread = comment.threadId { index[thread] = threads.count }
        threads.append([comment])
      }
    }
    return threads
  }

  /// Whether `self` is the message sent as `text` at `sent`, once the reply to it was lost: written by the viewer,
  /// not there before, no older than the clocks can differ.
  public func confirms(_ text: String, sent: Date, known: Set<String>) -> Bool {
    func plain(_ text: String) -> String {
      text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard viewerDidAuthor, !known.contains(id), let createdDate, createdDate >= sent.addingTimeInterval(-300) else { return false }
    return plain(body) == plain(text)
  }
}

/// A task's page: what the list row doesn't carry.
public struct TaskDetails: Sendable, Equatable {
  public var body = ""
  /// The host couldn't read the description, which is not the same as there being none.
  public var bodyUnavailable = false
  public var labels: [String] = []
  public var assignees: [String] = []
  public var comments: [TaskComment] = []
  /// A pull or merge request's checks; nil where none were sent.
  public var checks: [PullRequestCheck]?
  public var headSha: String?
  public var mergeable: String?
  /// The tracker issue as its own read has it.
  public var issue: TrackerIssue?
}

public struct LinearState: Sendable, Equatable, Identifiable {
  public var id: String
  public var name: String
  public var type: String
  public var color: String?
}

public enum TaskActionFailure: Error, Sendable, Equatable {
  /// The host can't aim an edit at the exact repository, and could change another one's item.
  case hostTooOld
  case notFound
  case refused(String)
}

extension ConnectionError {
  /// The request was sent and its answer never came: the host may have done it.
  public var leavesOutcomeUnknown: Bool {
    switch self {
    case .interrupted, .timedOut: true
    default: false
    }
  }
}

extension HostCapability {
  static let exactWorkItemTarget = "github.exact-work-item-target.v1"
  static let exactDetailsReadIntent = "github.exact-details-read-intent.v1"
}

extension HostAPI {
  private func itemParams(_ item: GitHubWorkItem, _ extra: [String: JSONValue]) -> [String: JSONValue] {
    var params = extra
    params["repo"] = .string("id:\(item.repoId)")
    if let project = item.gitLabProject { params["projectRef"] = project }
    return params
  }

  /// `capabilities` decide whether the read may name the item's own repository, which a fork's upstream issues need.
  /// `refresh` passes the host's cache.
  public func taskDetails(_ item: TaskItem, capabilities: Set<String>, refresh: Bool = false) async throws -> TaskDetails {
    switch item {
    case .github(let work) where !work.isInOrca:
      var params = try Self.slugParams(work)
      params["type"] = .string(work.kind.rawValue)
      let reply = try await connection.request("github.project.workItemDetailsBySlug", .object(params), timeout: .seconds(30))
      try Self.checkRefusal(reply)
      guard let read = reply["details"], case .object = read else { throw TaskActionFailure.notFound }
      var details = Self.details(read)
      details.checks = work.kind == .pr ? read["checks"]?.arrayValue.map { $0.compactMap { PullRequestCheck($0) } } : nil
      return details
    case .github(let work):
      var params = itemParams(work, ["number": .number(Double(work.number)), "type": .string(work.kind.rawValue)])
      if capabilities.contains(HostCapability.exactWorkItemTarget), let slug = work.repositorySlug { params["ownerRepo"] = slug.json }
      if capabilities.contains(HostCapability.exactDetailsReadIntent) { params["canonical"] = .bool(refresh) }
      let reply = try await connection.request("github.workItemDetails", .object(params), timeout: .seconds(30))
      guard case .object = reply else { throw TaskActionFailure.notFound }
      // A number found in another repository is another item.
      if let number = reply["item"]?["number"]?.intValue, number != work.number { throw TaskActionFailure.notFound }
      var details = Self.details(reply)
      details.checks = work.kind == .pr ? reply["checks"]?.arrayValue.map { $0.compactMap { PullRequestCheck($0) } } : nil
      details.headSha = reply["headSha"]?.stringValue ?? work.review?.headSha
      return details
    case .gitlab(let work):
      var params = itemParams(
        work,
        [
          "iid": .number(Double(work.number)), "type": .string(work.kind == .pr ? "mr" : "issue"), "markViewerComments": true,
        ])
      if refresh { params["wakeWslDistro"] = true }
      let reply = try await connection.request("gitlab.workItemDetails", .object(params), timeout: .seconds(30))
      guard case .object = reply else { throw TaskActionFailure.notFound }
      var details = Self.details(reply)
      details.checks = work.kind == .pr ? PullRequestDetails.gitLabChecks(reply) : nil
      details.mergeable = reply["item"]?["mergeable"]?.stringValue
      return details
    case .linear(let issue):
      async let detail = linearIssue(id: issue.id, workspaceId: issue.workspaceId)
      async let thread = linearComments(issueId: issue.id, workspaceId: issue.workspaceId)
      guard let found = try await detail else { throw TaskActionFailure.notFound }
      return Self.details(found, row: issue, thread: await thread)
    case .jira(let issue):
      async let detail = jiraIssue(key: issue.identifier, siteId: issue.workspaceId)
      async let thread = jiraComments(key: issue.identifier, siteId: issue.workspaceId)
      guard let found = try await detail else { throw TaskActionFailure.notFound }
      return Self.details(found, row: issue, thread: await thread)
    case .todo:
      throw TaskActionFailure.notFound
    }
  }

  private static func details(_ reply: JSONValue) -> TaskDetails {
    var details = TaskDetails()
    details.body = reply["body"]?.stringValue ?? ""
    details.bodyUnavailable = reply["bodyUnavailable"]?.boolValue == true
    details.labels = (reply["item"]?["labels"]?.arrayValue ?? []).compactMap(\.stringValue)
    details.assignees = (reply["assignees"]?.arrayValue ?? []).compactMap(\.stringValue)
    details.comments = (reply["comments"]?.arrayValue ?? []).compactMap { TaskComment($0) }
    return details
  }

  private static func details(_ issue: TrackerIssue, row: TrackerIssue, thread: [TrackerComment]) -> TaskDetails {
    var issue = issue
    // Only the list row knew its workspace or site.
    issue.workspaceId = issue.workspaceId ?? row.workspaceId
    issue.workspaceName = issue.workspaceName ?? row.workspaceName
    var details = TaskDetails()
    details.body = issue.description ?? ""
    details.labels = issue.labels
    details.assignees = issue.assignee.map { [$0] } ?? []
    details.comments = thread.map { TaskComment($0) }
    details.issue = issue
    return details
  }

  /// A GitHub Project's item whose repository isn't on the host is addressed by `owner/repo`.
  private static func slugParams(_ work: GitHubWorkItem) throws -> [String: JSONValue] {
    guard case .object(var params)? = work.repositorySlug?.json else { throw TaskActionFailure.notFound }
    params["number"] = .number(Double(work.number))
    return params
  }

  /// Posts a comment; answers it as the host stored it, else as sent.
  public func addTaskComment(_ item: TaskItem, body: String) async throws -> TaskComment {
    let method: String
    var params: [String: JSONValue]
    switch item {
    case .github(let work) where !work.isInOrca:
      method = "github.project.addIssueCommentBySlug"
      params = try Self.slugParams(work)
    case .github(let work):
      method = "github.addIssueComment"
      params = itemParams(work, ["number": .number(Double(work.number)), "type": .string(work.kind.rawValue)])
      if let slug = work.repositorySlug { params["prRepo"] = slug.json }
    case .gitlab(let work):
      method = work.kind == .pr ? "gitlab.addMRComment" : "gitlab.addIssueComment"
      params = itemParams(work, [work.kind == .pr ? "iid" : "number": .number(Double(work.number))])
    case .linear(let issue):
      method = "linear.addIssueComment"
      params = ["issueId": .string(issue.id)]
      if let workspaceId = issue.workspaceId { params["workspaceId"] = .string(workspaceId) }
    case .jira, .todo:
      throw TaskActionFailure.notFound
    }
    params["body"] = .string(body)
    let reply = try await connection.request(method, .object(params), timeout: .seconds(30))
    try Self.checkRefusal(reply)
    if let comment = reply["comment"].flatMap({ TaskComment($0) }) { return comment }
    let now = ISO8601DateFormatter().string(from: Date())
    return TaskComment(id: "local-\(UUID().uuidString)", author: "", body: body, createdAt: now)
  }

  /// Closes or reopens an issue or review.
  public func setTaskOpen(_ item: TaskItem, _ open: Bool, capabilities: Set<String>) async throws {
    let method: String
    var params: [String: JSONValue]
    switch item {
    case .github(let work) where !work.isInOrca:
      method = work.kind == .pr ? "github.project.updatePullRequestBySlug" : "github.project.updateIssueBySlug"
      params = try Self.slugParams(work)
      params["updates"] = ["state": .string(open ? "open" : "closed")]
    case .github(let work):
      params = itemParams(work, ["updates": ["state": .string(open ? "open" : "closed")]])
      if work.kind == .pr {
        method = "github.updatePRState"
        params["prNumber"] = .number(Double(work.number))
        if let slug = work.repositorySlug { params["prRepo"] = slug.json }
      } else {
        guard capabilities.contains(HostCapability.exactWorkItemTarget) else { throw TaskActionFailure.hostTooOld }
        method = "github.updateIssue"
        params["number"] = .number(Double(work.number))
        if let slug = work.repositorySlug { params["ownerRepo"] = slug.json }
      }
    case .gitlab(let work):
      let state: JSONValue = .string(open ? "opened" : "closed")
      if work.kind == .pr {
        method = "gitlab.updateMRState"
        params = itemParams(work, ["iid": .number(Double(work.number)), "state": state])
      } else {
        method = "gitlab.updateIssue"
        params = itemParams(work, ["number": .number(Double(work.number)), "updates": ["state": state]])
      }
    default: throw TaskActionFailure.notFound
    }
    try Self.checkRefusal(try await connection.request(method, .object(params), timeout: .seconds(30)))
  }

  /// Merges a pull or merge request; true when it joined a merge queue and stays open for now.
  public func mergeTask(_ item: TaskItem, method: String, headSha: String?) async throws -> Bool {
    guard let work = item.workItem else { throw TaskActionFailure.notFound }
    var params = itemParams(work, ["method": .string(method)])
    if item.provider == .gitlab {
      params["iid"] = .number(Double(work.number))
      try Self.checkRefusal(try await connection.request("gitlab.mergeMR", .object(params), timeout: .seconds(60)))
      return false
    }
    params["prNumber"] = .number(Double(work.number))
    if let slug = work.repositorySlug { params["prRepo"] = slug.json }
    if let headSha { params["expectedHeadSha"] = .string(headSha) }
    let reply = try await connection.request("github.mergePR", .object(params), timeout: .seconds(60))
    try Self.checkRefusal(reply)
    return reply["queued"]?.boolValue == true || work.review?.mergeQueueRequired == true
  }

  public func linearStates(teamId: String, workspaceId: String?) async throws -> [LinearState] {
    var params: [String: JSONValue] = ["teamId": .string(teamId)]
    if let workspaceId { params["workspaceId"] = .string(workspaceId) }
    let reply = try await connection.request("linear.teamStates", .object(params), timeout: .seconds(30))
    return (reply.arrayValue ?? []).compactMap { state in
      guard let id = state["id"]?.stringValue, let name = state["name"]?.stringValue else { return nil }
      return LinearState(id: id, name: name, type: state["type"]?.stringValue ?? "", color: state["color"]?.stringValue)
    }
  }

  public func setLinearState(issueId: String, stateId: String, workspaceId: String?) async throws {
    var params: [String: JSONValue] = ["id": .string(issueId), "updates": ["stateId": .string(stateId)]]
    if let workspaceId { params["workspaceId"] = .string(workspaceId) }
    _ = try await connection.request("linear.updateIssue", .object(params), timeout: .seconds(30))
  }

  /// `{ok: false, error}` is the host declining with its reason; any other reply is success.
  static func checkRefusal(_ reply: JSONValue) throws {
    guard reply["ok"]?.boolValue == false else { return }
    throw TaskActionFailure.refused(reply["error"]?.stringValue ?? reply["error"]?["message"]?.stringValue ?? "")
  }
}
