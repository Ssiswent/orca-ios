import Foundation
import Testing

@testable import OrcaCore

@Suite struct WorkspaceCreateTests {
  private static func status(_ capabilities: [String]) -> HostStatus {
    HostStatus(["capabilities": .array(capabilities.map(JSONValue.string))])
  }

  private static func create(
    _ capabilities: [String], agent: String? = nil, responder: @escaping FakeHost.Responder
  ) async throws -> (result: Result<WorkspaceCreateResult, Error>, sent: [JSONValue]) {
    let host = FakeHost { request, socket in
      // The handshake's own requests aren't what these hosts drop or refuse.
      if request["method"] == "runtime.clientCapabilities.update" { return socket.succeed(request, [:]) }
      responder(request, socket)
    }
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    await waitFor(.connected, on: connection)
    let request = WorkspaceCreateRequest(
      repoId: "r1", name: "fix", displayName: "fix", nameWasGenerated: false, agent: agent)
    let result: Result<WorkspaceCreateResult, Error>
    do {
      result = .success(
        try await HostAPI(connection: connection, clientId: "c").createWorkspace(request, support: .init(status(capabilities))))
    } catch {
      result = .failure(error)
    }
    await connection.close()
    return (
      result,
      host.seenRequests.filter { ["worktree.create", "agent.launch", "agent.launchReplay"].contains($0["method"]?.stringValue) }
    )
  }

  private static func refuse(_ request: JSONValue, _ socket: FakeHostSocket, _ code: String, _ message: String) {
    socket.reply(["id": request["id"] ?? .null, "ok": false, "error": ["code": .string(code), "message": .string(message)]])
  }

  @Test func aLostReplyIsAskedForAgainWithTheSameId() async throws {
    let (result, sent) = try await Self.create(["worktree.create-idempotency.v1", "worktree.create-replay-only.v1"]) {
      request, socket in
      if socket.serial == 1 { return socket.drop() }
      socket.succeed(request, ["worktree": ["id": "w1", "displayName": "fix"]])
    }
    #expect(try result.get().worktreeId == "w1")
    #expect(sent.count == 2)
    #expect(sent[0]["params"]?["clientMutationId"] == sent[1]["params"]?["clientMutationId"])
    #expect(sent[0]["params"]?["clientMutationReplayOnly"] == nil)
    #expect(sent[1]["params"]?["clientMutationReplayOnly"] == true)
  }

  @Test func aLostReplyIsNeverRepeatedWithoutALedger() async throws {
    for (capabilities, agent) in [([], nil), (["agent.launch.v2", "worktree.create-idempotency.v1"], "claude")] as [([String], String?)] {
      let (result, sent) = try await Self.create(capabilities, agent: agent) { _, socket in socket.drop() }
      #expect(throws: WorkspaceCreateFailure.uncertain) { try result.get() }
      #expect(sent.count == 1)
    }
  }

  @Test func aRefusalAfterARepeatMayFollowACreate() async throws {
    let (result, _) = try await Self.create(["worktree.create-idempotency.v1"]) { request, socket in
      if socket.serial == 1 { return socket.drop() }
      Self.refuse(request, socket, "create_failed", "Branch \"fix\" already exists. Pick another")
    }
    #expect(throws: WorkspaceCreateFailure.uncertain) { try result.get() }
  }

  @Test func aTakenNameMovesOnUnderANewId() async throws {
    let (result, sent) = try await Self.create(["worktree.create-idempotency.v1"]) { request, socket in
      if request["params"]?["name"] == "fix" {
        return Self.refuse(request, socket, "create_failed", "Worktree folder already exists locally")
      }
      socket.succeed(request, ["worktree": ["id": "w2"]])
    }
    #expect(try result.get().name == "fix-2")
    #expect(sent.count == 2)
    #expect(sent[0]["params"]?["clientMutationId"] != sent[1]["params"]?["clientMutationId"])
  }

  @Test func aHostWithoutTheLaunchMethodCreatesInstead() async throws {
    let (result, sent) = try await Self.create(["agent.launch.v2"], agent: "claude") { request, socket in
      if request["method"] == "agent.launch" { return Self.refuse(request, socket, "method_not_found", "Unknown method") }
      socket.succeed(request, ["worktree": ["id": "w1"]])
    }
    #expect(try result.get().worktreeId == "w1")
    #expect(sent.map { $0["method"]?.stringValue } == ["agent.launch", "worktree.create"])
    #expect(sent[0]["params"]?["target"]?["create"]?["startupAgent"] == nil)
    #expect(sent[1]["params"]?["startupAgent"] == "claude")
  }

  @Test func branchesNeedAHostThatKnowsTheChoice() async throws {
    #expect(BranchRef(refName: "refs/remotes/origin/a/b", localBranchName: "a/b").canReuse)
    #expect(BranchRef(refName: "origin/a", localBranchName: "a").canReuse)
    #expect(!BranchRef(refName: "refs/tags/a", localBranchName: "a").canReuse)
    let old = WorkspaceCreateSupport(Self.status(["worktree.open-existing-branch.v2"]))
    #expect(old.branchOff && !old.openBranch && old.replayWindow == nil)
    #expect(HostStatus(["worktreeCreateIdempotency": ["dedupeTtlMs": 90_000]]).createReplayWindow == 60)
    #expect(HostStatus(["worktreeCreateIdempotency": [:]]).createReplayWindow == 0)
  }
}
