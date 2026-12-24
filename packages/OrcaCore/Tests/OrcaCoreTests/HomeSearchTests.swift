import Testing

@testable import OrcaCore

@Suite struct HomeSearchTests {
  private struct Entry { var name: String; var fields: [String] = []; var at = 0.0 }

  private func find(_ query: String, _ entries: [Entry]) -> [String] {
    HomeSearch(query).best(entries, title: \.name, fields: \.fields, activity: \.at).map(\.name)
  }

  @Test func namesComeBeforeWhereTheyLive() {
    let entries = [
      Entry(name: "docs", fields: ["orca", "feature/login"], at: 9), Entry(name: "fix-login"), Entry(name: "Login page"),
      Entry(name: "relogin"), Entry(name: "other"),
    ]
    #expect(find("login", entries) == ["Login page", "fix-login", "relogin", "docs"])
  }

  @Test func everyWordMustBeSomewhere() {
    let entries = [Entry(name: "Café menu", fields: ["web"]), Entry(name: "Cafe", fields: ["ios"])]
    #expect(find("cafe web", entries) == ["Café menu"])
    #expect(find("  ", entries).isEmpty)
  }

  @Test func tiesGoToTheLatestAndTheListIsCut() {
    let entries = (0..<12).map { Entry(name: "task \($0)", at: Double($0)) }
    #expect(find("task", entries) == (4..<12).reversed().map { "task \($0)" })
  }
}
