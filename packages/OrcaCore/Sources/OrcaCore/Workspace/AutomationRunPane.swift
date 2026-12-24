import Foundation

/// Whether a run's own agent pane can still open (automation-run-agent.ts).
public enum AutomationRunPane: Sendable, Equatable {
  case available, gone, unverifiable
}

extension AutomationRun {
  /// What one `terminal.list` answer says of the run's pane; `retry` asks again for that many rows.
  static func pane(
    _ reply: JSONValue, tabId: String, leafId: String, workspaceId: String, ptyId: String?, limit: Int?
  ) -> (pane: AutomationRunPane, retry: Int?) {
    guard let terminals = reply["terminals"]?.arrayValue else { return (.unverifiable, nil) }
    let terminal = terminals.first {
      $0["worktreeId"]?.stringValue == workspaceId && $0["tabId"]?.stringValue == tabId && $0["leafId"]?.stringValue == leafId
        && (ptyId == nil || $0["ptyId"]?.stringValue == ptyId)
    }
    if let terminal {
      let verdict = terminal["verdict"]?.stringValue
      if terminal["orphaned"]?.boolValue != true, terminal["ptyId"]?.stringValue?.isEmpty == false,
        verdict == "live" || (verdict == nil && terminal["connected"]?.boolValue == true)
      {
        return (.available, nil)
      }
      if verdict == "unverifiable" { return (.unverifiable, nil) }
    }
    // Only a list that covers every host it could, in full, proves the pane is gone.
    func known(_ host: String) -> Bool { host == "local" || host.hasPrefix("ssh:") || host.hasPrefix("runtime:") }
    guard let covered = reply["hostScope"]?["hostIds"]?.arrayValue, covered.contains(where: { $0.stringValue.map(known) == true }),
      let omitted = reply["hostScope"]?["omittedHostIds"]?.arrayValue,
      omitted.allSatisfy({ $0.stringValue?.hasPrefix("runtime:") == true }),
      let count = reply["totalCount"]?.intValue, count >= terminals.count, let truncated = reply["truncated"]?.boolValue
    else { return (.unverifiable, nil) }
    if let limit, count > limit { return (.unverifiable, nil) }
    if !truncated, count == terminals.count { return (.gone, nil) }
    return (.unverifiable, limit == nil && truncated && count > terminals.count ? count : nil)
  }
}

extension HostAPI {
  public func automationRunPane(_ run: AutomationRun) async -> AutomationRunPane {
    let parts = (run.terminalPaneKey ?? "").split(separator: ":", omittingEmptySubsequences: false).map(String.init)
    guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }), let workspaceId = run.workspaceId else { return .gone }
    var limit: Int?
    while true {
      var params: [String: JSONValue] = [
        "worktree": .string("id:\(workspaceId)"), "includeVisualLayouts": false, "includePreview": false,
      ]
      if let limit { params["limit"] = .number(Double(limit)) }
      guard let reply = try? await connection.request("terminal.list", .object(params)) else { return .unverifiable }
      let read = AutomationRun.pane(
        reply, tabId: parts[0], leafId: parts[1], workspaceId: workspaceId, ptyId: run.terminalPtyId, limit: limit)
      guard let retry = read.retry else { return read.pane }
      limit = retry
    }
  }
}
