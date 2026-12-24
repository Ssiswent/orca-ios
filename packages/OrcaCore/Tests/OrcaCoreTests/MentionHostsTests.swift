import Foundation
import Testing

@testable import OrcaCore

@Suite struct MentionHostsTests {
  private let mac = UUID()
  private let studio = UUID()
  private let box = UUID()
  private let vm = UUID()

  private func read(_ installation: String, _ servers: [(String, String?, Bool)] = []) -> PairedServerRead {
    .init(installationId: installation, servers: servers.map { .init(environmentId: $0.0, key: $0.1, isSupported: $0.2) })
  }

  @Test func listsTheServersOfTheChatsComputer() {
    let hosts = MentionHost.all(
      active: mac, activeInstallation: "mac", environment: nil, computer: mac, directKey: "k-mac",
      servers: [(box, "env-1", "box"), (vm, "env-2", "mac")], reads: [(studio, read("studio"))])
    #expect(hosts == [MentionHost(id: box, scope: .server("env-1"))])
  }

  @Test func aServersChatNamesTheComputersPairedWithIt() {
    let hosts = MentionHost.all(
      active: box, activeInstallation: "box", environment: "env-1", computer: mac, directKey: nil,
      servers: [(box, "env-1", "box"), (vm, "env-2", "vm")],
      reads: [(mac, read("mac", [("env-1", "k", true)])), (studio, read("studio", [("other", "k", true)])), (vm, read("vm"))])
    #expect(hosts == [MentionHost(id: mac, scope: .client("mac")), MentionHost(id: studio, scope: .client("studio"))])
  }

  @Test func aHostPairedDirectlyIsMatchedByItsKey() {
    let hosts = MentionHost.all(
      active: box, activeInstallation: "box", environment: nil, computer: box, directKey: "k", servers: [],
      reads: [(box, read("box")), (mac, read("mac", [("e", "k", true)])), (studio, read("studio", [("e", "k", false)]))])
    #expect(hosts == [MentionHost(id: mac, scope: .client("mac"))])
  }

  @Test func oneMachineIsListedOnce() {
    let hosts = MentionHost.all(
      active: mac, activeInstallation: "mac", environment: nil, computer: mac, directKey: "k",
      servers: [(box, "env-1", "box")], reads: [(studio, read("box", [("e", "k", true)]))])
    #expect(hosts.map(\.id) == [box])
  }

  @Test func spellsAKeyAsComputersDo() {
    #expect(MentionHost.fingerprint(publicKeyB64: "AAAA") == "cJ6AyISHokEeHuTfufIqhhSS0gxHZRUMDHlKvXD4FHw")
    #expect(MentionHost.fingerprint(publicKeyB64: "") == nil)
  }
}
