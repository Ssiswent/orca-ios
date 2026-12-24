import Foundation
import Testing

@testable import OrcaCore

@Suite struct PageDeepLinkTests {
  private func link(_ text: String) -> PageDeepLink? { URL(string: text).flatMap(PageDeepLink.init) }

  @Test func readsPages() {
    let old = link("orca://h/ABC/pr/repo%3A%3A%2FUsers%2Fme%2Fa%20b?name=x")
    #expect(old?.page == .pr)
    #expect(old?.hostId == "ABC")
    #expect(old?.worktreeId == "repo::/Users/me/a b")
    #expect(link("orca:///h/ABC/pr/w")?.page == .pr)
    #expect(link("orca://h/ABC/source-control/w?tab=pr")?.page == .pr)
    #expect(link("orca://h/ABC/source-control/w")?.page == .changes)
    #expect(link("orca://h/ABC/files/w?executionHost=ssh:box")?.server == "ssh:box")
    #expect(link("orca://h/ABC/session/w?executionHost=local")?.server == nil)
    #expect(link("orca://h/ABC")?.worktreeId == nil)
  }

  @Test func leavesOthers() {
    for text in ["orca://open?host=1", "orca://pair?code=1", "orca://h/ABC/nope/w", "orca://h/ABC/pr", "https://h/ABC/pr/w", "orca://h"] {
      #expect(link(text) == nil)
    }
  }

  @Test func becomesAWorkspaceLink() throws {
    let url = try #require(link("orca://h/ABC/pr/r%3A%3A%2Fa%2Bb%26c")?.workspaceURL)
    let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    #expect(items == [.init(name: "host", value: "ABC"), .init(name: "worktree", value: "r::/a+b&c"), .init(name: "page", value: "pr")])
  }
}
