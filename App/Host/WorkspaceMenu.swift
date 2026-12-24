import OrcaCore
import UIKit

/// A workspace row's long-press menu and swipes (use-workspace-row-menu-actions.ts), the same wherever a row is listed.
/// What can't be done to a row is left out, not greyed.
@MainActor
struct WorkspaceMenu {
  let session: HostSession
  let worktree: Worktree
  weak var presenter: UIViewController?

  private var api: HostAPI { session.api }

  private func push(_ controller: UIViewController) {
    presenter?.navigationController?.pushViewController(controller, animated: true)
  }

  /// Runs a row write, telling why when the desktop refuses it.
  private func write(_ change: @escaping (inout Worktree) -> Void, _ send: @escaping () async throws -> Void) {
    let id = worktree.id
    Task { [session] in
      do {
        try await session.edit(worktree: id, change, write: send)
      } catch let error as RPCError {
        Toast.shared.show(error.message.isEmpty ? Self.refused : error.message, kind: .error)
      } catch {
        Toast.shared.show(Self.refused, kind: .error)
      }
    }
  }

  static var refused: String {
    String(localized: "hostScreen.viewSettings.desktopRejected", defaultValue: "The desktop did not take that change.")
  }

  func toggleRead() {
    let unread = !worktree.unread
    write({ $0.unread = unread }) { [api, worktree] in
      try await api.setUnread(unread, worktree: worktree.selector, acknowledge: !unread)
    }
  }

  func togglePin() {
    let pinned = !worktree.isPinned
    write({ $0.isPinned = pinned }) { [api, worktree] in try await api.setPinned(pinned, worktree: worktree.selector) }
  }

  private var readTitle: String {
    worktree.unread
      ? String(localized: "hostScreen.hostScreenOverlays.markRead", defaultValue: "Mark as read")
      : String(localized: "hostScreen.hostScreenOverlays.markUnread", defaultValue: "Mark as unread")
  }

  private var pinTitle: String {
    worktree.isPinned
      ? String(localized: "hostScreen.hostScreenOverlays.unpin", defaultValue: "Unpin")
      : String(localized: "hostScreen.hostScreenOverlays.pin", defaultValue: "Pin")
  }

  // MARK: Swipe

  func swipeActions() -> UISwipeActionsConfiguration? {
    guard !worktree.isFolderWorkspace, session.connectionState != .authFailed else { return nil }
    let read = UIContextualAction(
      style: .normal,
      title: worktree.unread
        ? String(localized: "agents.swipe.read", defaultValue: "Read")
        : String(localized: "agents.swipe.unread", defaultValue: "Unread")
    ) { _, _, done in
      toggleRead()
      done(true)
    }
    read.image = (worktree.unread ? Lucide.eye : Lucide.eyeOff).image(size: 20)
    read.backgroundColor = Palette.accentBlue
    let pin = UIContextualAction(style: .normal, title: pinTitle) { _, _, done in
      togglePin()
      done(true)
    }
    pin.image = (worktree.isPinned ? Lucide.pinOff : Lucide.pin).image(size: 20)
    pin.backgroundColor = Palette.textMuted
    let actions = UISwipeActionsConfiguration(actions: [read, pin])
    actions.performsFirstActionWithFullSwipe = false
    return actions
  }

  // MARK: Menu

  func menu() -> UIMenu {
    var groups = [inline(details()), inline(openActions()), inline(toggles()), inline(changes()), inline(endings())]
    groups.removeAll { $0.children.isEmpty }
    let branch = worktree.branch.replacingOccurrences(of: "refs/heads/", with: "")
    let subject = [worktree.repo, branch == worktree.displayName ? "" : branch].filter { !$0.isEmpty }.joined(separator: " · ")
    return UIMenu(title: [worktree.displayName, subject].filter { !$0.isEmpty }.joined(separator: "\n"), children: groups)
  }

  private func inline(_ children: [UIMenuElement]) -> UIMenu { UIMenu(options: .displayInline, children: children) }

  private func action(
    _ title: String, _ icon: Lucide, subtitle: String? = nil, attributes: UIMenuElement.Attributes = [],
    _ run: @escaping () -> Void
  ) -> UIAction {
    UIAction(title: title, subtitle: subtitle, image: icon.image(size: 18), attributes: attributes) { _ in run() }
  }

  /// Linked items, where it came from and its notes (workspace-details-model.ts).
  private func details() -> [UIMenuElement] {
    var rows: [UIMenuElement] = worktree.links.map { link in
      let pr = worktree.linkedPR.flatMap { link.provider == "github" && link.type == "pr" && link.number == $0.number ? $0 : nil }
      var facts = [link.title == nil ? nil : link.label]
      if let pr {
        facts.append(PullRequestGlyph.label(pr.state))
        if pr.state == "open" { facts.append(Self.checksLabel(pr.checksStatus)) }
      } else {
        facts.append(["github": "GitHub", "gitlab": "GitLab", "linear": "Linear", "jira": "Jira"][link.provider] ?? link.provider)
      }
      let icon = link.type == "issue" ? Lucide.circleDot : PullRequestGlyph.icon(pr?.state ?? "open")
      let url = link.url.flatMap(URL.init(string:))
      return action(
        link.title ?? link.label, icon, subtitle: facts.compactMap { $0 }.joined(separator: " · "),
        attributes: url == nil ? .disabled : []
      ) {
        if let url { UIApplication.shared.open(url) }
      }
    }
    if worktree.automationCreated {
      rows.append(
        action(
          worktree.automationName.map {
            String(
              format: String(
                localized: "hostScreen.workspaceDetailsSheet.createdByNamedAutomation",
                defaultValue: "Created by automation “%1$@”"), $0)
          } ?? String(localized: "hostScreen.workspaceDetailsSheet.createdByAutomation", defaultValue: "Created by automation"),
          .calendarClock, attributes: .disabled) {})
    } else if worktree.cliCreated {
      rows.append(
        action(
          String(localized: "hostScreen.workspaceDetailsSheet.createdFromCli", defaultValue: "Created from Orca CLI"), .terminal,
          attributes: .disabled) {})
    }
    let notes = worktree.comment.trimmingCharacters(in: .whitespacesAndNewlines)
    if !notes.isEmpty {
      rows.append(
        action(
          String(localized: "hostScreen.workspaceOptionControls.notes", defaultValue: "Notes"), .stickyNote, subtitle: notes
        ) {
          let alert = UIAlertController(
            title: String(localized: "hostScreen.workspaceOptionControls.notes", defaultValue: "Notes"), message: notes,
            preferredStyle: .alert)
          alert.addAction(
            UIAlertAction(title: String(localized: "common.copy", defaultValue: "Copy"), style: .default) { _ in
              UIPasteboard.general.string = notes
            })
          alert.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .cancel))
          presenter?.topPresenter.present(alert, animated: true)
        })
    }
    return rows
  }

  private static func checksLabel(_ status: String?) -> String? {
    switch status {
    case "success": String(localized: "hostScreen.workspaceDetailsSheet.checksPassing", defaultValue: "Checks: Passing")
    case "failure": String(localized: "hostScreen.workspaceDetailsSheet.checksFailing", defaultValue: "Checks: Failing")
    case "pending": String(localized: "hostScreen.workspaceDetailsSheet.checksPending", defaultValue: "Checks: Pending")
    default: nil
    }
  }

  /// The pages about a workspace, and handing one of its past sessions to another agent.
  private func openActions() -> [UIMenuElement] {
    let (session, worktree) = (session, worktree)
    var actions: [UIMenuElement] = [
      action(String(localized: "agentHistory.worktreeNavigationActions.sourceControl", defaultValue: "Source control"), .gitBranch) {
        push(FolderSourceControlViewController.page(session: session, worktreeId: worktree.id))
      }
    ]
    if session.status?.supports(HostAPI.agentHistoryCapability) == true {
      actions.append(
        action(
          String(localized: "agentHistory.worktreeNavigationActions.agentSessionHistory", defaultValue: "Agent history"), .history
        ) { push(AgentHistoryViewController(session: session, worktreeId: worktree.id)) })
    }
    // One Hand off: to an agent, picked from the history, or to a bot, which takes the whole workspace.
    let title = String(localized: "hostScreen.hostScreenOverlays.handOff", defaultValue: "Hand off")
    var choices: [UIAction] = []
    if AgentHistoryActions.canHandOff(session.status) {
      choices.append(
        action(String(localized: "hostScreen.hostScreenOverlays.handOffToAgent", defaultValue: "To an agent"), .squareTerminal) {
          push(AgentHistoryViewController(session: session, worktreeId: worktree.id, mode: .pickHandoff))
        })
    }
    if session.bots.enabled, !worktree.isFolderWorkspace, worktree.hostId?.hasPrefix("runtime:") != true {
      choices.append(
        action(String(localized: "hostScreen.hostScreenOverlays.handOffToBot", defaultValue: "To a bot"), .bot) {
          presenter?.topPresenter.present(
            HandToBotViewController.sheet(session: session, worktree: worktree) { bot, sessionId in
              push(SessionViewController(session: session, worktreeId: bot.homeWorktreeId, sessionId: sessionId))
            }, animated: true)
        })
    }
    if choices.count > 1 {
      actions.append(UIMenu(title: title, image: Lucide.bot.image(size: 18), children: choices))
    } else if let only = choices.first {
      only.title = title
      actions.append(only)
    }
    return actions
  }

  private func toggles() -> [UIMenuElement] {
    var actions: [UIMenuElement] = []
    if !worktree.isFolderWorkspace {
      actions.append(action(readTitle, worktree.unread ? .eye : .eyeOff) { toggleRead() })
      actions.append(action(pinTitle, worktree.isPinned ? .pinOff : .pin) { togglePin() })
    }
    // Read each time the menu opens; a desktop too old to mute one workspace gets no row.
    let (api, id) = (api, worktree.id)
    actions.append(
      UIDeferredMenuElement.uncached { done in
        Task { @MainActor in
          guard let muted = try? await api.mutedWorkspaces() else { return done([]) }
          let isMuted = muted[id] == true
          done([
            action(
              isMuted
                ? String(localized: "hostScreen.hostScreenOverlays.unmuteNotifications", defaultValue: "Unmute notifications")
                : String(localized: "hostScreen.hostScreenOverlays.muteNotifications", defaultValue: "Mute notifications"),
              isMuted ? .bell : .bellOff
            ) {
              Task {
                do {
                  try await api.setMuted(!isMuted, worktreeId: id)
                } catch {
                  Toast.shared.show((error as? RPCError)?.message ?? Self.refused, kind: .error)
                }
              }
            }
          ])
        }
      })
    return actions
  }

  private func changes() -> [UIMenuElement] {
    let branch = worktree.branch.replacingOccurrences(of: "refs/heads/", with: "")
    var actions: [UIMenuElement] = []
    if !worktree.isFolderWorkspace {
      actions.append(action(String(localized: "hostScreen.hostScreenOverlays.rename", defaultValue: "Rename"), .pencil) { rename() })
      if worktree.hostId?.hasPrefix("runtime:") != true { actions.append(statusMenu()) }
    }
    if let keep = HostServers.keepReachable(session, presenter: { presenter }) { actions.append(keep) }
    if !branch.isEmpty {
      actions.append(
        action(String(localized: "common.copy", defaultValue: "Copy"), .copy, subtitle: branch) {
          UIPasteboard.general.string = branch
        })
    }
    return actions
  }

  private func statusMenu() -> UIMenu {
    let view = session.workspaceView
    let current = view.status(of: worktree)
    let name = view.statuses.first { $0.id == current }.map(Self.statusLabel) ?? current
    let (api, selector) = (api, worktree.selector)
    return UIMenu(
      title: String(localized: "hostScreen.hostScreenOverlays.status", defaultValue: "Status"), subtitle: name,
      image: Lucide.circleDashed.image(size: 18), options: .singleSelection,
      children: view.statuses.map { status in
        UIAction(title: Self.statusLabel(status), state: status.id == current ? .on : .off) { _ in
          write({ $0.workspaceStatus = status.id }) { try await api.setStatus(status.id, worktree: selector) }
        }
      })
  }

  /// Orca's own statuses are translated; names set on the desktop stay as written (workspace-status-label.ts).
  static func statusLabel(_ status: (id: String, label: String)) -> String {
    let label = status.label.trimmingCharacters(in: .whitespaces)
    guard let shipped = WorkspaceView.defaultStatuses.first(where: { $0.id == status.id }),
      label.isEmpty || label.lowercased() == shipped.label.lowercased()
    else { return status.label }
    switch status.id {
    case "todo": return String(localized: "worktree.workspaceStatus.todo", defaultValue: "Todo")
    case "in-progress": return String(localized: "worktree.workspaceStatus.inProgress", defaultValue: "In progress")
    case "in-review": return String(localized: "worktree.workspaceStatus.inReview", defaultValue: "In review")
    default: return String(localized: "worktree.workspaceStatus.done", defaultValue: "Done")
    }
  }

  private func endings() -> [UIMenuElement] {
    var actions: [UIMenuElement] = []
    if worktree.hasHostSidebarActivity != false {
      let (api, selector) = (api, worktree.selector)
      actions.append(
        action(String(localized: "hostScreen.hostScreenOverlays.sleep", defaultValue: "Sleep"), .moon) {
          write({
            $0.hasHostSidebarActivity = false
            $0.sidebarStatus = nil
          }) { try await api.sleep(worktree: selector) }
        })
    }
    if !worktree.isMainWorktree {
      actions.append(
        action(
          worktree.isFolderId
            ? String(localized: "hostScreen.deleteConfirm.removeTitle", defaultValue: "Remove workspace")
            : String(localized: "common.delete", defaultValue: "Delete"), .trash2, attributes: .destructive
        ) {
          guard let presenter else { return }
          WorkspaceDeletion(session: session, worktree: worktree, from: presenter).confirm()
        })
    }
    return actions
  }

  // MARK: Rename

  /// Empty goes back to the automatic name; unchanged text isn't written, as that would pin it.
  private func rename(draft: String? = nil, failure: String? = nil) {
    let hint: String? =
      !worktree.branch.isEmpty
      ? String(localized: "hostScreen.workspaceRenameSheet.emptyUsesBranch", defaultValue: "Leave empty to use the branch name.")
      : worktree.detachedHead
        ? nil
        : String(localized: "hostScreen.workspaceRenameSheet.emptyUsesFolder", defaultValue: "Leave empty to use the folder name.")
    let alert = UIAlertController(
      title: String(localized: "hostScreen.workspaceRenameSheet.title", defaultValue: "Rename Workspace"),
      message: failure ?? hint, preferredStyle: .alert)
    alert.addTextField { field in
      field.text = draft ?? worktree.displayName
      field.placeholder = worktree.automaticName
      field.clearButtonMode = .whileEditing
      field.returnKeyType = .done
      Task { @MainActor in field.selectAll(nil) }
    }
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    let save = UIAlertAction(title: String(localized: "common.save", defaultValue: "Save"), style: .default) { [weak alert] _ in
      let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      guard name != worktree.displayName else { return }
      let shown = name.isEmpty ? worktree.automaticName : name
      Task {
        do {
          try await session.edit(worktree: worktree.id) { $0.displayName = shown } write: {
            try await api.rename(worktree: worktree.selector, to: name)
          }
        } catch {
          let reason = (error as? RPCError)?.message ?? Self.refused
          rename(
            draft: name,
            failure: String(
              format: String(
                localized: "hostScreen.workspaceRenameSheet.failed", defaultValue: "Couldn't rename the workspace. %1$@"), reason))
        }
      }
    }
    alert.addAction(save)
    alert.preferredAction = save
    presenter?.topPresenter.present(alert, animated: true)
  }
}
