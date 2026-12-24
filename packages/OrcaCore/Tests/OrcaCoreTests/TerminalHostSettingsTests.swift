import Testing

@testable import OrcaCore

@Suite struct TerminalHostSettingsTests {
  @Test func anOlderHostMeansTheDesktopDefaults() {
    #expect(TerminalHostSettings([:]) == TerminalHostSettings())
    #expect(TerminalHostSettings(nil).scrollbackRows == 5000)
  }

  @Test func scrollbackIsHeldToWhatAPhoneKeeps() {
    #expect(TerminalHostSettings(["terminalScrollbackRows": 50_000]).scrollbackRows == 10_000)
    #expect(TerminalHostSettings(["terminalScrollbackRows": 10]).scrollbackRows == 1000)
  }

  @Test func readsTheRest() {
    let settings = TerminalHostSettings([
      "terminalWordSeparator": " /", "terminalScrollOnUserInput": false, "terminalCopyTrimsGutter": false,
    ])
    #expect(settings.wordSeparator == " /")
    #expect(!settings.scrollsOnInput)
    #expect(!settings.copyTrimsGutter)
  }

  @Test func trimsTheIndentEveryLineShares() {
    #expect(TerminalHostSettings.trimmingGutter("  one\n\n    two\n  three") == "one\n\n  two\nthree")
  }

  @Test func leavesTextWithNoSharedIndent() {
    #expect(TerminalHostSettings.trimmingGutter("one\n  two") == "one\n  two")
    #expect(TerminalHostSettings.trimmingGutter("   \n ") == "   \n ")
  }

  @Test func followsTheCursorBeingHidden() {
    var modes = TerminalModes()
    modes.scan(Array("\u{1b}[?25l".utf8))
    #expect(!modes.showsCursor)
    modes.scan(Array("\u{1b}[?25h".utf8))
    #expect(modes.showsCursor)
  }
}
