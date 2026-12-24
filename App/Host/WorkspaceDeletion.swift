import OrcaCore
import UIKit

/// Deleting a workspace (workspace-actions/use-host-worktree-delete.ts): what it throws away, the project's archive
/// script and its trust, and Delete anyway when that script fails. Kept alive by the alerts it presents.
@MainActor
final class WorkspaceDeletion {
  private let session: HostSession
  private let worktree: Worktree
  private weak var presenter: UIViewController?
  private var approvedHash: String?

  init(session: HostSession, worktree: Worktree, from presenter: UIViewController) {
    self.session = session
    self.worktree = worktree
    self.presenter = presenter
  }

  private var name: String { worktree.displayName.isEmpty ? worktree.repo : worktree.displayName }

  func confirm() {
    let folder = worktree.isFolderId
    let alert = UIAlertController(
      title: folder
        ? String(localized: "hostScreen.deleteConfirm.removeTitle", defaultValue: "Remove workspace")
        : String(localized: "common.delete", defaultValue: "Delete"),
      message: message(folder || worktree.isMainWorktree ? .none : .checking), preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    alert.addAction(
      UIAlertAction(
        title: folder
          ? String(localized: "common.remove", defaultValue: "Remove")
          : String(localized: "common.delete", defaultValue: "Delete"), style: .destructive
      ) { _ in
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        self.start(waiveFailedHook: false)
      })
    presenter?.topPresenter.present(alert, animated: true)
    Task { [weak alert, session, worktree] in
      let loss = await session.api.deleteLoss(of: worktree)
      alert?.message = self.message(loss)
    }
  }

  private func message(_ loss: WorkspaceDeleteLoss) -> String {
    var lines: [String] = []
    if worktree.isFolderId {
      lines.append(
        String(
          format: String(
            localized: "hostScreen.deleteConfirm.removeFolderMessage",
            defaultValue: "Remove \"%1$@\" from Orca? The folder on disk is kept."), name))
    } else {
      lines.append(
        String(
          format: String(localized: "hostScreen.hostScreenOverlays.deleteConfirmMessage", defaultValue: "Delete \"%1$@\" (%2$@)?"),
          name, worktree.branch.replacingOccurrences(of: "refs/heads/", with: "")))
    }
    if let environment = worktree.recipeEnvironment {
      lines.append(
        String(
          format: environment.destroys
            ? String(
              localized: "hostScreen.hostScreenOverlays.deleteDestroysEnvironment",
              defaultValue:
                "This also destroys the environment \"%1$@\" that Orca created for it, with any uncommitted work and running terminals on it."
            )
            : String(
              localized: "hostScreen.hostScreenOverlays.deleteKeepsEnvironment",
              defaultValue:
                "The environment \"%1$@\" that Orca created for it keeps running: its recipe has no destroy step."),
          environment.name))
    }
    return (lines + Self.lossLines(loss)).joined(separator: "\n\n")
  }

  static func lossLines(_ loss: WorkspaceDeleteLoss) -> [String] {
    switch loss {
    case .none: return []
    case .checking: return [String(localized: "hostScreen.deleteConfirm.checking", defaultValue: "Checking for changes…")]
    case .unchecked: return [String(localized: "hostScreen.deleteConfirm.unchecked", defaultValue: "Changes could not be checked")]
    case .known(let count, let ignored):
      var lines: [String] = []
      let changes = count > 0 ? String.localizedStringWithFormat(String(localized: "hostScreen.deleteConfirm.changes"), count) : nil
      let hasIgnored = (ignored?.count ?? 0) > 0
      if let changes {
        lines.append(
          String(
            format: hasIgnored
              ? String(
                localized: "hostScreen.deleteConfirm.changesAndIgnoredLost", defaultValue: "%1$@ and ignored files will be lost")
              : String(localized: "hostScreen.deleteConfirm.lost", defaultValue: "%1$@ will be lost"), changes))
      } else if hasIgnored {
        lines.append(String(localized: "hostScreen.deleteConfirm.ignoredLost", defaultValue: "Ignored files will be lost"))
      }
      guard let ignored else { return lines }
      let names = ignored.samplePaths.joined(separator: ", ")
      if names.isEmpty {
        if !ignored.complete {
          lines.append(
            String(localized: "hostScreen.deleteConfirm.ignoredUnchecked", defaultValue: "Ignored files could not be fully checked"))
        }
      } else if !ignored.complete {
        lines.append(String(format: String(localized: "hostScreen.deleteConfirm.ignoredNamesMore", defaultValue: "%1$@ and more"), names))
      } else if ignored.count > ignored.samplePaths.count {
        lines.append("\(names) +\(ignored.count - ignored.samplePaths.count)")
      } else {
        lines.append(names)
      }
      if ignored.archiveHookOnlyInCheckout {
        lines.append(
          String(
            localized: "hostScreen.deleteConfirm.archiveHookOnlyInCheckout",
            defaultValue: "The archive script won't run: it's in the checkout's orca.yaml, but the project root has no orca.yaml."))
      }
      return lines
    }
  }

  /// The row leaves the list at once and comes back when the delete is cancelled or refused. The script is read again
  /// every time, Delete anyway included: it may have changed since it was approved.
  private func start(waiveFailedHook: Bool) {
    session.setHidden(true, worktree: worktree.id)
    Task {
      switch await session.api.archiveHookDecision(for: worktree, repoIds: session.repos.map(\.id), approvedHash: approvedHash) {
      case .run: await remove(WorkspaceRemoval(runHooks: true, allowFailedArchiveHook: waiveFailedHook))
      case .skip: await remove(WorkspaceRemoval(runHooks: false, allowFailedArchiveHook: waiveFailedHook))
      case .ask(let prompt, let trust): ask(prompt, trust: trust, waiveFailedHook: waiveFailedHook)
      }
    }
  }

  private func ask(_ prompt: ArchiveHookPrompt, trust: OrcaHookTrust, waiveFailedHook: Bool) {
    let controller = SetupHookTrustViewController(
      prompt: .init(
        repoId: prompt.trustId, repoName: prompt.repoName, script: prompt.script,
        previouslyApproved: prompt.previouslyApproved, versionOnly: prompt.versionOnly, createdBranch: false, archive: true,
        sharedFolder: prompt.sharedFolder)
    ) { run, always in
      self.presenter?.dismiss(animated: true)
      guard run else {
        Task { await self.remove(WorkspaceRemoval(runHooks: false)) }
        return
      }
      Task {
        do {
          if prompt.versionOnly {
            _ = try await self.session.api.approveHook(
              repoId: prompt.trustId, kind: "archive", contentHash: prompt.script.contentHash)
          }
          if always { _ = try await self.session.api.approveHook(repoId: prompt.trustId, contentHash: nil) }
          self.approvedHash = prompt.script.contentHash
          await self.remove(WorkspaceRemoval(runHooks: true, allowFailedArchiveHook: waiveFailedHook))
        } catch {
          self.session.setHidden(false, worktree: self.worktree.id)
          Toast.shared.show(
            (error as? RPCError)?.message
              ?? String(localized: "hostScreen.worktreeDelete.trustArchiveScriptFailed", defaultValue: "Failed to trust archive script."),
            kind: .error)
        }
      }
    }
    controller.navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .close,
      primaryAction: UIAction { [weak controller] _ in
        self.session.setHidden(false, worktree: self.worktree.id)
        controller?.dismiss(animated: true)
      })
    let sheet = UINavigationController(rootViewController: controller)
    // Only an answer or Close ends it; a swipe would leave the row hidden.
    sheet.isModalInPresentation = true
    sheet.sheetPresentationController?.detents = [.medium(), .large()]
    guard let presenter else {
      session.setHidden(false, worktree: worktree.id)
      return
    }
    presenter.topPresenter.present(sheet, animated: true)
  }

  private func remove(_ removal: WorkspaceRemoval) async {
    do {
      try await session.api.removeWorkspace(worktree, removal)
      await session.refresh()
      session.setHidden(false, worktree: worktree.id)
    } catch {
      await session.refresh()
      session.setHidden(false, worktree: worktree.id)
      // A lost reply says nothing about the delete; the list that was just read does.
      guard let refusal = error as? RPCError else { return }
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      failed(refusal)
    }
  }

  private func failed(_ refusal: RPCError) {
    let alert = UIAlertController(
      title: String(
        format: String(localized: "hostScreen.hostScreenOverlays.deleteFailed", defaultValue: "Failed to delete \"%1$@\""), name),
      message: refusal.message, preferredStyle: .alert)
    if refusal.code == WorkspaceRemoval.archiveHookFailedCode {
      alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
      alert.addAction(
        UIAlertAction(title: String(localized: "common.delete", defaultValue: "Delete"), style: .destructive) { _ in
          self.start(waiveFailedHook: true)
        })
    } else {
      alert.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default))
    }
    presenter?.topPresenter.present(alert, animated: true)
  }
}
