import Foundation
import Testing

@testable import OrcaCore

@Suite struct TerminalModesTests {
  @Test func followsModeChangesAcrossChunks() {
    var modes = TerminalModes()
    modes.scan(Array("hello\u{1b}[?1049h\u{1b}[?1h\u{1b}[?2004h".utf8))
    #expect(modes.alternateScreen && modes.applicationCursor && modes.bracketedPaste)

    // A sequence split mid-parameter still lands.
    modes.scan(Array("\u{1b}[?10".utf8))
    #expect(modes.alternateScreen)
    modes.scan(Array("49l text \u{1b}[?1000;1006h".utf8))
    #expect(!modes.alternateScreen)
    #expect(modes.mouseTracking && modes.sgrMouse)

    modes.scan(Array("\u{1b}[?1l\u{1b}[?2004l\u{1b}[?1000l".utf8))
    #expect(!modes.applicationCursor && !modes.bracketedPaste && !modes.mouseTracking)
  }

  @Test func ignoresLookalikes() {
    var modes = TerminalModes()
    // Not private, a different final byte, and a `>` sequence with the same numbers.
    modes.scan(Array("\u{1b}[1049h\u{1b}[?1049$p\u{1b}[>1;2004h\u{1b}[?2004m".utf8))
    #expect(!modes.alternateScreen && !modes.bracketedPaste && !modes.applicationCursor && !modes.mouseTracking)

    modes.scan(Array("\u{1b}[?2004h".utf8))
    modes.reset()
    #expect(!modes.bracketedPaste)
  }

  @Test func followsKeyboardProtocols() {
    var modes = TerminalModes()
    modes.scan(Array("\u{1b}[>1u\u{1b}[=4;2u".utf8))
    #expect(modes.kittyFlags == 5)
    // The other screen has a stack of its own.
    modes.scan(Array("\u{1b}[?1049h".utf8))
    #expect(modes.kittyFlags == 0)
    modes.scan(Array("\u{1b}[>7u\u{1b}[?1049l\u{1b}[<9u".utf8))
    #expect(modes.kittyFlags == 0)
    modes.scan(Array("\u{1b}[>4;2m".utf8))
    #expect(modes.modifyOtherKeys == 2)
    modes.scan(Array("\u{1b}[>4m".utf8))
    #expect(modes.modifyOtherKeys == 0)
    modes.scan(Array("\u{1b}[?1;2004h\u{1b}c".utf8))
    #expect(!modes.applicationCursor && !modes.bracketedPaste)
  }
}

@Suite struct TerminalInputTests {
  @Test func framesPastes() throws {
    var modes = TerminalModes()
    #expect(TerminalInput.paste("a\r\nb\nc", modes: modes) == ["a\rb\rc"])
    // A pasted ESC must not be able to close the bracket or start a sequence.
    #expect(TerminalInput.paste("x\u{1b}[201~rm -rf", modes: modes) == ["x\u{241b}[201~rm -rf"])

    modes.scan(Array("\u{1b}[?2004h".utf8))
    #expect(TerminalInput.paste("ls\n", modes: modes) == ["\u{1b}[200~ls\r\u{1b}[201~"])

    let long = String(repeating: "漢", count: 30_000)
    let chunks = try #require(TerminalInput.paste(long, modes: modes))
    #expect(chunks.count == 2)
    #expect(chunks.allSatisfy { $0.utf8.count <= 64 * 1024 })
    #expect(chunks.joined() == "\u{1b}[200~" + long + "\u{1b}[201~")
    #expect(TerminalInput.paste(String(repeating: "a", count: 16 * 1024 * 1024 + 1), modes: modes) == nil)
  }

  @Test func fitsWholeCellsAndRefusesUselessWidths() throws {
    let grid = try #require(TerminalInput.grid(width: 390, height: 600, cellWidth: 7.8, cellHeight: 16))
    #expect(grid.cols == 50 && grid.rows == 37)
    #expect(TerminalInput.grid(width: 390, height: 40, cellWidth: 7.8, cellHeight: 16)?.rows == 8)
    #expect(TerminalInput.grid(width: 120, height: 600, cellWidth: 7.8, cellHeight: 16) == nil)
    #expect(TerminalInput.grid(width: 390, height: 600, cellWidth: 0, cellHeight: 16) == nil)
  }
}

@Suite struct TerminalKeyBytesTests {
  private func bytes(_ key: TerminalKeyBytes?, after output: String = "", on platform: String? = "darwin") -> String? {
    var modes = TerminalModes()
    modes.scan(Array(output.utf8))
    return key?.encoded(modes: modes, hostPlatform: platform)
  }

  @Test func encodesNamedKeys() {
    #expect(bytes(TerminalKeyBytes(.arrowUp)) == "\u{1b}[A")
    #expect(bytes(TerminalKeyBytes(.arrowUp), after: "\u{1b}[?1h") == "\u{1b}OA")
    // A program on the Kitty protocol reads the plain form even with application cursor keys on.
    #expect(bytes(TerminalKeyBytes(.arrowUp), after: "\u{1b}[?1h\u{1b}[>1u") == "\u{1b}[A")
    #expect(bytes(TerminalKeyBytes(.arrowLeft, .shift)) == "\u{1b}[1;2D")
    #expect(bytes(TerminalKeyBytes(.f1)) == "\u{1b}OP")
    #expect(bytes(TerminalKeyBytes(.f1, .control)) == "\u{1b}[1;5P")
    #expect(bytes(TerminalKeyBytes(.f5, [.control, .shift])) == "\u{1b}[15;6~")
    #expect(bytes(TerminalKeyBytes(.pageUp)) == "\u{1b}[5~")
    #expect(bytes(TerminalKeyBytes(.tab, .shift)) == "\u{1b}[Z")
    #expect(bytes(TerminalKeyBytes(.backspace, .control)) == "\u{17}")
    #expect(bytes(TerminalKeyBytes(.backspace, .alt)) == "\u{1b}\u{7f}")
    #expect(TerminalKeyBytes(.f5, [.control, .shift]).label == "Ctrl+Shift+F5")
  }

  @Test func encodesCharactersAndRefusesWhatHasNoBytes() {
    #expect(bytes(TerminalKeyBytes(.character("c"), .control)) == "\u{03}")
    #expect(bytes(TerminalKeyBytes(.character("["), .control)) == "\u{1b}")
    #expect(bytes(TerminalKeyBytes(.character("b"), .alt)) == "\u{1b}b")
    #expect(bytes(TerminalKeyBytes(.character("2"), .shift)) == "@")
    #expect(TerminalKeyBytes(.character("1"), .control) == nil)
    #expect(TerminalKeyBytes(.character("é"), .alt) == nil)
    #expect(TerminalKeyBytes(.character("c"), .control)?.label == "Ctrl+C")
  }

  @Test func newlineKeysFollowWhatTheProgramReads() {
    let shift = TerminalKeyBytes(.enter, .shift)
    #expect(bytes(shift) == "\u{1b}\r")
    #expect(bytes(shift, after: "\u{1b}[>1u") == "\u{1b}[13;2u")
    #expect(bytes(shift, after: "\u{1b}[>4;2m") == "\u{1b}[27;2;13~")
    let control = TerminalKeyBytes(.enter, .control)
    #expect(bytes(control) == "\u{1b}[13;5u")
    #expect(bytes(control, on: "win32") == "\r")
    #expect(bytes(control, on: nil) == "\r")
  }
}

@Suite struct TerminalGestureLimiterTests {
  @Test func onlyScrollsCount() {
    #expect(TerminalGestureLimiter.scrollSequences("\u{1b}[<64;3;4M\u{1b}[<65;3;4M", arrowsScroll: false)?.count == 2)
    #expect(TerminalGestureLimiter.scrollSequences("\u{1b}[<0;3;4M", arrowsScroll: false) == nil)
    #expect(TerminalGestureLimiter.scrollSequences("\u{1b}OA", arrowsScroll: false) == nil)
    #expect(TerminalGestureLimiter.scrollSequences("\u{1b}OA\u{1b}[B", arrowsScroll: true)?.count == 2)
  }

  @Test func holdsABudgetAndDropsWhatIsLate() {
    var limiter = TerminalGestureLimiter()
    limiter.add((0..<32).map(String.init), now: 0)
    #expect(limiter.take(now: 0) != nil)
    limiter.add((0..<40).map { "\($0)," }, now: 0)
    // The newest 32 are kept.
    #expect(limiter.take(now: 0)?.hasPrefix("8,") == true)
    limiter.add(["a"], now: 0)
    #expect(limiter.take(now: 0) == nil)
    #expect(limiter.take(now: 0.1) == "a")
    limiter.add(["late"], now: 1)
    #expect(limiter.take(now: 1.5) == nil)
  }
}

@Suite struct TerminalQueryReplyTests {
  @Test func recognisesRepliesAndOnlyReplies() {
    for reply in ["\u{1b}[12;40R", "\u{1b}[?1;2c", "\u{1b}[>0;276;0c", "\u{1b}[?2004;1$y", "\u{1b}[?1u", "\u{1b}[8;24;80t",
                  "\u{1b}]11;rgb:1e1e/1e1e/1e1e\u{07}", "\u{1b}]10;rgb:ffff/ffff/ffff\u{1b}\\", "\u{1b}P>|ghostty 1.2\u{1b}\\",
                  "\u{1b}[?997;1n", "\u{1b}[12;40R\u{1b}[?1;2c"] {
      #expect(TerminalQueryReply.isReply(reply), "\(reply.debugDescription)")
    }
    for typed in ["ls", "\u{1b}", "\u{1b}[A", "\u{1b}OA", "\r", "\u{1b}[200~ls\u{1b}[201~", "\u{1b}[12;40Rx", "\u{1b}[13;2u"] {
      #expect(!TerminalQueryReply.isReply(typed), "\(typed.debugDescription)")
    }
  }
}
