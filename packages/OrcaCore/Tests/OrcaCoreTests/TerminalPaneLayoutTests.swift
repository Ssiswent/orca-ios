import Testing

@testable import OrcaCore

@Suite struct TerminalPaneLayoutTests {
  @Test func onePaneWithoutAPair() {
    #expect(TerminalPaneLayout.visible(active: "a", pair: nil, open: ["a", "b"]) == ["a"])
  }

  @Test func thePairKeepsItsOrderWhicheverIsActive() {
    #expect(TerminalPaneLayout.visible(active: "b", pair: ["a", "b"], open: ["a", "b", "c"]) == ["a", "b"])
  }

  @Test func aThirdTabTakesThePlaceOfOne() {
    #expect(TerminalPaneLayout.visible(active: "c", pair: ["a", "b"], open: ["a", "b", "c"]) == ["c", "a"])
  }

  @Test func aClosedPaneLeavesOne() {
    #expect(TerminalPaneLayout.visible(active: "a", pair: ["a", "b"], open: ["a", "c"]) == ["a"])
  }

  @Test func columnsNeedRoom() {
    #expect(TerminalPaneLayout.auto.isSideBySide(width: 800, height: 600, windowWidth: 800))
    #expect(!TerminalPaneLayout.auto.isSideBySide(width: 700, height: 900, windowWidth: 700))
    #expect(!TerminalPaneLayout.sideBySide.isSideBySide(width: 390, height: 800, windowWidth: 390))
    // Beside an open sidebar the pane area may be narrow while the window is not.
    #expect(TerminalPaneLayout.sideBySide.isSideBySide(width: 500, height: 800, windowWidth: 1000))
    #expect(!TerminalPaneLayout.stacked.isSideBySide(width: 1000, height: 600, windowWidth: 1000))
  }
}
