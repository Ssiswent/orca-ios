import Foundation
import Testing

@testable import OrcaCore

@Suite struct CrashReportTextTests {
  private let report = "Orca iOS 1.0 (2)\nReason: native-crash\n\nCrashed thread:\n0  Orca +12\n\nThread 1:\n0  Orca +13"

  @Test func putsTheNotesAheadOfTheStack() {
    #expect(CrashReportText.text(report, notes: " \n") == "[Crash Report]\n\n" + report)
    let text = CrashReportText.text(report, notes: "Opened a chat\nCrashed thread: token=abc123")
    #expect(text.hasPrefix("[Crash Report]\n\nOrca iOS 1.0 (2)\nReason: native-crash\n\nUser notes:\n--- begin user notes ---\n  Opened a chat\n  Crashed"))
    #expect(!text.contains("abc123"))
    #expect(text.hasSuffix("--- end user notes ---\n\nCrashed thread:\n0  Orca +12\n\nThread 1:\n0  Orca +13"))
  }

  @Test func keepsWithinTheLimit() {
    let long = CrashReportText.text("Orca\n\n" + String(repeating: "é", count: 50_000), notes: String(repeating: "n", count: 20_000))
    #expect(long.utf8.count <= CrashReportText.maxText)
    #expect(long.contains("...\n--- end user notes ---"))
    #expect(long.hasSuffix("[Crash report truncated.]"))
  }

  @Test func tellsCrashesApart() {
    let one = CrashReportText.signature(reason: "native-crash", facts: ["Signal: 6"], stack: "0 a")
    #expect(one != nil && one == CrashReportText.signature(reason: "native-crash", facts: ["Signal: 6"], stack: "0 a"))
    #expect(one != CrashReportText.signature(reason: "native-crash", facts: ["Signal: 6"], stack: "0 b"))
    #expect(CrashReportText.signature(reason: "native-crash", facts: [], stack: "") == nil)
  }
}
