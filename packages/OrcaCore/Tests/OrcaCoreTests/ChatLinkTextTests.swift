import Testing

@testable import OrcaCore

@Suite struct ChatLinkTextTests {
  private func link(_ text: String, files: Set<String> = [], repo: GitHubOwnerRepo? = nil, rootName: String? = nil) -> String {
    ChatLinkText.linking(text, repo: repo, rootName: rootName) { files.contains($0.path) }
  }

  @Test func readsLines() {
    #expect(ChatPathReference("src/a.ts:12:5") == .init(path: "src/a.ts", line: 12, column: 5))
    #expect(ChatPathReference("src/a.ts:12-20") == .init(path: "src/a.ts", line: 12))
    #expect(ChatPathReference("src/a.ts#L10C5") == .init(path: "src/a.ts", line: 10, column: 5))
    #expect(ChatPathReference("src/a.ts#L10-L20") == .init(path: "src/a.ts", line: 10))
    #expect(ChatPathReference("C:/x/a.ts") == .init(path: "C:/x/a.ts"))
  }

  @Test func linksOnlyFilesThatAreThere() {
    let files: Set = ["src/a.ts", "README.md", "Makefile"]
    #expect(link("See `src/a.ts` and `src/b.ts`", files: files) == "See [`src/a.ts`](orca-path:src/a.ts) and `src/b.ts`")
    #expect(link("`README.md`, `Makefile`, `1.2.3`", files: files) == "[`README.md`](orca-path:README.md), [`Makefile`](orca-path:Makefile), `1.2.3`")
    #expect(link("Edited src/a.ts:12:5.", files: files) == "Edited [src/a.ts:12:5](orca-path:src/a.ts:12:5).")
    #expect(link("改了 src/a.ts。", files: files) == "改了 [src/a.ts](orca-path:src/a.ts)。")
    #expect(link("`demo/src/a.ts`", files: files, rootName: "demo") == "[`demo/src/a.ts`](orca-path:src/a.ts)")
  }

  @Test func leavesCodeAndLinksAlone() {
    let files: Set = ["src/a.ts"]
    for text in ["```\nsrc/a.ts\n```", "[src/a.ts](https://x.dev)", "https://x.dev/src/a.ts", "`cat src/a.ts`", "[a]: src/a.ts"] {
      #expect(link(text, files: files) == text)
    }
  }

  @Test func linksIssues() {
    let repo = GitHubOwnerRepo(["owner": "stablyai", "repo": "orca"])
    #expect(link("Fixes #12.", repo: repo) == "Fixes [#12](https://github.com/stablyai/orca/issues/12).")
    #expect(link("a/b#3") == "[a/b#3](https://github.com/a/b/issues/3)")
    for text in ["#12", "## 3", "#1/2"] { #expect(link(text) == text) }
    for text in ["#1.5", "#316..#320", "&#39;", "`#12`", "abc#12"] { #expect(link(text, repo: repo) == text) }
  }

  @Test func looksInTheWorkspace() {
    let look = { (path: String) in ChatPathLookup(ChatPathReference(path), root: "/w/demo") }
    #expect(look("src/a.ts") == .ask("src/a.ts"))
    #expect(look("/w/demo/src/../b.ts") == .ask("b.ts"))
    #expect(look("/w/demo") == .linked)
    #expect(look("src/") == .plain)
    #expect(look("/etc/hosts") == .plain)
    #expect(look("/tmp/x.png") == .linked)
    #expect(look("../other/a.ts") == .linked)
    #expect(ChatPathLookup(ChatPathReference("a.ts"), root: "/w/demo", base: "/w/demo/app") == .ask("app/a.ts"))
    #expect(ChatPathLookup(ChatPathReference("src/a.ts"), root: "/w/demo", hostChecks: false) == .linked)
  }

  @Test func readsLinkDestinations() {
    #expect(ChatPathReference.destination("src/a.ts:3") == .init(path: "src/a.ts", line: 3))
    #expect(ChatPathReference.destination("a.ts:3") == .init(path: "a.ts", line: 3))
    #expect(ChatPathReference.destination("file:///w/a%20b.ts") == .init(path: "/w/a b.ts"))
    #expect(ChatPathReference.destination("https://x.dev") == nil)
    #expect(ChatPathReference.destination("item:12") == nil)
    #expect(ChatPathReference.destination("mailto:a@b.c") == nil)
    #expect(ChatPathReference.destination("#part") == nil)
  }
}
