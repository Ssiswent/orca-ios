import Foundation
import Testing

@testable import OrcaCore

@Suite struct SessionTabWritesTests {
  @Test func namesAChatAsTheHostStoresIt() {
    #expect(normalizedChatName("  Fix\n the\tbuild  ") == "Fix the build")
    #expect(normalizedChatName("a\u{200B}b") == "a b")
    #expect(normalizedChatName("👩\u{200D}💻") == "👩\u{200D}💻")
    #expect(normalizedChatName(" \n ") == nil)
    #expect(normalizedChatName(String(repeating: "x", count: 300))?.count == 200)
  }

  @Test func countsDownToAWorkersClose() {
    let reply = WorkerAutoClose(["autoClose": ["kept": false, "closesAt": "2026-01-01T00:02:00.000Z"]])!
    let now = Date(timeIntervalSince1970: 1_767_225_600)
    #expect(WorkerAutoClose.countdown(to: reply.closesAt!, now: now) == "2:00")
    #expect(WorkerAutoClose.countdown(to: reply.closesAt!, now: now.addingTimeInterval(110.4)) == "0:10")
    #expect(WorkerAutoClose.countdown(to: reply.closesAt!, now: now.addingTimeInterval(500)) == "0:00")
    #expect(!reply.isBound && !reply.kept)
    #expect(WorkerAutoClose(["autoClose": nil]) == nil)
    #expect(WorkerAutoClose(["autoClose": ["kept": true]]) == .keptOpen)
  }

  @Test func dropsADraftOnlyWhenTheChatEnded() {
    #expect(!TabCloseReply(["closed": true]).retired)
    #expect(TabCloseReply(["closed": true, "retirementConfirmed": true]).retired)
    #expect(!TabCloseReply(["refused": true]).closed)
  }

  @Test func picksChatOrCLIAsTheSwitchAndTheHostSay() {
    var agents = NewTabAgents(clis: ["claude", "aider"], chats: ["claude"], defaults: .unset, hostsChats: true)
    #expect(agents.surface(picked: nil) == .chat)
    #expect(agents.asChat("claude", picked: nil) == true)
    #expect(agents.asChat("aider", picked: .chat) == false)
    #expect(agents.asChat("claude", picked: .terminal) == false)
    agents.defaults = .set(chatFirst: false, agents: ["claude": true])
    agents.chats = nil
    #expect(agents.surface(picked: nil) == nil)
    #expect(agents.asChat("claude", picked: nil) == nil)
    agents.defaults = .unknown
    #expect(!agents.offersSurface && agents.asChat("claude", picked: .chat) == nil)
    agents.chatOnly = ["dsh"]
    #expect(agents.asChat("dsh", picked: .terminal) == true)
  }

  @Test func readsTheHostsChatDefaults() {
    #expect(HostChatDefaults(settings: [:]) == .unknown)
    #expect(HostChatDefaults(settings: ["nativeChatDefaults": nil]) == .unset)
    #expect(
      HostChatDefaults(settings: ["nativeChatDefaults": ["agentDefaultSurface": "chat", "nativeChatProviders": ["codex": false]]])
        == .set(chatFirst: true, agents: ["codex": false]))
  }

  @Test func findsALaunchByItsReservedIds() {
    let old = AgentLaunchReservation(agent: "claude", capabilities: [])
    #expect(old.sessionId.hasPrefix("claude_") && !old.sessionId.contains("-"))
    let plain = AgentLaunchReservation(agent: "claude", capabilities: [HostCapability.launchPlainSessionId])
    var tabs = SessionTabs()
    #expect(plain.tab(in: tabs) == nil)
    tabs.tabs = [
      SessionTab(["id": "c", "type": "agent-session", "title": "", "sessionId": .string(plain.sessionId), "agent": "claude"])!,
      SessionTab(["id": "p", "type": "terminal", "title": "", "parentTabId": .string(old.tabId), "leafId": .string(old.leafId)])!,
    ]
    #expect(plain.tab(in: tabs)?.id == "c")
    #expect(old.tab(in: tabs)?.id == "p")
  }
}
