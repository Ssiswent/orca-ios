import Foundation
import Testing

@testable import OrcaCore

@MainActor @Suite struct ReviewNotesTests {
  private func entry(_ fields: [String: JSONValue]) throws -> GitStatusEntry {
    try #require(GitStatusEntry(.object(["path": "src/a.ts", "area": "staged", "status": "modified"].merging(fields) { $1 })))
  }

  /// Reference values from the official buildMobileDiffIdentity.
  @Test func identityMatchesTheOfficialApp() throws {
    #expect(ReviewFile.identity(["a", ""]) == "dvtzw39")
    #expect(ReviewFile(try entry(["area": "unstaged", "added": 3, "removed": 1])).identity == "d1psvw1j")
    #expect(ReviewFile(try entry(["path": "src/中😀.ts", "indexOid": "abc"])).identity == "d1l1s0sv")
  }

  @Test func viewedMarkEndsWhenTheDiffChanges() throws {
    let file = ReviewFile(try entry(["added": 1]))
    var progress = ReviewProgress(["version": 1, "files": [:], "completedAt": 5])
    progress.set(file, viewed: true, now: Date())
    #expect(progress.isViewed(file))
    let changed = ReviewFile(try entry(["added": 2]))
    #expect(changed.key == file.key && !progress.isViewed(changed))
    progress.set(file, viewed: false, now: Date())
    #expect(!progress.isViewed(file) && progress.json["completedAt"] == nil)
  }

  @Test func noteGoesStaleWithItsText() throws {
    let file = ReviewFile(try entry(["area": "unstaged"]))
    let note = ReviewNote(worktreeId: "w", file: file, lines: 3...5, body: "x", contentId: "d1")
    #expect(note.belongs(to: file) && !note.isStale(for: file, contentId: "d1"))
    #expect(note.isStale(for: file, contentId: "d2"))
    #expect(note.isStale(for: file, contentId: nil))
    #expect(!note.belongs(to: ReviewFile(try entry([:]))))
  }

  @Test func promptQuotesNotes() throws {
    let file = ReviewFile(try entry([:]))
    let notes = [
      ReviewNote(worktreeId: "w", file: file, lines: nil, body: "say \"hi\"\nthen \\", contentId: nil),
      ReviewNote(worktreeId: "w", file: file, lines: 4...4, body: "one", contentId: nil),
      ReviewNote(worktreeId: "w", file: file, lines: 4...6, body: "range", contentId: nil),
    ]
    #expect(
      ReviewNote.prompt(notes) == """
        File: src/a.ts
        Scope: file
        User comment: "say \\"hi\\"\\nthen \\\\"

        File: src/a.ts
        Line: 4
        User comment: "one"

        File: src/a.ts
        Lines: 4-6
        User comment: "range"
        """)
  }

  @Test func refusedNoteIsTakenBackAndOthersKeepUnknownFields() async throws {
    let existing: JSONValue = ["id": "n1", "filePath": "a", "body": "old", "lineNumber": 1, "future": "kept"]
    let host = FakeHost { request, socket in
      switch request["method"]?.stringValue {
      case "worktree.show": socket.succeed(request, ["worktree": ["diffComments": [existing]]])
      case "worktree.set":
        let sent = request["params"]?["diffComments"]?.arrayValue ?? []
        if sent.contains(where: { $0["body"] == "bad" }) {
          socket.reply(["id": request["id"] ?? .null, "ok": false, "error": ["code": "x", "message": "no"]])
        } else {
          socket.succeed(request, ["worktree": ["diffComments": .array(sent)]])
        }
      default: socket.succeed(request, [:])
      }
    }
    let connection = OrcaConnection(configuration: host.configuration(), dialer: host)
    await connection.start()
    await waitFor(.connected, on: connection)
    let review = WorkspaceReview(api: HostAPI(connection: connection, clientId: "c"), worktreeId: "w")
    try await review.load()
    let file = ReviewFile(try entry([:]))
    let good = ReviewNote(worktreeId: "w", file: file, lines: nil, body: "good", contentId: nil)
    let bad = ReviewNote(worktreeId: "w", file: file, lines: nil, body: "bad", contentId: nil)
    let refused = Task { try await review.add(bad) }
    let kept = Task { try await review.add(good) }
    await #expect(throws: RPCError.self) { try await refused.value }
    try await kept.value
    #expect(review.notes.map(\.body) == ["old", "good"])
    #expect(review.notes.first?.json["future"] == "kept")
    try await review.markSent(review.notes)
    #expect(review.unsent.isEmpty)
    try await review.edit(good.id, body: "better")
    #expect(review.unsent.map(\.body) == ["better"])
    await connection.close()
  }
}
