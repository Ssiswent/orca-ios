import Testing

@testable import OrcaCore

@Suite struct BackgroundTaskTests {
  private func child(_ id: String, _ kind: String = "agent", state: String = "working", _ more: [String: JSONValue] = [:]) -> JSONValue {
    var fields: [String: JSONValue] = [
      "id": .string(id), "providerId": .string("p-" + id), "kind": .string(kind), "state": .string(state), "membership": "live",
      "firstObservedAt": 1, "observedAt": 2, "stoppable": true,
    ]
    fields.merge(more) { $1 }
    return .object(fields)
  }

  private func roster(_ children: [JSONValue], _ more: [String: JSONValue] = [:]) -> BackgroundTaskRoster {
    var fields: [String: JSONValue] = ["state": "monitoring", "supportsTaskStop": true, "children": .array(children)]
    fields.merge(more) { $1 }
    return BackgroundTaskRoster(.object(fields))
  }

  @Test func showsWhatAnAgentStartedUnderIt() {
    let tasks = roster([
      child("sh", "command", ["description": "npm test", "firstObservedAt": 0]),
      child("a", state: "idle", ["description": "Fix the tests"]),
      child("b", "command", ["description": "tail -f log", "parentChildWorkId": "a"]),
    ]).tasks
    #expect(tasks.map(\.label) == ["Fix the tests", "tail -f log", "npm test"])
    #expect(tasks.map(\.depth) == [0, 1, 0])
    #expect(tasks[0].state == "monitoring" && tasks[0].detail == .monitoring)
    #expect(tasks[0].id == "p-a" && tasks[0].stoppable)
  }

  @Test func aFinishedOwnerLeavesOnlyWhatStillRuns() {
    let tasks = roster([
      child("a", state: "done", ["membership": "settled"]), child("b", "command", ["description": "server", "parentChildWorkId": "a"]),
      child("c", state: "done", ["membership": "settled"]),
    ]).tasks
    #expect(tasks.map(\.label) == ["server"])
    #expect(tasks[0].depth == 0)
  }

  @Test func saysWhatEachIsDoing() {
    let tasks = roster([
      child("a", "agent", ["name": "One", "operation": ["toolName": "Bash", "input": "ls"]]),
      child("b", "agent", ["name": "Two", "lastMessage": "Reading the code"]),
      child("c-123", state: "unverifiable", ["agentType": "Explore", "name": "Explore"]),
    ]).tasks
    #expect(tasks.map(\.detail) == [.tool(name: "Bash", input: "ls"), .message("Reading the code"), .noUpdate])
    #expect(tasks[2].label == "Explore (123)")
  }

  @Test func offersOneStopOnlyWhereNoneCanBeNamed() {
    #expect(!roster([child("a")]).stopsAll)
    #expect(roster([child("a")], ["supportsTaskStop": false]).stopsAll)
    #expect(!roster([child("a")], ["supportsTaskStop": false, "supportsStopAll": false]).stopsAll)
    let unlisted = roster([], ["incomplete": true])
    #expect(unlisted.tasks.isEmpty && unlisted.isIncomplete)
  }
}
