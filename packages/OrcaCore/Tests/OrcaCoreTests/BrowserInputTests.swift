import Foundation
import Testing

@testable import OrcaCore

@MainActor @Suite struct BrowserInputTests {
  private func text(_ steps: [BrowserInputStep]) -> [String] {
    steps.map {
      switch $0 {
      case .text(let text): text
      case .key(let key): "<\(key)>"
      case .run: "run"
      }
    }
  }

  @Test func typingIsTheDifferenceBetweenTwoTexts() {
    #expect(text(BrowserTyping.steps(from: "hel", to: "hello")) == ["lo"])
    #expect(text(BrowserTyping.steps(from: "teh", to: "the")) == ["<Backspace>", "<Backspace>", "he"])
    #expect(text(BrowserTyping.steps(from: "a👨‍👩‍👧", to: "a")) == ["<Backspace>"])
    #expect(text(BrowserTyping.steps(from: "👍", to: "👍🏽")) == ["<Backspace>", "👍🏽"])
    #expect(text(BrowserTyping.steps(from: "你好", to: "你好")).isEmpty)
  }

  @Test func inputStaysInOrderAndDropsTypingAfterALoss() async {
    var sent: [String] = []
    var refuses = false
    var lost = 0
    let queue = BrowserInputQueue { step in
      try? await Task.sleep(for: .milliseconds(5))
      if case .text(let text) = step { sent.append(text) }
      return !refuses
    }
    queue.onTypingLost = { lost += 1 }
    let done = AsyncStream<Void>.makeStream()
    queue.add([.text("a")])
    queue.add([.text("b")])
    queue.add([.text("c"), .run { done.continuation.yield() }])
    var ends = done.stream.makeAsyncIterator()
    await ends.next()
    #expect(sent.joined() == "abc")
    refuses = true
    sent = []
    queue.add([.text("x"), .key("Tab"), .text("y"), .run { done.continuation.yield() }])
    await ends.next()
    #expect(sent == ["x"] && lost == 1)
  }

  @Test func wheelCarriesWhatRoundingLeaves() {
    var batch = BrowserWheelBatch()
    batch.add(dx: 0, dy: 5.6)
    #expect(batch.take(least: 8) == nil)
    batch.add(dx: 0, dy: 5.6)
    #expect(batch.take(least: 8)?.dy == 11)
    batch.add(dx: 0, dy: 7.9)
    #expect(batch.take(least: 8)?.dy == 8)
  }

  @Test func promptsParseAndAnswerInTheHostsWords() {
    let event = BrowserScreencastEvent([
      "type": "pagePrompt",
      "request": ["requestId": "r", "kind": "http-auth", "details": ["origin": "https://a.b", "retry": true]],
    ])
    guard case .pagePrompt(let prompt) = event else {
      Issue.record("not a prompt")
      return
    }
    #expect(prompt.kind == .signIn(origin: "https://a.b", retry: true))
    #expect(prompt.wire(.credentials(username: "u", password: "p")) == ["username": "u", "password": "p"])
    #expect(prompt.wire(.no) == .null)
    #expect(BrowserScreencastEvent(["type": "pagePrompt", "request": ["requestId": "r", "kind": "new"]]) == .other)
  }

  @Test func addressesReadAsTheirSite() {
    #expect(BrowserURL.label("https://www.example.com/a?b")?.text == "example.com")
    #expect(BrowserURL.label("http://localhost:3000/")?.text == "localhost:3000")
    #expect(BrowserURL.label("about:blank") == nil)
    #expect(BrowserURL.isLoopback("http://127.0.0.1:8080") && !BrowserURL.isLoopback("https://example.com"))
    #expect(BrowserURL.opensOnPhone("https://example.com") && !BrowserURL.opensOnPhone("http://192.168.1.2"))
  }
}
