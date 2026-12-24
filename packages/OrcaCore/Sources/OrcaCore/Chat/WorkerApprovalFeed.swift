import Foundation

/// The permission requests of one chat's workers, as its stream sends them: a whole list each time.
struct WorkerApprovalFeed {
  static let method = "orchestration.workerApprovalsSubscribe"

  private(set) var open: [WorkerApproval] = []
  private(set) var closed: [WorkerReceipt] = []
  private var next: (open: [WorkerApproval], closed: [WorkerReceipt])?

  /// True when the list may have changed. Nil says the stream broke off, and with it what is open.
  mutating func take(_ frame: JSONValue?) -> Bool {
    switch frame?["type"]?.stringValue {
    case "begin": next = ([], [])
    case "approval":
      if let entry = frame?["entry"].flatMap(WorkerApproval.init) { next?.open.append(entry) }
      if let entry = frame?["entry"].flatMap(WorkerReceipt.init) { next?.closed.append(entry) }
    case "complete":
      if let next { (open, closed) = next }
      next = nil
      return true
    case nil:
      next = nil
      open = []
      return true
    default: break
    }
    return false
  }
}

extension HostAPI {
  /// Keeps an orchestration stream open; `take` gets nil when what it sent is no longer kept current.
  func follow(
    _ method: String, _ params: JSONValue, isolation: isolated (any Actor)? = #isolation, take: (JSONValue?) -> Void
  ) async {
    while !Task.isCancelled {
      let subscription = await connection.subscribe(
        method, params,
        release: .requestKeyed(method: "orchestration.workerApprovalsUnsubscribe") { ["subscriptionId": .string($0)] })
      do {
        for try await frame in subscription.events where frame["type"] != "end" { take(frame) }
      } catch let error as RPCError where ["method_not_found", "forbidden", "unsupported_method"].contains(error.code) {
        return
      } catch {}
      guard !Task.isCancelled else { return }
      take(nil)
      guard (try? await Task.sleep(for: .seconds(5))) != nil else { return }
    }
  }

  /// What the workers of this chat ask permission for, without opening the chat; `take` gets each new list.
  public func followWorkerApprovals(
    sessionId: String, isolation: isolated (any Actor)? = #isolation, take: ([WorkerApproval]) -> Void
  ) async {
    var feed = WorkerApprovalFeed()
    await follow(WorkerApprovalFeed.method, ["party": .string("orca_session_id:" + sessionId)]) { frame in
      if feed.take(frame) { take(feed.open.filter { !$0.hasLapsed(at: .now) }) }
    }
  }

  /// Nil once the host took it.
  public func answer(_ approval: WorkerApproval, _ decision: WorkerApproval.Decision) async -> String? {
    var fields: [String: JSONValue] = [
      "dispatch": .string(approval.dispatchId), "prompt": .string(approval.id), "decision": .string(decision.rawValue),
    ]
    // The worker is told this word for word.
    if decision == .deny { fields["reason"] = "Denied by the owner." }
    do {
      _ = try await connection.request(
        "orchestration.approvalAnswer", .object(fields), timeout: .seconds(15), envelope: ["orchestrationContractVersion": 1])
      return nil
    } catch {
      return HostSession.describe(error)
    }
  }

  /// Paired servers' agents waiting to message a bot here; nil when it couldn't be read.
  public func pairedServerAsks() async -> [PairedServerAsk]? {
    guard let reply = try? await connection.request("pairedServerAsks.list", [:]) else { return nil }
    return (reply["cards"]?.arrayValue ?? []).compactMap(PairedServerAsk.init)
  }
}
