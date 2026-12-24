import OrcaCore
import UIKit

/// The words of one step (MobileNativeChatToolLine.tsx, native-chat-tool-row-verb-copy.ts).
enum ToolStepWords {
  static func verb(_ verb: ToolLine.Verb) -> String {
    func word(_ key: String, _ fallback: String) -> String { Bundle.main.localizedString(forKey: key, value: fallback, table: nil) }
    switch verb {
    case .updatingPlan: return word("chat.toolRun.liveTodoListOnce", "Updating the plan")
    case .updatedPlan: return word("chat.toolRun.settledTodoListOnce", "Updated the plan")
    default: return word("chat.nativeChatToolLine.\(verb.rawValue)", verb.rawValue)
    }
  }

  /// "Edited Theme.swift", or the command, or the agent's own words for it.
  static func sentence(_ line: ToolLine) -> String {
    if let skill = line.skill {
      return String(format: String(localized: "chat.nativeChatToolLine.loadedSkill", defaultValue: "Loaded %1$@ skill"), skill)
    }
    if line.standsAlone { return line.target }
    return joined([line.verb.map(verb) ?? line.name, line.target])
  }

  static func sentence(_ file: ChatEdit.File) -> String {
    let name = (file.path as NSString).lastPathComponent
    switch file.change {
    case .added: return joined([verb(.added), name])
    case .deleted: return joined([verb(.deleted), name])
    case .edited: return joined([verb(.edited), name])
    case .renamed: return joined([verb(.renamed), "\((file.oldPath.map { ($0 as NSString).lastPathComponent }) ?? "") → \(name)"])
    }
  }

  private static func joined(_ parts: [String]) -> String { parts.filter { !$0.isEmpty }.joined(separator: " ") }

  static func outcome(_ outcome: TranscriptItem.ToolCall.Outcome) -> String {
    switch outcome {
    case .running: String(localized: "chat.eventRow.running", defaultValue: "Running")
    case .done: String(localized: "chat.toolSheet.done", defaultValue: "Done")
    case .failed: String(localized: "chat.toolSheet.failed", defaultValue: "Failed")
    case .stopped: String(localized: "chat.toolSheet.stopped", defaultValue: "Stopped")
    }
  }

  static func duration(_ seconds: Int) -> String {
    if seconds < 60 {
      return String(format: String(localized: "chat.nativeChatToolLine.durationSeconds", defaultValue: "%1$@s"), "\(seconds)")
    }
    if seconds < 3600 {
      return String(
        format: String(localized: "chat.nativeChatToolLine.durationMinutes", defaultValue: "%1$@m %2$@s"), "\(seconds / 60)", "\(seconds % 60)")
    }
    return String(
      format: String(localized: "chat.nativeChatToolLine.durationHours", defaultValue: "%1$@h %2$@m %3$@s"),
      "\(seconds / 3600)", "\(seconds / 60 % 60)", "\(seconds % 60)")
  }

  /// "Failed · exit 1 · 12s": what a clean, quick step leaves out isn't news.
  static func status(_ call: TranscriptItem.ToolCall, task: ChatBackgroundRun?) -> String {
    var parts = [outcome(task.map { $0.isRunning ? .running : $0.state == .stopped ? .stopped : call.outcome } ?? call.outcome)]
    if let exit = call.exitCode, exit != 0 {
      parts.append(String(format: String(localized: "chat.toolSheet.exitCode", defaultValue: "exit %1$@"), "\(exit)"))
    }
    if let ms = call.durationMs, ms >= 1000 { parts.append(duration(Int(ms / 1000))) }
    return parts.joined(separator: " · ")
  }

  // MARK: Background tasks

  static func state(_ run: ChatBackgroundRun) -> String {
    switch run.state {
    case .working: String(localized: "session.backgroundTask.stateWorking", defaultValue: "working")
    case .monitoring: String(localized: "session.backgroundTask.stateMonitoring", defaultValue: "monitoring")
    case .waiting: String(localized: "session.backgroundTask.stateWaiting", defaultValue: "waiting")
    case .done: String(localized: "session.backgroundTask.stateDone", defaultValue: "done")
    case .failed: String(localized: "chat.eventRow.failedValue", defaultValue: "failed")
    case .stopped: String(localized: "session.backgroundTask.stateIdle", defaultValue: "stopped")
    case .unknown: String(localized: "session.backgroundTask.stateUnverifiable", defaultValue: "status unavailable")
    }
  }

  /// "stopped · 1m 2s".
  static func status(_ run: ChatBackgroundRun) -> String {
    var parts = [state(run)]
    if let tokens = run.tokens, tokens > 0 { parts.append(ChatDockView.compact(tokens)) }
    if let seconds = run.seconds { parts.append(duration(seconds)) }
    return parts.joined(separator: " · ")
  }

  static func name(_ run: ChatBackgroundRun) -> String {
    if !run.name.isEmpty { return run.name }
    switch run.kind {
    case "agent": return String(localized: "session.backgroundTask.agent", defaultValue: "Background agent")
    case "workflow": return String(localized: "session.backgroundTask.workflow", defaultValue: "Background workflow")
    case "command": return String(localized: "session.backgroundTask.command", defaultValue: "Background command")
    case "monitor": return String(localized: "session.backgroundTask.monitor", defaultValue: "Background monitor")
    default: return String(localized: "session.backgroundTask.task", defaultValue: "Background task")
    }
  }

  static func icon(_ run: ChatBackgroundRun) -> Lucide {
    switch run.kind {
    case "agent": .bot
    case "command": .squareTerminal
    case "monitor": .activity
    case "workflow": .workflow
    default: .circleHelp
    }
  }
}

/// One step of an opened run: what it did on one line, and only news at the end of it, a failure, a stop, a task
/// it left running. Its command, output or diff opens in a sheet.
final class ToolStepView: UIView {
  private let icon = LucideView(.wrench, size: 13, strokeWidth: 2, color: Palette.textMuted)
  private let words = TextLabel(size: ChatProse.metaSize, color: Palette.textSecondary, lines: 1)
  private let counts = DiffCountsLabel()
  private let news = TextLabel(size: ChatProse.metaSize, color: Palette.textMuted, lines: 1)

  init() {
    super.init(frame: .zero)
    let rule = UIView()
    rule.backgroundColor = Palette.borderSubtle
    rule.translatesAutoresizingMaskIntoConstraints = false
    addSubview(rule)
    words.lineBreakMode = .byTruncatingTail
    words.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    for label in [counts, news] { label.setContentCompressionResistancePriority(.required, for: .horizontal) }
    let row = UIStackView(arrangedSubviews: [icon, words, counts, UIView(), news])
    row.spacing = 6
    row.alignment = .center
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      rule.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg + 7),
      rule.widthAnchor.constraint(equalToConstant: 1),
      rule.topAnchor.constraint(equalTo: topAnchor),
      rule.bottomAnchor.constraint(equalTo: bottomAnchor),
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg + 23),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      row.topAnchor.constraint(equalTo: topAnchor),
      row.bottomAnchor.constraint(equalTo: bottomAnchor),
      row.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
    ])
    isAccessibilityElement = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ call: TranscriptItem.ToolCall, task: ChatBackgroundRun?, opens: Bool) {
    let line = call.line
    let failed = call.outcome == .failed
    let trailing = failed || call.outcome == .stopped ? ToolStepWords.outcome(call.outcome) : task.map(ToolStepWords.status)
    show(icon: failed ? .circleAlert : line.category.icon, text: ToolStepWords.sentence(line), news: trailing, failed: failed, opens: opens)
  }

  func show(_ file: ChatEdit.File) {
    let icon: Lucide = switch file.change {
    case .added: .filePlus2
    case .deleted: .fileMinus2
    case .edited, .renamed: .filePen
    }
    show(icon: icon, text: ToolStepWords.sentence(file), news: nil, failed: false, opens: true)
    counts.show(added: file.added, removed: file.removed)
  }

  private func show(icon glyph: Lucide, text: String, news trailing: String?, failed: Bool, opens: Bool) {
    icon.icon = glyph
    icon.color = failed ? Palette.statusRed : Palette.textMuted
    words.text = text
    counts.isHidden = true
    news.text = trailing
    news.textColor = failed ? Palette.statusRed : Palette.textMuted
    news.isHidden = trailing == nil
    accessibilityLabel = [text, trailing].compactMap { $0 }.joined(separator: ", ")
    accessibilityTraits = opens ? .button : .staticText
    accessibilityHint = opens ? String(localized: "chat.nativeChatToolLine.opensDetails", defaultValue: "Opens its details") : nil
  }
}

/// "+4 −1", without the side that is nothing.
final class DiffCountsLabel: UILabel {
  func show(added: Int, removed: Int) {
    let text = NSMutableAttributedString()
    let font = UIFont.monospacedDigitSystemFont(ofSize: ChatProse.metaSize, weight: .regular)
    if added > 0 { text.append(NSAttributedString(string: "+\(added)", attributes: [.font: font, .foregroundColor: Palette.statusGreen])) }
    if removed > 0 {
      text.append(
        NSAttributedString(string: (added > 0 ? " " : "") + "−\(removed)", attributes: [.font: font, .foregroundColor: Palette.statusRed]))
    }
    attributedText = text
    isHidden = text.length == 0
    accessibilityLabel = Self.words(added, removed)
  }

  static func words(_ added: Int, _ removed: Int) -> String {
    [added > 0 ? "+\(added)" : nil, removed > 0 ? "−\(removed)" : nil].compactMap { $0 }.joined(separator: " ")
  }
}

/// A background task's own row: one that failed, or that no step on screen started.
final class BackgroundRunView: UIView {
  private let icon = LucideView(.circleAlert, size: 15, strokeWidth: 2, color: Palette.textMuted)
  private let name = TextLabel(size: ChatProse.metaSize, color: Palette.textSecondary, lines: 1)
  private let state = TextLabel(size: ChatProse.metaSize, color: Palette.textMuted, lines: 1)
  private let failure = TextLabel(size: ChatProse.metaSize, color: Palette.statusRed, lines: 1)
  private let chevron = LucideView(.chevronRight, size: 13, strokeWidth: 2, color: Palette.textMuted)

  init() {
    super.init(frame: .zero)
    name.lineBreakMode = .byTruncatingTail
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    failure.lineBreakMode = .byTruncatingTail
    let row = UIStackView(arrangedSubviews: [icon, name, UIView(), state, chevron])
    row.spacing = Spacing.sm
    row.alignment = .center
    let column = UIStackView(arrangedSubviews: [row, failure])
    column.axis = .vertical
    column.spacing = 2
    column.translatesAutoresizingMaskIntoConstraints = false
    addSubview(column)
    NSLayoutConstraint.activate([
      column.topAnchor.constraint(equalTo: topAnchor, constant: 7),
      column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
      column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
    ])
    isAccessibilityElement = true
    accessibilityTraits = .button
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ run: ChatBackgroundRun) {
    let failed = run.state == .failed
    icon.icon = failed ? .circleAlert : ToolStepWords.icon(run)
    icon.color = failed ? Palette.statusRed : Palette.textMuted
    name.font = run.isCommand ? Typography.mono(ChatProse.metaSize - 1) : .systemFont(ofSize: ChatProse.metaSize)
    name.text = ToolStepWords.name(run)
    state.text = failed ? ToolStepWords.state(run) : ToolStepWords.status(run)
    state.textColor = failed ? Palette.statusRed : Palette.textMuted
    failure.text = failed ? run.lastLine ?? run.sentence : nil
    failure.isHidden = failure.text == nil
    accessibilityLabel = [name.text, state.text, failure.text].compactMap { $0 }.joined(separator: ", ")
  }
}

/// A plan the agent keeps: how far it is, and what this update changed, or the whole list.
final class TaskListView: UIView {
  private let stack = UIStackView()

  init(inset: CGFloat = Spacing.lg + 23) {
    super.init(frame: .zero)
    stack.axis = .vertical
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 7),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ tasks: ChatTasks, since previous: ChatTasks? = nil, header: Bool = true) {
    stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    if header {
      let icon = LucideView(.listChecks, size: 13, strokeWidth: 2, color: Palette.textMuted)
      let title = TextLabel(String(localized: "chat.taskList.title", defaultValue: "Tasks"), size: ChatProse.metaSize, color: Palette.textSecondary)
      let count = TextLabel("\(tasks.completed)/\(tasks.entries.count)", size: ChatProse.metaSize, color: Palette.textMuted, tabular: true)
      let row = UIStackView(arrangedSubviews: [icon, title, count, UIView()])
      row.spacing = 6
      row.alignment = .center
      stack.addArrangedSubview(row)
    }
    if let previous {
      let changes = tasks.changes(since: previous)
      if changes.isEmpty { note(String(localized: "chat.taskList.unchanged", defaultValue: "Tasks unchanged")) }
      for (change, entry) in changes { add(entry, words: Self.words(change, entry), struck: false) }
    } else if tasks.entries.isEmpty {
      note(String(localized: "chat.taskList.empty", defaultValue: "No tasks"))
    } else {
      for entry in tasks.entries { add(entry, words: entry.label, struck: entry.status == .completed || entry.status == .skipped) }
    }
  }

  private func note(_ text: String) {
    stack.addArrangedSubview(TextLabel(text, size: ChatProse.metaSize, color: Palette.textMuted))
  }

  private func add(_ entry: ChatTasks.Entry, words: String, struck: Bool) {
    let glyph: Lucide = switch entry.status {
    case .completed: .circleCheck
    case .inProgress: .circleDot
    case .skipped: .circleMinus
    case .failed: .circleX
    case .pending: .circle
    }
    let active = entry.status == .inProgress
    let icon = LucideView(
      glyph, size: 14, strokeWidth: 2, color: entry.status == .failed ? Palette.statusRed : active ? Palette.textPrimary : Palette.textMuted)
    let label = UILabel()
    label.numberOfLines = 0
    var attributes: [NSAttributedString.Key: Any] = [
      .font: UIFont.systemFont(ofSize: ChatProse.metaSize), .foregroundColor: active ? Palette.textPrimary : Palette.textSecondary,
    ]
    if struck {
      attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
      attributes[.foregroundColor] = Palette.textMuted
    }
    label.attributedText = NSAttributedString(string: words, attributes: attributes)
    let row = UIStackView(arrangedSubviews: [icon, label])
    row.spacing = Spacing.sm
    row.alignment = .firstBaseline
    icon.setContentHuggingPriority(.required, for: .horizontal)
    row.alignment = .top
    row.isAccessibilityElement = true
    row.accessibilityLabel = String(
      format: String(localized: "chat.taskList.taskStatus", defaultValue: "%1$@: %2$@"), Self.status(entry.status), words)
    stack.addArrangedSubview(row)
  }

  private static func status(_ status: ChatTasks.Status) -> String {
    switch status {
    case .completed: String(localized: "chat.taskList.completed", defaultValue: "Completed")
    case .inProgress: String(localized: "chat.taskList.inProgress", defaultValue: "In progress")
    case .pending: String(localized: "chat.taskList.pending", defaultValue: "Pending")
    case .skipped: String(localized: "chat.taskList.skipped", defaultValue: "Skipped")
    case .failed: String(localized: "chat.taskList.failed", defaultValue: "Failed")
    }
  }

  private static func words(_ change: ChatTasks.Change, _ entry: ChatTasks.Entry) -> String {
    let format = switch change {
    case .added: String(localized: "chat.taskList.added", defaultValue: "Added %1$@")
    case .removed: String(localized: "chat.taskList.removed", defaultValue: "Removed %1$@")
    case .started: String(localized: "chat.taskList.started", defaultValue: "Started %1$@")
    case .completed: String(localized: "chat.taskList.finished", defaultValue: "Completed %1$@")
    case .skipped: String(localized: "chat.taskList.skippedTask", defaultValue: "Skipped %1$@")
    case .failed: String(localized: "chat.taskList.failedTask", defaultValue: "Failed %1$@")
    case .reset: String(localized: "chat.taskList.reset", defaultValue: "Marked pending: %1$@")
    case .updated: String(localized: "chat.taskList.updated", defaultValue: "Updated %1$@")
    }
    return String(format: format, change == .updated ? entry.label : entry.content)
  }
}

/// The files a turn changed, under its reply (MobileNativeChatTurnDiffRollup.tsx): one row a file however many
/// edits it took, opening its diffs.
final class ChangedFilesView: UIView {
  static let limit = 20

  var onOpen: ((ChatEdit.TurnFile) -> Void)?
  var onFold: (() -> Void)?
  var onShowAll: (() -> Void)?
  private let stack = UIStackView()
  private let card = UIView()

  init() {
    super.init(frame: .zero)
    card.layer.cornerRadius = Radius.surface
    card.layer.cornerCurve = .continuous
    card.layer.borderWidth = 1
    card.layer.borderColor = Palette.borderSubtle.cgColor
    card.translatesAutoresizingMaskIntoConstraints = false
    stack.axis = .vertical
    stack.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(stack)
    addSubview(card)
    NSLayoutConstraint.activate([
      card.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.sm),
      card.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.sm),
      card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 2),
      stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -2),
      stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Spacing.md),
      stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Spacing.md),
    ])
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ChangedFilesView, _) in
      view.card.layer.borderColor = Palette.borderSubtle.cgColor
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ files: [ChatEdit.TurnFile], folded: Bool, all: Bool) {
    stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    let title = TextLabel(
      String.localizedStringWithFormat(
        String(localized: "components.native-chat.turnDiff.changed", defaultValue: "Changed %1$lld files"), files.count),
      size: ChatProse.metaSize, color: Palette.textSecondary, lines: 1)
    let counts = DiffCountsLabel()
    counts.show(added: files.reduce(0) { $0 + $1.added }, removed: files.reduce(0) { $0 + $1.removed })
    var head: [UIView] = [title, counts]
    if files.contains(where: \.truncated) {
      head.append(
        TextLabel(
          String(localized: "components.native-chat.turnDiff.partial", defaultValue: "Partial diff"), size: ChatProse.metaSize,
          color: Palette.textMuted, lines: 1))
    }
    let chevron = LucideView(.chevronRight, size: 13, strokeWidth: 2, color: Palette.textMuted)
    chevron.transform = folded ? .identity : CGAffineTransform(rotationAngle: .pi / 2)
    add(head + [UIView(), chevron], label: title.text ?? "", selected: !folded) { [weak self] in self?.onFold?() }
    guard !folded else { return }
    for file in all ? files[...] : files.prefix(Self.limit) {
      let name = TextLabel((file.path as NSString).lastPathComponent, size: ChatProse.metaSize, color: Palette.textPrimary, lines: 1)
      let folder = TextLabel((file.path as NSString).deletingLastPathComponent, size: ChatProse.metaSize, color: Palette.textMuted, lines: 1)
      folder.lineBreakMode = .byTruncatingHead
      folder.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      let counts = DiffCountsLabel()
      counts.show(added: file.added, removed: file.removed)
      let open = LucideView(.chevronRight, size: 13, strokeWidth: 2, color: Palette.textMuted)
      add([name, folder, UIView(), counts, open], label: "\(file.path), \(DiffCountsLabel.words(file.added, file.removed))") { [weak self] in
        self?.onOpen?(file)
      }
    }
    if !all, files.count > Self.limit {
      let more = TextLabel(
        String.localizedStringWithFormat(
          String(localized: "components.native-chat.turnDiff.showMoreFiles", defaultValue: "Show %1$lld more"), files.count - Self.limit),
        size: ChatProse.metaSize, color: Palette.accentBlue, lines: 1)
      add([more, UIView()], label: more.text ?? "") { [weak self] in self?.onShowAll?() }
    }
  }

  private func add(_ views: [UIView], label: String, selected: Bool = false, action: @escaping () -> Void) {
    let row = UIStackView(arrangedSubviews: views)
    row.spacing = Spacing.sm
    row.alignment = .center
    row.heightAnchor.constraint(greaterThanOrEqualToConstant: 38).isActive = true
    for case let count as DiffCountsLabel in views { count.setContentCompressionResistancePriority(.required, for: .horizontal) }
    let tap = UIButton(type: .custom)
    tap.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
    tap.accessibilityLabel = label
    if selected { tap.accessibilityTraits.insert(.selected) }
    tap.translatesAutoresizingMaskIntoConstraints = false
    row.addSubview(tap)
    tap.pin(to: row)
    stack.addArrangedSubview(row)
  }
}
