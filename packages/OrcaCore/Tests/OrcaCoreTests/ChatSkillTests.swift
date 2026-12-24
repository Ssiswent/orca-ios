import Foundation
import Testing

@testable import OrcaCore

@MainActor
@Suite struct ChatSkillTests {
  static let folders = ChatSkill.list([
    "compact": true, "roots": ["/home/"],
    "skills": [
      ["name": "review", "description": "Read a diff", "sourceKind": "home", "rootIndex": 0, "skillFilePath": "review/SKILL.md"],
      ["name": "review", "description": "Ours", "sourceKind": "repo", "skillFilePath": "/w/review/SKILL.md"],
      ["name": "two words", "sourceKind": "home", "skillFilePath": "/x/SKILL.md", "directoryPath": "two-words"],
      ["name": "lost", "sourceKind": "home", "rootIndex": 9, "skillFilePath": "x"],
    ],
  ])

  static func command(_ fields: JSONValue) -> ChatCommand { ChatCommand(fields)! }

  @Test func foldersOfferEachNameOnceFromTheNearestScope() {
    let menu = ChatSkill.menu(reported: nil, scanned: Self.folders, agent: "claude")
    #expect(menu.map(\.token) == ["/review", "/two-words"])
    #expect(menu[0].description == "Ours")
    #expect(ChatSkill.menu(reported: nil, scanned: Self.folders, agent: "pi").map(\.token) == ["/skill:review", "/skill:two-words"])
  }

  @Test func aSessionsReportReplacesTheFoldersUnlessItLeavesSkillsOut() {
    let report = [Self.command(["name": "deploy", "kind": "skill", "path": "/s/deploy/SKILL.md"]), Self.command(["name": "help", "kind": "command"])]
    let codex = ChatSkill.menu(reported: report, scanned: Self.folders, agent: "codex")
    #expect(codex.map(\.token) == ["$deploy"])
    #expect(codex[0].path == "/s/deploy/SKILL.md")
    let opencode = ChatSkill.menu(reported: report, scanned: Self.folders, agent: "opencode")
    #expect(opencode.map(\.name) == ["review", "two-words", "deploy"])
    #expect(opencode[0].path == nil)
  }

  @Test func aShellWordNeverMeetsADescription() {
    let menu = ChatSkill.menu(reported: nil, scanned: Self.folders, agent: "codex")
    #expect(ChatSkill.matching("our", in: menu, descriptions: false).isEmpty)
    #expect(ChatSkill.matching("our", in: menu, descriptions: true).map(\.name) == ["review"])
    #expect(ChatSkill.matching("wor", in: menu, descriptions: false).map(\.name) == ["two-words"])
  }
}
