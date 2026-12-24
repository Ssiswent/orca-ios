import OrcaCore
import UIKit

/// The transcript's records: answered questions and approvals, subagents, and messages between agents.
extension ChatViewController {
  /// The official sentence marks its names, which this row draws in the same words' colour.
  private static func fill(_ format: String, _ values: CVarArg...) -> String {
    String(format: format.replacingOccurrences(of: "</?(tool|task|answer)>", with: "", options: .regularExpression), arguments: values)
  }

  private var detailLinks: ChatDetailSheet.Links {
    ChatDetailSheet.Links(
      openFile: { [weak self] in self?.onOpenPath?($0) }, files: fileLinks, openURL: { [weak self] in self?.open($0) },
      images: { [weak self] in self?.imageSources($0) ?? [] }, openImage: { [weak self] in self?.openImage($0) })
  }

  // MARK: Questions and approvals

  /// A question a terminal agent asked with a call.
  private static func askLook(_ call: TranscriptItem.ToolCall, _ asked: [String]) -> ActivityLook {
    let waits = call.isAwaitingAnswer
    let subject =
      asked.count > 1
      ? String(format: String(localized: "chat.askRow.questionCount", defaultValue: "%1$@ questions"), String(asked.count))
      : asked.first
    return ActivityLook(
      icon: waits ? .messageSquareMore : .messageCircleQuestion,
      text: waits
        ? String(localized: "chat.askRow.awaiting", defaultValue: "Awaiting user input:")
        : String(localized: "chat.askRow.asked", defaultValue: "Asked:"),
      detail: subject, running: false, attention: waits)
  }

  static func promptLook(_ item: TranscriptItem) -> ActivityLook {
    if case .toolCall(let call) = item.body, let asked = call.asked { return askLook(call, asked) }
    guard let receipt = item.receipt, !ChatProjection.isWaiting(item) else {
      let approval: Bool = { if case .approval = item.body { true } else { false } }()
      return ActivityLook(
        icon: .messageSquareMore,
        text: approval
          ? String(localized: "orcaios.chat.awaitingApproval", defaultValue: "Waiting for your approval")
          : String(localized: "orcaios.chat.awaitingAnswer", defaultValue: "Waiting for your answer"),
        detail: item.receipt?.title, running: false, attention: true)
    }
    let time = receipt.resolvedAt.map(ActivityLook.Value.time)
    if receipt.isQuestion {
      if receipt.isCancelled {
        return ActivityLook(
          icon: .messageCircleQuestion, text: String(localized: "chat.receipt.questionCancelled", defaultValue: "Question cancelled"),
          running: false, opens: !receipt.questions.isEmpty, value: time)
      }
      guard let first = receipt.answers.first else {
        return ActivityLook(
          icon: .messageCircleQuestion, text: String(localized: "chat.askRow.asked", defaultValue: "Asked:"),
          detail: receipt.questions.first, running: false, opens: !receipt.questions.isEmpty, value: time)
      }
      let text = receipt.answers.count == 1
        ? Self.fill(
          String(localized: "chat.receipt.youAnswered", defaultValue: "You answered: <answer>%1$@</answer>"),
          Self.answer(first).replacingOccurrences(of: "\n", with: " "))
        : Self.fill(
          String.localizedStringWithFormat(
            String(localized: "chat.receipt.answeredCount", defaultValue: "You answered <answer>%1$lld questions</answer>"),
            receipt.answers.count))
      return ActivityLook(icon: .messageCircleQuestion, text: text, running: false, value: time)
    }
    if let page = receipt.page {
      return ActivityLook(
        icon: .globe,
        text: page.finished
          ? String(localized: "chat.urlRequest.finished", defaultValue: "Sign-in finished")
          : String(localized: "chat.urlRequest.opened", defaultValue: "Opened the sign-in page in your browser."),
        detail: page.finished ? page.message ?? page.host : page.host, running: false, opens: false, value: time)
    }
    let icon: Lucide =
      switch receipt.tone {
      case .allowed: .shieldCheck
      case .denied: .shieldX
      case .closed: .shieldMinus
      }
    let first = receipt.command?.split(separator: "\n").first.map { line in
      receipt.command?.contains("\n") == true ? "\(line.trimmingCharacters(in: .whitespaces))…" : String(line)
    }
    return ActivityLook(
      icon: icon, text: words(receipt), detail: first ?? (receipt.isPlan ? receipt.title : nil), running: false,
      opens: receipt.detail != nil || receipt.toolName == nil, value: time, note: receipt.feedback)
  }

  private static func answer(_ answer: PromptReceipt.Answer) -> String {
    guard let text = answer.text else {
      return String(localized: "chat.receipt.unavailable", defaultValue: "Selected answer unavailable")
    }
    if !text.isEmpty { return text }
    return answer.files.isEmpty
      ? String(localized: "chat.receipt.emptyAnswer", defaultValue: "Empty answer") : fileNames(answer.files)
  }

  private static func fileNames(_ files: [String]) -> String {
    files.map { ($0.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent }.joined(separator: ", ")
  }

  private static func words(_ receipt: PromptReceipt) -> String {
    let format =
      switch receipt.sentence {
      case .cancelled: String(localized: "chat.approvalRecord.cancelled", defaultValue: "Request for <tool>%1$@</tool> cancelled")
      case .coordinatorAllowed:
        String(localized: "chat.approvalRecord.coordinatorAllowed", defaultValue: "Coordinator allowed <tool>%1$@</tool>")
      case .coordinatorDenied:
        String(localized: "chat.approvalRecord.coordinatorDenied", defaultValue: "Coordinator denied <tool>%1$@</tool>")
      case .allowed: String(localized: "chat.approvalRecord.allowedUnnamed", defaultValue: "Allowed <tool>%1$@</tool>")
      case .denied: String(localized: "chat.approvalRecord.deniedUnnamed", defaultValue: "Denied <tool>%1$@</tool>")
      case .youAllowed: String(localized: "chat.approvalRecord.youAllowed", defaultValue: "You allowed <tool>%1$@</tool>")
      case .youAllowedForSession:
        String(localized: "chat.approvalRecord.youAllowedForSession", defaultValue: "You allowed <tool>%1$@</tool> for this session")
      case .youDenied: String(localized: "chat.approvalRecord.youDenied", defaultValue: "You denied <tool>%1$@</tool>")
      case .youAnswered:
        String(localized: "chat.approvalRecord.youAnswered", defaultValue: "You answered <tool>%1$@</tool>: <answer>%2$@</answer>")
      }
    if case .youAnswered(let label) = receipt.sentence {
      return fill(format, receipt.tool, label ?? String(localized: "chat.receipt.unavailable", defaultValue: "Selected answer unavailable"))
    }
    return fill(format, receipt.tool)
  }

  func openReceipt(_ item: TranscriptItem) {
    guard let receipt = item.receipt else { return }
    var parts: [ChatDetailSheet.Part] = []
    var copy: String?
    if receipt.isQuestion {
      if receipt.answers.isEmpty {
        parts = receipt.questions.map { .prose($0) }
      } else {
        for answer in receipt.answers {
          if let question = answer.question ?? (receipt.answers.count == 1 ? receipt.questions.first : nil) { parts.append(.prose(question)) }
          parts.append(.plain(Self.answer(answer), muted: true))
          if answer.text?.isEmpty == false, !answer.files.isEmpty {
            parts.append(
              .facts(
                String(format: String(localized: "chat.receipt.attachedFiles", defaultValue: "Attached: %1$@"), Self.fileNames(answer.files))))
          }
        }
        copy = receipt.answers.map(Self.answer).joined(separator: "\n\n")
      }
    } else if let command = receipt.command {
      parts.append(.code(command))
      copy = command
    } else {
      let detail = receipt.detail ?? receipt.title
      parts.append(receipt.isPlan ? .prose(detail) : .plain(detail))
      copy = detail
    }
    if let feedback = receipt.feedback { parts.append(.plain(feedback)) }
    if let device = receipt.device {
      let name =
        switch device {
        case .thisPhone: String(localized: "chat.receipt.thisPhone", defaultValue: "this phone")
        case .computer: String(localized: "chat.receipt.computer", defaultValue: "the computer")
        case .other: String(localized: "chat.receipt.otherDevice", defaultValue: "another device")
        case .named(let name): name
        }
      parts.append(
        .facts(
          String(
            format: receipt.isCancelled
              ? String(localized: "chat.receipt.cancelledBy", defaultValue: "Cancelled on %1$@")
              : String(localized: "chat.receipt.resolver", defaultValue: "Answered on %1$@"), name)))
    }
    let look = Self.promptLook(item)
    let page = ChatDetailSheet.Page(
      title: receipt.isQuestion ? String(localized: "orcaios.chat.questionTitle", defaultValue: "Question") : look.text,
      subtitle: receipt.resolvedAt.map(MessageClock.full), parts: parts,
      copyTitle: receipt.command == nil
        ? String(localized: "common.copy", defaultValue: "Copy") : String(localized: "chat.toolSheet.copyCommand", defaultValue: "Copy command"),
      copyText: copy)
    present(ChatDetailSheet(links: detailLinks) { page }.inSheet(), animated: true)
  }

  // MARK: Workers' permission requests

  static func receiptLook(_ receipt: WorkerReceipt) -> ActivityLook {
    let format =
      switch receipt.sentence {
      case .youAllowed:
        String(localized: "chat.workerApproval.record.youAllowedFor", defaultValue: "You allowed <tool>%1$@</tool> for <task>%2$@</task>")
      case .youDenied:
        String(localized: "chat.workerApproval.record.youDeniedFor", defaultValue: "You denied <tool>%1$@</tool> for <task>%2$@</task>")
      case .coordinatorAllowed:
        String(
          localized: "chat.workerApproval.record.coordinatorAllowed",
          defaultValue: "Coordinator allowed <tool>%1$@</tool> for <task>%2$@</task>")
      case .coordinatorDenied:
        String(
          localized: "chat.workerApproval.record.coordinatorDenied", defaultValue: "Coordinator denied <tool>%1$@</tool> for <task>%2$@</task>")
      case .allowedInTerminal:
        String(
          localized: "chat.workerApproval.record.allowedInTerminal",
          defaultValue: "<tool>%1$@</tool> for <task>%2$@</task> allowed in its terminal")
      case .deniedInTerminal:
        String(
          localized: "chat.workerApproval.record.deniedInTerminal",
          defaultValue: "<tool>%1$@</tool> for <task>%2$@</task> denied in its terminal")
      case .allowedInChat:
        String(
          localized: "chat.workerApproval.record.allowedInChat", defaultValue: "<tool>%1$@</tool> for <task>%2$@</task> allowed in its chat")
      case .deniedInChat:
        String(localized: "chat.workerApproval.record.deniedInChat", defaultValue: "<tool>%1$@</tool> for <task>%2$@</task> denied in its chat")
      case .timedOut:
        String(localized: "chat.workerApproval.record.timedOut", defaultValue: "<tool>%1$@</tool> for <task>%2$@</task> timed out")
      case .workerEnded:
        String(
          localized: "chat.workerApproval.record.workerEnded",
          defaultValue: "<tool>%1$@</tool> for <task>%2$@</task> closed: the worker ended")
      case .unanswered:
        String(
          localized: "chat.workerApproval.record.closedUnnamed",
          defaultValue: "<tool>%1$@</tool> for <task>%2$@</task> closed without a recorded answer")
      }
    let icon: Lucide =
      switch receipt.tone {
      case .allowed: .shieldCheck
      case .denied: .shieldX
      case .closed: .shieldMinus
      }
    return ActivityLook(icon: icon, text: fill(format, receipt.tool, receipt.task), running: false, value: .time(receipt.closedAt))
  }

  func openReceipt(_ receipt: WorkerReceipt) {
    var parts: [ChatDetailSheet.Part] = []
    if let reason = receipt.reason {
      parts.append(
        .heading(
          receipt.reasonWasMessage
            ? String(localized: "chat.workerApproval.record.reasonSentAsMessage", defaultValue: "Reason, sent as a message")
            : String(localized: "chat.workerApproval.record.coordinatorReason", defaultValue: "Coordinator's reason")))
      parts.append(.plain(reason))
    }
    if let detail = receipt.detail { parts.append(.code(detail)) }
    parts.append(.link(String(localized: "chat.workerApproval.openWorker", defaultValue: "Open worker"), id: receipt.dispatchId))
    var links = detailLinks
    links.follow = { [weak self] _ in self?.openWorker(receipt.dispatchId, name: receipt.task) }
    let page = ChatDetailSheet.Page(
      title: Self.receiptLook(receipt).text, subtitle: MessageClock.full(receipt.closedAt), parts: parts,
      copyTitle: receipt.detail == nil ? nil : String(localized: "chat.toolSheet.copyCommand", defaultValue: "Copy command"),
      copyText: receipt.detail)
    present(ChatDetailSheet(links: links) { page }.inSheet(), animated: true)
  }

  // MARK: Subagents

  private static func state(_ agent: ChatSubagent) -> String {
    switch agent.knownState {
    case "working": String(localized: "chat.liveRail.working", defaultValue: "Working")
    case "idle": String(localized: "chat.subagentGroup.stateIdle", defaultValue: "idle")
    case "failed": String(localized: "chat.eventRow.failedValue", defaultValue: "failed")
    case "stopped": String(localized: "chat.subagentGroup.stateStopped", defaultValue: "stopped")
    case "completed": String(localized: "chat.eventRow.doneValue", defaultValue: "done")
    default: String(localized: "chat.subagentGroup.stateUnverifiable", defaultValue: "status unavailable")
    }
  }

  func subagentLook(_ agent: ChatSubagent, grouped: Bool) -> ActivityLook {
    var value: ActivityLook.Value = .text(Self.state(agent), failed: agent.state == "failed")
    if agent.isWorking || agent.knownState == "completed", let start = agent.workStartedAt, agent.isWorking || agent.settledAt != nil {
      value = .clock(from: start, to: agent.isWorking ? nil : agent.settledAt)
    }
    let said = AgentMail.firstLine(agent.lastMessage ?? "")
    let sentence = said.firstRange(of: /[.!?。！？](?=\s|$)/).map { String(said[..<$0.upperBound]) } ?? said
    let name = agent.givenName
    // A group's own line already says these are subagents.
    let kind = grouped && !name.isEmpty && name == agent.label.trimmingCharacters(in: .whitespacesAndNewlines)
      ? nil : String(localized: "chat.nativeChatToolLine.subagent", defaultValue: "Subagent")
    return ActivityLook(
      kind: kind, text: name, detail: agent.isWorking ? agent.operation : sentence, running: false,
      opens: agent.lastMessage != nil || agent.tokens != nil || agent.operation != nil || agent.agentType != nil || agent.model != nil
        || !model.subagentItems(agent.id).isEmpty,
      value: value, valueWord: agent.isWorking ? Self.state(agent) : nil, indented: grouped)
  }

  func groupLook(_ key: String, _ members: [ChatSubagent]) -> ActivityLook {
    let agents = members.map { member in currentSubagent(model.transcript.subagents.first { $0.id == member.id } ?? member) }
    let summary = SubagentSummary(agents)
    let words = summary.working > 0
      ? String.localizedStringWithFormat(
        String(localized: "chat.subagentGroup.started", defaultValue: "Kicked off %1$lld subagents"), summary.total)
      : String.localizedStringWithFormat(String(localized: "chat.subagentGroup.ran", defaultValue: "Ran %1$lld subagents"), summary.total)
    let verdict = Self.count(summary.verdict, summary.verdictCount)
    let alert = summary.alert.map { "+" + Self.count($0, summary.alertCount) }
    // Only what failed is red.
    let failure = summary.alert == "failed" ? alert : summary.alert == nil && summary.verdict == "failed" ? verdict : nil
    let detail = failure == nil ? [verdict, alert].compactMap { $0 }.joined(separator: " ") : alert == nil ? nil : verdict
    return ActivityLook(
      text: words, detail: detail, failure: failure, running: false, expanded: projection.opened.contains(key),
      value: summary.startedAt.map { .clock(from: $0, to: summary.working > 0 ? nil : summary.settledAt) })
  }

  private static func count(_ state: String, _ count: Int) -> String {
    let format: String
    switch state {
    case "completed": return String(localized: "chat.subagentGroup.stateCompleted", defaultValue: "completed")
    case "working": format = String(localized: "chat.subagentGroup.stateWorkingCount", defaultValue: "%1$lld working")
    case "idle": format = String(localized: "chat.subagentGroup.stateIdleCount", defaultValue: "%1$lld idle")
    case "failed": format = String(localized: "chat.subagentGroup.stateFailedCount", defaultValue: "%1$lld failed")
    case "stopped": format = String(localized: "chat.subagentGroup.stateStoppedCount", defaultValue: "%1$lld stopped")
    default: format = String(localized: "chat.subagentGroup.stateUnverifiableCount", defaultValue: "%1$lld with status unavailable")
    }
    return String.localizedStringWithFormat(format, count)
  }

  /// Its answer, or what it is doing, then its role, where it runs and its tokens. What it wrote and ran along
  /// the way opens from there.
  func openSubagent(_ fallback: ChatSubagent) {
    var links = detailLinks
    links.follow = { [weak self] _ in
      guard let self else { return }
      let call = { [weak self] in
        TranscriptItem.ToolCall(
          name: ChatDockView.name(fallback), input: .null, output: Self.transcriptText(self?.model.subagentItems(fallback.id) ?? []))
      }
      self.present(ToolOutputViewController.sheet(call: call(), load: nil, live: call), animated: true)
    }
    let sheet = ChatDetailSheet(links: links) { [weak self] in
      guard let self else { return .init(title: ChatDockView.name(fallback), parts: []) }
      let agent = self.currentSubagent(self.model.transcript.subagents.first { $0.id == fallback.id } ?? fallback)
      var parts: [ChatDetailSheet.Part] = []
      let said = agent.lastMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      if agent.isWorking, let doing = agent.operation { parts.append(.plain(doing, muted: true)) }
      if !said.isEmpty { parts.append(.prose(said)) }
      let role = agent.agentType.flatMap { type -> String? in
        let words = type.replacingOccurrences(of: "[-_]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty, words != "default" else { return nil }
        return words.lowercased() == "general purpose"
          ? String(localized: "components.native-chat.subagents.role.generalPurpose", defaultValue: "General purpose")
          : words.prefix(1).uppercased() + words.dropFirst()
      }
      let tokens = agent.tokens.flatMap { count in
        count > 0
          ? String(format: String(localized: "chat.subagentGroup.tokens", defaultValue: "%1$@ tokens"), ChatDockView.compact(count)) : nil
      }
      let facts = [role, agent.model, agent.effort, tokens].compactMap { $0 }.joined(separator: " · ")
      if !facts.isEmpty { parts.append(.facts(facts)) }
      if !self.model.subagentItems(agent.id).isEmpty {
        parts.append(.link(String(localized: "orcaios.chat.subagentSteps", defaultValue: "What it did"), id: "steps"))
      }
      let ran = agent.workStartedAt.flatMap { start in agent.settledAt.map { WorkSummaryView.duration(max(1, Int(($0 - start) / 1000))) } }
      return .init(
        title: ChatDockView.name(agent),
        subtitle: [ChatDockView.agentState(agent.state), ran].compactMap { $0 }.joined(separator: " · "), parts: parts,
        copyTitle: said.isEmpty ? nil : String(localized: "chat.toolSheet.copyAnswer", defaultValue: "Copy answer"), copyText: said)
    }
    present(sheet.inSheet(), animated: true)
  }

  // MARK: Workers

  /// A worker's task and its report, read whole from the host once it ended.
  func openWorker(_ id: String, name: String = "", task: String = "") {
    let model = model
    let report = WorkerReport()
    var links = detailLinks
    links.follow = { [weak self] _ in
      if let session = model.workers.first(where: { $0.id == id })?.sessionId { self?.onOpenChat?(session) }
    }
    let canOpen = onOpenChat != nil
    let sheet = ChatDetailSheet(links: links) {
      let worker = model.workers.first { $0.id == id }
      let title = worker.flatMap { $0.title.isEmpty ? nil : $0.title }
        ?? (name.isEmpty ? worker?.agent ?? ChatDockView.unnamedAgent : name)
      let said = report.text ?? worker?.summary ?? ""
      var parts: [ChatDetailSheet.Part] = []
      if !task.isEmpty { parts += [.heading(String(localized: "chat.toolSheet.asked", defaultValue: "Asked")), .prose(task)] }
      if !said.isEmpty {
        if !task.isEmpty { parts.append(.heading(String(localized: "chat.toolSheet.answer", defaultValue: "Answer"))) }
        parts.append(.prose(said))
      }
      if report.isReading { parts.append(.spinner) }
      return .init(
        title: title,
        subtitle: [worker.map { ChatDockView.agentState($0.displayState) }, worker?.agent.map(Self.agentName)]
          .compactMap { $0 }.joined(separator: " · "),
        parts: parts, copyTitle: said.isEmpty ? nil : String(localized: "chat.toolSheet.copyAnswer", defaultValue: "Copy answer"),
        copyText: said,
        action: canOpen && worker?.sessionId != nil ? String(localized: "chat.agentMessage.openWorker", defaultValue: "Open worker") : nil)
    }
    present(sheet.inSheet(), animated: true)
    guard !id.isEmpty, model.workers.first(where: { $0.id == id })?.state != "working" else { return }
    report.isReading = true
    Task {
      let text = await model.workerReport(id)
      report.isReading = false
      if let text, !text.isEmpty { report.text = text }
    }
  }

  // MARK: Messages between agents

  /// "Ava, Ben and 1 more".
  func mailNames(_ senders: [AgentMail.Sender], heading: AgentMail.Heading = .message, limit: Int = 3) -> String {
    var seen = Set<String>()
    let distinct = senders.filter { $0.address.isEmpty || seen.insert($0.key).inserted }
    let names = distinct.prefix(limit).map { $0.shownName ?? Self.unnamed(heading) }.joined(separator: ", ")
    if names.isEmpty { return Self.unnamed(heading) }
    guard distinct.count > limit else { return names }
    return String(
      format: String(localized: "chat.agentMessage.row.namesAndMore", defaultValue: "%1$@ and %2$lld more"), names, distinct.count - limit)
  }

  private static func unnamed(_ heading: AgentMail.Heading) -> String {
    heading.namesRecipient
      ? String(localized: "chat.agentMessage.unnamedRecipient", defaultValue: "an agent")
      : String(localized: "session.agentMessageAttribution.unnamedSender", defaultValue: "an agent")
  }

  /// The word before the name; a plain message has none.
  private static func kind(_ heading: AgentMail.Heading) -> String? {
    switch heading {
    case .started, .startedAgent: String(localized: "chat.agentMessage.kind.started", defaultValue: "Started")
    case .reopened: String(localized: "chat.agentMessage.kind.reopened", defaultValue: "Reopened")
    case .followedUp: String(localized: "chat.agentMessage.kind.followedUp", defaultValue: "Follow-up")
    case .handedOff: String(localized: "chat.agentMessage.kind.handedOff", defaultValue: "Handed off")
    case .task: String(localized: "chat.agentMessage.kind.task", defaultValue: "Task")
    case .worker, .coordinator, .message, .itemUpdate: nil
    }
  }

  /// The same as words on their own, for an earlier message under a newer one.
  private static func event(_ heading: AgentMail.Heading) -> String {
    switch heading {
    case .followedUp: String(localized: "chat.agentMessage.event.followedUp", defaultValue: "Sent follow-up")
    case .worker: String(localized: "chat.agentMessage.event.update", defaultValue: "Update")
    case .message, .coordinator, .itemUpdate: String(localized: "chat.agentMessage.event.message", defaultValue: "Message")
    default: kind(heading) ?? ""
    }
  }

  func mailLook(_ item: TranscriptItem) -> ActivityLook? {
    guard var look = deliveredMailLook(item) else { return nil }
    if projection.untakenMail.contains(item.id) {
      look.dimmed = true
      look.value = .text(String(localized: "chat.agentMessage.row.notTakenYet", defaultValue: "Not taken yet"), failed: false)
    }
    return look
  }

  /// VoiceOver says a message that arrives and waits, as its row reads; not those already there.
  func announceWaitingMail() {
    let before = heardMail
    heardMail = model.phase == .ready ? projection.untakenMail : nil
    guard let before, UIAccessibility.isVoiceOverRunning, view.window != nil else { return }
    for id in projection.untakenMail.subtracting(before).sorted() {
      guard let look = projection.items[id].flatMap(deliveredMailLook) else { continue }
      let state = String(localized: "chat.agentMessage.row.notSentYet", defaultValue: "not sent yet")
      UIAccessibility.post(notification: .announcement, argument: "\(look.text), \(state)" + (look.detail.map { ": \($0)" } ?? ""))
    }
  }

  private func deliveredMailLook(_ item: TranscriptItem) -> ActivityLook? {
    guard let mail = item.mail else { return nil }
    if case .itemUpdate(let owner) = mail.heading {
      return ActivityLook(
        icon: .listTodo,
        text: owner.map { "\(String(localized: "bots.items.chat.forBotLead", defaultValue: "For")) \($0)" }
          ?? String(localized: "bots.items.chat.itemUpdate", defaultValue: "Item update"),
        detail: mail.preview, running: false, value: .time(item.observedAt))
    }
    let single = Set(mail.senders.map(\.key)).count <= 1
    let last = mail.letters.last?.sender ?? mail.senders.first
    let worker = ChatWorker.about(mail, at: item.observedAt, in: model.workers)
    var badge: ActivityLook.Badge?
    if single, let worker, worker.state == "working" {
      badge = worker.pendingQuestion ? .asks : worker.isWorking ? (worker.activity == "working" ? .working : nil) : .idle
    }
    let names = mailNames(mail.letters.isEmpty ? mail.senders : mail.letters.map(\.sender), heading: mail.heading)
    var preview = mail.preview
    if mail.letters.isEmpty {
      preview = Self.withoutLeadingName(preview, names)
    } else if !preview.isEmpty {
      preview = String(
        format: String(localized: "chat.agentMessage.foldedSinglePreview", defaultValue: "%1$@, and %2$@ more"), preview,
        "\(mail.letters.count - 1)")
    } else {
      preview = Self.messageCount(mail.letters.count)
    }
    return ActivityLook(
      icon: last?.isScript == true ? .terminal : .bot, agent: last?.agent ?? worker?.agent,
      text: [Self.kind(mail.heading), names, forItems(item.id)].compactMap { $0 }.joined(separator: " "), detail: preview, running: false,
      opens: true, badge: badge, count: mail.letters.count, value: .time(item.observedAt))
  }

  /// "for <item>", when a bot linked the worker it started to its items.
  private func forItems(_ id: String) -> String? {
    guard let items = projection.startItems[id], !items.isEmpty else { return nil }
    let lead = String(localized: "chat.agentMessage.row.forItems", defaultValue: "for")
    return "\(lead) \(items.map(\.title).joined(separator: ", "))"
  }

  private static func messageCount(_ count: Int) -> String {
    String.localizedStringWithFormat(String(localized: "chat.agentMessage.foldedCount", defaultValue: "%1$lld messages"), count)
  }

  /// Mail often opens with its sender's name, which the row already says.
  private static func withoutLeadingName(_ preview: String, _ name: String) -> String {
    guard !name.isEmpty, preview.lowercased().hasPrefix(name.lowercased()) else { return preview }
    let after = preview.dropFirst(name.count)
    if let next = after.first, next.isLetter || next.isNumber || next == "_" { return preview }
    let rest = after.drop { " \t:,·—-：，".contains($0) }
    return rest.isEmpty ? preview : String(rest)
  }

  /// The machine result a worker hands back as JSON, which no one reads on a phone.
  private static func withoutResults(_ text: String) -> String {
    var kept: [Substring] = []
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    var at = 0
    while at < lines.count {
      let line = lines[at].trimmingCharacters(in: .whitespaces)
      guard let mark = ["```", "~~~"].first(where: line.hasPrefix),
        let end = lines[(at + 1)...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix(mark) })
      else {
        kept.append(lines[at])
        at += 1
        continue
      }
      let body = lines[(at + 1)..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
      let isResult = (body.hasPrefix("{") || body.hasPrefix("[")) && (try? JSONSerialization.jsonObject(with: Data(body.utf8))) != nil
      if !isResult { kept += lines[at...end] }
      at = end + 1
    }
    return kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func canOpen(_ sender: AgentMail.Sender) -> Bool { onOpenSender != nil && sender.canOpen }

  func openMail(_ item: TranscriptItem) {
    guard let mail = item.mail else { return }
    let whole = WorkerReport()
    let earlier = (projection.mergedMail[item.id] ?? []).compactMap { projection.items[$0] }
    let paths: [String] = { if case .message(let message) = item.body { message.imagePaths } else { [] } }()
    let worker = ChatWorker.about(mail, at: item.observedAt, in: model.workers)
    let opened = mail.senders.first?.sessionId ?? worker?.sessionId
    let several = Set(mail.senders.map(\.key)).count > 1
    var links = detailLinks
    let person = mail.senders.first.flatMap { canOpen($0) ? $0 : nil }
    links.follow = { [weak self] key in
      if let sender = key.flatMap({ key in mail.senders.first { $0.key == key } }) ?? person {
        self?.onOpenSender?(sender, mail.letters.filter { $0.sender.key == sender.key }.map(\.id))
      } else if let opened {
        self?.onOpenChat?(opened)
      }
    }
    let opensChat = (person != nil || (onOpenChat != nil && opened != nil)) && !several
    let model = model
    let waits = projection.untakenMail.contains(item.id)
    let title: String
    if case .itemUpdate = mail.heading {
      title = String(localized: "bots.items.chat.itemUpdate", defaultValue: "Item update")
    } else {
      title = mailNames(mail.letters.isEmpty ? mail.senders : mail.letters.map(\.sender), heading: mail.heading)
    }
    let sheet = ChatDetailSheet(links: links) { [weak self] in
      let shown = whole.mail ?? mail
      var parts: [ChatDetailSheet.Part] = []
      if several, let self {
        for sender in shown.senders where self.canOpen(sender) {
          parts.append(
            .link(
              String(
                format: String(localized: "chat.agentMessage.open", defaultValue: "Open %1$@"), sender.shownName ?? Self.unnamed(shown.heading)),
              id: sender.key))
        }
      }
      if !paths.isEmpty { parts.append(.images(paths)) }
      if shown.letters.contains(where: { !$0.subject.isEmpty || !$0.body.isEmpty }) {
        for letter in shown.letters {
          let name = letter.sender.shownName ?? Self.unnamed(shown.heading)
          parts.append(.heading([name, letter.type.map(Self.letterType)].compactMap { $0 }.joined(separator: " · ")))
          parts.append(.prose(Self.withoutResults([letter.subject, letter.body].filter { !$0.isEmpty }.joined(separator: "\n\n"))))
        }
      } else {
        let body = Self.withoutResults(shown.text)
        if !body.isEmpty { parts.append(.prose(body)) }
      }
      if let report = worker.flatMap({ worker in model.workers.first { $0.id == worker.id }?.summary }), mail.heading == .started, !report.isEmpty {
        parts += [.heading(String(localized: "chat.toolSheet.answer", defaultValue: "Answer")), .prose(Self.withoutResults(report))]
      }
      if whole.isReading { parts.append(.spinner) }
      for old in earlier {
        guard let past = old.mail else { continue }
        parts.append(
          .heading([Self.event(past.heading), self?.forItems(old.id), MessageClock.short(old.observedAt)].compactMap { $0 }.joined(separator: " · ")))
        let words = Self.withoutResults(past.text)
        if !words.isEmpty { parts.append(.prose(words)) }
      }
      return .init(
        title: title,
        subtitle: [
          mail.letters.isEmpty ? Self.kind(mail.heading) : Self.messageCount(mail.letters.count),
          waits ? String(localized: "chat.agentMessage.row.notTakenYet", defaultValue: "Not taken yet") : MessageClock.short(item.observedAt),
        ]
          .compactMap { $0 }.joined(separator: " · "),
        parts: parts, copyTitle: String(localized: "chat.message.copyMessage", defaultValue: "Copy message"), copyText: shown.text,
        action: !opensChat ? nil
          : mail.heading.isWorker
            ? String(localized: "chat.agentMessage.openWorker", defaultValue: "Open worker")
            : String(localized: "chat.agentMessage.openChat", defaultValue: "Open chat"))
    }
    present(sheet.inSheet(), animated: true)
    guard item.shortened else { return }
    whole.isReading = true
    Task {
      whole.mail = await model.fullItem(item.id)?.mail
      whole.isReading = false
    }
  }

  private static func letterType(_ type: String) -> String {
    switch type {
    case "worker_done": String(localized: "chat.eventRow.doneValue", defaultValue: "done")
    case "question", "decision_gate": String(localized: "orcaios.chat.mailQuestion", defaultValue: "question")
    case "status": String(localized: "chat.agentMessage.event.update", defaultValue: "Update")
    default: type.replacingOccurrences(of: "_", with: " ")
    }
  }
}

/// What a sheet reads from the host while it is open.
@Observable private final class WorkerReport {
  var text: String?
  var mail: AgentMail?
  var isReading = false
}
