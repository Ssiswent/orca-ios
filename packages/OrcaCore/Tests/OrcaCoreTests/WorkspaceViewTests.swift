import Foundation
import Testing

@testable import OrcaCore

struct WorkspaceViewTests {
  private func row(_ extra: [String: JSONValue] = [:]) -> Worktree {
    Worktree(.object(["worktreeId": "w", "repoId": "r", "repo": "orca", "displayName": "w"].merging(extra) { $1 }))!
  }

  @Test func aHostKeepingTheDevicesFilterToItselfHidesThem() {
    let other = row(["desktopOtherClient": true])
    #expect(!WorkspaceView([:]).keeps(other, knownRepoIds: ["r"]))
    #expect(WorkspaceView(["hideWorkspacesFromOtherDevices": false]).keeps(other, knownRepoIds: ["r"]))
    #expect(!WorkspaceView(["hideWorkspacesFromOtherDevices": true]).keeps(other, knownRepoIds: ["r"]))
    #expect(WorkspaceView([:]).keeps(row(), knownRepoIds: ["r"]))
    // Home's own list never defers to a desktop.
    #expect(HomeWorkspaceView(stored: HomeWorkspaceView().stored).view.keeps(other, knownRepoIds: ["r"]))
  }

  @Test func theExemptionCountsOnlyDuringASleepingSweep() {
    var view = WorkspaceView(["alwaysShowDefaultBranchWorkspace": false])
    #expect(view.activeFilterCount == 0)
    view.hideSleeping = true
    #expect(view.activeFilterCount == 2)
    #expect(view.cleared.activeFilterCount == 0)
  }
}
