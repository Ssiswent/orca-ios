import OrcaCore
import UIKit

/// Writing review notes and handing them to an agent (use-mobile-diff-review-comment-actions.ts,
/// use-mobile-diff-review-send-actions.ts).
extension GitDiffViewController {
  /// What the user typed for a range and didn't send, by workspace; kept until the app closes.
  private static var rangeDrafts: [String: String] = [:]

  private static func saveMessage(_ error: Error) -> String {
    switch error {
    case WorkspaceReview.SaveError.notLoaded:
      String(localized: "session.diffReviewLoaders.reviewNotesLoadFailed", defaultValue: "Unable to load review notes")
    case WorkspaceReview.SaveError.noteDropped:
      String(localized: "session.useDiffReviewCommentActions.saveStateFailed", defaultValue: "Failed to save review state")
    default:
      (error as? RPCError)?.message
        ?? String(localized: "session.useDiffReviewCommentActions.saveFailed", defaultValue: "Failed to save review")
    }
  }

  /// Saves a change whose result is already on show; the review takes it back if the host refuses.
  func saveNotes(_ change: @escaping (WorkspaceReview) async throws -> Void) {
    let review = review
    Task {
      do { try await change(review) } catch { Toast.shared.show(Self.saveMessage(error), kind: .error) }
    }
  }

  // MARK: Composing

  func composeNote(on file: ReviewFile, contentId: String?) {
    let review = review
    let worktreeId = worktreeId
    let sheet = PullRequestTextSheet(
      title: String(localized: "components.diffReviewDrawers.fileNote", defaultValue: "File note"),
      placeholder: String(localized: "components.diffReviewDrawers.reviewNote", defaultValue: "Review note"),
      submitTitle: String(localized: "common.save", defaultValue: "Save")
    ) { body in
      do {
        try await review.add(ReviewNote(worktreeId: worktreeId, file: file, lines: nil, body: body, contentId: contentId))
        return nil
      } catch {
        return Self.saveMessage(error)
      }
    }
    sheet.navigationItem.subtitle = (file.path as NSString).lastPathComponent
    present(sheet.presented(), animated: true)
  }

  func editNote(_ note: ReviewNote) {
    let review = review
    let sheet = PullRequestTextSheet(
      title: String(localized: "components.diffReviewDrawers.editNote", defaultValue: "Edit note"), initial: note.body,
      placeholder: String(localized: "components.diffReviewDrawers.reviewNote", defaultValue: "Review note"),
      submitTitle: String(localized: "common.save", defaultValue: "Save")
    ) { body in
      do {
        try await review.edit(note.id, body: body)
        return nil
      } catch {
        return Self.saveMessage(error)
      }
    }
    sheet.navigationItem.subtitle = (note.path as NSString).lastPathComponent
    sheet.deletion = (
      String(localized: "components.diffReviewDrawers.deleteNote", defaultValue: "Delete note"),
      { [weak self] in self?.saveNotes { try await $0.remove(note.id) } }
    )
    present(sheet.presented(), animated: true)
  }

  /// A comment on the selected lines: for the agent in this workspace, or on the PR where GitHub takes one there.
  func composeRange(
    _ lines: ClosedRange<Int>, code: [String], file: ReviewFile, contentId: String?, gitHub: Bool, done: @escaping () -> Void
  ) {
    let review = review
    let worktreeId = worktreeId
    let api = session.api
    let pr = gitHub ? pullRequest.pr : nil
    let headSha = pullRequest.details?.headSha
    let target = RangeTarget()
    let agentTitle = String(localized: "components.diffReviewDrawers.anAgentInWorkspace", defaultValue: "Agent in this workspace")
    var note: ReviewNote?

    let quote = TextLabel(size: Typography.metaSize, color: Palette.textSecondary, lines: 6)
    quote.font = Typography.mono(Typography.metaSize)
    quote.text = code.prefix(6).joined(separator: "\n").replacingOccurrences(of: "\t", with: "    ")
    let header = UIStackView(arrangedSubviews: [quote])
    header.axis = .vertical
    header.alignment = .leading
    header.spacing = Spacing.md
    if let pr {
      var configuration = UIButton.Configuration.gray()
      configuration.cornerStyle = .capsule
      let picker = UIButton(configuration: configuration)
      picker.showsMenuAsPrimaryAction = true
      picker.changesSelectionAsPrimaryAction = true
      picker.menu = UIMenu(
        title: String(localized: "components.diffReviewDrawers.sendTo", defaultValue: "Send to"), options: .singleSelection,
        children: [
          UIAction(title: agentTitle, image: Lucide.bot.image(size: 18), state: .on) { _ in target.isGitHub = false },
          UIAction(
            title: String(
              format: String(localized: "components.diffReviewDrawers.gitHubOnPr", defaultValue: "GitHub, on PR #%1$@"),
              "\(pr.number)"),
            image: Lucide.gitPullRequest.image(size: 18)
          ) { _ in target.isGitHub = true },
        ])
      header.addArrangedSubview(picker)
    }
    let title =
      lines.count == 1
      ? String(
        format: String(localized: "components.diffReviewDrawers.rangeLine", defaultValue: "Line %1$@"), "\(lines.upperBound)")
      : String(
        format: String(localized: "components.diffReviewDrawers.rangeLines", defaultValue: "Lines %1$@–%2$@"),
        "\(lines.lowerBound)", "\(lines.upperBound)")
    let sheet = PullRequestTextSheet(
      title: title,
      placeholder: String(localized: "components.diffReviewDrawers.rangePlaceholder", defaultValue: "What should change here?"),
      submitTitle: String(localized: "components.diffReviewDrawers.send", defaultValue: "Send")
    ) { body in
      do {
        if target.isGitHub, let pr, let headSha {
          try await api.addPullRequestLineComment(
            worktreeId: worktreeId, pr: pr, headSha: headSha, path: file.path, lines: lines, body: body)
        } else {
          let written = ReviewNote(worktreeId: worktreeId, file: file, lines: lines, body: body, contentId: contentId)
          try await review.add(written)
          note = written
        }
        return nil
      } catch {
        return target.isGitHub ? PullRequestController.message(error) : Self.saveMessage(error)
      }
    }
    sheet.navigationItem.subtitle = (file.path as NSString).lastPathComponent
    sheet.header = header
    sheet.draft = Self.rangeDrafts[worktreeId]
    sheet.keepDraft = { Self.rangeDrafts[worktreeId] = $0 }
    sheet.onFinish = { [weak self] in
      guard let self else { return }
      done()
      if let note { sendNotes([note], direct: true) } else { pullRequest.reread() }
    }
    present(sheet.presented(), animated: true)
  }

  private final class RangeTarget { var isGitHub = false }

  // MARK: Sending

  func copyNotes(_ notes: [ReviewNote]) {
    UIPasteboard.general.string = ReviewNote.prompt(notes)
    Toast.shared.show(String(localized: "session.useDiffReviewSendActions.notesCopied", defaultValue: "Review notes copied"))
  }

  /// Asks where the notes go. `direct`: straight to the workspace's agent when only one runs there.
  func sendNotes(_ notes: [ReviewNote], direct: Bool = false) {
    guard !notes.isEmpty, !sending else { return }
    guard session.connectionState == .connected else {
      return Toast.shared.show(String(localized: "common.waitingForHost", defaultValue: "Waiting for host…"), kind: .error)
    }
    sending = true
    let api = session.api
    let worktreeId = worktreeId
    Task { [weak self] in
      do {
        let tabs = try await api.sessionTabs(worktree: "id:\(worktreeId)").tabs.filter { $0.terminalHandle != nil }
        guard let self else { return }
        let running = tabs.filter { $0.runningAgent != nil }
        if direct, running.count == 1 {
          await deliver(notes, to: running[0])
        } else {
          sending = false
          chooseTarget(notes, tabs: running + tabs.filter { $0.runningAgent == nil })
          return
        }
      } catch {
        Toast.shared.show(
          (error as? RPCError)?.message
            ?? String(localized: "session.useDiffReviewSendActions.loadSessionsFailed", defaultValue: "Unable to load agent sessions"),
          kind: .error)
      }
      self?.sending = false
    }
  }

  private func chooseTarget(_ notes: [ReviewNote], tabs: [SessionTab]) {
    let sheet = UIAlertController(
      title: String(localized: "components.diffReviewDrawers.sendNotes", defaultValue: "Send Notes"),
      message: String.localizedStringWithFormat(
        String(localized: "components.diffReviewDrawers.notes", defaultValue: "%lld notes"), notes.count),
      preferredStyle: .actionSheet)
    for tab in tabs {
      let agent = tab.runningAgent.map { NewWorkspaceViewController.agentNames[$0] ?? $0 }
      let title = [agent, tab.title.isEmpty ? String(localized: "components.diffReviewDrawers.terminal", defaultValue: "Terminal") : tab.title]
        .compactMap { $0 }.joined(separator: " · ")
      sheet.addAction(
        UIAlertAction(title: title, style: .default) { [weak self] _ in self?.start { await $0.deliver(notes, to: tab) } })
    }
    sheet.addAction(
      UIAlertAction(
        title: String(localized: "components.diffReviewDrawers.newAgentSession", defaultValue: "New Agent Session"), style: .default
      ) { [weak self] _ in self?.start { await $0.deliverToNewAgent(notes) } })
    sheet.addAction(
      UIAlertAction(title: String(localized: "components.diffReviewDrawers.copyNotes", defaultValue: "Copy notes"), style: .default) {
        [weak self] _ in self?.copyNotes(notes)
      })
    sheet.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    sheet.popoverPresentationController?.sourceItem = navigationItem.rightBarButtonItems?.first
    present(sheet, animated: true)
  }

  private func start(_ body: @escaping (GitDiffViewController) async -> Void) {
    guard !sending else { return }
    sending = true
    Task {
      await body(self)
      sending = false
    }
  }

  private func deliver(_ notes: [ReviewNote], to tab: SessionTab) async {
    guard let handle = tab.terminalHandle else { return }
    let api = session.api
    if session.status?.supports(HostCapability.agentStatusNoRetry) == true, await api.terminalAwaitsAnswer(handle) {
      return Toast.shared.show(
        String(
          localized: "session.writeNotice.promptPending", defaultValue: "The agent is waiting for an answer to a question or approval."),
        kind: .error, lines: 3)
    }
    do {
      try await api.sendTerminalPrompt(ReviewNote.prompt(notes), handle: handle)
      sent(notes)
    } catch is TerminalInputLocked {
      Toast.shared.show(
        String(localized: "session.useDiffReviewSendActions.inputLocked", defaultValue: "Terminal input is locked"), kind: .error)
    } catch {
      Toast.shared.show(
        (error as? RPCError)?.message
          ?? String(localized: "session.useDiffReviewSendActions.sendFailed", defaultValue: "Failed to send notes"), kind: .error)
    }
  }

  private func deliverToNewAgent(_ notes: [ReviewNote]) async {
    guard session.status?.supports(HostCapability.agentLaunch) == true else {
      return Toast.shared.show(
        String(
          localized: "session.prAiTriageLaunch.updateRequired",
          defaultValue: "Update Orca on this host to start an agent from your phone."), kind: .error, lines: 3)
    }
    Toast.shared.show(String(localized: "session.useDiffReviewSendActions.startingAgent", defaultValue: "Starting an agent..."))
    guard let agent = await pullRequest.launchAgentName() else {
      return Toast.shared.show(
        String(localized: "session.prAiTriageLaunch.loadFailed", defaultValue: "Could not load the available agents."), kind: .error)
    }
    do {
      let result = try await session.api.launchAgent(agent, worktree: "id:\(worktreeId)", prompt: ReviewNote.prompt(notes))
      guard result.promptDelivered else {
        return Toast.shared.show(
          String(
            localized: "session.useDiffReviewSendActions.promptNotSent",
            defaultValue: "The agent started, but the notes weren't sent. Use Copy Notes to paste them."), kind: .error, lines: 4)
      }
      sent(notes)
    } catch {
      Toast.shared.show(
        (error as? AgentLaunchFailure).map(AgentHistoryActions.message) ?? PullRequestController.message(error), kind: .error,
        lines: 4)
    }
  }

  private func sent(_ notes: [ReviewNote]) {
    UINotificationFeedbackGenerator().notificationOccurred(.success)
    Toast.shared.show(String(localized: "session.useDiffReviewSendActions.notesSent", defaultValue: "Review notes sent"))
    saveNotes { try await $0.markSent(notes) }
  }

  // MARK: Session

  /// Opens the file's diff as a tab on the desktop and shows it in the workspace's session.
  func openInSession() {
    guard let entry = items[index].entry else { return }
    let api = session.api
    let worktreeId = worktreeId
    Task { [weak self] in
      do {
        try await api.openDiffTab(worktreeId: worktreeId, entry: entry)
        var opened: SessionTab?
        for wait in [0, 300, 600, 900] {
          try await Task.sleep(for: .milliseconds(wait))
          opened = try await api.sessionTabs(worktree: "id:\(worktreeId)").tabs.first {
            $0.kind == .file(relativePath: entry.path, isDiff: true)
          }
          if opened != nil { break }
        }
        guard let self, let opened else { throw PullRequestReplyError.refused("") }
        await api.activateTab(opened.id, worktree: "id:\(worktreeId)")
        guard let navigation = navigationController, navigation.topViewController === self else { return }
        // Source Control is usually opened from the session, which then already follows its tabs.
        if let existing = navigation.viewControllers.last(where: { $0 is SessionViewController }) {
          navigation.popToViewController(existing, animated: true)
        } else {
          navigation.pushViewController(SessionViewController(session: session, worktreeId: worktreeId), animated: true)
        }
      } catch {
        Toast.shared.show(
          (error as? RPCError)?.message
            ?? String(localized: "session.useDiffReviewInteractions.openFailed", defaultValue: "Unable to open in session"),
          kind: .error)
      }
    }
  }
}
