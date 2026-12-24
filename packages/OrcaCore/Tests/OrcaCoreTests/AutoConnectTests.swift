import Foundation
import Testing

@testable import OrcaCore

@Suite struct AutoConnectTests {
  private func hosts(_ count: Int) -> [AutoConnect.Host] {
    (0..<count).map {
      .init(
        id: UUID(), lastUsed: Date(timeIntervalSince1970: Double(1000 - $0)), connected: false, dialing: true, refused: false,
        attempts: 0, patience: AutoConnect.coldPatience)
    }
  }

  @Test func dialsTheLastThreeUsed() {
    var policy = AutoConnect()
    let all = hosts(5)
    #expect(policy.admit(all.shuffled(), online: true) == all.prefix(3).map(\.id))
  }

  @Test func oneThatIsNotAnsweringMakesRoomForAnother() {
    var policy = AutoConnect()
    var all = hosts(8)
    all[0].dialing = false
    all[0].attempts = 3
    #expect(policy.admit(all, online: true).count == 4)
    // It keeps its place while it is dialed again, and gives the extra one back once it answers.
    all[0].dialing = true
    #expect(policy.admit(all, online: true).count == 4)
    all[0].connected = true
    #expect(policy.admit(all, online: true).count == 3)
    for index in all.indices {
      all[index].connected = false
      all[index].dialing = false
      all[index].refused = true
    }
    #expect(policy.admit(all, online: true).count == AutoConnect.ceiling)
  }

  @Test func failuresWhileThePhoneIsOfflineDoNotCount() {
    var policy = AutoConnect()
    var all = hosts(4)
    all[0].dialing = false
    all[0].attempts = 7
    #expect(policy.admit(all, online: false).count == 3)
    #expect(policy.admit(all, online: true).count == 3)
    all[0].attempts = 9
    #expect(policy.admit(all, online: true).count == 3)
    all[0].attempts = 10
    #expect(policy.admit(all, online: true).count == 4)
  }
}
