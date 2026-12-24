import Testing

@testable import OrcaCore

@Suite struct BotMentionTests {
  @Test(arguments: [
    BotMention(name: "Eng", id: "a-1"),
    BotMention(name: "Eng [x] \\ y", id: "a-1", chatId: "chat_9"),
    BotMention(name: "Eng", id: "a", server: "box (home)!"),
    BotMention(name: "Eng", id: "a", client: "inst-1"),
  ])
  func tokenReadsBack(_ mention: BotMention) {
    let found = BotMention.all(in: "ask \(mention.token) now")
    #expect(found.map(\.mention) == [mention])
  }

  @Test func writesWhatTheHostReads() {
    #expect(BotMention(name: "Eng", id: "a", chatId: "c1").token == "[Bot: Eng](bot-chat:a/c1)")
    #expect(BotMention(name: "Eng", id: "a", server: "x (y)").token == "[Bot: Eng](bot:a@x%20%28y%29)")
  }

  @Test func readsAsNames() {
    #expect(BotMention.plain("hi [Bot: Eng](bot:a), see [Bot: Ops](bot-chat:b/12345678)") == "hi @Eng, see @Ops › chat 123456")
    #expect(BotMention.plain("[Bot: Eng](https://x)") == "[Bot: Eng](https://x)")
    // A server id not written as we write it stays plain text.
    #expect(BotMention.all(in: "[Bot: Eng](bot:a@%7e)").isEmpty)
  }

  private var ranking: MentionRanking {
    MentionRanking([
      .init(key: "neil", name: "Eng - Neil"), .init(key: "eng", name: "Eng", detail: "Reviews pull requests (PR)"),
      .init(key: "ops", name: "Ops Eng"), .init(key: "old", name: "Engine", isAvailable: false), .init(key: "zh", name: "发版助手"),
    ])
  }

  @Test func ranksNames() {
    #expect(ranking.matches("eng").keys == ["eng", "neil", "ops", "old"])
    #expect(ranking.matches("engn").keys == ["neil"])
    #expect(ranking.matches("eng ne").keys == ["neil"])
    #expect(ranking.matches("助手").keys == ["zh"])
    #expect(ranking.matches("pr").keys == ["eng"])
    #expect(ranking.matches("./src").keys.isEmpty)
  }

  @Test func recentOnesLead() {
    let shown = ranking.matches("", recent: ["ops", "old", "neil"])
    #expect(shown.recentCount == 2)
    #expect(shown.keys.prefix(2) == ["ops", "neil"])
    #expect(shown.keys.last == "old")
  }

  @Test func aSpaceKeepsAnUnfinishedName() {
    #expect(ranking.keepsOpen("eng n"))
    #expect(!ranking.keepsOpen("eng "))
    #expect(!ranking.keepsOpen("hello there"))
  }

  @Test func offersChatsThatTakeMail() {
    #expect(BotMentionChat(["id": "a", "closed": true]) == nil)
    #expect(BotMentionChat(["id": "a", "self": true]) == nil)
    let chats = [BotMentionChat(["id": "a", "title": "Fix login", "lastSaid": "Done"]), BotMentionChat(["id": "b", "title": "Other"])].compactMap(\.self)
    #expect(BotMentionChat.matching("done fix", in: chats) { $0.title ?? "" }.map(\.id) == ["a"])
  }
}
