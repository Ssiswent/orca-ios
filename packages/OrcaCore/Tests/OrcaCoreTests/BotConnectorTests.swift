import Foundation
import Testing

@testable import OrcaCore

@Suite struct BotConnectorTests {
  private let words = BotConnectorEntry.Words(webhooks: "Webhooks", viaComposio: "via Composio", composioApps: "Composio apps", separator: " · ")

  private func bot(_ more: [String: JSONValue]) throws -> Bot {
    try #require(Bot(.object(["id": "b1", "name": "Ada", "agent": "claude", "folderWorkspaceId": "w1"].merging(more) { $1 })))
  }

  private func slack(_ json: JSONValue) -> BotSlackStates { BotSlackStates(json) }

  @Test func listsServicesInOrder() throws {
    let bot = try bot([
      "slackApps": [["appId": "A1", "teamId": "T1"]], "slackPending": "T2",
      "linearWorkspaces": [["workspaceId": "L1", "workspaceName": "Stably", "urlKey": "stably"]],
      "telegramBots": [["telegramBotId": "9", "botUsername": "ada_bot"]], "github": ["removedInstallationIds": ["2"]], "google": true,
    ])
    var facts = BotConnectorEntry.Facts(words: words)
    facts.slack = slack([
      "state": "installed", "teamId": "T1",
      "teams": [["state": "installed", "teamId": "T1", "teamName": "Acme", "updateNeeded": true], ["state": "created", "teamId": "T2"]],
    ])
    facts.github = BotGitHubState([
      "account": ["userId": "1", "login": "ada"],
      "installations": [
        ["installationId": "1", "accountLogin": "stablyai"], ["installationId": "2", "accountLogin": "gone"],
      ],
    ])
    facts.webhooks = true
    let entries = BotConnectorEntry.all(of: bot, facts)
    #expect(entries.map(\.id) == ["slack:T1", "slack:T2", "linear:L1", "telegram:9", "github:1", "google", "webhooks"])
    #expect(entries[0].updateNeeded && entries[0].place == "Acme")
    #expect(entries[1].needsOwner && !entries[1].updateNeeded)
    #expect(!entries[2].needsOwner)  // Linear isn't read yet.
    #expect(entries[5].needsOwner)
    #expect(bot.connectorServices == ["Slack", "Linear", "Telegram", "GitHub", "Google"])
  }

  @Test func rowsOfOneServiceSayWhatTellsThemApart() throws {
    let bot = try bot([:])
    var facts = BotConnectorEntry.Facts(words: words)
    facts.composio.key = "ok"
    facts.composio.connections = [
      ComposioConnection(id: "1", app: "notion", status: "active", label: "ada@acme.com"),
      ComposioConnection(id: "2", app: "notion", status: "expired", label: "work@acme.com"),
      ComposioConnection(id: "3", app: "jira", status: "active"),
      ComposioConnection(id: "4", app: "box", status: "pending"),
    ]
    let entries = BotConnectorEntry.all(of: bot, facts)
    #expect(entries.map(\.service) == ["Notion", "Notion", "Jira"])
    #expect(entries.map(\.place) == ["ada@acme.com", "work@acme.com", nil])
    #expect(entries.map(\.needsOwner) == [false, true, false])
    // Beside the vendor's own server, "via Composio" is enough.
    facts.composio.connections.removeLast(3)
    facts.tools = [BotTool(name: "notion", detail: "https://mcp.notion.com/mcp", remote: true)]
    #expect(BotConnectorEntry.all(of: bot, facts).map(\.place) == ["via Composio", "mcp.notion.com"])
  }

  @Test func composioTroubleWithNothingKnownIsOneRow() throws {
    let bot = try bot([:])
    var facts = BotConnectorEntry.Facts(words: words)
    facts.composio.key = "rejected"
    #expect(BotConnectorEntry.all(of: bot, facts).isEmpty)
    facts.composio.added = true
    #expect(BotConnectorEntry.all(of: bot, facts).map(\.kind) == [.composioProblem(.key)])
  }

  @Test func slackPeopleOutliveTheirApp() throws {
    let member: JSONValue = ["id": "U1", "name": "Bo", "source": "slack", "workspaceId": "T1"]
    #expect(BotConnectorEntry.all(of: try bot(["members": [member]]), .init(words: words)).map(\.id) == ["slack"])
    // One waiting in the same workspace shows them already.
    #expect(try bot(["members": [member], "slackPending": "T1"]).slackPeopleOnly == false)
  }

  @Test func slackSetupGoesThroughOrcaWhereAllowed() {
    let states = slack([
      "state": "not_created",
      "viaOrca": [
        ["teamId": "T1", "teamName": "Acme", "step": "allow"], ["teamId": "T2", "step": "ready"], ["teamId": "T3", "step": "waiting"],
      ],
    ])
    #expect(states.orcaStart("T1") == .allow(teamId: "T1", teamName: "Acme", already: true))
    #expect(states.orcaStart("T2") == .adding(teamId: "T2"))
    #expect(states.orcaWorkspace()?.teamId == "T3")
    #expect(states.orcaStart("T9") == nil)
    #expect(states.setupTeamIds(known: ["T9"]) == ["T9", "T1", "T2", "T3"])
    #expect(states.orcaNext("T1") == nil)
    let own = slack(["state": "created", "teamId": "T1", "viaOrca": [["teamId": "T1", "step": "ready"]]])
    #expect(own.orcaNext("T1") == .adding(teamId: "T1"))
    let lost = slack(["state": "uncertain", "teamId": "T1", "viaOrca": [["teamId": "T1", "step": "ready"]]])
    #expect(lost.orcaStart("T1") == .lost(teamId: "T1"))
  }

  @Test func slackSaysWhenAnAdminHasToApprove() {
    // The answer carries the app's own link too, which waits for the admin.
    #expect(SlackSetUpReply(["authorizeUrl": "https://slack.com/x", "adminApproval": "needed"]) == .admin(.needed))
    #expect(SlackSetUpReply(["authorizeUrl": "https://slack.com/x", "adminApproval": "later"]) == .app(.init(authorizeUrl: "https://slack.com/x", expiresAt: nil)))
    let made = slack(["state": "created", "teamId": "T1", "viaOrca": [["teamId": "T1", "step": "allow"]]])
    #expect(made.orcaNext("T1") == nil)
    let gone = slack(["state": "created", "teamId": "T1", "viaOrca": []])
    #expect(gone.orcaNext("T1") == .adding(teamId: "T1") && gone.orcaNext("T1", hasLink: true) == nil)
  }

  @Test func tellsSlacksTwoTokensApart() {
    #expect(SlackConfigToken(" xoxe-1-abc\n") == .refresh)
    #expect(SlackConfigToken("xoxe.xoxp-1-abc") == .access)
    #expect(SlackConfigToken("xoxe-1 abc") == nil)
    #expect(SlackConfigToken("hello") == nil)
  }

  @Test func opensOnlyTheProvidersOwnPages() {
    #expect(ConnectorLink.target("https://github.com/apps/orca", on: ConnectorLink.gitHub) != nil)
    #expect(ConnectorLink.target("https://github.com.evil.dev/apps", on: ConnectorLink.gitHub) == nil)
    #expect(ConnectorLink.target("http://github.com/apps") == nil)
    #expect(ConnectorLink.target("https://me:pw@github.com/apps") == nil)
    #expect(
      ConnectorLink.googleConsole("https://console.cloud.google.com/apis?project=p", account: "a@b.c")?.absoluteString
        == "https://console.cloud.google.com/apis?project=p&authuser=a@b.c")
  }

  @Test func readsTheReturnLink() throws {
    let token = String(repeating: "a", count: 43)
    func read(_ text: String) -> ConnectorReturnLink? { URL(string: text).flatMap(ConnectorReturnLink.init) }
    let link = try #require(read("orca://linear/link?t=\(token)"))
    #expect(link.source == "linear" && link.redeemable)
    #expect(read("orca://linear/link?t=short")?.redeemable == false)
    #expect(read("orca://bot/link?t=\(token)") == nil)
  }

  @Test func googleServicesGroupAtTheirWorst() {
    let status = GoogleStatus([
      "client": ["clientId": "c", "projectId": "p"], "defaultAccount": .null,
      "accounts": [
        [
          "email": "a@b.c",
          "services": [
            ["service": "gmail", "state": "ready"], ["service": "drive", "state": "ready"], ["service": "docs", "state": "api-disabled"],
            ["service": "contacts", "state": "ready"], ["service": "tasks", "state": "error"],
          ],
        ], ["email": "d@e.f", "status": "reconnect", "services": []],
      ],
    ])
    #expect(status.accounts[0].uses.map(\.key) == ["gmail", "files"])
    #expect(status.accounts[0].problems == 1)
    #expect(status.accounts[0].choices == ["gmail", "files"])
    #expect(status.defaultAccount == .unset && status.used == nil)
    #expect(status.hostState == .connected)
    #expect(status.exportFileName == "p-google-app.orca.json")
    #expect(GoogleStatus(["accounts": []]).hostState == .noApp)
    #expect(GoogleStatus([:]).defaultAccount == .unsupported)
  }

  @Test func readsAWebhook() throws {
    let hook = try #require(
      Webhook([
        "hookId": "h", "botId": "b1", "state": "live", "url": "https://x/h", "adapter": "sentry", "lastCall": ["at": 5, "signatureValid": true],
        "host": "online", "automationName": "Triage", "resultsTo": ["channel": "C1", "label": "#ops"],
        "filters": ["where": [["path": "level", "op": "in", "values": ["error", "fatal"]], ["path": "x", "op": "new"]], "pick": ["title"]],
        "pendingCalls": 2, "keyGeneration": 1,
      ]))
    #expect(hook.resultsTo == .place("#ops"))
    #expect(hook.clauses == [.init(path: "level", test: .isOne, values: ["error", "fatal"])])
    #expect(hook.quotes == ["title"] && hook.sender?.generates == false)
    #expect(WebhookCall(["kind": "call", "state": "invented", "receivedAt": 1]) == nil)
    #expect(WebhookCall(["kind": "duplicate", "minute": 60, "count": 3]) == .rollUp(kind: "duplicate", minute: 60, count: 3))
  }
}
