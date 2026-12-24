import Testing

@testable import OrcaCore

@Suite struct HomeUsageTests {
  private let account: JSONValue = ["id": "a", "email": "a@example.com"]
  private let reading: JSONValue = ["provider": "claude", "status": "ok", "session": ["usedPercent": 10], "updatedAt": 5]

  @Test func activeLoginComesFirstAndAnUnreadSystemDefaultIsLeftOut() {
    let usage = HomeUsage(
      AccountsSnapshot([
        "claude": ["accounts": [account, ["id": "b", "email": "b@example.com"]], "activeAccountId": "b"], "codex": [:],
        "rateLimits": ["claude": reading],
      ]))
    #expect(usage.providers.map(\.id) == ["claude"])
    #expect(usage.providers[0].logins.map(\.account?.id) == ["b", "a"])
    #expect(usage.providers[0].logins[0].usage?.session?.usedPercent == 10)
    #expect(usage.providers[0].logins[1].usage == nil)
  }

  @Test func theAgentsOwnLoginShowsWhenItIsTheOneInUse() {
    let usage = HomeUsage(
      AccountsSnapshot(["claude": ["accounts": [account], "activeAccountId": .null], "codex": [:], "rateLimits": [:]]))
    #expect(usage.providers[0].logins.map(\.account?.id) == [nil, "a"])
    #expect(usage.providers[0].logins[0].metered == false)
  }

  @Test func aProviderWithNeitherAccountsNorQuotaIsLeftOut() {
    let usage = HomeUsage(
      AccountsSnapshot([
        "claude": ["accounts": []], "codex": ["accounts": []],
        "rateLimits": ["claude": ["provider": "claude", "status": "error", "error": "nope"]],
      ]))
    #expect(usage.isEmpty)
  }

  @Test func statsAddUpAcrossDesktops() {
    let desktops = [
      StatsSummary(["totalAgentsSpawned": 3, "totalAgentTimeMs": 100]), StatsSummary([:]),
      StatsSummary(["totalAgentsSpawned": 4, "totalPRsCreated": 1]),
    ].compactMap { $0 }
    let total = StatsSummary.total(desktops)
    #expect(total?.agentsSpawned == 7)
    #expect(total?.prsCreated == 1)
    #expect(total?.agentTimeMs == 100)
    #expect(StatsSummary.total([]) == nil)
  }
}
