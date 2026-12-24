import Foundation
import Synchronization
import Testing

@testable import OrcaCore

@MainActor @Suite struct FileEditTests {
  private func open(_ responder: @escaping FakeHost.Responder) async -> (HostAPI, FakeHost, OrcaConnection) {
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "runtime.clientCapabilities.update": socket.succeed(request, [:])
      case "worktree.show": socket.succeed(request, ["worktree": ["hostId": "local"]])
      default: responder(request, socket)
      }
    }
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    await waitFor(.connected, on: connection)
    return (HostAPI(connection: connection, clientId: "c"), host, connection)
  }

  private func settle(_ done: () -> Bool) async {
    for _ in 0..<500 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
  }

  /// Values from upstream's own function.
  @Test func signatureMatchesTheHosts() {
    #expect(DiskSignature.of("") == "811c9dc5-50c5d1f-0")
    #expect(DiskSignature.of("hello\r\nworld") == "f92774fc-33f75f52-c")
    #expect(DiskSignature.of("中文 😀 ok\n") == "ea2353a6-991229cc-9")
  }

  @Test func savesKeepTheFilesLineEndings() {
    #expect(LineEndings.fileText("a\nb\n", like: "x\r\ny\r\nz\n") == "a\r\nb\r\n")
    #expect(LineEndings.fileText("a\nb", like: "x\ry\r") == "a\rb")
    #expect(LineEndings.fileText("a\nb", like: "one line") == "a\nb")
    #expect(LineEndings.editorText("a\r\nb\rc") == "a\nb\nc")
  }

  @Test func aConflictIsKeptUntilOverwrittenAgainstAFreshRead() async {
    let (api, host, connection) = await open { request, socket in
      switch request["method"]?.stringValue {
      case "files.read": socket.succeed(request, ["content": "theirs"])
      default:
        let expected = request["params"]?["diskPrecondition"]?["expectedSignature"]?.stringValue
        socket.succeed(
          request, expected == DiskSignature.of("theirs") ? ["ok": true] : ["ok": false, "diskConflict": "changed"])
      }
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let drafts = DocumentDraftStore(folder: folder)
    let source = DocumentEdit.Source.file(worktreeId: "w", path: "a.txt")
    let edit = DocumentEdit(source: source, api: api, hostId: "h", drafts: drafts)
    edit.accept("old")
    edit.draft = "mine"
    #expect(await edit.save() == false)
    #expect(edit.conflict == .changed && edit.draft == "mine")
    edit.keepDraftNow()

    // Left like this, the text is offered next time, and no longer fits a file that moved on.
    let again = DocumentEdit(source: source, api: api, hostId: "h", drafts: drafts)
    again.accept("theirs")
    #expect(again.offer?.text == "mine" && again.offer?.fits == false)
    #expect(again.draft == "theirs")

    #expect(await edit.save(overwrite: true))
    #expect(!edit.isDirty && edit.conflict == nil)
    #expect(host.seenRequests.last?["params"]?["content"] == "mine")
    let after = DocumentEdit(source: source, api: api, hostId: "h", drafts: drafts)
    after.accept("mine")
    #expect(after.offer == nil)
    await connection.close()
  }

  @Test func duplicateTakesTheFirstFreeName() async throws {
    let (api, host, connection) = await open { request, socket in
      switch request["method"]?.stringValue {
      case "files.pathsExist":
        let paths = request["params"]?["relativePaths"]?.arrayValue ?? []
        socket.succeed(request, .array(paths.map { ["exists": .bool($0 == "src/a copy.txt")] }))
      default:
        // Someone took the second name after the check.
        if request["params"]?["destinationRelativePath"] == "src/a copy 2.txt" {
          socket.reply(["id": request["id"] ?? .null, "ok": false, "error": ["code": "x", "message": "File already exists"]])
        } else {
          socket.succeed(request, [:])
        }
      }
    }
    #expect(try await api.duplicateFile(worktreeId: "w", path: "src/a.txt") == "src/a copy 3.txt")
    #expect(host.seenRequests.last?["params"]?["expectedExecutionHostId"] == "local")
    #expect(FilePaths.copyName(".env", 2) == ".env copy 2")
    await connection.close()
  }

  @Test func uploadsAskOnceForAPicksClashes() async throws {
    let (api, host, connection) = await open { request, socket in
      switch request["method"]?.stringValue {
      case "files.pathsExist":
        socket.succeed(request, .array((request["params"]?["relativePaths"]?.arrayValue ?? []).map { _ in ["exists": false] }))
      case "files.uploadBegin":
        socket.succeed(request, ["saveId": request["params"]?["relativePath"] ?? .null])
      case "files.uploadCommit" where request["params"]?["saveId"]?.stringValue?.contains("copy") == false:
        socket.reply(["id": request["id"] ?? .null, "ok": false, "error": ["code": "x", "message": "already exists"]])
      default: socket.succeed(request, [:])
      }
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let files = ["a.txt", "b.txt"].map { folder.appendingPathComponent($0) }
    for file in files { try Data("hi".utf8).write(to: file) }
    let uploads = FileUploads(api: api)
    var finished: FileUploads.Finished?
    uploads.onFinished = { finished = $0 }
    uploads.add(files, worktreeId: "w", folder: "docs")
    await settle { uploads.rows.first?.status == .clash(copyName: "a copy.txt") }
    let first = try #require(uploads.rows.first)
    uploads.resolve(first.id, .keepBoth, all: true)
    await settle { finished != nil }
    #expect(finished == FileUploads.Finished(count: 2, worktreeId: "w", folder: "docs"))
    #expect(uploads.rows.isEmpty)
    let commits = host.seenRequests.filter { $0["method"] == "files.uploadCommit" }.compactMap { $0["params"]?["saveId"]?.stringValue }
    #expect(commits.suffix(2).contains("docs/b copy.txt") && commits.contains("docs/a copy.txt"))
    await connection.close()
  }

  @Test func linksResolveAgainstTheirDocument() {
    #expect(FileLink("../src/a.ts#L12")?.path(from: "docs/x/readme.md") == "docs/src/a.ts")
    #expect(FileLink("../src/a.ts#L12")?.line == 12)
    #expect(FileLink("a%20b.md:4:2") == FileLink("a b.md:4:2"))
    #expect(FileLink("main.swift:4:2")?.column == 2)
    #expect(FileLink("../../x")?.path(from: "docs/a.md") == nil)
    #expect(FileLink("/etc/hosts")?.path(from: "docs/a.md") == nil)
    #expect(FileLink("https://a.b/c") == nil && FileLink("#top") == nil && FileLink("mailto:a@b.c") == nil)
  }

  @Test func picturesOnTheirOwnLinesAreCutOut() {
    let pieces = MarkdownPiece.split(
      """
      ---
      title: x
      ---
      # Hi
      <p align="center"><img src="a.png" width="120" alt="Logo"/></p>
      [![CI](https://x/ci.svg)](https://x)

      See ![inline](b.png) here.
      ```
      ![no](c.png)
      ```
      """)
    #expect(pieces.count == 3)
    #expect(pieces.first == .text("~~~~yaml\ntitle: x\n~~~~\n\n# Hi"))
    #expect(
      pieces.dropFirst().first
        == .pictures([
          .init(source: "a.png", alt: "Logo", width: 120), .init(source: "https://x/ci.svg", alt: "CI", link: "https://x"),
        ]))
  }

  @Test func foldersShowTheirStrongestStatus() {
    let entries = [
      GitStatusEntry(["path": "a/b/new.txt", "status": "untracked", "area": "untracked"]),
      GitStatusEntry(["path": "a/b/old.txt", "status": "modified", "area": "unstaged"]),
      GitStatusEntry(["path": "c/gone.txt", "status": "deleted", "area": "unstaged"]),
    ].compactMap { $0 }
    let marks = FileDecorations(entries)
    #expect(marks.status("a", isDirectory: true) == "modified")
    #expect(marks.status("a/b/new.txt", isDirectory: false) == "untracked")
    #expect(marks.status("c", isDirectory: true) == nil)
  }
}
