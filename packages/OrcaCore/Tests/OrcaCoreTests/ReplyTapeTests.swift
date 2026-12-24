import Foundation
import Testing

@testable import OrcaCore

@Suite struct ReplyTapeTests {
  @Test func answersTheSameQuestionHoweverItWasAsked() {
    let name = "tape-test-" + UUID().uuidString
    let cache = FrameCache(name: name)
    defer { cache.remove() }
    let tape = ReplyTape(cache)
    #expect(tape.isEmpty)
    tape.keep(["n": 1], to: "git.status", ["worktree": "id:a", "admissionTier": "background"])
    tape.keep(["n": 2], to: "git.status", ["worktree": "id:b"])
    #expect(tape.reply(to: "git.status", ["worktree": "id:a"]) == ["n": 1])
    #expect(tape.reply(to: "git.status", ["worktree": "id:c"]) == nil)
    tape.keep(["n": 3], to: "git.status", ["worktree": "id:a"])
    #expect(tape.reply(to: "git.status", ["worktree": "id:a"]) == ["n": 3])
  }

  @Test func outlivesTheApp() async throws {
    let name = "tape-test-" + UUID().uuidString
    let cache = FrameCache(name: name)
    defer { cache.remove() }
    ReplyTape(cache).keep(["ok": true], to: "stats.summary", nil)
    try await Task.sleep(for: .milliseconds(1500))
    #expect(ReplyTape(FrameCache(name: name)).reply(to: "stats.summary", [:]) == ["ok": true])
  }
}
