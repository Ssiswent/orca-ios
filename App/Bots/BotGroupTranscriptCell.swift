import OrcaCore
import UIKit

/// Hosts the same message and activity views used by a Bot's own chat.
final class BotGroupTranscriptCell: UITableViewCell {
  enum Kind: String, CaseIterable {
    case owner, reply, activity, head, note, thought

    init(_ content: BotGroupTranscriptRow.Content) {
      switch content {
      case .owner: self = .owner
      case .reply: self = .reply
      case .activity, .tools, .call, .thoughts, .prompt: self = .activity
      case .head: self = .head
      case .note: self = .note
      case .thoughtText: self = .thought
      }
    }
  }

  private let avatar = BotAvatarView(size: 24)
  private let person = UIImageView(image: UIImage(systemName: "person.crop.circle.fill"))
  private let name = TextLabel(size: Typography.metaSize, weight: .semibold, color: Palette.textSecondary, lines: 0)
  private let header = UIStackView()
  private let owner: UserMessageView?
  private let reply: AnswerView?
  private let activity: ActivityRowView?
  private let head: BotGroupTurnHeadView?
  private let note: BotGroupNoteView?
  private let thought: ThoughtTextView?

  struct Actions {
    var openURL: ((URL) -> Void)?
    var openPath: ((String) -> Void)?
    var openImage: ((Int) -> Void)?
    var scrollToTop: (() -> Void)?
    var stop: (() -> Void)?
    var reply: (() -> Void)?
  }

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    let kind = Kind(rawValue: reuseIdentifier ?? "") ?? .activity
    owner = kind == .owner ? UserMessageView(allowsRewind: false) : nil
    reply = kind == .reply ? AnswerView(
      allowsFork: false, replyLabel: String(localized: "tasks.projectComments.reply", defaultValue: "Reply")) : nil
    activity = kind == .activity ? ActivityRowView() : nil
    head = kind == .head ? BotGroupTurnHeadView() : nil
    note = kind == .note ? BotGroupNoteView() : nil
    thought = kind == .thought ? ThoughtTextView() : nil
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    if let alone = (activity as UIView?) ?? head ?? note ?? thought {
      contentView.addSubview(alone)
      alone.pin(to: contentView)
      return
    }
    guard let message = (owner as UIView?) ?? (reply as UIView?) else { return }
    header.axis = .horizontal
    header.alignment = .center
    header.spacing = Spacing.sm
    if kind == .owner {
      person.tintColor = Palette.textSecondary
      person.contentMode = .scaleAspectFit
      person.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        person.widthAnchor.constraint(equalToConstant: 24), person.heightAnchor.constraint(equalToConstant: 24),
      ])
      for view in [UIView(), name, person] { header.addArrangedSubview(view) }
    } else {
      for view in [avatar, name, UIView()] { header.addArrangedSubview(view) }
    }
    header.isAccessibilityElement = true
    header.accessibilityTraits = .header
    avatar.isAccessibilityElement = false
    person.isAccessibilityElement = false
    name.isAccessibilityElement = false
    header.layoutMargins = .init(top: Spacing.sm, left: Spacing.lg, bottom: 0, right: Spacing.lg)
    header.isLayoutMarginsRelativeArrangement = true
    let stack = UIStackView(arrangedSubviews: [header, message])
    stack.axis = .vertical
    contentView.addSubview(stack)
    stack.pin(to: contentView)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(
    _ row: BotGroupTranscriptRow, width: CGFloat, showsAuthor: Bool, bot: Bot?, session: HostSession? = nil, scale: CGFloat,
    images: [ImageViewerController.Source] = [], measuring: Bool = false, actions: Actions = Actions()
  ) {
    header.isHidden = !showsAuthor
    switch row.content {
    case let .owner(text, _, time):
      showName(String(localized: "bots.groups.you", defaultValue: "You"), scale: scale)
      owner?.onOpenImage = actions.openImage
      owner?.show(
        text: text, images: images, at: time, sending: row.delivery == .sending,
        notice: row.delivery == .failed
          ? String(localized: "session.structuredSendDelivery.messageNotSent", defaultValue: "Message not sent") : nil,
        sendingStatus: row.delivery == .sending
          ? String(localized: "bots.groups.sending", defaultValue: "Sending…") : nil,
        scale: scale)
    case let .reply(text, author, _, time, _):
      let label = author ?? String(localized: "bots.groups.unknownBot", defaultValue: "Bot")
      showName(label, scale: scale)
      if let bot { avatar.show(bot, session: session) } else { avatar.show(initialOf: label) }
      reply?.measures = measuring
      reply?.onOpenURL = actions.openURL
      reply?.onOpenPath = actions.openPath
      reply?.onScrollToTop = actions.scrollToTop
      reply?.onReply = actions.reply
      reply?.show(markdown: text, id: row.id, at: time, streaming: row.isOpen, width: width, scale: scale)
    case let .activity(event):
      activity?.wrapsText = true
      activity?.show(icon: event.icon, text: event.label, running: false, opens: false)
    case let .tools(calls, running, open):
      activity?.wrapsText = false
      activity?.show(
        icon: ToolCategory.icon(for: calls), text: ToolCategory.sentence(for: calls, live: running),
        detail: running ? calls.last?.summary : nil, running: running, expanded: open)
    case let .call(call):
      activity?.wrapsText = false
      activity?.show(
        icon: ToolCategory.of(call).icon, text: call.name, detail: call.summary, running: call.state == "running",
        attention: call.state == "failed", opens: false)
    case let .thoughts(running, open):
      activity?.wrapsText = false
      activity?.show(
        icon: .brain, text: String(localized: "chat.turnStatus.thinking", defaultValue: "Thinking"), running: running, expanded: open)
    case let .thoughtText(text):
      thought?.show(text, id: row.id, streaming: false)
    case let .prompt(item):
      let waiting = ChatProjection.isWaiting(item)
      let approval = if case .approval = item.body { true } else { false }
      activity?.wrapsText = false
      activity?.show(
        icon: waiting ? .messageSquareMore : .check,
        text: !waiting ? ChatViewController.receipt(item) : approval
          ? String(localized: "orcaios.chat.awaitingApproval", defaultValue: "Waiting for your approval")
          : String(localized: "orcaios.chat.awaitingAnswer", defaultValue: "Waiting for your answer"),
        detail: ChatViewController.promptTitle(item), running: false, attention: waiting, opens: waiting)
    case let .head(value):
      head?.onStop = actions.stop
      head?.onReply = actions.reply
      head?.show(value, bot: bot, session: session, scale: scale)
    case let .note(value):
      note?.show(value, session: session, scale: scale)
    }
  }

  private func showName(_ label: String, scale: CGFloat) {
    name.font = .systemFont(ofSize: ChatProse.metaSize * scale, weight: .semibold)
    name.text = label
    header.accessibilityLabel = label
  }
}

private extension BotGroupTranscriptRow.Activity {
  var icon: Lucide {
    switch self {
    case .paused: .pause
    case .automation: .clock
    default: .cornerDownRight
    }
  }

  var label: String {
    switch self {
    case let .asked(from, to): String(localized: "bots.groups.peerAsked", defaultValue: "\(from) asked \(to)")
    case let .told(from, to): String(localized: "bots.groups.peerTold", defaultValue: "\(from) told \(to)")
    case let .readReply(bot, peer):
      String(localized: "bots.groups.peerReadReplyFrom", defaultValue: "\(bot) read the reply from \(peer)")
    case let .readItems(bot): String(localized: "bots.groups.peerReadItems", defaultValue: "\(bot) read an update to its items")
    case let .followedUp(bot): String(localized: "bots.groups.peerFollowedUp", defaultValue: "\(bot) followed up")
    case let .paused(count):
      String(localized: "bots.groups.handoffsPaused", defaultValue: "Paused after \(count) hand-offs. Reply to continue.")
    case let .automation(name): String(localized: "chat.automation.ran", defaultValue: "Ran") + " · " + name
    }
  }
}
