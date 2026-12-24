import Foundation

extension BotItem {
  /// A pull request as the host's cache last read it.
  public struct PullRequest: Sendable, Equatable {
    public var ref: String
    public var number: Int
    public var url: String
    /// `open`, `draft`, `merged` or `closed`.
    public var state: String
    /// `success`, `failure`, `pending`…
    public var checks: String?
    public var title: String?
  }

  /// Work an item points at: a worker (`dispatch`), a `pr`, a `url`, a `file` or an `automation` that wakes the bot.
  public struct Link: Sendable, Equatable {
    public var kind: String
    public var ref: String
    /// The worker's task, or the automation's name.
    public var title: String?
    /// The worker's: `working`, `completed`, `failed`, `stopped`, `unknown` or `missing`.
    public var state: String?
    /// The newest Dispatch of the worker's chain, when a follow-up continued the linked one.
    public var latest: String?
    public var agent: String?
    /// Its start failed before an agent ran, so there is no worker to open.
    public var neverStarted: Bool
    public var hostName: String?
    public var hostEnvironmentId: String?
    public var startedAt: Double?
    public var settledAt: Double?
    public var reportSubject: String?
    public var reportBody: String?
    public var reason: String?
    public var pullRequest: PullRequest?
    /// Server-hosted work: the host reads no pull request for it yet.
    public var serverPullRequest: Bool
    public var issueTitle: String?
    /// `open` or `closed`.
    public var issueState: String?
    /// The automation still exists and is on.
    public var active: Bool
    public var on: [BotItemWait.Trigger]
    public var wakesAt: Double?

    init?(_ json: JSONValue) {
      guard let kind = json["kind"]?.stringValue, let ref = json["ref"]?.stringValue else { return nil }
      self.kind = kind
      self.ref = ref
      title = json["title"]?.stringValue ?? json["name"]?.stringValue
      state = json["state"]?.stringValue
      latest = json["latest"]?.stringValue
      agent = json["agent"]?.stringValue
      neverStarted = json["neverStarted"]?.boolValue == true
      hostName = json["host"]?.stringValue
      hostEnvironmentId = json["hostEnvironmentId"]?.stringValue
      startedAt = json["startedAt"]?.doubleValue
      settledAt = json["settledAt"]?.doubleValue
      reportSubject = json["report"]?["subject"]?.stringValue
      reportBody = json["report"]?["body"]?.stringValue
      reason = json["reason"]?.stringValue
      if let pr = json["pr"], pr["shown"]?.boolValue == true, let prRef = pr["ref"]?.stringValue,
        let number = pr["number"]?.intValue, let url = pr["url"]?.stringValue, let prState = pr["state"]?.stringValue
      {
        pullRequest = PullRequest(
          ref: prRef, number: number, url: url, state: prState, checks: pr["checks"]?.stringValue, title: pr["title"]?.stringValue)
      }
      serverPullRequest = json["pr"]?["shown"]?.boolValue == false
      issueTitle = json["issue"]?["title"]?.stringValue
      issueState = json["issue"]?["state"]?.stringValue
      active = json["active"]?.boolValue == true
      on = BotItemWait.triggers(json["on"])
      wakesAt = json["wakesAt"]?.doubleValue
    }

    /// Running, or unreadable, which is no evidence it ended.
    public var isLiveWorker: Bool { kind == "dispatch" && (state == "working" || state == "unknown") }

    public enum WorkerState: Sendable { case running, unreachable, done, failed }

    public var workerState: WorkerState {
      switch state {
      case "working": .running
      case "unknown": .unreachable
      case "failed", "stopped": .failed
      default: .done
      }
    }

    /// One link per worker: each step of a follow-up chain reads as the chain's newest Dispatch.
    public static func onePerChain(_ links: [Link]) -> [Link] {
      var chains: Set<String> = []
      return links.filter { $0.kind != "dispatch" || chains.insert($0.latest ?? $0.ref).inserted }
    }
  }
}

/// A linked thing's short name (shared/bots/bot-item-link-names.ts).
public enum BotItemLinkName {
  /// A github.com pull request or issue URL.
  public static func gitHub(_ url: String) -> (isPullRequest: Bool, repo: String, number: Int)? {
    guard let match = url.wholeMatch(of: /(?i:https?:\/\/(?:www\.)?github\.com)\/([\w.-]+\/[\w.-]+)\/(pull|issues)\/(\d+).*/),
      let number = Int(match.3)
    else { return nil }
    return (match.2 == "pull", String(match.1), number)
  }

  public static func host(_ url: String) -> String {
    let host = URL(string: url)?.host()?.lowercased() ?? ""
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }

  /// A Linear issue URL's key.
  public static func linearKey(_ url: String) -> String? {
    let host = host(url)
    guard host == "linear.app" || host.hasSuffix(".linear.app"),
      let match = URL(string: url)?.path().firstMatch(of: /^\/[^\/]+\/issue\/([A-Za-z0-9]+-\d+)/)
    else { return nil }
    return match.1.uppercased()
  }

  public static func file(_ path: String) -> String {
    path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
  }

  static func pullRequest(_ ref: String) -> (repo: String, number: Int)? {
    guard let match = ref.trimmingCharacters(in: .whitespaces).wholeMatch(of: /([\w.-]+\/[\w.-]+)#(\d+)/), let number = Int(match.2)
    else { return nil }
    return (String(match.1), number)
  }

  /// The repo most of an item's GitHub links share, the first on a tie, lower-cased.
  static func homeRepo(_ repos: [String]) -> String? {
    var counts: [String: Int] = [:]
    var order: [String] = []
    for repo in repos.map({ $0.lowercased() }) {
      if counts[repo] == nil { order.append(repo) }
      counts[repo, default: 0] += 1
    }
    return order.reduce(nil as String?) { home, repo in home.map { counts[repo]! > counts[$0]! ? repo : $0 } ?? repo }
  }

  /// Short names for stored links (`kind:ref`); a worker or automation the item no longer names is nil in place.
  public static func names(_ words: [String], links: [BotItem.Link]) -> [String?] {
    var repos: [String: String] = [:]
    var order: [String] = []
    for link in links {
      let key: String, repo: String
      if let pr = BotItemLinkRow.pullRequestRef(link) {
        key = "pr:" + pr.lowercased()
        repo = String(pr.split(separator: "#")[0])
      } else if link.kind == "url", let issue = gitHub(link.ref) {
        key = "issue:\(issue.repo)#\(issue.number)".lowercased()
        repo = issue.repo
      } else {
        continue
      }
      if repos.updateValue(repo, forKey: key) == nil { order.append(key) }
    }
    let home = homeRepo(order.map { repos[$0]! })
    let named = { (repo: String, number: Int) in home != nil && repo.lowercased() != home ? "\(repo)#\(number)" : "#\(number)" }
    return words.map { word in
      let cut = word.firstIndex(of: ":") ?? word.endIndex
      let kind = word[..<cut]
      let ref = String(word[cut...].dropFirst())
      switch kind {
      case "dispatch", "automation":
        return links.first { $0.kind == kind && $0.ref == ref }?.title.flatMap { $0.isEmpty ? nil : $0 }
      case "pr": return pullRequest(ref).map { named($0.repo, $0.number) } ?? ref
      case "url":
        if let link = gitHub(ref) { return named(link.repo, link.number) }
        let host = host(ref)
        return linearKey(ref) ?? (host.isEmpty ? ref : host)
      case "file": return file(ref)
      default: return word
      }
    }
  }
}

/// One row of an item's Links section (shared/bots/bot-item-link-rows.ts, in the phone's order).
public enum BotItemLinkRow: Sendable, Equatable, Identifiable {
  public struct GitHub: Sendable, Equatable {
    public var isPullRequest: Bool
    public var url: String
    public var repo: String
    public var number: Int
    /// nil until the host's cache has read it, as is `state`.
    public var title: String?
    public var state: String?
    public var checks: String?
    /// Its repo isn't the one the item's other GitHub links share.
    public var showsRepo = false

    public var reference: String { showsRepo ? "\(repo)#\(number)" : "#\(number)" }
  }

  case worker(BotItem.Link)
  case github(GitHub)
  case serverPullRequest
  /// `brand` is github, linear or slack.
  case web(url: String, title: String, brand: String?)
  case file(path: String)
  case automation(BotItem.Link)

  public static let previewCount = 5

  public var id: String {
    switch self {
    case .worker(let link): "dispatch:\(link.ref)"
    case .github(let row): (row.isPullRequest ? "pr:" : "issue:") + "\(row.repo)#\(row.number)".lowercased()
    case .serverPullRequest: "server-pr"
    case .web(let url, _, _): "url:\(url)"
    case .file(let path): "file:\(path)"
    case .automation(let link): "automation:\(link.ref)"
    }
  }

  static func pullRequestRef(_ link: BotItem.Link) -> String? {
    switch link.kind {
    case "dispatch", "pr":
      if let pr = link.pullRequest { return refOfURL(pr.url) ?? pr.ref }
      return link.kind == "pr" && !link.serverPullRequest ? link.ref : nil
    case "url": return refOfURL(link.ref)
    default: return nil
    }
  }

  private static func refOfURL(_ url: String) -> String? {
    guard let match = BotItemLinkName.gitHub(url), match.isPullRequest else { return nil }
    return "\(match.repo)#\(match.number)"
  }

  private static func web(_ url: String) -> BotItemLinkRow {
    let host = BotItemLinkName.host(url)
    let brand = ["github.com", "linear.app", "slack.com"].first { host == $0 || host.hasSuffix(".\($0)") }?.split(separator: ".").first
      .map(String.init)
    var title = url.replacingOccurrences(of: #"^https?://"#, with: "", options: [.regularExpression, .caseInsensitive])
    if title.hasSuffix("/") { title.removeLast() }
    return .web(url: url, title: BotItemLinkName.linearKey(url) ?? title, brand: brand)
  }

  /// Running workers, open and draft pull requests, other links, failed workers, then the rest; each newest first.
  public static func rows(_ links: [BotItem.Link]) -> [BotItemLinkRow] {
    var rows: [BotItemLinkRow] = []
    var newest: [String: Int] = [:]
    var at: [String: Int] = [:]
    var chainAt: [String: Int] = [:]
    for (index, link) in links.enumerated() where link.kind == "dispatch" { chainAt[link.latest ?? link.ref] = index }
    var seenPRs: [String: GitHub] = [:]
    var order: [String] = []
    var chains: Set<String> = []
    func push(_ row: BotItemLinkRow, _ index: Int) {
      if newest[row.id] == nil { rows.append(row) }
      newest[row.id] = max(newest[row.id] ?? -1, index)
    }
    func pull(_ ref: String, _ read: BotItem.PullRequest?, _ index: Int) {
      let key = ref.trimmingCharacters(in: .whitespaces).lowercased()
      at[key] = max(at[key] ?? -1, index)
      guard let name = BotItemLinkName.pullRequest(ref) else {
        if read == nil { push(web(ref), index) }
        return
      }
      if seenPRs[key] == nil { order.append(key) }
      if let read {
        if seenPRs[key]?.state == nil {
          seenPRs[key] = GitHub(
            isPullRequest: true, url: read.url, repo: name.repo, number: read.number,
            title: read.title.flatMap { $0.isEmpty ? nil : $0 }, state: read.state, checks: read.checks)
        }
      } else if seenPRs[key] == nil {
        seenPRs[key] = GitHub(
          isPullRequest: true, url: "https://github.com/\(name.repo)/pull/\(name.number)", repo: name.repo, number: name.number)
      }
    }
    for (index, link) in links.enumerated() {
      if link.kind == "dispatch" {
        let chain = link.latest ?? link.ref
        if chains.insert(chain).inserted { push(.worker(link), chainAt[chain] ?? index) }
      }
      if link.serverPullRequest { push(.serverPullRequest, index) }
      if let ref = pullRequestRef(link) {
        pull(ref, link.pullRequest, index)
        continue
      }
      switch link.kind {
      case "url":
        if let issue = BotItemLinkName.gitHub(link.ref) {
          push(
            .github(
              GitHub(
                isPullRequest: false, url: link.ref, repo: issue.repo, number: issue.number, title: link.issueTitle,
                state: link.issueState)), index)
        } else {
          push(web(link.ref), index)
        }
      case "file": push(.file(path: link.ref), index)
      // An ended wait is the item's Activity, not a link.
      case "automation" where link.active: push(.automation(link), index)
      default: break
      }
    }
    for key in order { if let row = seenPRs[key] { push(.github(row), at[key] ?? -1) } }
    let home = BotItemLinkName.homeRepo(rows.compactMap { if case .github(let row) = $0 { row.repo } else { nil } })
    rows = rows.map { row in
      guard case .github(var link) = row else { return row }
      link.showsRepo = link.repo.lowercased() != home
      return .github(link)
    }
    return rows.enumerated().sorted { a, b in
      let left = (a.element.importance, -(newest[a.element.id] ?? -1), a.offset)
      let right = (b.element.importance, -(newest[b.element.id] ?? -1), b.offset)
      return left < right
    }.map(\.element)
  }

  private var importance: Int {
    switch self {
    case .worker(let link):
      switch link.workerState {
      case .running: 0
      case .failed: 3
      default: 4
      }
    case .github(let row) where row.isPullRequest && (row.state == "open" || row.state == "draft"): 1
    default: 2
    }
  }
}
