import Foundation

/// One task from any source, as the Tasks lists mix them.
public enum TaskItem: Sendable, Equatable, Identifiable {
  case github(GitHubWorkItem)
  /// A GitLab issue, or a merge request (`.pr`).
  case gitlab(GitHubWorkItem)
  case todo(GitLabTodo)
  case linear(TrackerIssue)
  case jira(TrackerIssue)

  public var id: String {
    switch self {
    // GitHub's own address, so a fork's upstream issue read through two projects is still one row per project.
    case .github(let item): "github:\(item.repoId):\(item.kind.rawValue):\(item.number)"
    case .gitlab(let item): "gitlab:\(item.repoId):\(item.kind.rawValue):\(item.number)"
    case .todo(let todo): "todo:\(todo.id)"
    case .linear(let issue): "linear:\(issue.workspaceId ?? ""):\(issue.id)"
    case .jira(let issue): "jira:\(issue.workspaceId ?? ""):\(issue.identifier)"
    }
  }

  public var provider: TaskProvider {
    switch self {
    case .github: .github
    case .gitlab, .todo: .gitlab
    case .linear: .linear
    case .jira: .jira
    }
  }

  public var title: String {
    switch self {
    case .github(let item), .gitlab(let item): item.title
    case .todo(let todo): todo.targetTitle ?? todo.targetRef
    case .linear(let issue), .jira(let issue): issue.title
    }
  }

  public var url: String {
    switch self {
    case .github(let item), .gitlab(let item): item.url
    case .todo(let todo): todo.targetUrl
    case .linear(let issue), .jira(let issue): issue.url
    }
  }

  /// Where it lives, as its own tool names it: `web #12`, `web !3`, `ENG-4`.
  public var reference: String {
    switch self {
    case .github(let item): "\(item.repoName) #\(item.number)"
    case .gitlab(let item): "\(item.repoName) \(item.kind == .pr ? "!" : "#")\(item.number)"
    case .todo(let todo): [todo.projectPath, todo.targetRef].filter { !$0.isEmpty }.joined(separator: " ")
    case .linear(let issue), .jira(let issue): issue.identifier
    }
  }

  public var workItem: GitHubWorkItem? {
    switch self {
    case .github(let item), .gitlab(let item): item
    default: nil
    }
  }

  public var issue: TrackerIssue? {
    switch self {
    case .linear(let issue), .jira(let issue): issue
    default: nil
    }
  }

  /// When it was opened, which orders every list; a host that doesn't send it gives its last change.
  public var openedAt: Date? {
    switch self {
    case .github(let item), .gitlab(let item): TaskDates.parse(item.createdAt) ?? item.updatedDate
    case .todo(let todo): todo.updatedDate
    case .linear(let issue), .jira(let issue): TaskDates.parse(issue.createdAt) ?? issue.updatedDate
    }
  }

  /// Linear's scale, 1 urgent to 4 low; nil where none is set or the source has none (task-priority.ts).
  public var priority: Int? {
    switch self {
    case .linear(let issue): (1...4).contains(issue.priority) ? issue.priority : nil
    case .jira(let issue):
      switch issue.priorityName?.trimmingCharacters(in: .whitespaces).lowercased() {
      case "urgent", "highest": 1
      case "high": 2
      case "medium": 3
      case "low", "lowest": 4
      default: nil
      }
    default: nil
    }
  }

  /// A review its author has to act on: conflicts, failed checks or requested changes.
  public var isStuck: Bool {
    switch self {
    case .todo(let todo): return todo.actionName == "build_failed" || todo.actionName == "unmergeable"
    case .github(let item), .gitlab(let item):
      guard let review = item.review else { return false }
      return review.mergeable == "CONFLICTING" || review.checksSummary?.outcome == "failure"
        || review.reviewDecision?.uppercased() == "CHANGES_REQUESTED"
    default: return false
    }
  }

  /// Done, by its own tracker: Linear's completed and canceled, Jira's done category. Nil where it can't be told.
  public var isFinished: Bool? {
    switch self {
    case .linear(let issue): ["completed", "canceled", "duplicate"].contains(issue.stateType ?? "")
    case .jira(let issue): issue.stateType == nil || issue.stateType == "undefined" ? nil : issue.stateType == "done"
    default: nil
    }
  }
}

/// The parts of For you, in the order they show.
public enum TaskSection: String, Sendable, CaseIterable { case review, mine, assigned }

/// What Issues and Pull requests list.
public enum TaskState: String, Sendable, CaseIterable { case open, merged, closed }

/// How the lists are put together from what each source answered (task-list/task-entries.ts).
public enum TaskLists {
  /// Rows one read brought; `section` is nil for GitLab's todos, which each say whose turn it is.
  public struct Stream: Sendable {
    public var section: TaskSection?
    public var items: [TaskItem]

    public init(section: TaskSection?, items: [TaskItem]) {
      self.section = section
      self.items = items
    }
  }

  public static func newestFirst(_ items: [TaskItem]) -> [TaskItem] {
    // Dates are read once each: a list compares every row many times.
    let dated: [(index: Int, item: TaskItem, at: Date)] = items.enumerated().map {
      (index: $0.offset, item: $0.element, at: $0.element.openedAt ?? .distantPast)
    }
    return dated.sorted { $0.at == $1.at ? $0.index < $1.index : $0.at > $1.at }.map(\.item)
  }

  private static func section(_ stream: Stream, _ item: TaskItem) -> TaskSection {
    if let section = stream.section { return section }
    guard case .todo(let todo) = item else { return .assigned }
    switch todo.actionName {
    case "review_requested", "approval_required": return .review
    case "build_failed", "unmergeable", "merge_train_removed", "ok_to_merge", "review_submitted": return .mine
    default: return .assigned
    }
  }

  /// What waits on your review, your own reviews with stuck ones first, then what's assigned to you. Each task shows
  /// once, where it asks most of you; `search` narrows by words.
  public static func forYou(_ streams: [Stream], search: String) -> [(section: TaskSection, items: [TaskItem])] {
    let words = search.lowercased().split(whereSeparator: \.isWhitespace)
    var seen = Set<String>()
    return TaskSection.allCases.compactMap { section in
      let items = streams.flatMap { stream in
        stream.items.filter { item in
          guard Self.section(stream, item) == section else { return false }
          if case .linear = item, item.isFinished == true { return false }
          let text = "\(item.title) \(item.reference)".lowercased()
          return words.allSatisfy { text.contains($0) }
        }
      }
      // A merge request with several todos keeps its stuck one.
      let kept = (items.filter(\.isStuck) + items).filter { item in
        if case .todo(let todo) = item { return seen.insert(todo.targetUrl).inserted }
        return seen.insert(item.id).inserted
      }
      let sorted = newestFirst(kept)
      let rows = section == .mine ? sorted.filter(\.isStuck) + sorted.filter { !$0.isStuck } : sorted
      return rows.isEmpty ? nil : (section, rows)
    }
  }

  /// GitHub's rows with the other sources' among them, newest first. While GitHub has more to load, rows older than
  /// its last one wait, so loading more only adds below.
  public static func merge(github: [TaskItem], others: [TaskItem], githubHasMore: Bool) -> [TaskItem] {
    let reached = githubHasMore ? github.last?.openedAt : nil
    var merged: [TaskItem] = []
    var next = 0
    for item in newestFirst(others) {
      let at = item.openedAt ?? .distantPast
      if let reached, at <= reached { break }
      while next < github.count, (github[next].openedAt ?? .distantPast) >= at {
        merged.append(github[next])
        next += 1
      }
      merged.append(item)
    }
    return merged + github[next...]
  }

  /// A tracker or GitLab row that belongs on this tab: a typed search answers with tasks in any state.
  public static func belongs(_ item: TaskItem, pullRequests: Bool, state: TaskState) -> Bool {
    switch item {
    case .gitlab(let work): (work.kind == .pr) == pullRequests
    case .linear, .jira: !pullRequests && (item.isFinished ?? (state != .open)) == (state != .open)
    default: true
    }
  }

  /// GitHub's rows newest created first as each project's pages arrive. A project with more to load may still have
  /// rows down to where its last page ended, so later ones are held until it is read past them.
  public static func ordered(
    _ items: [GitHubWorkItem], lastPage: [GitHubWorkItem], perRepoLimit: Int, more: Bool
  ) -> [GitHubWorkItem] {
    let dates = Dictionary(items.map { ($0.id + $0.repoId, TaskDates.parse($0.createdAt)) }, uniquingKeysWith: { first, _ in first })
    func date(_ item: GitHubWorkItem) -> Date? { dates[item.id + item.repoId] ?? TaskDates.parse(item.createdAt) }
    if Set(items.map(\.repoId)).count > 1, items.contains(where: { date($0) == nil }) { return items }
    func before(_ a: GitHubWorkItem, _ b: GitHubWorkItem) -> Bool {
      let (left, right) = (date(a) ?? .distantPast, date(b) ?? .distantPast)
      return left == right ? a.number > b.number : left > right
    }
    let sorted = items.sorted(by: before)
    guard more else { return sorted }
    let unfinished = Dictionary(grouping: lastPage, by: \.repoId).values.filter { $0.count >= perRepoLimit }
    guard let reached = unfinished.compactMap({ $0.sorted(by: before).last }).sorted(by: before).first, date(reached) != nil
    else { return sorted }
    return sorted.filter { !before(reached, $0) }
  }

  /// A re-read first page over the rows already loaded: what left the list goes, later pages stay.
  public static func refreshed(_ loaded: [GitHubWorkItem], firstPage: [GitHubWorkItem], perRepoLimit: Int) -> [GitHubWorkItem] {
    let read = Set(firstPage.map { "\($0.repoId)#\($0.number)" })
    // Within a project numbers follow creation, so a row the page should have held but didn't has left.
    let last = Dictionary(grouping: firstPage, by: \.repoId).filter { $0.value.count >= perRepoLimit }
      .mapValues { $0.map(\.number).min() ?? 0 }
    return firstPage + loaded.filter { !read.contains("\($0.repoId)#\($0.number)") && $0.number < (last[$0.repoId] ?? 0) }
  }

  /// `label:bug` is GitHub's own search language; the other sources would look for those words.
  public static func hasQualifier(_ text: String) -> Bool {
    text.range(of: #"(?:^|\s)-?[a-z][a-z-]*:\S"#, options: [.regularExpression, .caseInsensitive]) != nil
  }
}

extension TaskItem {
  /// The workspace working on this task: one whose agent needs you, else one at work, else the first linked
  /// (task-workspaces.ts). The same number in another repository is another task.
  public func workspace(in worktrees: [Worktree]) -> Worktree? {
    var best: (worktree: Worktree, rank: Int)?
    for worktree in worktrees where !worktree.isArchived && worktree.links.contains(where: { matches($0, in: worktree) }) {
      let rank = worktree.needsAttention ? 2 : worktree.isWorking ? 1 : 0
      if rank > best?.rank ?? -1 { best = (worktree, rank) }
    }
    return best?.worktree
  }

  private func matches(_ link: Worktree.Link, in worktree: Worktree) -> Bool {
    switch self {
    case .github(let item), .gitlab(let item):
      let type = item.kind == .issue ? "issue" : provider == .gitlab ? "mr" : "pr"
      guard link.provider == provider.rawValue, link.type == type, link.number == item.number else { return false }
      if let mine = Self.project(item.url), let theirs = link.url.flatMap(Self.project) { return mine == theirs }
      return worktree.repoId == item.repoId
    case .linear(let issue):
      guard link.provider == "linear", link.identifier?.lowercased() == issue.identifier.lowercased() else { return false }
      return link.linearWorkspaceId == nil || issue.workspaceId == nil || link.linearWorkspaceId == issue.workspaceId
    case .jira(let issue):
      guard link.provider == "jira", link.identifier?.lowercased() == issue.identifier.lowercased() else { return false }
      let (mine, theirs) = (URL(string: issue.url)?.host(), link.url.flatMap { URL(string: $0)?.host() })
      return mine == nil || theirs == nil || mine == theirs
    case .todo: return false
    }
  }

  /// `github.com/owner/repo` from an item's address: everything before its issue or review segment.
  private static func project(_ url: String) -> String? {
    guard let components = URLComponents(string: url), let host = components.host else { return nil }
    var parts = components.path.split(separator: "/").map(String.init)
    guard let kind = parts.lastIndex(where: { ["issues", "pull", "merge_requests", "work_items"].contains($0) }) else { return nil }
    parts.removeSubrange(kind...)
    if parts.last == "-" { parts.removeLast() }
    return parts.isEmpty ? nil : ([host] + parts).joined(separator: "/").lowercased()
  }
}
