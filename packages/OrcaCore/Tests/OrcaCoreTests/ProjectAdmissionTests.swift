import Foundation
import Testing

@testable import OrcaCore

@MainActor @Suite struct ProjectAdmissionTests {
  @Test func pathsFollowTheHost() {
    #expect(HostPath.child("b", of: "/a", isWindows: false) == "/a/b")
    #expect(HostPath.child("a", of: "/", isWindows: false) == "/a")
    #expect(HostPath.child("M:\\", of: "/", isWindows: true) == "M:\\")
    #expect(HostPath.child("code", of: "C:\\", isWindows: true) == "C:\\code")
    #expect(HostPath.parent("/a/b", isWindows: false) == "/a")
    #expect(HostPath.parent("/a", isWindows: false) == "/")
    #expect(HostPath.parent("/", isWindows: false) == nil)
    #expect(HostPath.parent("C:\\code", isWindows: true) == "C:\\")
    #expect(HostPath.parent("C:\\", isWindows: true) == "/")
    #expect(HostPath.shown("/Users/k/code", home: "/Users/k") == "~/code")
    #expect(HostPath.shown("/Users/kim", home: "/Users/k") == "/Users/kim")
    #expect(HostPath.name("/a/b\\c", isWindows: false) == "b\\c")
  }

  @Test func accessFailuresNameTheService() {
    #expect(GitAccess.isFailure("remote: Repository not found."))
    #expect(!GitAccess.isFailure("fatal: early EOF"))
    #expect(GitAccess.service(for: "git@github.com:a/b.git") == "GitHub")
    #expect(GitAccess.service(for: "https://git.example.com/a/b") == "git.example.com")
  }

  private func clone(_ respond: @escaping FakeHost.Responder) async -> (ProjectClone, HostAPI, FakeHost) {
    let host = FakeHost(respond: respond)
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    await waitFor(.connected, on: connection)
    return (ProjectClone(), HostAPI(connection: connection, clientId: "c"), host)
  }

  private let target = CloneTarget(url: "https://github.com/a/b", destination: "/p", folderName: "b")

  private func settle(_ done: () -> Bool) async {
    for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
  }

  @Test func aCloneLandsWithItsProject() async {
    let (clone, api, host) = await clone { request, socket in
      socket.succeed(request, ["repo": ["id": "r", "displayName": "b", "path": "/p/b"]])
    }
    var landed: Repo?
    clone.onLanded = { landed = $0 }
    clone.start(target, name: "b", api: api, cancellable: true)
    #expect(clone.isRunning)
    await settle { landed != nil }
    #expect(landed?.id == "r" && clone.state == .idle)
    #expect(host.seenRequests.contains { $0["method"] == "repo.cloneCancellable" && $0["params"]?["operationId"] != nil })
  }

  @Test func anUnconfirmedCancelKeepsTheClone() async {
    let (clone, api, _) = await clone { request, socket in
      if request["method"] == "repo.cloneCancellable" { return }
      socket.succeed(request, ["cancelled": false])
    }
    clone.start(target, name: "b", api: api, cancellable: true)
    await clone.cancel(api: api)
    #expect(clone.cancelUnconfirmed && clone.isRunning)
  }

  @Test func aConfirmedCancelEndsIt() async {
    let (clone, api, _) = await clone { request, socket in
      if request["method"] == "repo.cloneCancellable" { return }
      socket.succeed(request, ["cancelled": true])
    }
    clone.start(target, name: "b", api: api, cancellable: true)
    await clone.cancel(api: api)
    #expect(clone.state == .idle && !clone.isRunning)
  }
}
