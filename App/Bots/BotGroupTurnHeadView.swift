import OrcaCore
import UIKit

/// Whose words follow and where they stand: its face and name, the turn's clock, and Stop while it works
/// (bots/MobileBotGroupTurns.tsx).
final class BotGroupTurnHeadView: UIView {
  var onStop: (() -> Void)?
  var onReply: (() -> Void)?
  private let avatar = BotAvatarView(size: 24)
  private let name = TextLabel(size: Typography.metaSize, weight: .semibold, color: Palette.textSecondary, lines: 1)
  private let state = TextLabel(size: Typography.metaSize, color: Palette.textMuted, lines: 1, tabular: true)
  private let failure = TextLabel(size: Typography.metaSize, color: Palette.statusRed, lines: 1)
  private let time = TextLabel(size: Typography.metaSize, color: Palette.textMuted, lines: 1, tabular: true)
  private let chevron = LucideView(.chevronRight, size: 13, strokeWidth: 2, color: Palette.textMuted)
  private let stop = UIButton(configuration: .plain())
  private let reply = UIButton(configuration: .plain())
  private var clock: Timer?
  private var since: Double?

  init() {
    super.init(frame: .zero)
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let row = UIStackView(arrangedSubviews: [avatar, name, state, failure, time, chevron, UIView(), reply, stop])
    row.alignment = .center
    row.spacing = Spacing.sm
    row.setCustomSpacing(0, after: state)
    // The words shrink before the name, the failures or the time do.
    state.setContentCompressionResistancePriority(.fittingSizeLevel, for: .horizontal)
    for label in [failure, time] { label.setContentCompressionResistancePriority(.required, for: .horizontal) }
    row.isLayoutMarginsRelativeArrangement = true
    row.directionalLayoutMargins = .init(top: Spacing.sm, leading: Spacing.lg, bottom: 0, trailing: Spacing.lg - 8)
    addSubview(row)
    row.pin(to: self)
    row.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
    for (button, glyph, color) in [(stop, Lucide.square, Palette.textSecondary), (reply, .reply, Palette.textMuted)] {
      button.configuration?.image = glyph.image(size: 15, strokeWidth: 2.2)
      button.configuration?.baseForegroundColor = color
      button.configuration?.contentInsets = .init(top: 6, leading: 8, bottom: 6, trailing: 8)
      button.setContentHuggingPriority(.required, for: .horizontal)
    }
    stop.addAction(UIAction { [weak self] _ in
      UIImpactFeedbackGenerator(style: .medium).impactOccurred()
      self?.onStop?()
    }, for: .primaryActionTriggered)
    reply.addAction(UIAction { [weak self] _ in self?.onReply?() }, for: .primaryActionTriggered)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ head: BotGroupTranscriptRow.Head, bot: Bot?, session: HostSession?, scale: CGFloat) {
    avatar.show(bot ?? head.face, session: bot == nil ? nil : session)
    name.font = .systemFont(ofSize: ChatProse.metaSize * scale, weight: .semibold)
    state.font = .monospacedDigitSystemFont(ofSize: ChatProse.metaSize * scale, weight: .regular)
    name.text = bot?.name ?? head.face.name
    since = if case .working(let since?) = head.state { since } else { nil }
    let did = head.summary.flatMap { $0.isEmpty ? nil : $0 }
    state.text = did?.words ?? Self.words(head.state)
    failure.text = did?.failedWords.map { (did?.words.isEmpty == true ? "" : " · ") + $0 }
    time.text = if did != nil, case .worked(let seconds, _) = head.state { WorkSummaryView.duration(Int(seconds)) } else { nil }
    for label in [failure, time] {
      label.font = state.font
      label.isHidden = label.text == nil
    }
    state.textColor =
      switch head.state {
      case .worked(_, .failed), .remote(.notSent, _), .remote(.unknown, _): Palette.statusRed
      default: Palette.textMuted
      }
    chevron.isHidden = !head.canExpand
    chevron.transform = head.isExpanded ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
    stop.isHidden = !head.canStop
    stop.accessibilityLabel = String(localized: "bots.groups.stopValue", defaultValue: "Stop \(name.text ?? "")")
    reply.isHidden = !head.canReply
    reply.accessibilityLabel = String(localized: "bots.groups.replyToValue", defaultValue: "Reply to \(name.text ?? "")")
    tick()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    tick()
  }

  /// The clock runs only on screen.
  private func tick() {
    clock?.invalidate()
    clock = nil
    guard since != nil, window != nil else { return }
    let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, let since = self.since else { return }
        self.state.text = Self.words(.working(since: since))
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    clock = timer
  }

  static func words(_ state: BotGroupTranscriptRow.Head.State) -> String {
    switch state {
    case .removed: return String(localized: "bots.groups.memberRemoved", defaultValue: "Member removed")
    case .queued: return String(localized: "chat.queuedMessages.queuedState", defaultValue: "Queued")
    case .starting: return String(localized: "bots.groups.starting", defaultValue: "Starting…")
    case .notStarted: return String(localized: "bots.groups.notStarted", defaultValue: "Not started")
    case .ended: return String(localized: "session.agentChildRow.ended", defaultValue: "Ended")
    case .working(let since?):
      let time = WorkSummaryView.duration(max(0, Int(Date().timeIntervalSince1970 - since / 1000)))
      return String(localized: "chat.turnStatus.workingFor", defaultValue: "Working for \(time)")
    case .working(nil): return String(localized: "chat.turnStatus.working", defaultValue: "Working…")
    case .worked(let seconds, let verdict):
      let time = WorkSummaryView.duration(Int(seconds))
      switch verdict {
      case .worked: return String(localized: "chat.turnStatus.workedFor", defaultValue: "Worked for \(time)")
      case .interrupted: return String(localized: "chat.turnStatus.interruptedAfter", defaultValue: "Interrupted after \(time)")
      case .failed: return String(localized: "chat.turnStatus.failedAfter", defaultValue: "Failed after \(time)")
      }
    case .remote(let status, let computer):
      switch status {
      case .replied: return String(localized: "bots.groups.remoteReplied", defaultValue: "Replied on \(computer)")
      case .notice: return String(localized: "bots.groups.remoteNotice", defaultValue: "Didn't answer on \(computer)")
      case .notSent: return String(localized: "bots.groups.remoteNotSent", defaultValue: "Not sent to \(computer)")
      case .unknown: return String(localized: "bots.groups.remoteUnknown", defaultValue: "Delivery unknown")
      case .stopped: return String(localized: "bots.groups.remoteStopped", defaultValue: "Stopped here")
      case .sending: return String(localized: "bots.groups.remoteSending", defaultValue: "Asking on \(computer)…")
      case .asked: return String(localized: "bots.groups.remoteAsked", defaultValue: "Asked on \(computer)")
      }
    }
  }
}

/// A sentence under a turn's head: why it didn't start, how it ended, or when its limit lifts.
final class BotGroupNoteView: UIView {
  private let label = TextLabel(size: ChatProse.metaSize, color: Palette.textSecondary, lines: 0)

  init() {
    super.init(frame: .zero)
    label.translatesAutoresizingMaskIntoConstraints = false
    addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.lg),
      label.topAnchor.constraint(equalTo: topAnchor, constant: 4),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ note: BotGroupTranscriptRow.Note, session: HostSession?, scale: CGFloat) {
    label.font = .systemFont(ofSize: ChatProse.metaSize * scale)
    label.text = Self.words(note, session: session)
  }

  private static func words(_ note: BotGroupTranscriptRow.Note, session: HostSession?) -> String {
    switch note {
    case .error(let message, let failure): return BotFailureText.text(message, failure)
    case .ending(.stopped): return String(localized: "bots.groups.stoppedBeforeReply", defaultValue: "Stopped before replying")
    case .ending(.noReply): return String(localized: "bots.groups.noReply", defaultValue: "Ended without a reply")
    case .ending(.continued):
      return String(localized: "bots.groups.continuedInNextMessage", defaultValue: "Continued with your next message")
    case .nothingToReport: return String(localized: "bots.chat.nothingToReport", defaultValue: "Nothing to report")
    case .shortened(let computer):
      return String(localized: "bots.groups.remoteShortened", defaultValue: "Shortened. Full answer is on \(computer).")
    case .remote(let mayAnswer, let computer, let error, let failure):
      let answer = mayAnswer
        ? String(localized: "bots.groups.remoteMayAnswer", defaultValue: "May still answer on \(computer).") : nil
      return [answer, error.map { BotFailureText.text($0, failure) }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    case .usageLimit(let sessionId, _, let resetUnknown):
      let reached = String(localized: "bots.usageLimit.reachedTitle", defaultValue: "Usage limit reached")
      let stop = sessionId.flatMap { session?.chatStatuses[$0]?.usageLimit }
      guard let stop, stop.at / 1000 > Date().timeIntervalSince1970 else {
        guard resetUnknown else { return reached }
        return reached + " · "
          + String(localized: "components.native-chat.usageLimitActions.statusUnknown", defaultValue: "Reset time unknown.")
      }
      let time = BotRowText.clock(stop.at)
      return reached + " · " + (stop.continues
        ? String(localized: "bots.usageLimit.continuesAt", defaultValue: "Continues at \(time)")
        : String(localized: "bots.usageLimit.resetsDetail", defaultValue: "Resets \(time)"))
    }
  }
}
