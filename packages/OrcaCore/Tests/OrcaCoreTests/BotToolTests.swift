import Testing

@testable import OrcaCore

@Suite struct BotToolTests {
  @Test func namesAToolFromItsAddressOrCommand() {
    #expect(ToolNaming.name(from: "https://mcp.notion.com/mcp") == "notion")
    #expect(ToolNaming.name(from: "npx -y @sentry/mcp-server@latest") == "sentry")
    #expect(ToolNaming.name(from: "npx -y @acme/globex-metrics") == "globex-metrics")
    #expect(ToolNaming.name(from: "node /Users/dana/tools/metrics-mcp/index.js") == "metrics")
    #expect(ToolNaming.name(from: "node /Users/dana/index.js") == "tool")
    #expect(ToolNaming.free("notion", taken: ["notion", "notion-2"]) == "notion-3")
  }

  @Test func aRowSaysTheHostOrWhatRuns() {
    #expect(BotTool(name: "a", detail: "https://mcp.sentry.dev:8443/mcp").subtitle == "mcp.sentry.dev:8443")
    #expect(BotTool(name: "a", detail: "npx -y server-postgres@1.2").subtitle == "server-postgres")
    #expect(BotTool(name: "a", detail: "node ~/tools/metrics-mcp/index.js").subtitle == "metrics-mcp")
    #expect(BotTool(name: "c", detail: "https://backend.composio.dev/tool_router/trs_1/mcp").isComposio)
    #expect(!BotTool(name: "c", detail: "https://mcp.vercel.com").isComposio)
    #expect(BotTool(name: "globex-metrics", detail: "x").title == "Globex metrics")
    #expect(BotTool(name: "posthog", detail: "x").title == "PostHog")
  }

  @Test func theSignInFaceFollowsWhoSignsIn() throws {
    let lost = try #require(ToolSignIn(["state": "lost"]))
    let tool = BotTool(name: "a", detail: "https://a.dev", signIn: lost)
    #expect(tool.face(nil) == .signInAgain)
    #expect(tool.face(nil, attempt: .waiting) == .waiting)
    #expect(tool.face(nil, needsUpdate: true) == .updateNeeded)
    #expect(tool.face(nil, failure: .unavailable) == .unreachable)
    #expect(BotTool(name: "a", detail: "https://a.dev", remote: true).face(ToolProblem(kind: .signIn)) == .needsSignIn)
    #expect(BotTool(name: "a", detail: "npx a").face(ToolProblem(kind: .failed)) == nil)
    #expect(ToolSignIn(["state": "from-the-future"])?.state == .signedOut)
  }

  private func waiting() -> ToolSignInAttempt {
    ToolSignInAttempt(
      flowId: "f", revision: 1, expiresAt: 0,
      state: .waiting(
        authorizationURL: "https://auth.example.com/authorize?client_id=a&state=s%2B1", redirectURI: "http://127.0.0.1:5321/callback"))
  }

  @Test func onlyThisSignInsAddressIsSent() {
    let attempt = waiting()
    #expect(attempt.query(pasted: " http://127.0.0.1:5321/callback?code=c&state=s%2B1\n") == "code=c&state=s%2B1")
    for wrong in [
      "http://127.0.0.1:9/callback?code=c&state=s%2B1", "http://127.0.0.1:5321/other?code=c&state=s%2B1",
      "http://127.0.0.1:5321/callback?code=c&state=nope", "http://127.0.0.1:5321/callback?code=c&code=d&state=s%2B1",
      "http://u:p@127.0.0.1:5321/callback?code=c&state=s%2B1", "http://127.0.0.1:5321/callback?code=c&state=s%2B1#x", "code=c", "",
    ] { #expect(attempt.query(pasted: wrong) == nil) }
  }

  private func details() throws -> ToolDetails {
    try #require(
      ToolDetails([
        "version": "v1",
        "server": [
          "name": "a", "url": "https://a.dev/mcp", "transport": "http", "headers": [["key": "Authorization", "configured": true]],
        ],
      ]))
  }

  @Test func aSavedHeaderStaysWhileItsServerDoes() throws {
    let saved = try details()
    var draft = ToolDraft(saved)
    #expect(draft.problem(onWindows: false, saved: saved) == nil)
    draft.headers[0].key = "authorization"
    #expect(draft.json["headers"]?.arrayValue?.first?["keep"] == true)
    draft.url = "https://a.dev/v2"
    #expect(draft.problem(onWindows: false, saved: saved) == nil)
    draft.url = "https://b.dev/mcp"
    #expect(draft.problem(onWindows: false, saved: saved) == .destinationChanged)
    draft.headers[0].value = "Bearer x"
    #expect(draft.problem(onWindows: false, saved: saved) == nil)
    draft.headers[0].key = "X-Other"
    draft.headers[0].value = ""
    #expect(draft.problem(onWindows: false, saved: saved) == .rowInvalid)
  }

  @Test func aDraftSaysWhatIsWrong() throws {
    let saved = try details()
    var draft = ToolDraft(saved)
    draft.url = "https://user:pass@a.dev/mcp"
    #expect(draft.problem(onWindows: false, saved: saved) == .invalid)
    draft.url = "https://a.dev/@owner/mcp"
    draft.headers = [.init(key: "A", value: "1"), .init(key: "a", value: "2")]
    #expect(draft.problem(onWindows: false, saved: saved) == .namesRepeat)
    draft.isURL = false
    draft.command = "npx"
    draft.env = [.init(key: "A", value: "1"), .init(key: "a", value: "2")]
    #expect(draft.problem(onWindows: false, saved: saved) == nil)
    #expect(draft.problem(onWindows: true, saved: saved) == .namesRepeat)
    draft.command = "npx "
    #expect(draft.problem(onWindows: false, saved: saved) == .invalid)
  }

  @Test func anAppsAddressFillsItsBlank() throws {
    let datadog = try #require(BotMCPApp.all.first { $0.id == "datadog" })
    #expect(datadog.address() == "https://mcp.datadoghq.com/v1/mcp")
    #expect(datadog.tag(of: "https://mcp.datadoghq.eu/v1/mcp") == "EU")
    #expect(datadog.tag(of: datadog.address()) == nil)
    let gitlab = try #require(BotMCPApp.all.first { $0.id == "gitlab" })
    #expect(gitlab.tag(of: "https://git.acme.dev/api/v4/mcp") == "git.acme.dev")
    #expect(BotMCPApp.host(typed: "http://git.acme.dev:8443/group") == "git.acme.dev:8443")
    #expect(BotMCPApp.host(typed: "git.acme.dev:8443") == "git.acme.dev:8443")
    #expect(BotMCPApp.host(typed: "ssh://git.acme.dev") == nil)
    #expect(BotMCPApp.host(typed: "  ") == "")
  }

  @Test func tickingFromAllPicksOnlyThatWorkspace() {
    let all = McpServer.Workspaces.all
    #expect(all.toggling("a", known: ["a", "b"]) == .init(later: false, on: ["a"], off: []))
    let butB = McpServer.Workspaces(later: true, on: [], off: ["b"])
    #expect(butB.toggling("b", known: ["a", "b"]) == .all)
    #expect(butB.toggling("a", known: ["a", "b"]) == .init(later: true, on: [], off: ["b", "a"]))
    #expect(butB.isAll(known: ["a"]))
    #expect(butB.settingLater(false, known: ["a", "b"]) == .init(later: false, on: ["a"], off: []))
    #expect(McpServer.Workspaces(["later": "?"]).isOn("a") == false)
  }

  @Test func aServerIsNamedByTheCatalog() throws {
    let github = try #require(
      McpServer(["id": "1", "name": "gh", "detail": "https://api.githubcopilot.com/mcp/", "transport": "http", "workspaces": ["later": true, "on": [], "off": []]]))
    #expect(github.title == "GitHub")
    #expect(github.address == "api.githubcopilot.com")
    #expect(github.fullAddress == "api.githubcopilot.com/mcp")
    let command = try #require(McpServer(["id": "2", "name": "pg", "detail": "npx -y server-postgres", "transport": "command"]))
    #expect(command.address == "npx server-postgres")
    #expect(McpCatalogEntry.filled("abc", prefix: "Bearer ") == "Bearer abc")
    #expect(McpCatalogEntry.filled("Basic abc", prefix: "Bearer ") == "Basic abc")
  }
}

@Test func reenteringSecretsReplacesEveryHeaderButKeepsOtherVariables() throws {
  let server = try #require(McpServer(["id": "1", "name": "github", "detail": "https://api.githubcopilot.com/mcp/", "transport": "http"]))
  let http = try #require(
    ToolDetails(["version": "v", "server": ["name": "github", "url": "https://api.githubcopilot.com/mcp/", "headers": [["key": "Old", "configured": true]]]]))
  let headers = http.reentering([("Authorization", "abc"), ("X-Team", "two words")], of: server)["headers"]?.arrayValue
  #expect(headers?.map { $0["key"]?.stringValue } == ["Authorization", "X-Team"])
  #expect(headers?.map { $0["value"]?.stringValue } == ["Bearer abc", "two words"])

  let command = try #require(
    ToolDetails([
      "version": "v",
      "server": ["name": "db", "command": "npx", "args": ["x"], "env": [["key": "A", "configured": true], ["key": "B", "configured": true]]],
    ]))
  let env = command.reentering([("B", "2")], of: server)["env"]?.arrayValue
  #expect(env?.first?["keep"]?.boolValue == true && env?.first?["key"] == "A")
  #expect(env?.last?["value"] == "2" && env?.count == 2)
}
