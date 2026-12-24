import Foundation

/// Which of the paths a chat's words name are files on its computer, and the repository its bare `#123` mean.
/// One per chat; an answer asks while it draws and draws again when `changed` is posted.
@MainActor
public final class ChatFileLinks {
  public static let changed = Notification.Name("orca.chatFileLinks.changed")

  private struct Answer {
    var exists: Bool
    /// The recheck it was asked in; an older answer still shows but is asked again.
    var round: Int
  }

  private static let batch = 128
  /// A computer that couldn't answer is asked again a few times, then at the next recheck.
  private static let retries: [Duration] = [.seconds(2), .seconds(10), .seconds(30)]

  private let api: HostAPI
  private let worktreeId: String
  private let root: String?
  private let repoId: String?
  private var answers: [String: Answer] = [:]
  private var asked: [String: Int] = [:]
  private var waiting: Set<String> = []
  private var round = 0
  private var hostChecks = true
  private var failures = 0
  private var askingRepo = false

  public private(set) var repo: GitHubOwnerRepo?

  /// `repoId` is nil for a folder workspace: its `#123` stay words.
  public init(api: HostAPI, worktreeId: String, root: String?, repoId: String?) {
    self.api = api
    self.worktreeId = worktreeId
    self.root = root
    self.repoId = worktreeId.hasPrefix("folder:") ? nil : repoId
  }

  /// The answer's words with its files and issues as links. Only what is already known while the words still
  /// come in (`asks` false): half a path isn't worth a question.
  public func linking(_ markdown: String, asks: Bool) -> String {
    if asks, markdown.contains("#") { findRepo() }
    let name = root.map { ($0 as NSString).lastPathComponent }
    return ChatLinkText.linking(markdown, repo: repo, rootName: hostChecks ? name : nil) { exists($0, asks: asks) }
  }

  private func exists(_ reference: ChatPathReference, asks: Bool) -> Bool {
    switch ChatPathLookup(reference, root: root, hostChecks: hostChecks) {
    case .linked: return true
    case .plain: return false
    case .ask(let path):
      let known = answers[path]
      if asks, known?.round != round, asked[path] != round {
        asked[path] = round
        if waiting.isEmpty { Task { [weak self] in await self?.send() } }
        waiting.insert(path)
      }
      return known?.exists ?? false
    }
  }

  /// Files may have changed: a turn ended, or the computer came back.
  public func recheck() {
    round += 1
    failures = 0
    NotificationCenter.default.post(name: Self.changed, object: self)
  }

  private func send() async {
    let paths = Array(waiting)
    waiting = []
    let sentIn = round
    var changed = false
    for start in stride(from: 0, to: paths.count, by: Self.batch) {
      let part = Array(paths[start..<min(start + Self.batch, paths.count)])
      do {
        let found = try await api.pathsExist(worktreeId: worktreeId, paths: part)
        for (path, exists) in zip(part, found) {
          // Refused, not missing: it stays as it was.
          guard let exists, (answers[path]?.round ?? -1) <= sentIn else { continue }
          if (answers[path]?.exists ?? false) != exists { changed = true }
          answers[path] = Answer(exists: exists, round: sentIn)
        }
      } catch let error as RPCError where error.isMethodUnavailable {
        hostChecks = false
        changed = true
      } catch {
        for path in part where asked[path] == sentIn { asked[path] = nil }
        retry(sentIn)
      }
    }
    if changed { NotificationCenter.default.post(name: Self.changed, object: self) }
  }

  private func retry(_ sentIn: Int) {
    guard sentIn == round, failures < Self.retries.count else { return }
    let delay = Self.retries[failures]
    failures += 1
    Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard let self, self.round == sentIn else { return }
      NotificationCenter.default.post(name: Self.changed, object: self)
    }
  }

  private func findRepo() {
    guard repo == nil, !askingRepo, let repoId else { return }
    askingRepo = true
    Task { [weak self, api] in
      let found = try? await api.issueRepository(repoId: repoId)
      guard let self else { return }
      // Not reached: asked again after the next recheck. Reached without one: there is none.
      if found == nil { self.askingRepo = false }
      guard let found = found ?? nil else { return }
      self.repo = found
      NotificationCenter.default.post(name: Self.changed, object: self)
    }
  }
}

extension HostAPI {
  /// Whether each path, from the workspace's folder, is there; nil for one the computer wouldn't look at.
  func pathsExist(worktreeId: String, paths: [String]) async throws -> [Bool?] {
    let result = try await connection.request(
      "files.pathsExist",
      ["worktree": .string("id:\(worktreeId)"), "relativePaths": .array(paths.map { .string($0) })])
    guard let rows = result.arrayValue, rows.count == paths.count else { throw RPCError.incompatibleReply(method: "files.pathsExist") }
    return rows.map { $0["exists"]?.boolValue }
  }

  /// The GitHub repository a project's issues live in, its upstream for a fork that reads them there; nil when
  /// it has none on github.com.
  func issueRepository(repoId: String) async throws -> GitHubOwnerRepo? {
    let read = { (method: String) async throws -> GitHubOwnerRepo? in
      let json = try await self.connection.request(method, ["repo": .string("id:\(repoId)")])
      if let host = json["host"]?.stringValue, !host.isEmpty, host.lowercased() != "github.com" { return nil }
      return GitHubOwnerRepo(json)
    }
    do {
      return try await read("github.repoIssueSource")
    } catch let error as RPCError where error.isMethodUnavailable {
      return try await read("github.repoSlug")
    }
  }
}
