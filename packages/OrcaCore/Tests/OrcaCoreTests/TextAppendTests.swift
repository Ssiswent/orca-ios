import Testing

@testable import OrcaCore

private func reply(_ id: String, _ text: String, append: JSONValue? = nil, done: Bool = false) -> JSONValue {
  var body: [String: JSONValue] = ["kind": "message", "role": "assistant", "blocks": [["type": "text", "text": .string(text)]]]
  if done { body["completedAt"] = 1 }
  var item: [String: JSONValue] = ["itemId": .string(id), "body": .object(body)]
  item["textAppend"] = append
  return .object(item)
}

private func batch(_ items: [JSONValue], removed: [JSONValue] = [], epoch: String = "e") -> JSONValue {
  ["type": "batch", "batch": ["cursor": ["epoch": .string(epoch)], "items": .array(items), "removedItemIds": .array(removed)]]
}

private func text(_ frame: JSONValue?, _ index: Int = 0) -> String? {
  let body = frame?["batch"]?["items"]?[index]?["body"]
  return body?["output"]?["head"]?.stringValue ?? body?["blocks"]?[0]?["text"]?.stringValue
}

@Suite struct TextAppendTests {
  private func reader(_ items: [JSONValue], toolOutput: Bool = true) -> TextAppendReader {
    var reader = TextAppendReader(toolOutput: toolOutput)
    _ = reader.read(["type": "snapshot", "page": ["epoch": "e", "items": .array(items)]])
    return reader
  }

  @Test func putsAGrowingReplyBackTogether() {
    var stream = reader([reply("a", "你好😀")])
    let next = stream.read(batch([reply("a", "", append: ["from": 4, "text": " there"])]))
    #expect(text(next) == "你好😀 there")
    #expect(next?["batch"]?["items"]?[0]?["textAppend"] == nil)
    #expect(text(stream.read(batch([reply("a", "", append: ["from": 10, "text": "!"])]))) == "你好😀 there!")
  }

  @Test func growsAToolCallsOutput() {
    let call: (String, JSONValue?) -> JSONValue = { head, append in
      var item: [String: JSONValue] = [
        "itemId": "t", "body": ["kind": "tool-call", "state": "running", "output": ["head": .string(head)]],
      ]
      item["textAppend"] = append
      return .object(item)
    }
    var stream = reader([call("one\n", nil)])
    #expect(text(stream.read(batch([call("", ["from": 4, "text": "two"])]))) == "one\ntwo")
  }

  @Test func asksForANewStreamWhenItLostThePlace() {
    var stream = reader([reply("a", "hey")])
    #expect(stream.read(batch([reply("a", "", append: ["from": 9, "text": "x"])])) == nil)
    var removed = reader([reply("a", "hey")])
    #expect(removed.read(batch([], removed: ["a"])) != nil)
    #expect(removed.read(batch([reply("a", "", append: ["from": 3, "text": "x"])])) == nil)
    var renumbered = reader([reply("a", "hey")])
    #expect(renumbered.read(batch([reply("a", "", append: ["from": 3, "text": "x"])], epoch: "f")) == nil)
    var finished = reader([reply("a", "hey", done: true)])
    #expect(finished.read(batch([reply("a", "", append: ["from": 3, "text": "x"])])) == nil)
  }

  @Test func forgetsTheOldestAsTheHostDoes() {
    var stream = reader((0..<9).map { reply("r\($0)", "x") }, toolOutput: false)
    #expect(stream.read(batch([reply("r1", "", append: ["from": 1, "text": "y"])])) != nil)
    #expect(stream.read(batch([reply("r0", "", append: ["from": 1, "text": "y"])])) == nil)
  }
}
