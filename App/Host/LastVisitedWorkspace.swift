import Foundation
import OrcaCore

/// The workspace this phone last opened on each computer (last-visited-worktree-by-host.ts).
@MainActor
enum LastVisitedWorkspace {
  private static func key(_ session: HostSession) -> String { "orca.lastWorkspace.\(session.host.id.uuidString)" }

  static func record(_ worktreeId: String, on session: HostSession) {
    // Bots' homes and the floating workspace are not in the list this points into.
    guard worktreeId != "global-floating-terminal", !session.bots.bots.contains(where: { $0.homeWorktreeId == worktreeId }) else {
      return
    }
    UserDefaults.standard.set(worktreeId, forKey: key(session))
    // A server's workspaces are listed on its computer's page too.
    UserDefaults.standard.set(worktreeId, forKey: listKey(session.computer ?? session))
  }

  private static func listKey(_ session: HostSession) -> String { "orca.lastWorkspace.list.\(session.host.id.uuidString)" }

  /// The one last opened from this computer's list, its servers' included.
  static func inList(of session: HostSession) -> String? { UserDefaults.standard.string(forKey: listKey(session)) ?? id(on: session) }

  static func id(on session: HostSession) -> String? { UserDefaults.standard.string(forKey: key(session)) }
}
