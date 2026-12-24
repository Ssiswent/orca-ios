import Foundation
import Testing

@testable import OrcaCore

@Suite struct SlackMirrorTests {
  private func link(_ id: String = "T1:C2:17.5:U3", _ more: [String: JSONValue] = [:]) -> JSONValue {
    var fields: [String: JSONValue] = [
      "source": "slack", "externalId": .string(id), "sessionId": "s", "bot": ["botId": "b", "kind": "bot"], "mirror": true,
    ]
    fields.merge(more) { $1 }
    return .object(fields)
  }

  @Test func itsPlaceComesFromTheIdOrBesideIt() {
    #expect(SlackMirror(link())?.url.absoluteString == "https://app.slack.com/client/T1/C2/thread/C2-17.5")
    #expect(SlackMirror(link("T1:D2:D2"))?.url.absoluteString == "https://app.slack.com/client/T1/D2")
    // A channel without a thread, and ids that would change the address.
    #expect(SlackMirror(link("T1:C2:C2")) == nil)
    #expect(SlackMirror(link("T1:C/2:17.5")) == nil)
    let place: JSONValue = ["teamId": "T1", "channelId": "C9", "threadTs": "3"]
    #expect(SlackMirror(link("opaque", ["slackPlace": place]))?.url.absoluteString == "https://app.slack.com/client/T1/C9/thread/C9-3")
    #expect(SlackMirror(link("T1:C2:1", ["bot": ["botId": "b", "kind": "bot-chat"]])) == nil)
  }

  @Test func aChannelSharedOutsideWaitsForThePerson() {
    #expect(SlackMirror(link())?.isOn == true)
    #expect(SlackMirror(link("T1:C2:1", ["mirrorExternal": true]))?.isOn == false)
    #expect(SlackMirror(link("T1:C2:1", ["mirrorExternal": true, "mirrorChosen": true]))?.isOn == true)
    #expect(SlackMirror(link("T1:C2:1", ["mirrorChosen": true, "mirrorBlocked": "not_in_channel"]))?.isOn == false)
  }

  @Test func onlyMessagesThatWentMissingAreListed() {
    let posts: JSONValue = [
      "late": ["state": "failed", "at": 3, "error": "invalid_request"], "early": ["state": "failed", "at": 1],
      "nothing": ["state": "failed", "at": 2, "error": "empty"], "sent": ["state": "posted", "at": 4],
    ]
    let mirror = SlackMirror(link("T1:C2:1", ["mirrorPosts": posts]))
    #expect(mirror?.failed.map(\.id) == ["early", "late"])
    #expect(mirror?.failed.map(\.reason) == [.other, .tooLong])
  }

  @Test func theChannelReadsAsOneName() {
    let mirror = SlackMirror(link("T1:C2:1", ["place": "<eng>\n"]))
    #expect(mirror?.channel(nil) == "#eng")
    #expect(mirror?.channel(SlackMirror.Status(["channelName": "#ops"])) == "#ops")
  }
}
