import Observation
import OrcaCore
import UIKit

/// Which desktops can list published artifacts, asked of each once a connection (artifacts/use-artifact-hosts.ts).
@MainActor
@Observable
final class ArtifactHosts {
  static let shared = ArtifactHosts()

  private var available: Set<UUID> = []
  /// The connection each answer came over.
  @ObservationIgnored private var checked: [UUID: Date] = [:]

  private init() {}

  /// The connected desktops that said yes.
  var sessions: [HostSession] {
    AppModel.shared.orderedHosts.compactMap { AppModel.shared.session(for: $0.id) }
      .filter { $0.connectionState == .connected && available.contains($0.host.id) }
  }

  /// Asks desktops not asked on their current connection, or every one with `force`.
  func check(force: Bool = false) async {
    let sessions = AppModel.shared.sessions.values.filter {
      $0.connectionState == .connected && (force || checked[$0.host.id] != $0.lastConnectedAt)
    }
    let checks = sessions.map { session in Task { await check(session) } }
    for check in checks { _ = await check.value }
  }

  /// nil when the desktop didn't answer.
  @discardableResult
  func check(_ session: HostSession) async -> Bool? {
    let id = session.host.id
    let connection = session.lastConnectedAt
    checked[id] = connection
    guard let answer = try? await session.api.artifactsAvailable(), session.lastConnectedAt == connection else { return nil }
    if answer != available.contains(id) {
      if answer { available.insert(id) } else { available.remove(id) }
    }
    return answer
  }

  /// The answer in hand is about the connection in use.
  func isCurrent(_ session: HostSession) -> Bool {
    available.contains(session.host.id) && checked[session.host.id] == session.lastConnectedAt
  }
}
