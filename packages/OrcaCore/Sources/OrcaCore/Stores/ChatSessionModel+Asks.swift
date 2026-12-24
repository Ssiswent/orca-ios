import Foundation

/// What other agents want of the person in this chat: its workers' permission requests, and agents on paired servers.
extension ChatSessionModel {
  private var party: JSONValue { .string("orca_session_id:" + sessionId) }

  func watchAsks() {
    guard asksTasks.isEmpty else { return }
    if capabilities.contains(HostCapability.workerApprovals) {
      asksTasks.append(Task { [weak self] in await self?.followApprovals() })
    }
    asksTasks.append(Task { [weak self] in await self?.followDock() })
    if isBotChat, let host { watchSlackMirror(host) }
    if capabilities.contains(HostCapability.agentAsks), isBotChat, let host {
      asksTasks.append(
        Task { [weak self] in
          await self?.readPairedAsks()
          for await event in host.hostEvents() {
            let kinds = event["kinds"]?.arrayValue
            guard event["type"] == "ready" || (event["type"] == "botsChanged" && (kinds == nil || kinds?.contains("chats") == true)) else {
              continue
            }
            await self?.readPairedAsks()
          }
        })
    }
  }

  func stopWatchingAsks() {
    asksTasks.forEach { $0.cancel() }
    asksTasks = []
    workerApprovals = []
    pairedAsks = []
    dockWorkers = []
  }

  private func followApprovals() async {
    var feed = WorkerApprovalFeed()
    await api.follow(WorkerApprovalFeed.method, ["party": party]) { frame in
      guard feed.take(frame) else { return }
      if feed.open != self.workerApprovals { self.workerApprovals = feed.open }
      if feed.closed != self.workerReceipts { self.workerReceipts = feed.closed }
      self.dropLapsed()
    }
  }

  /// A request whose agent has decided by itself leaves, even before its closing report.
  private func dropLapsed() {
    lapseTask?.cancel()
    let now = Date()
    if workerApprovals.contains(where: { $0.hasLapsed(at: now) }) { workerApprovals.removeAll { $0.hasLapsed(at: now) } }
    guard let next = workerApprovals.compactMap(\.expiresAt).min() else { return }
    lapseTask = Task { [weak self] in
      let wait = next.addingTimeInterval(WorkerApproval.grace).timeIntervalSinceNow
      guard (try? await Task.sleep(for: .seconds(max(1, wait)))) != nil else { return }
      self?.dropLapsed()
    }
  }

  private func followDock() async {
    // A computer that hasn't looked at this chat since it started counts its workers first.
    _ = try? await api.connection.request(
      "orchestration.workerDockRead", ["party": party, "seed": true, "includeRows": false, "currentOnly": true], timeout: .seconds(8))
    var revision = -1.0
    await api.follow("orchestration.workerDockSubscribe", ["party": party, "includeRows": true, "currentOnly": true]) { frame in
      guard let frame else {
        revision = -1
        if !self.dockWorkers.isEmpty { self.dockWorkers = [] }
        return
      }
      guard let next = frame["revision"]?.doubleValue, next >= revision else { return }
      revision = next
      let workers = DockWorker.list(frame)
      if workers != self.dockWorkers { self.dockWorkers = workers }
    }
  }

  /// Nil once the host took it. One answered elsewhere leaves by itself.
  public func answer(_ approval: WorkerApproval, _ decision: WorkerApproval.Decision) async -> String? {
    if let failure = await api.answer(approval, decision) { return failure }
    workerApprovals.removeAll { $0.id == approval.id }
    return nil
  }

  // MARK: Paired servers

  private func readPairedAsks() async {
    // A failed read keeps what it showed.
    guard let cards = await api.pairedServerAsks()?.filter({ $0.chatSessionId == sessionId }) else { return }
    if cards != pairedAsks { pairedAsks = cards }
  }

  /// `once`, and `allow` or `not_now` for a whole server, `always` or `deny` for one message.
  public func answer(_ ask: PairedServerAsk, _ decision: String) async -> String? {
    do {
      _ = try await api.connection.request(
        "pairedServerAsks.decide", ["messageId": .string(ask.id), "decision": .string(decision)])
      pairedAsks.removeAll { $0.id == ask.id }
      return nil
    } catch {
      return HostSession.describe(error)
    }
  }
}
