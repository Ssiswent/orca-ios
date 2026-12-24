import Testing

@testable import OrcaCore

struct ReviewPollingTests {
  private func pr(_ state: String, checks: String = "pending") throws -> PullRequestInfo {
    try #require(
      PullRequestInfo([
        "number": 7, "title": "t", "url": "https://github.com/a/b/pull/7", "state": .string(state), "checksStatus": .string(checks),
      ]))
  }
  private let running = PullRequestCheck(name: "build", status: "in_progress", conclusion: nil)
  private let passed = PullRequestCheck(name: "build", status: "completed", conclusion: "success")

  @Test func unchangedChecksSlowItAndAChangeRestoresIt() throws {
    var polling = ReviewPolling()
    let open = try pr("open")
    #expect(polling.delay(for: open) == 60)
    polling.accept([running])
    #expect(polling.delay(for: open) == 60)
    polling.accept([running])
    polling.accept([running])
    #expect(polling.delay(for: open) == 120)
    polling.accept([passed])
    #expect(polling.delay(for: open) == 60)
  }

  @Test func failuresBackOffToFifteenMinutes() throws {
    var polling = ReviewPolling()
    polling.fail()
    #expect(polling.delay(for: try pr("open")) == 120)
    for _ in 0..<5 { polling.fail() }
    #expect(polling.delay(for: try pr("open")) == 900)
  }

  @Test func aMergedPullRequestStopsOnceItsChecksSettle() throws {
    var polling = ReviewPolling()
    #expect(polling.delay(for: try pr("merged")) == 60)
    #expect(polling.delay(for: try pr("merged", checks: "success")) == nil)
    polling.accept([running])
    #expect(polling.delay(for: try pr("merged", checks: "success")) == 60)
    polling.accept([passed])
    #expect(polling.delay(for: try pr("merged")) == nil)
    #expect(polling.delay(for: try pr("closed")) == 900)
  }

  @Test func theHostsSettingStretchesOrStopsIt() throws {
    var polling = ReviewPolling()
    polling.cadence = "reduced"
    #expect(polling.delay(for: try pr("open")) == 300)
    polling.cadence = "off"
    polling.fail()
    #expect(polling.delay(for: try pr("open")) == nil)
  }
}
