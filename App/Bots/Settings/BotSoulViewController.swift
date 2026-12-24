import OrcaCore
import UIKit

/// SOUL.md as the desktop's Read view shows it; a phone can't write files, so Change in chat asks the bot
/// (soul-memory/MobileBotSoulAndMemory.tsx).
final class BotSoulViewController: BotHomeFilePageController {
  private let markdown = BotMarkdownCell()

  init(route: BotRoute) { super.init(route: route, path: "SOUL.md") }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.soul.title", defaultValue: "Soul")
    markdown.onHeightChange = { [weak self] in self?.tableView.performBatchUpdates(nil) }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    if markdown.setWidth(tableView.layoutMarginsGuide.layoutFrame.width), file.text != nil { refresh() }
  }

  override func build(_ bot: Bot, text: String) -> [Section] {
    let lines = text.isEmpty ? 0 : text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").count
    let words = text.split(whereSeparator: \.isWhitespace).count
    let stats = String(localized: "bots.soul.stats", defaultValue: "\(String(lines)) lines · \(String(words)) words")
    let empty = words == 0
    if !empty { markdown.show(text) }
    return [
      Section(
        header: "SOUL.md · " + stats,
        rows: [.custom(empty ? noteCell(String(localized: "bots.soul.empty", defaultValue: "No instructions yet.")) : markdown)]),
      Section(rows: [
        .link(
          image: Lucide.messageSquareText.image(size: 18, strokeWidth: 2),
          title: String(localized: "bots.soul.changeInChat", defaultValue: "Change in chat")
        ) { [weak self] in
          guard let self else { return }
          self.route.ask(
            String(localized: "bots.soul.changeDraft", defaultValue: "Change your SOUL.md so that "), from: self.navigationController)
        }
      ]),
    ]
  }
}

/// A document in the chat's own prose, filling a row.
final class BotMarkdownCell: UITableViewCell {
  private let body = ChatAnswerMarkdownView()
  private var width: CGFloat = 0
  var onHeightChange: (() -> Void)?

  init() {
    super.init(style: .default, reuseIdentifier: nil)
    backgroundColor = Palette.bgRaised
    selectionStyle = .none
    contentView.addSubview(body)
    body.pin(to: contentView, insets: UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 16))
    body.onHeightChange = { [weak self] in self?.onHeightChange?() }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// The row's width; true when it changed.
  func setWidth(_ width: CGFloat) -> Bool {
    guard width > 32, abs(self.width - width) > 0.5 else { return false }
    self.width = width
    body.setWidth(width - 32)
    return true
  }

  func show(_ text: String) { body.show(text, streaming: false, identity: "document") }
}
