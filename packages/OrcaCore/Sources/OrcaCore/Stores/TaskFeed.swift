import CryptoKit
import Foundation
import Observation

public enum TasksTab: String, Sendable, CaseIterable { case forYou, issues, pullRequests }

/// Everything that makes one Tasks list a different list.
public struct TaskQuery: Hashable, Sendable {
  public var tab: TasksTab
  public var state: TaskState = .open
  /// As typed; For you filters what it has instead of asking again.
  public var text = ""
  public var sources: Set<TaskProvider>
  /// The picked projects; empty reads every one.
  public var repoIds: Set<String> = []
  public var linearWorkspaceId: String?
  /// The picked Linear teams, when the host can narrow to them; the list drops other teams' rows either way.
  public var linearTeamIds: Set<String> = []
  /// The most teams a host takes in one read.
  public static let linearTeamLimit = 100
  public var jiraSite: String?
  /// The project whose GitLab account's todos For you reads; nil for the first.
  public var inboxRepoId: String?

  public init(tab: TasksTab, sources: Set<TaskProvider>) {
    self.tab = tab
    self.sources = sources
  }

  public var pullRequests: Bool { tab == .pullRequests }

  /// Its answers' name on the phone; a typed search isn't kept.
  var page: String? {
    guard text.isEmpty else { return nil }
    var parts = [
      tab.rawValue, state.rawValue, sources.map(\.rawValue).sorted().joined(separator: "+"), repoIds.sorted().joined(separator: "+"),
      linearWorkspaceId ?? "", jiraSite ?? "", inboxRepoId ?? "",
    ]
    if !linearTeamIds.isEmpty { parts.append(linearTeamIds.sorted().joined(separator: "+")) }
    return "tasks-" + SHA256.hash(data: Data(parts.joined(separator: "|").utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
  }

  /// The sources this list asks: only code hosts have pull requests, and only GitHub knows `label:bug`.
  public var reads: Set<TaskProvider> {
    switch tab {
    case .forYou: sources
    case .issues, .pullRequests:
      sources.intersection(TaskSearch.hasQualifier(text) ? [.github] : pullRequests ? [.github, .gitlab] : Set(TaskProvider.allCases))
    }
  }
}

/// Something a read left out, shown above the rows that did arrive.
public enum TaskNote: Sendable, Equatable {
  case repositories(failed: Int, of: Int)
  /// A project's issues couldn't be read from `source`; its pull requests could.
  case issues(repo: String, source: String, message: String)
  /// The fork's upstream couldn't be read, so its own issues are shown.
  case fellBack(repo: String)
  case source(TaskProvider, message: String)
  /// The search wasn't valid JQL, so Jira matched it as text.
  case jiraText(String)
}

/// The tasks one query has read so far.
public struct TaskSnapshot: Sendable {
  struct Stream: Sendable {
    var section: TaskSection?
    var query: String
    var limit: Int
    var pages = 1
    var items: [GitHubWorkItem] = []
    /// The last page read of each project that has more.
    var last: [String: [GitHubWorkItem]] = [:]
    /// The next page of each project that has more.
    var next: [String: Int] = [:]
  }

  struct Part: Sendable {
    var section: TaskSection?
    var items: [TaskItem]
  }

  var github: [Stream] = []
  var others: [TaskProvider: Part] = [:]
  var notesBySource: [TaskProvider: [TaskNote]] = [:]
  public internal(set) var issueSources: [String: GitHubIssueSources] = [:]
  public internal(set) var readAt: Date?

  public var notes: [TaskNote] { TaskProvider.allCases.flatMap { notesBySource[$0] ?? [] } }
  public var hasMore: Bool { github.contains { !$0.next.isEmpty } }
  public var isEmpty: Bool { github.allSatisfy(\.items.isEmpty) && others.values.allSatisfy(\.items.isEmpty) }

  /// The rows to show. For you has its three parts; the other tabs are one list. `teams` narrows Linear.
  public func sections(_ query: TaskQuery, search: String, teams: Set<String>) -> [(section: TaskSection?, items: [TaskItem])] {
    let ordered = github.map { stream in
      TaskLists.ordered(
        stream.items, lastPage: stream.next.keys.flatMap { stream.last[$0] ?? [] }, perRepoLimit: stream.limit,
        more: !stream.next.isEmpty
      ).map(TaskItem.github)
    }
    if query.tab == .forYou {
      var streams = zip(github, ordered).map { TaskLists.Stream(section: $0.section, items: $1) }
      for provider in TaskProvider.allCases {
        if let part = others[provider] { streams.append(.init(section: part.section, items: part.items)) }
      }
      return TaskLists.forYou(streams, search: search).map { ($0.section, $0.items) }
    }
    let rest = TaskProvider.allCases.flatMap { others[$0]?.items ?? [] }.filter { item in
      if case .linear(let issue) = item, !teams.isEmpty, !(issue.teamId.map(teams.contains) ?? false) { return false }
      return TaskLists.belongs(item, pullRequests: query.pullRequests, state: query.state)
    }
    let rows = TaskLists.merge(github: ordered.flatMap { $0 }, others: rest, githubHasMore: hasMore)
    return rows.isEmpty ? [] : [(nil, rows)]
  }

  mutating func replace(_ item: TaskItem, with next: TaskItem?) {
    if case .github(let work) = item {
      for index in github.indices {
        guard let at = github[index].items.firstIndex(where: { $0.repoId == work.repoId && $0.number == work.number && $0.kind == work.kind })
        else { continue }
        if case .github(let changed)? = next { github[index].items[at] = changed } else { github[index].items.remove(at: at) }
      }
      return
    }
    guard var part = others[item.provider], let at = part.items.firstIndex(where: { $0.id == item.id }) else { return }
    if let next { part.items[at] = next } else { part.items.remove(at: at) }
    others[item.provider] = part
  }
}

/// Reads what a Tasks tab lists from every source at once (task-list/task-streams.ts), and keeps the last lists so
/// returning to one shows it while it is read again.
@MainActor @Observable public final class TaskFeed {
  public enum MoreFailure: Sendable, Equatable {
    case failed(page: Int)
    /// GitHub search stops at its first thousand results.
    case unreachable(page: Int)
  }

  /// Rows from the quick sources wait this long for the slow ones, so the list doesn't shuffle as each arrives.
  private static let slowSource = Duration.seconds(4)
  private static let keptLists = 12

  /// The page that keeps what the lists hang on: the projects, the accounts and how they were last filtered.
  public static let view = "tasks-view"

  public private(set) var query: TaskQuery?
  /// Nil until there is something to show for `query`.
  public private(set) var snapshot: TaskSnapshot?
  public private(set) var isReading = false
  public private(set) var isReadingMore = false
  public private(set) var moreFailure: MoreFailure?
  /// Why nothing could be read, when no source answered.
  public private(set) var failure: String?

  /// Calls about a project go where `routes` says it is.
  @ObservationIgnored public let api: HostAPI
  @ObservationIgnored public let routes = RepoRoutes()
  @ObservationIgnored private var kept: [TaskQuery: TaskSnapshot] = [:]
  @ObservationIgnored private var recent: [TaskQuery] = []
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var repos: [TaskRepo] = []
  @ObservationIgnored private var reading: Task<Void, Never>?
  @ObservationIgnored private var batchUnsupported = false

  public init(api: HostAPI) { self.api = api.routed(by: routes) }

  /// Shows what was last read for `query`, if anything, without reading.
  public func show(_ query: TaskQuery) {
    guard query != self.query else { return }
    generation += 1
    reading?.cancel()
    self.query = query
    snapshot = kept[query]
    (isReading, isReadingMore, moreFailure, failure) = (false, false, nil, nil)
    if snapshot == nil { restore(query) }
  }

  /// The list as it was when the app last read it.
  private func restore(_ query: TaskQuery) {
    guard let page = query.page, let kept = api.kept(page) else { return }
    let savedAt = api.keptAt(page)
    Task {
      let repos = query.reads.isDisjoint(with: [.github, .gitlab]) ? [] : (try? await api.kept(Self.view)?.taskRepos()) ?? []
      let asked = query.repoIds.isEmpty ? repos : repos.filter { query.repoIds.contains($0.id) }
      var saved = TaskSnapshot()
      for provider in query.reads {
        let part = await part(provider, query: query, repos: asked, refresh: false, api: kept)
        if part.failure == nil { part.apply(to: &saved) }
      }
      guard self.query == query, snapshot == nil, !saved.isEmpty else { return }
      // What a read left out was about that read.
      saved.notesBySource = [:]
      saved.readAt = savedAt
      snapshot = saved
    }
  }

  /// Reads `query` from the top. `repos` are the projects it covers; `refresh` passes the host's caches and may start
  /// a stopped WSL distro there.
  public func read(_ query: TaskQuery, repos: [TaskRepo], refresh: Bool = false) {
    show(query)
    generation += 1
    let id = generation
    reading?.cancel()
    self.repos = repos
    (isReading, isReadingMore, moreFailure) = (true, false, nil)
    let reads = query.reads
    let api = query.page.map(self.api.keeping) ?? self.api
    guard !reads.isEmpty else {
      (snapshot, isReading) = (TaskSnapshot(), false)
      return
    }
    reading = Task {
      var draft = snapshot ?? TaskSnapshot()
      var revealed = snapshot != nil
      var failures: [String] = []
      var answered = 0
      let started = ContinuousClock.now
      await withTaskGroup(of: Part?.self) { group in
        for provider in reads { group.addTask { await self.part(provider, query: query, repos: repos, refresh: refresh, api: api) } }
        group.addTask {
          try? await Task.sleep(for: Self.slowSource)
          return nil
        }
        while let part = await group.next() {
          guard id == generation, !Task.isCancelled else {
            group.cancelAll()
            return
          }
          if let part {
            answered += 1
            if let failure = part.failure { failures.append(failure) }
            part.apply(to: &draft)
          }
          if answered == reads.count { group.cancelAll() }
          if ContinuousClock.now - started >= Self.slowSource, !draft.isEmpty { revealed = true }
          if revealed { snapshot = draft }
          if answered == reads.count { break }
        }
      }
      guard id == generation, !Task.isCancelled else { return }
      isReading = false
      failure = failures.isEmpty || failures.count < reads.count ? nil : failures[0]
      if failure == nil {
        draft.readAt = Date()
        snapshot = draft
        keep(draft, for: query)
      }
    }
  }

  /// Reads the next page of every project that has one; a page that failed is tried again.
  public func readMore() {
    guard let query, let current = snapshot, current.hasMore, !isReading, !isReadingMore else { return }
    let id = generation
    isReadingMore = true
    moreFailure = nil
    let byId = Dictionary(repos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    struct Want: Sendable { var stream: Int, repo: TaskRepo, query: String, limit: Int, page: Int }
    var wants: [Want] = []
    var draft = current
    for (index, stream) in current.github.enumerated() {
      for (repoId, page) in stream.next {
        guard let repo = byId[repoId] else {
          draft.github[index].next[repoId] = nil
          continue
        }
        if page * stream.limit > GitHubTaskPaging.searchResultWindow {
          draft.github[index].next[repoId] = nil
          moreFailure = .unreachable(page: page)
          continue
        }
        wants.append(Want(stream: index, repo: repo, query: stream.query, limit: stream.limit, page: page))
      }
    }
    let api = api
    Task {
      let pages = await Self.limited(wants) { want in
        await Result { try await api.githubWorkItemPage(in: want.repo, query: want.query, limit: want.limit, page: want.page) }
      }
      guard id == generation, self.query == query else { return }
      for (want, result) in zip(wants, pages) {
        switch result {
        case .success(let page):
          let have = Set(draft.github[want.stream].items.map { "\($0.repoId)#\($0.number)" })
          draft.github[want.stream].pages = max(draft.github[want.stream].pages, want.page)
          draft.github[want.stream].items += page.items.filter { !have.contains("\($0.repoId)#\($0.number)") }
          let more = page.items.count >= want.limit
          draft.github[want.stream].next[want.repo.id] = more ? want.page + 1 : nil
          draft.github[want.stream].last[want.repo.id] = more ? page.items : nil
        case .failure: moreFailure = .failed(page: want.page)
        }
      }
      isReadingMore = false
      snapshot = draft
      keep(draft, for: query)
    }
  }

  /// Shows a changed task as it is now, or without `next` drops it, in every list kept.
  public func change(_ item: TaskItem, to next: TaskItem?) {
    snapshot?.replace(item, with: next)
    for key in kept.keys { kept[key]?.replace(item, with: next) }
  }

  private func keep(_ snapshot: TaskSnapshot, for query: TaskQuery) {
    kept[query] = snapshot
    recent.removeAll { $0 == query }
    recent.append(query)
    while recent.count > Self.keptLists { kept[recent.removeFirst()] = nil }
  }

  // MARK: Sources

  /// One source's answer. A source that failed leaves the rows it had.
  private struct Part: Sendable {
    var provider: TaskProvider
    var github: [TaskSnapshot.Stream]?
    var other: TaskSnapshot.Part?
    var issueSources: [String: GitHubIssueSources] = [:]
    var notes: [TaskNote] = []
    var failure: String?

    func apply(to snapshot: inout TaskSnapshot) {
      snapshot.notesBySource[provider] = notes
      if let other { snapshot.others[provider] = other }
      snapshot.issueSources.merge(issueSources) { _, new in new }
      guard let github else { return }
      // A re-read first page over a list that was scrolled on keeps the pages below it.
      guard snapshot.github.count == github.count else {
        snapshot.github = github
        return
      }
      for (index, fresh) in github.enumerated() {
        let old = snapshot.github[index]
        guard old.pages > 1, old.limit == fresh.limit else {
          snapshot.github[index] = fresh
          continue
        }
        snapshot.github[index].items = TaskLists.refreshed(old.items, firstPage: fresh.items, perRepoLimit: fresh.limit)
        for repoId in old.next.keys where fresh.next[repoId] == nil { snapshot.github[index].next[repoId] = nil }
      }
    }
  }

  private nonisolated func part(
    _ provider: TaskProvider, query: TaskQuery, repos: [TaskRepo], refresh: Bool, api: HostAPI
  ) async -> Part {
    switch provider {
    case .github: return await github(query, repos: repos, refresh: refresh, api: api)
    case .gitlab: return await gitlab(query, repos: repos, refresh: refresh, api: api)
    case .linear:
      return await tracker(.linear) {
        let filter = query.tab == .forYou ? "assigned" : query.state == .open ? "open" : "completed"
        let issues = try await api.linearIssues(
          filter: filter, query: query.text, workspaceId: query.linearWorkspaceId, teamIds: query.linearTeamIds)
        return (issues.map(TaskItem.linear), nil)
      }
    case .jira:
      return await tracker(.jira) {
        let issues: [TrackerIssue]
        var rejection: String?
        if query.tab == .forYou {
          issues = try await api.jiraIssues(filter: "assigned", siteId: query.jiraSite)
        } else if !query.text.isEmpty {
          (issues, rejection) = try await api.searchJira(query.text, siteId: query.jiraSite)
          // Nothing matched as text either, so Jira's own reason is the answer.
          if let rejection, issues.isEmpty { throw RPCError(code: "jira_search", message: rejection, data: nil) }
        } else if query.state == .open {
          issues = try await api.jiraIssues(filter: "all", siteId: query.jiraSite)
        } else {
          issues = try await api.finishedJiraIssues(siteId: query.jiraSite)
        }
        return (issues.map(TaskItem.jira), rejection.map(TaskNote.jiraText))
      }
    }
  }

  private nonisolated func tracker(
    _ provider: TaskProvider, _ read: @Sendable () async throws -> ([TaskItem], TaskNote?)
  ) async -> Part {
    do {
      let (items, note) = try await read()
      return Part(provider: provider, other: .init(section: .assigned, items: items), notes: note.map { [$0] } ?? [])
    } catch {
      let message = Self.message(error)
      return Part(provider: provider, notes: [.source(provider, message: message)], failure: message)
    }
  }

  private nonisolated func gitlab(_ query: TaskQuery, repos: [TaskRepo], refresh: Bool, api: HostAPI) async -> Part {
    if query.tab == .forYou {
      guard let repo = query.inboxRepoId.flatMap({ id in repos.first { $0.id == id } }) ?? repos.first else {
        return Part(provider: .gitlab, other: .init(items: []))
      }
      do {
        let todos = try await api.gitlabTodos(via: repo, wake: refresh)
        return Part(provider: .gitlab, other: .init(section: nil, items: todos.map(TaskItem.todo)))
      } catch {
        let message = Self.message(error)
        return Part(provider: .gitlab, notes: [.source(.gitlab, message: message)], failure: message)
      }
    }
    let state = query.state == .open ? "opened" : query.state.rawValue
    let replies = await Self.limited(repos) { repo in
      await Result { try await api.gitlabWorkItems(in: repo, state: state, query: query.text, wake: refresh) }
    }
    var items: [TaskItem] = []
    var failures: [String] = []
    for reply in replies {
      switch reply {
      case .success(let page):
        if let error = page.error { failures.append(error) } else { items += page.items.map(TaskItem.gitlab) }
      case .failure(let error): failures.append(Self.message(error))
      }
    }
    if !failures.isEmpty, failures.count == repos.count {
      return Part(provider: .gitlab, notes: [.source(.gitlab, message: failures[0])], failure: failures[0])
    }
    return Part(
      provider: .gitlab, other: .init(section: nil, items: items),
      notes: failures.isEmpty ? [] : [.repositories(failed: failures.count, of: repos.count)])
  }

  private nonisolated func github(_ query: TaskQuery, repos: [TaskRepo], refresh: Bool, api: HostAPI) async -> Part {
    let wanted: [(TaskSection?, String)] =
      query.tab == .forYou
      ? [
        (.review, GitHubTaskPreset.review.query), (.mine, GitHubTaskPreset.myPRs.query),
        (.assigned, GitHubTaskPreset.myIssues.query),
      ]
      : [(nil, TaskSearch.githubQuery(query.text, pullRequests: query.pullRequests, state: query.state))]
    let limit = GitHubTaskPaging.perRepoLimit(repoCount: repos.count)
    let queries = wanted.map(\.1)
    let replies = await Self.limited(repos) { repo in await self.githubPages(repo, queries: queries, limit: limit, refresh: refresh, api: api) }
    var part = Part(provider: .github)
    var streams = wanted.map { TaskSnapshot.Stream(section: $0.0, query: $0.1, limit: limit) }
    var failed: [String] = []
    for (repo, pages) in zip(repos, replies) {
      var reason: String?
      for (index, page) in pages.enumerated() {
        switch page {
        case .success(let page):
          streams[index].items += page.items
          if page.items.count >= limit {
            streams[index].next[repo.id] = 2
            streams[index].last[repo.id] = page.items
          }
          if let sources = page.sources { part.issueSources[repo.id] = sources }
          if page.fellBack, !part.notes.contains(.fellBack(repo: repo.displayName)) {
            part.notes.append(.fellBack(repo: repo.displayName))
          }
          if let message = page.issuesError {
            let note = TaskNote.issues(repo: repo.displayName, source: page.sources?.issues?.slug ?? repo.displayName, message: message)
            if !part.notes.contains(note) { part.notes.append(note) }
          }
        case .failure(let error): reason = Self.message(error)
        }
      }
      if let reason { failed.append(reason) }
    }
    if !failed.isEmpty, failed.count == repos.count, streams.allSatisfy(\.items.isEmpty) {
      return Part(provider: .github, notes: [.source(.github, message: failed[0])], failure: failed[0])
    }
    if !failed.isEmpty { part.notes.append(.repositories(failed: failed.count, of: repos.count)) }
    part.github = streams
    return part
  }

  /// For you asks its queries in one call per project; a host without that call gets one each.
  private nonisolated func githubPages(
    _ repo: TaskRepo, queries: [String], limit: Int, refresh: Bool, api: HostAPI
  ) async -> [Result<GitHubTaskPage, any Error>] {
    if queries.count > 1, await !batchUnsupported {
      do {
        if let pages = try await api.githubWorkItemPages(in: repo, queries: queries, limit: limit, refresh: refresh) { return pages }
        await MainActor.run { self.batchUnsupported = true }
      } catch {
        // Off the phone it only says that these were kept one by one.
        if !api.connection.replays { return queries.map { _ in .failure(error) } }
      }
    }
    var pages: [Result<GitHubTaskPage, any Error>] = []
    for query in queries {
      pages.append(await Result { try await api.githubWorkItemPage(in: repo, query: query, limit: limit, page: 1, refresh: refresh) })
    }
    return pages
  }

  /// Four at a time, as the desktop runs `gh`; more would queue there against this phone's deadline.
  private nonisolated static func limited<Input: Sendable, Output: Sendable>(
    _ inputs: [Input], _ body: @escaping @Sendable (Input) async -> Output
  ) async -> [Output] {
    await withTaskGroup(of: (Int, Output).self) { group in
      var results = [Output?](repeating: nil, count: inputs.count)
      var next = 0
      func add() {
        guard next < inputs.count else { return }
        let (index, input) = (next, inputs[next])
        next += 1
        group.addTask { (index, await body(input)) }
      }
      for _ in 0..<4 { add() }
      for await (index, output) in group {
        results[index] = output
        add()
      }
      return results.compactMap { $0 }
    }
  }

  nonisolated static func message(_ error: any Error) -> String {
    if let error = error as? RPCError, !error.message.isEmpty { return error.message }
    return error.localizedDescription
  }
}

extension Result where Failure == any Error, Success: Sendable {
  init(_ body: @Sendable () async throws -> Success) async {
    do { self = .success(try await body()) } catch { self = .failure(error) }
  }
}
