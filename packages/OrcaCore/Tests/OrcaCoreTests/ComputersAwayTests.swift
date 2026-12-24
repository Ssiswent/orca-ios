import Foundation
import Testing

@testable import OrcaCore

@Suite struct ComputersAwayTests {
  private let now = Date(timeIntervalSince1970: 1_000_000)

  private func split(_ computers: [(String, Bool, TimeInterval)]) -> [[String]] {
    let hour: TimeInterval = 3600
    let result = ComputersAway.split(
      computers.map { .init(id: $0.0, connected: $0.1, seenAt: now.addingTimeInterval(-$0.2 * hour)) }, now: now)
    return [result.shown, result.away]
  }

  @Test func foldsThoseGoneForADay() {
    #expect(split([("a", true, 90), ("b", false, 23), ("c", false, 25), ("d", false, 300)]) == [["a", "b"], ["c", "d"]])
  }

  @Test func oneAwayStaysInTheList() {
    #expect(split([("a", true, 0), ("b", false, 48)]) == [["a", "b"], []])
  }

  @Test func neverHidesEveryComputer() {
    #expect(split([("a", false, 48), ("b", false, 72)]) == [["a", "b"], []])
  }
}
