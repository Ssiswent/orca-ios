import OrcaCore
import UIKit

/// The workspace's pull request for the Source Control hub and the screens pushed from its PR tab
/// (use-mobile-pr-sidebar-controller.ts, use-mobile-pr-actions.ts): the PR the branch resolves to, its details
/// and checks, whether the branch can open one, and every write, each followed by a reread.
@MainActor
final class PullRequestController {
  enum State: Equatable {
    case idle, loading
    /// No PR for the branch; `orphanLinkedPR` names a linked one that no longer resolves.
    case none(orphanLinkedPR: Int?)
    case ready(PullRequestInfo)
    case error(String)
    /// The host's account can't read this PR; reading again won't change that.
    case blocked(String)
  }

  /// What is known about one check's run.
  enum CheckDetail {
    case loading
    case loaded(PullRequestCheckRunDetails?)
    case failed(String)
  }

  /// One thing being written, so its button can spin.
  enum Busy: Hashable {
    case merge, autoMerge, state, draft, title, body, rerun, link, unlink, comment, agent
    case editComment(Int), deleteComment(Int)
    case reviewer(String)
    case reply(String)
    case resolve(String)
  }

  let session: HostSession
  let worktreeId: String
  private(set) var state = State.idle
  /// Nil until read; a failed read keeps the last one and sets `detailsFailed`.
  private(set) var details: PullRequestDetails?
  private(set) var detailsFailed = false
  private(set) var checks: [PullRequestCheck] = []
  private(set) var checksError: String?
  private(set) var eligibility: HostedReviewEligibility?
  /// The last write's failure, shown until the next one.
  private(set) var error: String?
  /// What each action's last launch said: started, or why it didn't.
  private var agentNotices: [SourceControlAgentAction: (text: String, failed: Bool)] = [:]
  /// Opens the agent a launch started; set by the page whose navigation it belongs in.
  var onOpenAgent: ((AgentPlace) -> Void)?
  private(set) var busy = Set<Busy>()
  /// The PR or MR number the workspace itself links.
  private(set) var linkedPR: Int?
  /// A PR is still on show, but the last read of it failed.
  private(set) var refreshFailed = false
  private(set) var checkDetails: [String: CheckDetail] = [:]
  /// Where the repo's reviews live: `github`, `gitlab`, or another service this app can only open them on.
  private(set) var provider: String?
  private var botAuthors: Set<String> = []
  private var branch: String?
  private var headSha: String?
  private var lastStatus: GitStatus?
  private var loadTask: Task<Void, Never>?
  private var retryTask: Task<Void, Never>?
  private var eligibilityTask: Task<Void, Never>?
  private var liveTask: Task<Void, Never>?
  /// The pages on screen that show the PR; it is read again on a timer while there are any.
  private var livePages = Set<ObjectIdentifier>()
  private var polling = ReviewPolling()
  private var settingsRead = false
  private var observers: [UUID: () -> Void] = [:]

  init(session: HostSession, worktreeId: String) {
    self.session = session
    self.worktreeId = worktreeId
  }

  private var api: HostAPI { session.api }
  var pr: PullRequestInfo? { if case .ready(let pr) = state { pr } else { nil } }
  var isGitLab: Bool { pr?.isGitLab ?? (provider == "gitlab") }

  /// Calls `change` after every state change until the returned token is dropped.
  func observe(_ change: @escaping () -> Void) -> PRObservation {
    let id = UUID()
    observers[id] = change
    return PRObservation { [weak self] in self?.observers[id] = nil }
  }

  private func changed() {
    for observer in observers.values { observer() }
  }

  // MARK: Reading

  /// Reads the branch's PR, then its details and checks. `refresh` asks the host past its caches, as Refresh does.
  func load(branch: String?, headSha: String?, gitStatus: GitStatus?, refresh: Bool = false) {
    load(branch: branch, headSha: headSha, gitStatus: gitStatus, intent: refresh ? .refresh : .open)
  }

  private func load(branch: String?, headSha: String?, gitStatus: GitStatus?, intent: ReviewReadIntent) {
    let moved = branch != self.branch
    self.branch = branch
    self.headSha = headSha
    retryTask?.cancel()
    liveTask?.cancel()
    if moved { polling = ReviewPolling() }
    guard let branch else {
      state = .none(orphanLinkedPR: nil)
      eligibility = nil
      changed()
      return
    }
    if moved || state == .idle {
      state = .loading
      details = nil
      checks = []
      changed()
    }
    loadTask?.cancel()
    eligibilityTask?.cancel()
    let api = api
    let worktreeId = worktreeId
    // A reread keeps the last status the hub gave, for the Create eligibility.
    let gitStatus = gitStatus ?? lastStatus
    lastStatus = gitStatus
    let hasUncommitted = !(gitStatus?.entries.isEmpty ?? true)
    let upstream = gitStatus?.upstream
    let known = provider
    loadTask = Task { [weak self] in
      let link = try? await api.worktreeReviewLink(worktreeId: worktreeId)
      var provider = known
      if provider == nil { provider = await api.reviewProvider(worktreeId: worktreeId) }
      let linked = provider == "gitlab" ? link?.linkedMR : link?.linkedPR
      do {
        let lookup: PullRequestLookup =
          switch provider {
          case "gitlab":
            try await api.mergeRequestForBranch(
              worktreeId: worktreeId, branch: branch, linkedMR: linked, headSha: headSha, intent: intent)
          case "github", "unsupported", nil:
            try await api.pullRequestForBranch(
              worktreeId: worktreeId, branch: branch, linkedPR: linked, headSha: headSha, intent: intent)
          default: .none(retryAfter: nil)
          }
        guard !Task.isCancelled, let self else { return }
        self.provider = provider
        linkedPR = linked
        refreshFailed = false
        switch lookup {
        case .found(let pr, let retry):
          let previous = self.pr?.number
          state = .ready(pr)
          if previous != pr.number {
            details = nil
            checks = []
            checkDetails = [:]
          }
          changed()
          await readDetails(pr, intent: intent)
          if !Task.isCancelled {
            scheduleLiveRead()
            // Ten seconds at least, so a host that keeps asking isn't hurried.
            retryLater(retry.map { max(10, $0) }, intent: .background)
          }
        case .none(let retry):
          state = .none(orphanLinkedPR: linked)
          details = nil
          checks = []
          changed()
          retryLater(retry)
        case .revalidating(let retry):
          if state == .loading || state == .idle { state = .loading }
          retryLater(retry)
        case .upstreamError(let message):
          if pr == nil { state = Self.failure(message) } else { refreshFailed = true }
          polling.fail()
          changed()
          scheduleLiveRead()
        }
      } catch {
        guard !Task.isCancelled, let self else { return }
        // A failed refresh keeps the accepted PR.
        if pr == nil { state = Self.failure(words(error)) } else { refreshFailed = true }
        polling.fail()
        changed()
        scheduleLiveRead()
      }
      guard !Task.isCancelled, let self else { return }
      eligibility = try? await api.hostedReviewEligibility(
        worktreeId: worktreeId, branch: branch, hasUncommittedChanges: hasUncommitted, upstream: upstream,
        linkedPR: link?.linkedPR)
      changed()
    }
  }

  /// Asks again whether the branch can open a review, for a change that leaves its PR as it was.
  func rereadEligibility(_ status: GitStatus) {
    lastStatus = status
    guard let branch, eligibility != nil else { return }
    let api = api
    let worktreeId = worktreeId
    eligibilityTask?.cancel()
    eligibilityTask = Task { [weak self] in
      let link = try? await api.worktreeReviewLink(worktreeId: worktreeId)
      let read = try? await api.hostedReviewEligibility(
        worktreeId: worktreeId, branch: branch, hasUncommittedChanges: !status.entries.isEmpty, upstream: status.upstream,
        linkedPR: link?.linkedPR)
      guard !Task.isCancelled, let self, self.branch == branch, let read else { return }
      eligibility = read
      changed()
    }
  }

  /// Words that mean the account is the problem (mobile-pr-sidebar-state.ts classifyPrSidebarFailure).
  private static func failure(_ message: String) -> State {
    let blocked =
      #"\b(not connected|no github|no gitlab|unauthenticated|not authenticated|gh auth|glab auth|auth login|permission|forbidden|insufficient|401|403|404)\b"#
    if message.range(of: blocked, options: [.regularExpression, .caseInsensitive]) != nil { return .blocked(message) }
    return .error(
      message.isEmpty
        ? String(localized: "session.prSidebarState.loadFailed", defaultValue: "Unable to load pull request") : message)
  }

  private func retryLater(_ seconds: Double?, intent: ReviewReadIntent = .open) {
    guard let seconds, let branch else { return }
    let headSha = headSha
    retryTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(max(1, seconds)))
      guard !Task.isCancelled else { return }
      self?.load(branch: branch, headSha: headSha, gitStatus: nil, intent: intent)
    }
  }

  /// Whether the PR is being read on a timer, so the page can say Live.
  var isLive: Bool { !livePages.isEmpty && session.connectionState == .connected && pr.flatMap(polling.delay(for:)) != nil }

  /// `page` shows the PR, or stopped showing it.
  func setLive(_ live: Bool, for page: UIViewController) {
    let id = ObjectIdentifier(page)
    let was = !livePages.isEmpty
    if live { livePages.insert(id) } else { livePages.remove(id) }
    guard was == livePages.isEmpty else { return }
    livePages.isEmpty ? liveTask?.cancel() : scheduleLiveRead()
  }

  private func scheduleLiveRead() {
    liveTask?.cancel()
    guard !livePages.isEmpty, let delay = pr.flatMap(polling.delay(for:)) else { return }
    liveTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled, let self else { return }
      guard session.connectionState == .connected, busy.isEmpty else { return scheduleLiveRead() }
      load(branch: branch, headSha: headSha, gitStatus: nil, intent: .background)
    }
  }

  private func readDetails(_ pr: PullRequestInfo, intent: ReviewReadIntent) async {
    let api = api
    let worktreeId = worktreeId
    let head = pr.headSha ?? headSha
    if !settingsRead, let settings = await api.sourceControlSettings() {
      settingsRead = true
      botAuthors = settings.botAuthors
      polling.cadence = settings.prAutoRefresh
    }
    if pr.isGitLab {
      let read = await Self.capture { try await api.mergeRequestDetails(worktreeId: worktreeId, pr: pr, intent: intent) }
      guard !Task.isCancelled, self.pr?.number == pr.number else { return }
      switch read {
      case .success(let (value, jobs)):
        details = value ?? details
        detailsFailed = value == nil
        checks = jobs
        checksError = nil
        polling.accept(jobs)
      case .failure(let error):
        detailsFailed = true
        polling.fail()
        checksError = words(error)
      }
      changed()
      return
    }
    async let detailsRead = Self.capture {
      try await api.pullRequestDetails(worktreeId: worktreeId, pr: pr)
    }
    async let checksRead = Self.capture {
      try await api.pullRequestChecks(
        worktreeId: worktreeId, number: pr.number, headSha: head, prRepo: pr.prRepo, intent: intent)
    }
    let (detailsResult, checksResult) = await (detailsRead, checksRead)
    guard !Task.isCancelled, self.pr?.number == pr.number else { return }
    switch detailsResult {
    case .success(var value?):
      for index in value.comments.indices where botAuthors.contains(value.comments[index].author.lowercased()) {
        value.comments[index].isBot = true
      }
      details = value
      detailsFailed = false
    default:
      detailsFailed = true
    }
    switch checksResult {
    case .success(let value):
      checks = value
      checksError = nil
      polling.accept(value)
    case .failure(let error):
      checksError = words(error)
      polling.fail()
    }
    changed()
  }

  /// Rereads the shown PR after a write or a pull to refresh.
  func reread() {
    load(branch: branch, headSha: headSha, gitStatus: nil, refresh: true)
  }

  /// Reads what a check reported; a failed read, or one still without a log, is read again the next time.
  func loadCheckDetails(_ check: PullRequestCheck) {
    guard let pr else { return }
    switch checkDetails[check.key] {
    case .loading: return
    case .loaded(let details?) where details.jobs.allSatisfy({ $0.logTail != nil }): return
    default: break
    }
    if case .loaded = checkDetails[check.key] {} else { checkDetails[check.key] = .loading }
    let api = api
    let worktreeId = worktreeId
    Task { [weak self] in
      let result = await Self.capture { try await api.pullRequestCheckDetails(worktreeId: worktreeId, check: check, pr: pr) }
      guard let self, self.pr?.number == pr.number else { return }
      switch result {
      case .success(let details): checkDetails[check.key] = .loaded(details)
      case .failure(let error): checkDetails[check.key] = .failed(words(error))
      }
      changed()
    }
  }

  /// An older computer keeps some reads and writes from phones: that is said, not its refusal.
  private func words(_ error: Error) -> String {
    if let refusal = error as? RPCError, refusal.code == "method_not_found" || refusal.message.contains("not available to mobile clients") {
      return ChatCardFailure.updateNeeded(session)
    }
    return Self.message(error)
  }

  static func message(_ error: Error) -> String {
    switch error {
    case let failure as TextGenerationFailure: return TextGenerationFailureCopy.text(failure)
    case GitLabActionFailure.reviewerIdMissing:
      return String(
        localized: "pullRequest.gitlabActions.reviewerIdMissing", defaultValue: "Unable to resolve GitLab reviewer user ID.")
    case GitLabActionFailure.noRetryableJobs:
      return String(
        localized: "pullRequest.gitlabActions.noRetryableJobs", defaultValue: "No retryable failed GitLab jobs found.")
    default: break
    }
    return (error as? RPCError)?.message ?? error.localizedDescription
  }

  // MARK: Writing

  /// Runs one PR write as `key`, then rereads; a failure lands in `error`. `edit` shows at once, and is put back when
  /// the host refuses. A write whose answer was lost is never sent blindly again: the PR is read to see if it landed.
  @discardableResult
  func run(
    _ key: Busy, _ edit: PullRequestEdit? = nil, _ body: @escaping (HostAPI, String, PullRequestInfo?) async throws -> Void
  ) async -> Bool {
    guard !busy.contains(key) else { return false }
    busy.insert(key)
    error = nil
    let pr = pr
    let details = details
    if let edit { change { edit.apply(&$0, &$1) } }
    changed()
    var failure: String?
    do {
      try await send(edit, pr, body)
    } catch ConnectionError.interrupted, ConnectionError.timedOut {
      failure = await settle(edit, pr, details)
    } catch {
      if let edit, let pr, self.pr?.number == pr.number { change { edit.revert(&$0, &$1, to: pr, details) } }
      failure =
        error as? ConnectionError == .notSent
        ? String(localized: "session.usePrTitleAction.disconnected", defaultValue: "Not connected to desktop.") : words(error)
    }
    UINotificationFeedbackGenerator().notificationOccurred(failure == nil ? .success : .error)
    busy.remove(key)
    // Another PR on show by now has nothing to do with this one's trouble.
    if self.pr?.number == pr?.number { error = failure }
    changed()
    reread()
    return failure == nil
  }

  private func send(
    _ edit: PullRequestEdit?, _ pr: PullRequestInfo?, _ body: (HostAPI, String, PullRequestInfo?) async throws -> Void
  ) async throws {
    do {
      try await body(api, worktreeId, pr)
    } catch ConnectionError.interrupted, ConnectionError.timedOut where edit?.repeats == true {
      guard await reconnected() else { throw ConnectionError.interrupted }
      try await body(api, worktreeId, pr)
    }
  }

  /// What to say of a write whose answer was lost; nil when the PR shows it.
  private func settle(_ edit: PullRequestEdit?, _ pr: PullRequestInfo?, _ details: PullRequestDetails?) async -> String? {
    let unconfirmed = String(
      localized: "session.failure.unconfirmed", defaultValue: "Couldn't confirm whether this was sent. It hasn't been resent.")
    guard let edit, let pr, await reconnected() else { return unconfirmed }
    refreshFailed = false
    detailsFailed = false
    reread()
    await loadTask?.value
    guard let read = self.pr, read.number == pr.number, !refreshFailed else { return unconfirmed }
    switch edit.landed(read, detailsFailed ? nil : self.details) {
    case true?: return nil
    case false?:
      switch edit {
      case .comment, .deleteComment, .resolve:
        return String(localized: "session.usePrCommentActions.actionFailed", defaultValue: "Comment action failed")
      default: return unconfirmed
      }
    case nil: return unconfirmed
    }
  }

  /// Waits a little for the computer to come back.
  private func reconnected() async -> Bool {
    for _ in 0..<40 {
      if session.connectionState == .connected { return true }
      try? await Task.sleep(for: .milliseconds(500))
    }
    return session.connectionState == .connected
  }

  private func change(_ edit: (inout PullRequestInfo, inout PullRequestDetails?) -> Void) {
    guard case .ready(var pr) = state else { return }
    edit(&pr, &details)
    state = .ready(pr)
  }

  func isBusy(_ key: Busy) -> Bool { busy.contains(key) }

  /// Merges with `method`; `reviewed` is the PR as the user saw it, so a push read since then isn't merged unseen.
  func merge(method: String, reviewed: PullRequestInfo? = nil) async -> Bool {
    await run(.merge) { api, id, pr in
      guard let pr = reviewed ?? pr else { return }
      try await api.mergePullRequest(worktreeId: id, pr: pr, method: method)
    }
  }

  func setAutoMerge(_ enabled: Bool) {
    Task { await run(.autoMerge, .autoMerge(enabled)) { api, id, pr in if let pr { try await api.setPullRequestAutoMerge(worktreeId: id, pr: pr, enabled: enabled) } } }
  }

  func setOpen(_ open: Bool) {
    Task { await run(.state, .open(open)) { api, id, pr in if let pr { try await api.setPullRequestState(worktreeId: id, pr: pr, open: open) } } }
  }

  func setDraft(_ draft: Bool) {
    Task { await run(.draft, .draft(draft)) { api, id, pr in if let pr { try await api.setPullRequestDraft(worktreeId: id, pr: pr, draft: draft) } } }
  }

  func updateTitle(_ title: String) async -> Bool {
    await run(.title, .title(title)) { api, id, pr in if let pr { try await api.updatePullRequestTitle(worktreeId: id, pr: pr, title: title) } }
  }

  func updateBody(_ body: String) async -> Bool {
    await run(.body, .body(body)) { api, id, pr in if let pr { try await api.updatePullRequestBody(worktreeId: id, pr: pr, body: body) } }
  }

  func setReviewer(_ login: String, requested: Bool) {
    Task {
      await run(.reviewer(login.lowercased()), .reviewer(login, requested: requested)) { api, id, pr in
        if let pr { try await api.setPullRequestReviewer(worktreeId: id, pr: pr, login: login, requested: requested) }
      }
    }
  }

  func rerunFailedChecks() {
    let checks = checks
    Task { await run(.rerun) { api, id, pr in if let pr { try await api.rerunFailedChecks(worktreeId: id, pr: pr, checks: checks) } } }
  }

  func addComment(_ body: String) async -> Bool {
    await run(.comment) { api, id, pr in if let pr { try await api.addPullRequestComment(worktreeId: id, pr: pr, body: body) } }
  }

  func editComment(_ id: Int, body: String) async -> Bool {
    await run(.editComment(id), .comment(id, body: body)) { api, _, pr in if let pr { try await api.editPullRequestComment(pr: pr, commentId: id, body: body) } }
  }

  func deleteComment(_ id: Int) async -> Bool {
    await run(.deleteComment(id), .deleteComment(id)) { api, _, pr in if let pr { try await api.deletePullRequestComment(pr: pr, commentId: id) } }
  }

  func reply(to comment: PullRequestComment, body: String) async -> Bool {
    await run(.reply(comment.threadId ?? "\(comment.id)")) { api, id, pr in
      if let pr { try await api.replyToReviewThread(worktreeId: id, pr: pr, to: comment, body: body) }
    }
  }

  func resolveThread(_ threadId: String, resolve: Bool) {
    Task {
      await run(.resolve(threadId), .resolve(thread: threadId, resolve)) { api, id, pr in
        if let pr { try await api.resolveReviewThread(worktreeId: id, pr: pr, threadId: threadId, resolve: resolve) }
      }
    }
  }

  func link(_ number: Int) async -> Bool {
    let provider = isGitLab ? "gitlab" : "github"
    return await run(.link) { api, id, _ in try await api.setLinkedPullRequest(worktreeId: id, number: number, provider: provider) }
  }

  /// Unlinks the PR and suppresses it, so branch discovery doesn't bring it straight back.
  func unlink() {
    guard let number = pr?.number else { return }
    let provider = isGitLab ? "gitlab" : "github"
    Task {
      await run(.unlink) { api, id, _ in
        try await api.setLinkedPullRequest(worktreeId: id, number: nil, provider: provider, suppressing: number)
      }
    }
  }

  // MARK: Agents

  /// The agent an action starts and its saved recipe; without an action, the host's default or the first found.
  func pickAgent(for action: SourceControlAgentAction?) async throws -> (agent: String, recipe: SourceControlRecipe?) {
    do {
      return try await api.sourceControlAgent(
        for: action, worktreeId: worktreeId, repoId: session.worktree(id: worktreeId)?.repoId ?? "")
    } catch let failure as SourceControlAgentFailure {
      let reason =
        switch failure {
        case .unreadable:
          String(localized: "session.prAiTriageLaunch.loadFailed", defaultValue: "Could not load the available agents.")
        case .savedAgentMissing:
          String(
            localized: "session.sourceControlLaunchAgent.savedAgentUnavailable",
            defaultValue: "The saved agent for this action is not available on this workspace host.")
        case .noAgent:
          String(
            localized: "session.sourceControlLaunchAgent.noEnabledAgent",
            defaultValue: "No enabled AI agent was detected on this workspace host.")
        }
      throw PullRequestReplyError.refused(reason)
    }
  }

  /// Each action's agent, for "Fix with …" and "Resolve with …"; nil until read, and then the generic AI.
  private var agentLabels: [SourceControlAgentAction: String] = [:]
  private var agentLabelsRead: Set<SourceControlAgentAction> = []

  func agentLabel(_ action: SourceControlAgentAction) -> String? { agentLabels[action] }
  func agentNotice(_ action: SourceControlAgentAction) -> (text: String, failed: Bool)? { agentNotices[action] }

  func loadAgentLabel(_ action: SourceControlAgentAction) {
    guard agentLabelsRead.insert(action).inserted else { return }
    Task { [weak self] in
      guard let self, let agent = try? await pickAgent(for: action).agent else { return }
      agentLabels[action] = NewWorkspaceViewController.agentNames[agent] ?? agent
      changed()
    }
  }

  /// Hands `prompt` to the action's agent in this workspace; the host starts it and submits the prompt.
  func launchAgent(_ action: SourceControlAgentAction, prompt: @escaping () async -> String) {
    guard !busy.contains(.agent) else { return }
    let capabilities = session.status?.capabilities ?? []
    guard capabilities.contains(HostCapability.agentLaunch) else {
      agentNotices[action] = (
        String(
          localized: "session.prAiTriageLaunch.updateRequired",
          defaultValue: "Update Orca on this host to start an agent from your phone."), true
      )
      changed()
      return
    }
    busy.insert(.agent)
    agentNotices[action] = nil
    changed()
    let api = api
    let worktreeId = worktreeId
    Task { [weak self] in
      guard let self else { return }
      do {
        let (agent, recipe) = try await pickAgent(for: action)
        let base = await prompt()
        let text = recipe?.prompt(base) ?? base
        guard !text.isEmpty else {
          throw PullRequestReplyError.refused(
            String(
              localized: "session.prAiTriageLaunch.emptyPrompt",
              defaultValue: "This action's saved prompt is empty. Update Source Control AI settings on your computer."))
        }
        let result = try await api.launchAgent(
          agent, worktree: "id:\(worktreeId)", prompt: text,
          choices: recipe?.launch(of: agent, capabilities: Set(capabilities)), source: action.launchSource)
        guard result.promptDelivered else {
          Toast.shared.show(
            String(localized: "session.prAiTriageLaunch.promptNotSent", defaultValue: "The agent started, but the prompt wasn't sent."),
            seconds: 10,
            action: (
              String(localized: "components.agentLaunchNotice.copyPrompt", defaultValue: "Copy prompt"),
              { UIPasteboard.general.string = text }
            ))
          throw PullRequestReplyError.refused(
            String(localized: "session.prAiTriageLaunch.promptNotSent", defaultValue: "The agent started, but the prompt wasn't sent."))
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        let label = session.worktree(id: worktreeId)?.displayName
        let started =
          label.map {
            String(format: String(localized: "session.prAiTriageLaunch.agentStartedIn", defaultValue: "Agent started in %1$@"), $0)
          } ?? String(localized: "session.prAiTriageLaunch.agentStarted", defaultValue: "Agent started")
        agentNotices[action] = ([started, result.notice].compactMap(\.self).joined(separator: "\n"), false)
        if let onOpenAgent {
          let place = AgentPlace(worktreeId: result.worktreeId, sessionId: result.sessionId, paneKey: result.paneKey)
          Toast.shared.show(
            started,
            action: (
              String(localized: "automations.mobile.openAgent", defaultValue: "Open agent"), { onOpenAgent(place) }
            ))
        }
      } catch {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        agentNotices[action] = ((error as? AgentLaunchFailure).map(AgentHistoryActions.message) ?? words(error), true)
      }
      busy.remove(.agent)
      changed()
    }
  }

  /// The prompt for the PR's failing checks, with each one's log tail where the host can read it.
  func fixChecksPrompt(_ target: [PullRequestCheck]? = nil) -> () async -> String {
    let api = api
    let worktreeId = worktreeId
    let pr = pr
    let checks = target ?? checks
    return {
      guard let pr else { return "" }
      var tails: [String: String] = [:]
      for check in checks.filter(\.isBroken).prefix(5) {
        if let tail = await api.pullRequestCheckLogTail(worktreeId: worktreeId, check: check, pr: pr) {
          tails[check.name] = tail
        }
      }
      return SourceControlPrompts.fixChecks(number: pr.number, title: pr.title, url: pr.url, checks: checks, logTails: tails)
    }
  }

  func resolveCommentsPrompt(_ group: PullRequestCommentGroup) -> () async -> String {
    let pr = pr
    let path = session.worktree(id: worktreeId)?.path
    return { pr.map { SourceControlPrompts.resolveComments(pr: $0, group: group, worktreePath: path) } ?? "" }
  }
}

/// Ends an observation when released.
final class PRObservation {
  private let cancel: () -> Void
  init(_ cancel: @escaping () -> Void) { self.cancel = cancel }
  deinit { cancel() }
}

extension PullRequestController {
  nonisolated static func capture<T: Sendable>(_ body: @Sendable () async throws -> T) async -> Result<T, Error> {
    do { return .success(try await body()) } catch { return .failure(error) }
  }
}
