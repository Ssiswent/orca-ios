import CryptoKit
import Foundation
import Testing

@testable import OrcaCore

struct HostNotificationsTests {
  private static func alert(_ fields: [String: JSONValue] = [:]) -> HostAlert? {
    var json: [String: JSONValue] = [
      "type": "notification", "source": "agent-task-complete", "title": "Claude", "body": "Done", "notificationId": "n1",
      "notificationEpoch": "e1", "notificationSeq": 4,
    ]
    json.merge(fields) { $1 }
    return HostAlert(.object(json))
  }

  @Test func namesTheDesktopAsItsPushesDo() {
    let key = Data(repeating: 7, count: 32)
    let digest = Data(SHA256.hash(data: key)).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    #expect(HostFingerprint.derive(publicKeyB64: key.base64EncodedString()) == String(digest.prefix(16)))
    #expect(HostFingerprint.derive(publicKeyB64: "AAAA") == nil)
  }

  @Test func anAgentAlertsWhenItStops() {
    #expect(Self.alert(["agentState": "waiting"])?.agentState == .needsInput)
    #expect(Self.alert(["agentState": "done"])?.agentState == .finished)
    #expect(Self.alert(["agentState": "working"]) == nil)
    #expect(Self.alert(["source": "test"]) == nil)
    #expect(Self.alert(["body": .string(String(repeating: "a ", count: 200))])?.body.count == 180)
  }

  @Test func filtersFollowThePhonesChoices() throws {
    let finished = try #require(Self.alert(["desktopAway": false]))
    #expect(!PushFilter(onlyWhenDesktopAway: true).allows(finished))
    #expect(PushFilter().allows(finished))
    #expect(!PushFilter(onlyWhenAgentNeedsInput: true).allows(finished))
    let bell = try #require(Self.alert(["source": "terminal-bell"]))
    #expect(PushFilter(onlyWhenAgentNeedsInput: true).allows(bell))
    #expect(!PushFilter().allows(try #require(Self.alert(["desktopAllowed": false]))))
  }

  @Test func aDismissalReachesTheRedactedPushOfTheSameAlert() throws {
    let event = HostNotificationEvent([
      "type": "dismiss", "notificationId": "n1", "notificationEpoch": "e1", "notificationSeq": 6,
    ])
    guard case .dismissed(let dismissal)? = event else {
      Issue.record("not a dismissal")
      return
    }
    let redacted = try #require(AlertIdentity.names(of: "n1").first { $0.hasPrefix("redacted:") })
    #expect(dismissal.covers(id: redacted, epoch: "e1", seq: 5))
    #expect(!dismissal.covers(id: redacted, epoch: "e1", seq: 7))
    #expect(!dismissal.covers(id: redacted, epoch: "e2", seq: 5))

    var marks = DismissalWatermarks()
    let now = Date()
    for fence in dismissal.fences { marks.remember(fence, fingerprint: "f", now: now) }
    let late = try #require(AlertIdentity(id: redacted, epoch: "e1", seq: 6))
    #expect(marks.covers(late, fingerprint: "f", now: now))
    #expect(!marks.covers(late, fingerprint: "other", now: now))
    #expect(!marks.covers(late, fingerprint: "f", now: now + 25 * 60 * 60))
  }

  @Test func aBurstAboutOneThingShowsOnce() throws {
    var cooldown = AlertCooldown()
    func at(_ ms: Double, _ worktree: String) throws -> HostAlert {
      try #require(Self.alert(["emittedAt": .number(ms), "worktreeId": .string(worktree)]))
    }
    #expect(cooldown.admits(try at(10_000, "a")))
    #expect(!cooldown.admits(try at(12_000, "a")))
    #expect(cooldown.admits(try at(12_000, "b")))
    #expect(cooldown.admits(try at(15_000, "a")))
  }

  @Test func tapsLeadToTheirPlace() {
    #expect(
      AlertDestination(worktreeId: "w", paneKey: "t:l", executionHost: nil) == .workspace(id: "w", paneKey: "t:l"))
    #expect(AlertDestination(worktreeId: "w", paneKey: "bot-group-room:g1", executionHost: nil) == .botGroup("g1"))
    #expect(AlertDestination(worktreeId: "w", paneKey: nil, executionHost: "runtime:x") == .host)
    #expect(AlertDestination(worktreeId: nil, paneKey: nil, executionHost: nil) == .host)
  }

  @Test func turningOffIsRememberedForADesktopThatIsAway() throws {
    let id = UUID()
    var state = PushRegistrations()
    state.didRegister(id)
    state.turnOff()
    var restored = try JSONDecoder().decode(PushRegistrations.self, from: JSONEncoder().encode(state))
    #expect(restored.pendingUnregister == [id])
    restored.didUnregister(id)
    #expect(restored.registered.isEmpty && restored.pendingUnregister.isEmpty)
  }
}
