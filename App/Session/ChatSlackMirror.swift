import OrcaCore
import UIKit

/// Where a bot chat from Slack also posts, as a capsule over the composer that opens its sheet.
final class ChatSlackMirrorBar: UIView {
  var onOpen: (() -> Void)?
  private let button = UIButton(configuration: .glass())
  private var shown: (mirror: SlackMirror, bot: String)?

  init() {
    super.init(frame: .zero)
    addSubview(button)
    button.translatesAutoresizingMaskIntoConstraints = false
    button.configuration?.cornerStyle = .capsule
    button.configuration?.imagePadding = 6
    button.configuration?.titleLineBreakMode = .byTruncatingTail
    button.configuration?.contentInsets = .init(top: 6, leading: 12, bottom: 6, trailing: 12)
    button.addAction(UIAction { [weak self] _ in self?.onOpen?() }, for: .primaryActionTriggered)
    NSLayoutConstraint.activate([
      button.topAnchor.constraint(equalTo: topAnchor),
      button.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.sm),
      button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg),
      button.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Spacing.lg),
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
    ])
    isHidden = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ mirror: SlackMirror?, bot: String) {
    isHidden = mirror == nil
    guard let mirror, shown?.mirror != mirror || shown?.bot != bot else { return }
    shown = (mirror, bot)
    let failed = mirror.failed.isEmpty ? nil : String(
      localized: "components.native-chat.slackMirror.failed", defaultValue: "Not posted to Slack")
    let words = failed ?? (mirror.isOn ? SlackMirrorCopy.place(mirror) : SlackMirrorCopy.off(mirror))
    button.configuration?.attributedTitle = AttributedString(
      words, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 13, weight: .medium)]))
    button.configuration?.baseForegroundColor = failed == nil ? Palette.textSecondary : Palette.statusRed
    button.configuration?.image = SlackMark.image(size: 13, alpha: mirror.isOn ? 1 : 0.6)
    let full = mirror.isOn ? SlackMirrorCopy.alsoPosts(mirror, bot: bot) : SlackMirrorCopy.off(mirror)
    button.accessibilityLabel = [failed, full].compactMap { $0 }.joined(separator: ". ")
  }
}

enum SlackMark {
  private static let parts: [(UInt32, String)] = [
    (0xE01E5A, "M5.042 15.165a2.528 2.528 0 0 1-2.52 2.523A2.528 2.528 0 0 1 0 15.165a2.527 2.527 0 0 1 2.522-2.52h2.52v2.52zM6.313 15.165a2.527 2.527 0 0 1 2.521-2.52 2.527 2.527 0 0 1 2.521 2.52v6.313A2.528 2.528 0 0 1 8.834 24a2.528 2.528 0 0 1-2.521-2.522v-6.313z"),
    (0x36C5F0, "M8.834 5.042a2.528 2.528 0 0 1-2.521-2.52A2.528 2.528 0 0 1 8.834 0a2.528 2.528 0 0 1 2.521 2.522v2.52H8.834zM8.834 6.313a2.528 2.528 0 0 1 2.521 2.521 2.528 2.528 0 0 1-2.521 2.521H2.522A2.528 2.528 0 0 1 0 8.834a2.528 2.528 0 0 1 2.522-2.521h6.312z"),
    (0x2EB67D, "M18.956 8.834a2.528 2.528 0 0 1 2.522-2.521A2.528 2.528 0 0 1 24 8.834a2.528 2.528 0 0 1-2.522 2.521h-2.522V8.834zM17.688 8.834a2.528 2.528 0 0 1-2.523 2.521 2.527 2.527 0 0 1-2.52-2.521V2.522A2.527 2.527 0 0 1 15.165 0a2.528 2.528 0 0 1 2.523 2.522v6.312z"),
    (0xECB22E, "M15.165 18.956a2.528 2.528 0 0 1 2.523 2.522A2.528 2.528 0 0 1 15.165 24a2.527 2.527 0 0 1-2.52-2.522v-2.522h2.52zM15.165 17.688a2.527 2.527 0 0 1-2.52-2.523 2.526 2.526 0 0 1 2.52-2.52h6.313A2.527 2.527 0 0 1 24 15.165a2.528 2.528 0 0 1-2.522 2.523h-6.313z"),
  ]

  static func image(size: CGFloat, alpha: CGFloat = 1) -> UIImage {
    UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { context in
      context.cgContext.scaleBy(x: size / 24, y: size / 24)
      for (color, d) in parts {
        let path = CGMutablePath()
        SVGPathParser.append(d, to: path)
        context.cgContext.addPath(path)
        let channels = [16, 8, 0].map { CGFloat(color >> $0 & 0xFF) / 255 }
        context.cgContext.setFillColor(red: channels[0], green: channels[1], blue: channels[2], alpha: alpha)
        context.cgContext.fillPath()
      }
    }.withRenderingMode(.alwaysOriginal)
  }
}

/// What the capsule and the sheet say of the thread (slackMirrorView).
enum SlackMirrorCopy {
  static func place(_ mirror: SlackMirror) -> String {
    if mirror.isDM { return String(localized: "components.native-chat.slackMirror.shortDm", defaultValue: "Slack DM") }
    guard let channel = mirror.channel(nil) else {
      return String(localized: "components.native-chat.slackMirror.shortThread", defaultValue: "Slack thread")
    }
    return String(format: String(localized: "components.native-chat.slackMirror.shortChannel", defaultValue: "%1$@ thread"), channel)
  }

  static func off(_ mirror: SlackMirror) -> String {
    switch mirror.block {
    case .threadUnavailable:
      String(localized: "components.native-chat.slackMirror.offUnavailable", defaultValue: "Only in Orca · thread unavailable")
    case .notInChannel:
      String(localized: "components.native-chat.slackMirror.offNotInChannel", defaultValue: "Only in Orca · not in channel")
    case nil: String(localized: "components.native-chat.slackMirror.off", defaultValue: "Only in Orca")
    }
  }

  static func alsoPosts(_ mirror: SlackMirror, bot: String) -> String {
    if mirror.isDM, mirror.isOwn {
      return String(
        format: String(localized: "components.native-chat.slackMirror.ownDm", defaultValue: "Also posts to your DM with %1$@"), bot)
    }
    if mirror.isDM {
      guard let name = mirror.opener else {
        return String(
          format: String(localized: "components.native-chat.slackMirror.someonesDm", defaultValue: "Also posts to a DM with %1$@"), bot)
      }
      return String(
        format: String(localized: "components.native-chat.slackMirror.theirDm", defaultValue: "Also posts to %1$@'s DM with %2$@"), name, bot)
    }
    guard let channel = mirror.channel(nil) else {
      return String(localized: "components.native-chat.slackMirror.thread", defaultValue: "Also posts to the Slack thread")
    }
    return String(
      format: String(localized: "components.native-chat.slackMirror.channel", defaultValue: "Also posts to %1$@ thread"), channel)
  }

  static func heading(_ mirror: SlackMirror, _ status: SlackMirror.Status?) -> String {
    if mirror.isDM { return String(localized: "components.native-chat.slackMirror.headingDm", defaultValue: "Slack DM") }
    guard let channel = mirror.channel(status) else {
      return String(localized: "components.native-chat.slackMirror.headingThread", defaultValue: "Slack thread")
    }
    return String(
      format: String(localized: "components.native-chat.slackMirror.headingChannel", defaultValue: "Slack thread in %1$@"), channel)
  }

  /// Who sees it, or why it can't post.
  static func detail(_ mirror: SlackMirror, _ status: SlackMirror.Status?, bot: String) -> String {
    let channel = mirror.channel(status)
    switch mirror.block {
    case .threadUnavailable:
      return String(
        localized: "components.native-chat.slackMirror.detailUnavailable",
        defaultValue: "This Slack thread was deleted or its channel archived.")
    case .notInChannel:
      guard let channel else {
        return String(
          format: String(
            localized: "components.native-chat.slackMirror.detailRemoved", defaultValue: "%1$@ was removed from the channel."), bot)
      }
      return String(
        format: String(localized: "components.native-chat.slackMirror.detailRemovedFrom", defaultValue: "%1$@ was removed from %2$@."),
        bot, channel)
    case nil: break
    }
    if status?.postsAsYou == false {
      return String(
        format: String(
          localized: "components.native-chat.slackMirror.detailFallback",
          defaultValue: "Posts as %1$@ with your name. Update in Slack to post under your name."), bot)
    }
    if mirror.isDM, mirror.isOwn {
      return String(
        format: String(
          localized: "components.native-chat.slackMirror.detailOwnDm",
          defaultValue: "Your messages and %1$@'s replies. Only you see this DM. Tool calls and workers stay in Orca."), bot)
    }
    if mirror.isDM {
      guard let name = mirror.opener else {
        return String(
          format: String(
            localized: "components.native-chat.slackMirror.detailSomeonesDm",
            defaultValue: "Your messages and %1$@'s replies. The person in this DM sees them. Tool calls and workers stay in Orca."), bot)
      }
      return String(
        format: String(
          localized: "components.native-chat.slackMirror.detailTheirDm",
          defaultValue: "Your messages and %1$@'s replies. %2$@ sees them in their DM. Tool calls and workers stay in Orca."), bot, name)
    }
    guard let channel else {
      return String(
        format: String(
          localized: "components.native-chat.slackMirror.detailThread",
          defaultValue: "Your messages and %1$@'s replies. Everyone in the channel can see them. Tool calls and workers stay in Orca."), bot)
    }
    return String(
      format: status?.isExternal == true
        ? String(
          localized: "components.native-chat.slackMirror.detailExternal",
          defaultValue:
            "Your messages and %1$@'s replies. Everyone in %2$@ can see them, including people outside your workspace. Tool calls and workers stay in Orca."
        )
        : String(
          localized: "components.native-chat.slackMirror.detailChannel",
          defaultValue: "Your messages and %1$@'s replies. Everyone in %2$@ can see them. Tool calls and workers stay in Orca."),
      bot, channel)
  }

  static func reason(_ post: SlackMirror.Post) -> String? {
    switch post.reason {
    case .empty: String(localized: "components.native-chat.slackMirror.reasonEmpty", defaultValue: "There was nothing to post.")
    case .tooLong:
      String(localized: "components.native-chat.slackMirror.reasonTooLong", defaultValue: "The message is too long for Slack.")
    case .file: String(localized: "components.native-chat.slackMirror.reasonFile", defaultValue: "A file is too large for Slack.")
    case .other: nil
    }
  }

  /// What can be done with a message Slack didn't take: again, its words, or no more of it.
  static func actions(
    _ post: SlackMirror.Post, text: String?, retries: Bool, act: @escaping (ChatSessionModel.SlackPostAction) -> Void
  ) -> [UIMenuElement] {
    var actions: [UIMenuElement] = []
    if retries {
      actions.append(
        UIAction(title: String(localized: "bots.slack.setup.retry", defaultValue: "Try again"), image: Lucide.rotateCcw.image(size: 18)) { _ in
          act(.retry)
        })
    }
    if let text {
      actions.append(
        UIAction(
          title: String(localized: "components.native-chat.slackMirror.copyText", defaultValue: "Copy text"),
          image: Lucide.copy.image(size: 18)
        ) { _ in
          UIPasteboard.general.string = text
          Haptics.select()
        })
    }
    actions.append(
      UIAction(
        title: String(localized: "components.native-chat.dismissDeliveryNotice", defaultValue: "Dismiss"), image: Lucide.x.image(size: 18)
      ) { _ in act(.dismiss) })
    return actions
  }
}

/// The thread's switch, who sees what it posts, and the messages Slack didn't take.
final class ChatSlackMirrorSheet: SettingsPageViewController {
  private let model: ChatSessionModel
  private let bot: String
  private var shown: SlackMirror?
  private var status: SlackMirror.Status?

  init(model: ChatSessionModel, bot: String) {
    self.model = model
    self.bot = bot
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    Task { [weak self, model] in
      guard let read = await model.slackMirrorStatus() else { return }
      self?.status = read
      self?.rebuild()
    }
  }

  override func updateProperties() {
    super.updateProperties()
    // The transcript moves while the agent writes; a rebuild then would close an open menu.
    if model.slackMirror != shown || shown == nil { rebuild() }
  }

  private func rebuild() {
    guard let mirror = model.slackMirror else {
      if view.window != nil { dismiss(animated: true) }
      return
    }
    shown = mirror
    title = SlackMirrorCopy.heading(mirror, status)
    var next = [
      Section(
        footer: SlackMirrorCopy.detail(mirror, status, bot: bot),
        rows: [
          .toggle(
            title: String(localized: "components.native-chat.slackMirror.switch", defaultValue: "Post this chat to Slack"),
            isOn: mirror.isOn, enabled: mirror.block == nil,
            onChange: { [weak self, model] on in self?.run { await model.setSlackMirror(on) } })
        ]),
      Section(rows: [
        .link(
          image: SlackMark.image(size: 18),
          title: String(
            format: String(localized: "components.native-chat.connectorAsker.open", defaultValue: "Open in %1$@"), "Slack"),
          action: { UIApplication.shared.open(mirror.url) })
      ]),
    ]
    if !mirror.failed.isEmpty {
      next.append(
        Section(
          header: String(localized: "components.native-chat.slackMirror.failed", defaultValue: "Not posted to Slack"),
          rows: mirror.failed.map { .custom(cell($0, retries: mirror.block == nil)) }))
    }
    sections = next
  }

  private func cell(_ post: SlackMirror.Post, retries: Bool) -> UITableViewCell {
    let text = words(of: post.id)
    let reason = SlackMirrorCopy.reason(post)
    var content = UIListContentConfiguration.subtitleCell()
    content.text = text ?? reason ?? String(localized: "components.native-chat.slackMirror.failed", defaultValue: "Not posted to Slack")
    content.secondaryText = text == nil ? nil : reason
    content.textProperties.color = Palette.textPrimary
    content.textProperties.numberOfLines = 2
    content.secondaryTextProperties.color = Palette.statusRed
    let cell = UITableViewCell()
    cell.selectionStyle = .none
    cell.contentConfiguration = content
    let more = UIButton(configuration: .plain())
    more.configuration?.image = UIImage(systemName: "ellipsis")
    more.configuration?.baseForegroundColor = Palette.textSecondary
    more.accessibilityLabel = String(localized: "session.queuedMessageCardRow.moreActions", defaultValue: "More actions")
    more.showsMenuAsPrimaryAction = true
    more.menu = UIMenu(
      children: SlackMirrorCopy.actions(post, text: text, retries: retries) { [weak self, model] action in
        self?.run { await model.act(onSlackPost: post.id, action) }
      })
    more.frame.size = CGSize(width: 44, height: 44)
    cell.accessoryView = more
    return cell
  }

  private func words(of id: String) -> String? {
    guard case .message(let message)? = model.transcript.items.last(where: { $0.id == id })?.body else { return nil }
    let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
  }

  /// Rebuilt either way: a refused switch goes back to where it was.
  private func run(_ change: @escaping () async -> String?) {
    Task { [weak self] in
      let refusal = await change()
      self?.rebuild()
      if let refusal, let self, self.view.window != nil { self.showAlert(title: refusal, message: nil) }
    }
  }
}

extension ChatViewController {
  var slackBotName: String {
    let name = hostSession?.bots.bots.first { $0.id == model.slackMirror?.botId }?.name
    return SlackMirror.plain(name) ?? "Bot"
  }

  func showSlackMirror() {
    composer.endEditing(true)
    let sheet = ChatSlackMirrorSheet(model: model, bot: slackBotName)
    let navigation = UINavigationController(rootViewController: sheet)
    navigation.sheetPresentationController?.detents = [.medium(), .large()]
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    present(navigation, animated: true)
  }
}
