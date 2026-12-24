import Foundation

/// What a write changes in the PR on show, applied before the host answers (pr-comment-writes.ts,
/// pr-actions-engine.ts). New comments aren't here: they wait for the next read.
public enum PullRequestEdit: Sendable, Equatable {
  case title(String), body(String)
  case open(Bool), draft(Bool), autoMerge(Bool)
  case reviewer(String, requested: Bool)
  case comment(Int, body: String), deleteComment(Int)
  case resolve(thread: String, Bool)

  /// Saying it twice changes nothing more, so a write whose answer was lost is sent again.
  public var repeats: Bool {
    switch self {
    case .title, .body: true
    default: false
    }
  }

  public func apply(_ pr: inout PullRequestInfo, _ details: inout PullRequestDetails?) {
    switch self {
    case .title(let text):
      pr.title = text
      details?.title = text
    case .body(let text): details?.body = text
    case .open(let open): pr.state = open ? "open" : "closed"
    case .draft(let draft): pr.state = draft ? "draft" : "open"
    case .autoMerge(let on): pr.autoMergeEnabled = on
    case .reviewer(let login, let requested):
      details?.reviewRequests.removeAll { Self.same($0.login, login) }
      if requested { details?.reviewRequests.append(PullRequestUser(login: login)) }
    case .comment(let id, let body):
      for index in (details?.comments ?? []).indices where details?.comments[index].id == id { details?.comments[index].body = body }
    case .deleteComment(let id): details?.comments.removeAll { $0.id == id }
    case .resolve(let thread, let resolved):
      for index in (details?.comments ?? []).indices where details?.comments[index].threadId == thread {
        details?.comments[index].isResolved = resolved
      }
    }
  }

  /// Puts back only what this one changed, so another write that ended meanwhile keeps its result.
  public func revert(
    _ pr: inout PullRequestInfo, _ details: inout PullRequestDetails?, to before: PullRequestInfo, _ detailsBefore: PullRequestDetails?
  ) {
    switch self {
    case .title:
      pr.title = before.title
      if let detailsBefore { details?.title = detailsBefore.title }
    case .body: if let detailsBefore { details?.body = detailsBefore.body }
    case .open, .draft: pr.state = before.state
    case .autoMerge: pr.autoMergeEnabled = before.autoMergeEnabled
    case .reviewer(let login, _):
      details?.reviewRequests.removeAll { Self.same($0.login, login) }
      details?.reviewRequests += (detailsBefore?.reviewRequests ?? []).filter { Self.same($0.login, login) }
    case .comment(let id, _):
      guard let old = detailsBefore?.comments.first(where: { $0.id == id }) else { return }
      Self.comment(id, body: old.body).apply(&pr, &details)
    case .deleteComment(let id):
      guard let index = detailsBefore?.comments.firstIndex(where: { $0.id == id }), let old = detailsBefore?.comments[index],
        let count = details?.comments.count, details?.comments.contains(where: { $0.id == id }) == false
      else { return }
      details?.comments.insert(old, at: min(index, count))
    case .resolve(let thread, _):
      let was = Dictionary((detailsBefore?.comments ?? []).map { ($0.id, $0.isResolved) }, uniquingKeysWith: { first, _ in first })
      for index in (details?.comments ?? []).indices where details?.comments[index].threadId == thread {
        if let id = details?.comments[index].id, let old = was[id] { details?.comments[index].isResolved = old }
      }
    }
  }

  /// Whether a PR read after the answer was lost shows it; nil when it can't tell.
  public func landed(_ pr: PullRequestInfo, _ details: PullRequestDetails?) -> Bool? {
    switch self {
    case .title(let text): return pr.title == text
    case .body(let text): return details.map { $0.body == text }
    case .open(let open): return open ? pr.state == "open" || pr.state == "draft" : pr.state == "closed"
    case .draft(let draft): return (pr.state == "draft") == draft
    case .autoMerge(let on): return pr.autoMergeEnabled.map { $0 == on }
    case .reviewer(let login, let requested): return details.map { $0.reviewRequests.contains { Self.same($0.login, login) } == requested }
    case .comment(let id, let body): return details?.comments.first { $0.id == id }.map { $0.body == body }
    // An empty list may be a read whose every source failed.
    case .deleteComment(let id): return details.flatMap { $0.comments.isEmpty ? nil : !$0.comments.contains { $0.id == id } }
    case .resolve(let thread, let resolved):
      let comments = details?.comments.filter { $0.threadId == thread } ?? []
      return comments.isEmpty ? nil : comments.allSatisfy { ($0.isResolved == true) == resolved }
    }
  }

  private static func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }
}
