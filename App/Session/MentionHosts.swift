import OrcaCore
import UIKit

/// The bots of other computers and servers under `@` (mobile-cross-host-purposes.ts): read while a list shows, kept a
/// minute, and shown as last read while their computer is away.
@MainActor
final class MentionHosts {
  static let shared = MentionHosts()

  @MainActor struct Place {
    var session: HostSession
    var scope: MentionHost.Scope
    var bots: [Bot]
    var purposes: [String: String]
    var name: String { session.name }
    var isAway: Bool
  }

  private struct Listing {
    var bots: [Bot]
    var purposes: [String: String]
    var at: Date
  }

  private static let keep: TimeInterval = 60
  private var reads: [UUID: (read: PairedServerRead, at: Date)] = [:]
  private var listings: [UUID: Listing] = [:]
  /// Also remembered when a read fails, so a list that redraws doesn't ask again at once.
  private var asked: [String: Date] = [:]
  private var reading: Set<String> = []

  private func servers(of computer: HostSession) -> [HostSession] {
    guard computer.server == nil, computer.status?.supports(HostCapability.desktopRelay) == true else { return [] }
    return computer.servers.compactMap { computer.session(forServer: $0.id) }
  }

  private func isAway(_ session: HostSession) -> Bool {
    guard let server = session.server, let computer = session.computer else { return session.connectionState != .connected }
    return computer.connectionState != .connected || computer.servers.first { $0.id == server.id }?.relay != .ready
  }

  /// Every computer this phone is paired with, the chat's first, then the servers behind it.
  private func candidates(_ host: HostSession) -> [HostSession] {
    let computer = host.computer ?? host
    let model = AppModel.shared
    let others = model.orderedHosts.compactMap { model.sessions[$0.id] }.filter { $0 !== computer && !$0.isSharedAgent }
    return [computer] + others + servers(of: computer)
  }

  private func hosts(for host: HostSession) -> [(session: HostSession, scope: MentionHost.Scope)] {
    let computer = host.computer ?? host
    let candidates = candidates(host)
    let found = MentionHost.all(
      active: host.host.id,
      activeInstallation: host.status?.installationId ?? host.server?.installationId ?? reads[host.host.id]?.read.installationId,
      environment: host.server.flatMap(\.environmentId), computer: computer.host.id,
      directKey: MentionHost.fingerprint(publicKeyB64: computer.host.publicKeyB64),
      servers: servers(of: computer).compactMap { session in
        session.server.flatMap { server in server.environmentId.map { (session.host.id, $0, server.installationId) } }
      },
      reads: candidates.compactMap { session in reads[session.host.id].map { (session.host.id, $0.read) } })
    return found.compactMap { found in candidates.first { $0.host.id == found.id }.map { ($0, found.scope) } }
  }

  /// What is known now; `changed` once more of it is.
  func places(for host: HostSession, changed: @escaping () -> Void) -> [Place] {
    guard !host.isSharedAgent else { return [] }
    // Only a chat's server, or a computer another one could be paired with, needs to ask who knows whom.
    let candidates = candidates(host)
    if candidates.count > 1 {
      for session in candidates where session.server == nil && !isAway(session) { readServers(session, changed) }
    }
    return hosts(for: host).map { session, scope in
      if !isAway(session) { readBots(session, changed) }
      let listing = listings[session.host.id]
      return Place(
        session: session, scope: scope, bots: listing?.bots ?? session.bots.bots, purposes: listing?.purposes ?? [:], isAway: isAway(session))
    }
  }

  private func readServers(_ session: HostSession, _ changed: @escaping () -> Void) {
    let id = session.host.id
    guard reads[id].map({ -$0.at.timeIntervalSinceNow > Self.keep }) ?? true else { return }
    read("servers|\(id)", changed) { [weak self] in
      guard let found = try await session.api.pairedServers() else { return false }
      let changes = self?.reads[id]?.read != found
      self?.reads[id] = (found, .now)
      return changes
    }
  }

  private func readBots(_ session: HostSession, _ changed: @escaping () -> Void) {
    let id = session.host.id
    guard listings[id].map({ -$0.at.timeIntervalSinceNow > Self.keep }) ?? true else { return }
    read("bots|\(id)", changed) { [weak self] in
      let bots = try await session.api.bots().bots
      let purposes = bots.isEmpty ? [:] : await session.api.botPurposes()
      let before = self?.listings[id]
      self?.listings[id] = Listing(bots: bots, purposes: purposes, at: .now)
      return before?.bots != bots || before?.purposes != purposes
    }
  }

  private func read(_ key: String, _ changed: @escaping () -> Void, _ work: @escaping () async throws -> Bool) {
    guard !reading.contains(key), asked[key].map({ -$0.timeIntervalSinceNow > 10 }) ?? true else { return }
    reading.insert(key)
    asked[key] = .now
    Task {
      let changes = (try? await work()) ?? false
      reading.remove(key)
      if changes { changed() }
    }
  }
}
