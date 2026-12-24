import OrcaCore
import UIKit

/// The chat's notices: what each says, and what pressing it does.
extension ChatViewController {
  private var agentName: String { model.agent.map(Self.agentName) ?? String(localized: "chat.usageLimit.theAgent", defaultValue: "The agent") }
  private var machine: String {
    model.host?.name ?? String(localized: "chat.orcaStop.unnamedServer", defaultValue: "the remote server")
  }

  // MARK: The live line

  private static let compacting = "Compacting the conversation"

  /// The live line has more to say than the step or thought already spinning above it.
  var liveLineSpeaksUp: Bool {
    model.isStopping || model.transcript.retry != nil || model.transcript.activity == Self.compacting
  }

  var showsOlder: Bool {
    model.transcript.hasOlder && !model.rows.isEmpty && (model.isLoadingOlder || model.olderFailure != nil)
  }

  /// native-chat-turn-status.ts: the first of these that holds.
  var liveLine: (icon: Lucide, text: String, spins: Bool) {
    if model.isStopping { return (.circleStop, String(localized: "chat.turnStatus.stopping", defaultValue: "Stopping…"), true) }
    if let retry = model.transcript.retry { return (.rotateCw, ChatNoticeWords.retry(retry), true) }
    if let activity = model.transcript.activity?.trimmingCharacters(in: .whitespacesAndNewlines), !activity.isEmpty {
      return activity == Self.compacting
        ? (.circleDot, String(localized: "chat.turnStatus.compacting", defaultValue: "Compacting context…"), true)
        : (.activity, activity, true)
    }
    if projection.awaitsAgent, model.agent != nil {
      return (.hourglass, String(format: String(localized: "chat.turnStatus.waitingFor", defaultValue: "Waiting for %1$@…"), agentName), true)
    }
    let tasks = model.transcript.backgroundTasks.filter { $0.depth == 0 }
    if !tasks.isEmpty, answeredLast {
      let count = tasks.count
      let text = tasks.allSatisfy { $0.kind == "command" }
        ? String(format: String(localized: "chat.liveLine.waitingOnCommands", defaultValue: "Waiting on %1$lld commands"), count)
        : String(format: String(localized: "chat.liveLine.waitingOnTasks", defaultValue: "Waiting on %1$lld background tasks"), count)
      return (.clock, text, false)
    }
    return (.circleDot, String(localized: "chat.turnStatus.working", defaultValue: "Working…"), true)
  }

  /// The agent's words close the chat: only what it left running keeps the turn open.
  private var answeredLast: Bool {
    guard case .answer(let id)? = projection.lines.last(where: { $0 != .working }), let item = projection.items[id],
      case .message(let message) = item.body
    else { return false }
    return !message.isStreaming
  }

  // MARK: Dividers

  func dividerLook(_ item: TranscriptItem) -> NoticeDividerView.Look? {
    if case .message(let message) = item.body {
      if let taken = message.tookOver {
        return .init(text: String(format: String(localized: "chat.notice.tookOver", defaultValue: "Took over %@"), taken.workspace))
      }
      return .init(text: String(localized: "chat.notice.botCreated", defaultValue: "Bot created"))
    }
    guard let notice = item.notice else { return nil }
    switch notice.look {
    case .contextCleared: return .init(text: String(localized: "chat.notice.contextCleared", defaultValue: "Context cleared"))
    case .compacted(let before, let after, let idle):
      return .init(text: ChatNoticeWords.compacted(before: before, after: after, idle: idle))
    case .compactionFailed: return .init(text: HostText.localized(notice.text), icon: .alertTriangle, failed: true)
    case .forkedFrom(let source):
      let lead = String(localized: "chat.notice.forkedFrom", defaultValue: "Forked from")
      return .init(text: "\(lead) \(source.name)", link: source.isMissing || onOpenChat == nil ? nil : source.name)
    case .moved(let from, let to):
      let text = from.map {
        String(
          format: String(
            localized: "chat.notice.automaticSwitchOnwardMoved", defaultValue: "%1$@ isn't signed in. Switched to %2$@"), $0, to)
      } ?? String(format: String(localized: "chat.notice.automaticSwitchMoved", defaultValue: "Moved to %1$@"), to)
      return .init(text: text, icon: .arrowLeftRight)
    case .newSession(_, let lost):
      let title = newSessionTitle
      return .init(
        text: title,
        note: lost ? String(localized: "chat.sessionDivider.historyNotCarried", defaultValue: "Earlier messages weren’t carried over") : nil,
        link: title)
    default: return nil
    }
  }

  private var newSessionTitle: String {
    model.agent == nil
      ? String(localized: "chat.sessionDivider.newSession", defaultValue: "New agent session")
      : String(format: String(localized: "chat.sessionDivider.newAgentSession", defaultValue: "New %1$@ session"), agentName)
  }

  func dividerOpens(_ item: TranscriptItem) -> Bool { item.harnessSwitch == nil && dividerLook(item)?.link != nil }

  func openDivider(_ item: TranscriptItem) {
    switch item.notice?.look {
    case .forkedFrom(let source): onOpenChat?(source.sessionId)
    case .newSession(_, let lost):
      let carried = lost
        ? String(localized: "chat.sessionDivider.notCarriedOver", defaultValue: "Not carried over")
        : String(localized: "chat.sessionDivider.carriedOver", defaultValue: "Carried over")
      let sheet = ChatNoticeSheet(
        title: newSessionTitle, sentence: HostText.localized(item.notice?.text ?? ""),
        facts: [(String(localized: "chat.sessionDivider.earlierMessages", defaultValue: "Earlier messages"), carried)],
        details: item.notice?.failure?.shownDetail)
      present(sheet.inSheet(), animated: true)
    default: break
    }
  }

  // MARK: Rows

  func noticeLook(_ item: TranscriptItem) -> ChatNoticeLook {
    guard let notice = item.notice else { return ChatNoticeLook(icon: .info, text: "") }
    if let count = projection.goalChecks[item.id] {
      return ChatNoticeLook(
        icon: .listChecks, muted: true,
        text: String(format: String(localized: "chat.goal.checks", defaultValue: "%1$lld checks"), count), opens: true)
    }
    switch notice.look {
    case .usageLimit: return limitLook(item, notice)
    case .review(let review):
      let tone: ChatNotice.Tone? =
        switch review {
        case .permissionDenied, .autoDenied: .error
        case .safetyReview, .configuration: .warning
        default: nil
        }
      return ChatNoticeLook(icon: tone == nil ? .info : .circleAlert, tone: tone, text: ChatNoticeWords.review(review, agent: agentName), opens: true)
    case .hostStatus(let key):
      var look = ChatNoticeLook(icon: .info, muted: true, text: Self.hostStatus(key) ?? notice.text)
      if key == "antigravity-outdated", let host = model.host, host.status?.supports(HostCapability.agentCLIUpdates) == true {
        return cliUpdateLook(look, host, agent: "antigravity")
      }
      if key == "antigravity-outdated", onRunInTerminal != nil {
        look.actions = [.init(kind: .run(command: "agy update"), title: String(localized: "host.updates.update", defaultValue: "Update"))]
        look.muted = false
        look.tone = .warning
      }
      return look
    default: break
    }
    if let cause = notice.orcaStop {
      // Only the cut the chat still waits on offers Continue.
      let waits = model.cut?.noticeId == item.id && model.interruptedTurn != nil
      return ChatNoticeLook(
        icon: .circleAlert, tone: .notice, muted: !waits,
        text: ChatNoticeWords.orcaStop(cause, machine: model.host?.name, canContinue: waits),
        note: model.cut?.noticeId == item.id && model.interruptedContinueFailed
          ? String(localized: "chat.interruptedContinue.failed", defaultValue: "Couldn't continue this chat. Try again, or send a message.") : nil,
        actions: waits
          ? [
            .init(
              kind: .continueInterrupted, title: String(localized: "common.continue", defaultValue: "Continue"),
              hint: String(
                localized: "chat.interruptedContinue.explanation",
                defaultValue: "Continue, and the agent first checks whether its last step finished."))
          ] : [])
    }
    if signedInNotice == item.id {
      return ChatNoticeLook(
        icon: .circleCheck, muted: true, text: String(localized: "chat.notice.signedInSendAgain", defaultValue: "Signed in. Send again."))
    }
    let text = ChatNoticeWords.typed(notice, agent: agentName) ?? HostText.localized(notice.text)
    var look = ChatNoticeLook(
      icon: notice.tone == .error || notice.tone == .warning ? .circleAlert : .info, tone: notice.tone, muted: notice.isQuiet, text: text)
    if notice.failure?.kind == "providerRetrying" { look.icon = .rotateCw }
    look.opens = details(notice) != nil || text.count > 160
    if let action = fix(item, notice) {
      look.actions = [action]
      look.opens = false
    }
    return look
  }

  /// The computer updates the CLI itself, and the row follows it.
  private func cliUpdateLook(_ look: ChatNoticeLook, _ host: HostSession, agent: String) -> ChatNoticeLook {
    var look = look
    look.tone = .warning
    let row = host.agentCLIUpdates.rows.first { $0.agent == agent }
    if row?.updatedTo != nil {
      look.icon = .circleCheck
      look.text = String(
        localized: "chat.hostStatus.antigravityUpdated", defaultValue: "Antigravity CLI updated. Start a new chat to use the new version.")
      return look
    }
    look.icon = .circleAlert
    look.muted = false
    if case .message(let message)? = row?.update?.manual { look.note = message }
    let title: String
    switch row?.run {
    case .running: title = String(localized: "host.updates.updating", defaultValue: "Updating…")
    case .queued: title = String(localized: "host.updates.queued", defaultValue: "Queued")
    case .failed(let output, _, _):
      title = String(localized: "host.updates.tryAgain", defaultValue: "Try again")
      let failed = String(localized: "host.updates.updateFailed", defaultValue: "Update failed")
      look.note = look.note ?? [failed, output.map(AgentMail.firstLine) ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    case nil: title = String(localized: "host.updates.update", defaultValue: "Update")
    }
    let busy = row?.run == .running || row?.run == .queued
    look.actions = [
      .init(kind: .updateCLI(agent: agent), title: title, enabled: !busy && host.connectionState == .connected, busy: busy)
    ]
    return look
  }

  private static func hostStatus(_ key: String) -> String? {
    switch key {
    case "history-repaired":
      String(localized: "chat.hostStatus.historyRepaired", defaultValue: "Part of this chat's history couldn't be loaded.")
    case "history-item-too-large":
      String(localized: "chat.hostStatus.historyItemTooLarge", defaultValue: "This part of the chat was too large to show.")
    case "continued-outside": String(localized: "chat.hostStatus.continuedOutside", defaultValue: "Continued outside this chat.")
    case "continued-outside-rewound":
      String(
        localized: "chat.hostStatus.continuedOutsideRewound",
        defaultValue: "Continued outside this chat. Earlier replies above are no longer in this conversation's history.")
    case "continued-in-new-home": String(localized: "chat.hostStatus.continuedInNewHome", defaultValue: "Continued in a new Home Chat.")
    case "antigravity-outdated":
      String(
        localized: "chat.hostStatus.antigravityOutdated",
        defaultValue: "Your Antigravity CLI is older than 1.5.15. Run \"agy update\", then start a new chat.")
    default: nil
    }
  }

  /// The host's own words, when they say more than the row does.
  private func details(_ notice: ChatNotice) -> String? {
    var parts: [String] = []
    if let detail = notice.failure?.shownDetail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty,
      detail != notice.text.trimmingCharacters(in: .whitespacesAndNewlines)
    {
      parts.append(HostText.localized(detail))
    }
    if let frame = notice.frame, !frame.head.isEmpty, frame.provider != "orca" {
      parts.append(Self.pretty(frame.head))
      if frame.truncated {
        parts.append(
          String(
            format: String(localized: "chat.notice.truncatedResponse", defaultValue: "Provider response truncated (original size: %1$@ bytes)."),
            frame.byteLength.formatted()))
      }
    }
    return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
  }

  private static func pretty(_ json: String) -> String {
    guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed),
      let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .withoutEscapingSlashes, .fragmentsAllowed])
    else { return json }
    return String(decoding: data, as: UTF8.self)
  }

  private func fix(_ item: TranscriptItem, _ notice: ChatNotice) -> ChatNoticeLook.Action? {
    if model.agent == "antigravity", notice.tone == .error, notice.text == "Verification Required" {
      if let url = Self.googleChallenge(notice.frame?.head ?? "") {
        return .init(
          kind: .open(url), title: String(localized: "chat.notice.verifyGoogleAccount", defaultValue: "Verify Google account"), hint: url.host)
      }
      let help = URL(string: "https://support.google.com/accounts/answer/15437069")!
      return .init(
        kind: .open(help), title: String(localized: "chat.notice.googleVerificationHelp", defaultValue: "Google verification help"),
        hint: help.host)
    }
    guard let failure = notice.failure, failure.kind == "notSignedIn", let agent = model.agent, model.unresolvedFailures.contains(item.id)
    else { return nil }
    let title = String(localized: "chat.notice.signIn", defaultValue: "Sign in")
    if failure.account == "managed", agent == "claude" || agent == "codex", onSignInAccount != nil || onSwitchAccount != nil {
      return .init(
        kind: onSignInAccount != nil ? .signInAccount(agent: agent) : .switchAccount, title: title,
        hint: String(localized: "chat.notice.signInAccountHint", defaultValue: "Signs this account in again on the computer running this chat"))
    }
    guard onRunInTerminal != nil, let command = AgentSignIn.command(agent, account: failure.account) else { return nil }
    return .init(
      kind: .run(command: command), title: title,
      hint: String(localized: "chat.notice.signInHint", defaultValue: "Opens a terminal on the computer running this chat"))
  }

  /// Only Google's own challenge page is opened from an agent's output (antigravity-account-verification.ts).
  private static func googleChallenge(_ frame: String) -> URL? {
    guard let match = frame.firstMatch(of: /"?validation_url"?\s*:\s*\\?"?(https:\/\/accounts\.google\.com\/[^"\s'\\\]},)]+(?:\\u0026[^"\s'\\\]},)]+)*)/) else {
      return nil
    }
    let text = String(match.1).replacingOccurrences(of: "\\u0026", with: "&")
    guard text.count <= 2048, let parts = URLComponents(string: text), parts.host == "accounts.google.com", parts.user == nil,
      ["/signin/continue", "/v3/signin/continue"].contains(parts.path), parts.fragment == nil,
      parts.queryItems?.contains(where: { $0.name == "plt" && !($0.value ?? "").isEmpty }) == true,
      parts.queryItems?.filter({ $0.name == "continue" }).map(\.value)
        == ["https://developers.google.com/gemini-code-assist/auth/auth_success_gemini"],
      parts.queryItems?.allSatisfy({ ["plt", "continue", "sarp", "scc", "flowName", "authuser"].contains($0.name) }) == true
    else { return nil }
    return parts.url
  }

  // MARK: Usage limits

  private func limitState(_ item: TranscriptItem) -> ChatSessionModel.UsageLimitState? {
    model.usageLimit.flatMap { $0.noticeId == item.id ? $0 : nil }
  }

  private func limitLook(_ item: TranscriptItem, _ notice: ChatNotice) -> ChatNoticeLook {
    let limit = notice.failure?.usageLimit
    let state = limitState(item)
    let now = Date().timeIntervalSince1970 * 1000
    let shown = state?.shownAt ?? limit?.resetsAt
    let meta = shown.map { at -> String in
      if let account = state?.limitedAccount, !account.isEmpty {
        return String(
          format: String(localized: "chat.usageLimit.metaLimitedAccount", defaultValue: "%1$@ · %2$@"), account, ChatNoticeWords.clock(at))
      }
      return at <= now
        ? String(localized: "chat.usageLimit.metaReset", defaultValue: "Reset")
        : String(format: String(localized: "chat.usageLimit.metaResets", defaultValue: "Resets %1$@"), ChatNoticeWords.clock(at))
    }
    let passed = (state?.resumesAt ?? limit?.resetsAt).map { $0 <= now } ?? false
    let title = ChatNoticeWords.usageLimit(limit?.window)
    guard let state else {
      return ChatNoticeLook(icon: .gauge, muted: true, text: title, note: meta, opens: notice.failure?.shownDetail != nil)
    }
    var actions: [ChatNoticeLook.Action] = []
    if passed || state.resumesAt == nil {
      actions.append(.init(kind: .continueNow, title: String(localized: "common.continue", defaultValue: "Continue")))
    } else if state.autoContinue == true, !state.isChangingAuto {
      // Nothing needs pressing: one line says when it goes on, and its sheet turns that off.
      return ChatNoticeLook(
        icon: .gauge, tone: .warning, text: title,
        note: state.shownAt.map {
          String(format: String(localized: "chat.usageLimit.continuesAt", defaultValue: "Continues at %1$@"), ChatNoticeWords.clock($0))
        } ?? meta, opens: true)
    } else if state.autoContinue != nil {
      let title = state.shownAt.map {
        String(format: String(localized: "chat.usageLimit.continueAt", defaultValue: "Continue at %1$@"), ChatNoticeWords.clock($0))
      } ?? String(localized: "chat.usageLimit.continueOnReset", defaultValue: "Continue when it resets")
      actions.append(.init(kind: .autoContinue, title: title, enabled: state.canChangeAuto, busy: state.isChangingAuto))
    }
    if canSwitchAccount {
      actions.append(.init(kind: .switchAccount, title: String(localized: "chat.usageLimit.switchAccount", defaultValue: "Switch account")))
    }
    return ChatNoticeLook(icon: .gauge, tone: .warning, muted: passed, text: title, note: meta, actions: actions, opens: true)
  }

  private var canSwitchAccount: Bool {
    guard onSwitchAccount != nil, let options = model.options else { return false }
    return model.agent == "antigravity" ? options.canSwitchAntigravityAccount : options.canSwitchAccount
  }

  // MARK: Pressing

  func act(_ action: ChatNoticeLook.Action, on item: TranscriptItem, from button: UIView) {
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    switch action.kind {
    case .continueInterrupted:
      followsBottom = true
      Task { await model.continueInterrupted() }
    case .continueNow:
      followsBottom = true
      Task { await model.continueAfterUsageLimit() }
    case .autoContinue:
      Task {
        if await !model.setAutoContinue(true) {
          say(String(localized: "chat.usageLimit.autoContinueFailed", defaultValue: "Couldn't change auto-continue. Try again."))
        }
      }
    case .switchAccount: onSwitchAccount?()
    case .signInAccount(let agent):
      onSignInAccount?(agent) { [weak self] in
        self?.signedInNotice = item.id
        self?.setNeedsUpdateProperties()
      }
    case .run(let command): onRunInTerminal?(command)
    case .updateCLI(let agent):
      guard let updates = model.host?.agentCLIUpdates else { return }
      Task { if await updates.run(agent) { UINotificationFeedbackGenerator().notificationOccurred(.error) } }
    case .open(let url): UIApplication.shared.open(url)
    }
  }

  func openNotice(_ item: TranscriptItem) {
    guard let notice = item.notice, presentedViewController == nil else { return }
    let look = noticeLook(item)
    var title = agentName
    var sentence: String? = look.text
    var details = details(notice)
    var toggle: ChatNoticeSheet.Toggle?
    var link: ChatNoticeSheet.Link?
    if projection.goalChecks[item.id] != nil {
      title = look.text
      sentence = nil
      let lead = "Stop hook feedback: "
      details = notice.text.hasPrefix(lead) ? String(notice.text.dropFirst(lead.count)) : notice.text
    } else if case .review = notice.look {
      details = [notice.text, details].compactMap { $0 }.joined(separator: "\n\n")
    } else if notice.look == .usageLimit {
      title = look.text
      sentence = look.note
      if let state = limitState(item) {
        if let on = state.autoContinue {
          toggle = .init(
            title: String(localized: "chat.usageLimit.autoContinue", defaultValue: "Auto-continue"), isOn: on, isEnabled: state.canChangeAuto,
            set: { [weak self] in await self?.model.setAutoContinue($0) ?? false })
        }
        if canSwitchAccount {
          link = .init(title: String(localized: "chat.usageLimit.switchAccount", defaultValue: "Switch account")) { [weak self] in
            self?.onSwitchAccount?()
          }
        }
      }
      details = notice.failure?.detail ?? notice.text
    }
    present(ChatNoticeSheet(title: title, sentence: sentence, toggle: toggle, link: link, details: details).inSheet(), animated: true)
  }

  // MARK: Messages

  func marks(_ item: TranscriptItem, _ message: TranscriptItem.Message) -> UserMessageView.Marks {
    var marks = UserMessageView.Marks(isGoal: message.sentAsGoal)
    if let typist = message.typist {
      let computer = typist.computer ?? String(localized: "components.native-chat.typedBy.anotherComputer", defaultValue: "another computer")
      marks.sender = "\(typist.name) · \(computer)"
      marks.spokenSender = typist.phone.map {
        String(
          format: String(
            localized: "components.native-chat.typedBy.fromViaPhone", defaultValue: "From %1$@, typed on %2$@ via %3$@"),
          typist.name, $0, computer)
      } ?? String(
        format: String(localized: "components.native-chat.typedBy.fromVia", defaultValue: "From %1$@ via %2$@"), typist.name, computer)
    } else if let asker = message.asker {
      let source = Self.connectorNames[asker.source] ?? asker.source.capitalized
      let place = asker.isItem
        ? String(
          format: String(localized: "components.native-chat.connectorAsker.itemPlace", defaultValue: "%1$@ %2$@"), source, asker.place)
        : asker.kind == "direct_message"
          ? String(format: String(localized: "components.native-chat.connectorAsker.directMessage", defaultValue: "%1$@ DM"), source)
          : asker.kind == "group_message"
            ? String(
              format: String(localized: "components.native-chat.connectorAsker.groupMessage", defaultValue: "%1$@ group DM"), source)
            : source
      let person = asker.isOwner
        ? String(localized: "components.native-chat.connectorAsker.you", defaultValue: "You")
        : asker.name
          ?? (asker.isApp
            ? String(localized: "components.native-chat.connectorAsker.anApp", defaultValue: "An app")
            : String(localized: "components.native-chat.connectorAsker.someone", defaultValue: "Someone"))
      // Another bot wrote it for them.
      let name = asker.viaBot.map {
        String(format: String(localized: "components.native-chat.connectorAsker.via", defaultValue: "%1$@ via %2$@"), person, $0)
      } ?? person
      marks.sender = "\(name) · \(place)"
      marks.spokenSender = String(
        format: String(localized: "components.native-chat.connectorAsker.label", defaultValue: "%1$@ in %2$@"), name, place)
      if !asker.earlier.isEmpty {
        marks.earlier = asker.earlier.count == 1
          ? String(
            format: String(
              localized: "components.native-chat.connectorAsker.earlierMessages_one", defaultValue: "%1$lld earlier message in the thread"), 1)
          : String(
            format: String(
              localized: "components.native-chat.connectorAsker.earlierMessages_other",
              defaultValue: "%1$lld earlier messages in the thread"), asker.earlier.count)
      }
      marks.link = asker.url
    }
    switch model.deliveryMark(item) {
    case .unread:
      marks.note = String(localized: "components.native-chat.steer.unread", defaultValue: "Waiting to be read")
      marks.noteIcon = .clock
    case .notAnswered(let beforeStop):
      marks.note = beforeStop
        ? String(localized: "components.native-chat.steer.notAnsweredStop", defaultValue: "Not answered before Stop")
        : String(localized: "components.native-chat.steer.notAnswered", defaultValue: "Not answered")
    case .stopped: marks.note = String(localized: "chat.notice.stoppedManually", defaultValue: "Stopped manually")
    case .rejected(let reason):
      marks.note = reason.isEmpty
        ? String(localized: "session.structuredSendDelivery.messageNotSent", defaultValue: "Message not sent") : HostText.localized(reason)
      marks.isProblem = true
    case .unconfirmed:
      marks.note = String(localized: "chat.sendError.deliveryUnconfirmed", defaultValue: "Delivery unconfirmed — check chat before retrying")
    case nil: slackMark(item.id, &marks)
    }
    return marks
  }

  /// What people the bot doesn't answer wrote in the thread first.
  func openEarlier(_ asker: TranscriptItem.Message.Asker?, at: Double?) {
    guard let asker, !asker.earlier.isEmpty else { return }
    let source = Self.connectorNames[asker.source] ?? asker.source.capitalized
    let access = String(localized: "components.native-chat.connectorAsker.noAccess", defaultValue: "no access")
    openSheet(source, at: at) {
      asker.earlier.map { line in
        let name = line.name ?? String(localized: "components.native-chat.connectorAsker.someone", defaultValue: "Someone")
        return .init("\(name) · \(access)", [.text(asker.source == "slack" ? SlackMarkup.plain(line.text) : line.text)])
      }
    }
  }

  /// Under a message typed here while it goes to Slack, or once it didn't (slack-mirror-post-line.ts).
  private func slackMark(_ id: String, _ marks: inout UserMessageView.Marks) {
    guard let mirror = model.slackMirror else { return }
    if mirror.posting.contains(id) {
      marks.note = String(localized: "components.native-chat.slackMirror.posting", defaultValue: "Posting to Slack…")
    } else if let post = mirror.failed.first(where: { $0.id == id }) {
      marks.note =
        switch post.reason {
        case .tooLong:
          String(localized: "components.native-chat.slackMirror.failedTooLong", defaultValue: "Not posted to Slack · message too long")
        case .file:
          String(localized: "components.native-chat.slackMirror.failedFile", defaultValue: "Not posted to Slack · file too large")
        case .empty, .other: String(localized: "components.native-chat.slackMirror.failed", defaultValue: "Not posted to Slack")
        }
      marks.noteIcon = .alertCircle
      marks.isProblem = true
      marks.unposted = post
    } else if let post = mirror.empty.first(where: { $0.id == id }) {
      marks.note = String(localized: "components.native-chat.slackMirror.failedEmpty", defaultValue: "Not posted to Slack · nothing to post")
      marks.unposted = post
    }
  }

  func unpostedMenu(_ id: String, _ text: String) -> UIMenu? {
    guard let mirror = model.slackMirror, let post = (mirror.failed + mirror.empty).first(where: { $0.id == id }) else { return nil }
    let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return UIMenu(
      title: SlackMirrorCopy.reason(post) ?? "",
      children: SlackMirrorCopy.actions(post, text: words.isEmpty ? nil : words, retries: mirror.block == nil) { [weak self, model] action in
        Task { if let refusal = await model.act(onSlackPost: id, action) { self?.say(refusal) } }
      })
  }

  private static let connectorNames = ["slack": "Slack", "github": "GitHub", "linear": "Linear", "discord": "Discord", "telegram": "Telegram"]

  /// Editing goes back to the message; where that can't be done, its words can start another chat.
  func userActions(_ item: TranscriptItem, _ message: TranscriptItem.Message) -> [UIMenuElement] {
    guard !model.isTerminalChat, !readOnly else { return [] }
    var actions: [UIMenuElement] = []
    let editable = model.rewindTargets.contains(item.id) && model.wholeState(item.id) == nil
    let block = model.rewindBlock
    if editable {
      let edit = UIAction(title: String(localized: "common.edit", defaultValue: "Edit"), image: UIImage(systemName: "pencil")) { [weak self] _ in
        self?.rewind(to: item, text: message.text)
      }
      if let block {
        edit.attributes = .disabled
        edit.subtitle = rewindWords(.reason(block))
      }
      actions.append(edit)
    }
    if !editable || block != nil, onNewChat != nil, !message.text.isEmpty || !message.imagePaths.isEmpty {
      actions.append(
        UIAction(
          title: String(localized: "chat.messageActionsSheet.copyAndStartNewChat", defaultValue: "Copy & start new chat"),
          image: UIImage(systemName: "plus.bubble")
        ) { [weak self] _ in self?.startNewChat(with: item) })
    }
    if model.slackMirror?.posted.contains(item.id) == true {
      actions.append(
        UIAction(
          title: String(localized: "components.native-chat.slackMirror.delete", defaultValue: "Delete from Slack"),
          image: Lucide.trash2.image(size: 18), attributes: .destructive
        ) { [weak self, model] _ in
          Task { if let refusal = await model.act(onSlackPost: item.id, .delete) { self?.say(refusal) } }
        })
    }
    return actions
  }

  private func startNewChat(with item: TranscriptItem) {
    Task {
      var item = item
      if model.wholeState(item.id) != nil {
        guard let whole = await model.fullItem(item.id) else {
          return Toast.shared.show(
            String(localized: "chat.newChat.fullMessageUnavailable", defaultValue: "Couldn't load the full message."), kind: .error)
        }
        item = whole
      }
      guard case .message(let message) = item.body else { return }
      if !message.text.isEmpty { ChatClipboard.copy(message.text) }
      var images: [OutgoingAttachment] = []
      for path in message.imagePaths {
        if let data = await imageLoader?.image(path)?.jpegData(compressionQuality: 0.9) {
          images.append(OutgoingAttachment(kind: .image, name: ((path as NSString).lastPathComponent as NSString).deletingPathExtension + ".jpg", data: data))
        }
      }
      if images.count < message.imagePaths.count {
        Toast.shared.show(
          message.imagePaths.count == 1
            ? String(localized: "chat.newChat.imageCopyFailed", defaultValue: "Couldn't copy this message's image.")
            : String(localized: "chat.newChat.imagesNotCopied", defaultValue: "Some images couldn't be copied to the new chat."), kind: .error)
      }
      onNewChat?(message.text, images)
    }
  }

  func forkAction(_ itemId: String) -> UIAction? {
    guard !readOnly, onFork != nil, let offered = model.forkOffer(itemId) else { return nil }
    let fork = UIAction(
      title: String(localized: "chat.message.forkFromResponse", defaultValue: "Fork from this response"),
      image: UIImage(systemName: "arrow.triangle.branch")
    ) { [weak self] _ in self?.onFork?(itemId) }
    if !offered { fork.attributes = .disabled }
    return fork
  }

  // MARK: Rewind

  func rewindWords(_ notice: ChatSessionModel.RewindNotice) -> String {
    switch notice {
    case .filesKept(let partial):
      return partial
        ? String(
          localized: "chat.rewind.filesRestorePartialAfterRewind",
          defaultValue: "Chat was rewound, but workspace file restore and rollback did not finish cleanly. A backup of your previous files was kept on disk.")
        : String(
          localized: "chat.rewind.filesRestoreFailedAfterRewind",
          defaultValue: "Chat was rewound, but workspace files could not be restored. File changes on disk were kept.")
    case .reason(let reason):
      return switch reason {
      case "busy": String(localized: "chat.rewind.busy", defaultValue: "Available when chat is idle")
      case "unavailable": String(localized: "chat.rewind.unavailable", defaultValue: "Wait for the chat to finish connecting.")
      case "pending":
        String(localized: "chat.rewind.pending", defaultValue: "Wait for the conversation to go back to the earlier message.")
      case "unsupported": String(localized: "chat.rewind.unsupported", defaultValue: "This chat can't go back to an earlier message.")
      case "history-not-paginated":
        String(
          localized: "chat.rewind.historyNotPaginated",
          defaultValue: "This older Codex chat can't go back to an earlier message. Start a new chat to use Rewind to here.")
      case "stale-epoch":
        String(localized: "chat.rewind.staleEpoch", defaultValue: "The conversation changed. Review the latest messages and try again.")
      case "invalid-target":
        String(localized: "chat.rewind.invalidTarget", defaultValue: "The conversation can't go back to this message. Nothing was changed.")
      case "history-limit":
        String(localized: "chat.rewind.historyLimit", defaultValue: "This conversation is too long to go back in. Nothing was changed.")
      case "provider-refused": String(localized: "chat.rewind.providerRefused", defaultValue: "The agent couldn't go back to this message.")
      case "proof-mismatch":
        String(
          localized: "chat.rewind.proofMismatch",
          defaultValue: "The agent's history didn't match this chat. Check the conversation before continuing.")
      case "outcome-unknown":
        String(
          localized: "chat.rewind.outcomeUnknown",
          defaultValue:
            "Orca couldn't confirm whether the conversation went back to an earlier message. It checks before your next message is sent.")
      case "checkpoint-unavailable":
        String(
          localized: "chat.rewind.checkpointUnavailable",
          defaultValue: "The file snapshot for this message is no longer available. Nothing was changed.")
      case "workspace-busy":
        String(
          localized: "chat.rewind.workspaceBusy",
          defaultValue: "Another chat is active in this workspace. Stop it first to rewind files, or keep file changes.")
      case "git-index-locked":
        String(
          localized: "chat.rewind.gitIndexLocked",
          defaultValue: "Git is busy in this workspace (.git/index.lock is held). Wait for the other Git operation to finish and try again.")
      case "file-restore-failed":
        String(
          localized: "chat.rewind.fileRestoreFailed",
          defaultValue: "Orca could not restore the workspace files for this message. Nothing was changed.")
      default:
        String(
          localized: "chat.rewind.refused",
          defaultValue: "Orca couldn't go back to this message. Check the conversation before continuing.")
      }
    }
  }

  func rewind(to item: TranscriptItem, text: String) {
    if let block = model.rewindBlock { return say(rewindWords(.reason(block))) }
    guard model.rewindTargets.contains(item.id) else { return say(rewindWords(.reason("invalid-target"))) }
    let from = model.transcript.cursor
    if model.rewindsFiles {
      let sheet = RewindSheetController(
        probe: { [model] in await model.rewindFilesState(item.id) },
        confirm: { [weak self] files in self?.rewind(to: item, text: text, files: files, from: from) })
      return present(sheet.inSheet(), animated: true)
    }
    let alert = UIAlertController(
      title: String(localized: "chat.rewind.title", defaultValue: "Rewind to here?"),
      message: String(
        localized: "chat.rewind.confirmation",
        defaultValue:
          "Discard this message and everything after it? The message returns to the composer so you can edit and resend it. File changes on disk are kept."),
      preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    alert.addAction(
      UIAlertAction(title: String(localized: "chat.rewind.confirm", defaultValue: "Rewind"), style: .destructive) { [weak self] _ in
        self?.rewind(to: item, text: text, files: false, from: from)
      })
    present(alert, animated: true)
  }

  private func rewind(to item: TranscriptItem, text: String, files: Bool, from: TranscriptCursor?) {
    model.onRewindStalled = { [weak self] in
      guard let self, viewIfLoaded?.window != nil else { return }
      say(
        String(
          localized: "chat.rewind.timeout",
          defaultValue: "The chat didn't update after going back to this message. Reopen it to see the latest."))
    }
    Task {
      switch await model.rewind(to: item.id, restoringFiles: files, from: from) {
      case .done(let notice):
        composer.restore(text)
        if let notice { say(rewindWords(notice)) }
      case .unknown:
        composer.restore(text)
        say(
          String(
            localized: "chat.rewind.outcomeUnknownReturned",
            defaultValue:
              "Orca couldn't confirm whether the conversation went back to this message. Your message is back in the composer, and Orca checks the conversation before your next message is sent."
          ))
      case .refused(let notice): say(rewindWords(notice))
      }
    }
  }
}

/// "Rewind to here?" on a host that can put the workspace's files back too (MobileNativeChatRewindDialog.tsx).
final class RewindSheetController: UITableViewController {
  private let probe: () async -> ChatSessionModel.RewindFiles
  private let confirm: (Bool) -> Void
  private var state: ChatSessionModel.RewindFiles?
  private var wantsFiles = true

  init(probe: @escaping () async -> ChatSessionModel.RewindFiles, confirm: @escaping (Bool) -> Void) {
    self.probe = probe
    self.confirm = confirm
    super.init(style: .insetGrouped)
    title = String(localized: "chat.rewind.title", defaultValue: "Rewind to here?")
    navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func inSheet() -> UIViewController {
    let nav = UINavigationController(rootViewController: self)
    nav.sheetPresentationController?.detents = [.medium()]
    nav.sheetPresentationController?.prefersGrabberVisible = true
    return nav
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
    Task {
      state = await probe()
      tableView.reloadData()
    }
  }

  private var restoresFiles: Bool { state == .available && wantsFiles }

  override func numberOfSections(in tableView: UITableView) -> Int { 2 }
  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 1 }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { nil }

  override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
    guard section == 0 else {
      return String(
        localized: "chat.rewind.confirmationBase",
        defaultValue: "Discard this message and everything after it. The message returns to the composer so you can edit and resend it.")
    }
    switch state {
    case nil: return String(localized: "chat.rewind.checkingSnapshot", defaultValue: "Checking file snapshot...")
    case .available:
      return String(
        localized: "chat.rewind.restoreFilesDescription", defaultValue: "Undoes both agent and manual file edits made since this turn.")
    case .unavailable(let reason):
      return switch reason {
      case "non-git": String(localized: "chat.rewind.unavailableNonGit", defaultValue: "This folder is not a Git repository.")
      case "workspace-busy":
        String(
          localized: "chat.rewind.unavailableWorkspaceBusy",
          defaultValue: "Another chat is active in this workspace. Stop it first to rewind files.")
      case "capture-failed":
        String(localized: "chat.rewind.unavailableCaptureFailed", defaultValue: "The file snapshot for this message could not be saved.")
      case "no-checkpoint": String(localized: "chat.rewind.unavailableNoCheckpoint", defaultValue: "No file snapshot was saved for this message.")
      default: String(localized: "chat.rewind.unavailableExpired", defaultValue: "The file snapshot for this message is no longer available.")
      }
    }
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
    var content = UIListContentConfiguration.cell()
    cell.accessoryView = nil
    if indexPath.section == 0 {
      content.text = String(localized: "chat.rewind.restoreFilesLabel", defaultValue: "Also rewind workspace files")
      content.textProperties.color = state == .available ? .label : .secondaryLabel
      let toggle = UISwitch()
      toggle.isOn = state == nil ? wantsFiles : restoresFiles
      toggle.isEnabled = state == .available
      toggle.addAction(
        UIAction { [weak self, weak toggle] _ in
          guard let self, let toggle else { return }
          self.wantsFiles = toggle.isOn
          self.tableView.reconfigureRows(at: [IndexPath(row: 0, section: 1)])
        }, for: .valueChanged)
      cell.accessoryView = toggle
      cell.selectionStyle = .none
    } else {
      content.text = restoresFiles
        ? String(localized: "chat.rewind.confirmWithFiles", defaultValue: "Rewind chat & files")
        : String(localized: "chat.rewind.confirm", defaultValue: "Rewind")
      content.textProperties.alignment = .center
      content.textProperties.color = state == nil ? .tertiaryLabel : .systemRed
      cell.selectionStyle = state == nil ? .none : .default
    }
    cell.contentConfiguration = content
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard indexPath.section == 1, state != nil else { return }
    let files = restoresFiles
    dismiss(animated: true) { [confirm] in confirm(files) }
  }
}

/// The command that signs an agent in on its host, watched from another device: device codes where the agent has
/// them, since a browser login returns to the host's own localhost (agent-session-setup-commands.ts).
enum AgentSignIn {
  private static let commands = [
    "claude": "claude auth login", "codex": "codex login --device-auth", "grok": "grok login --device-auth",
    "opencode": "opencode auth login", "opencode2": "opencode2 auth login", "pi": "pi", "omp": "omp",
    "copilot": "copilot login --device-code", "kimi": "kimi login", "cursor": "cursor-agent login", "hermes": "hermes model",
    "kiro": "kiro-cli login --use-device-flow", "goose": "goose configure", "aug": "auggie auth login --headless --json",
    "kilo": "kilo auth login", "mimo-code": "mimo auth login", "gemini": "gemini", "droid": "droid", "qwen-code": "qwen",
    "cline": "cline auth", "devin": "devin auth login --force-manual-token-flow", "codebuddy": "codebuddy", "dsh": "dsh web",
    "qoder-cn": "qoderclicn", "muse": "muse login",
  ]

  static func command(_ agent: String, account: String?) -> String? {
    // Orca's own Antigravity homes keep their login; only a chat on agy's own signs in there.
    if agent == "antigravity" { return account == "system" ? "AGY_CLI_DISABLE_AUTO_UPDATE=true agy" : nil }
    return commands[agent]
  }
}
