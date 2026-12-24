import Testing

@testable import OrcaCore

@Suite struct RepoPicturesTests {
  private let reply: JSONValue = [
    "repos": [
      ["id": "a", "displayName": "A", "repoIcon": ["type": "image", "src": "https://x/a.png"]],
      ["id": "b", "displayName": "B", "connectionId": "my box", "repoIcon": ["type": "image", "src": "https://x/b.png"]],
      ["id": "c", "displayName": "C", "repoIcon": ["type": "emoji", "emoji": "🐳"]],
    ],
    "repoIconIds": ["local|a": "i1", "ssh:my%20box|b": "i2"],
  ]

  @Test func asksForLinkedPicturesByTheirHost() { #expect(RepoPictures.linked(reply) == ["i1", "i2"]) }

  @Test func putsAReadPictureInPlaceOfItsLink() {
    let filled = RepoPictures.fill(reply, from: ["i1": "data:image/png;base64,AA", "i2": nil])
    #expect(filled["repos"]?.arrayValue?.map { $0["repoIcon"]?["src"]?.stringValue } == ["data:image/png;base64,AA", "https://x/b.png", nil])
    #expect(RepoPictures.linked(filled) == ["i2"])
  }
}
