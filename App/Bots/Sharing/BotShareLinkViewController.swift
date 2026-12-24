import OrcaCore
import UIKit

/// New bot › From a link (bots/sharing/MobileBotSharePasteLink.tsx): a short sheet with the line that says what
/// to do, then the link field, whose Paste reads the clipboard only when tapped. Continue waits until the text
/// reads as a bot link, then reviews what the bot comes with before making it.
final class BotShareLinkViewController: UIViewController {
  private let receive: BotShareReceive
  private let field = OutlinedField(monospace: true)
  private let pasteButton = UIButton(type: .system)
  private let errorLabel = TextLabel(size: 13, color: Palette.statusRed, lines: 0)
  private var clipboardFailed = false

  /// The sheet fits the page while it shows, as the official drawer does, and grows back for what follows.
  private static let detent = UISheetPresentationController.Detent.custom(identifier: .init("orca.botLink")) { _ in 170 }

  init(receive: BotShareReceive) {
    self.receive = receive
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemGroupedBackground
    title = String(localized: "bots.share.receive.fromLink", defaultValue: "From a link")
    navigationItem.largeTitleDisplayMode = .never
    let next = UIBarButtonItem(
      title: String(localized: "bots.share.receive.continue", defaultValue: "Continue"), style: .prominent,
      target: nil, action: nil)
    next.primaryAction = UIAction(title: next.title ?? "") { [weak self] _ in self?.review() }
    navigationItem.rightBarButtonItem = next

    let description = TextLabel(
      String(localized: "bots.share.receive.pasteDescription", defaultValue: "Paste a link someone shared."), size: 14,
      color: Palette.textSecondary, lines: 0)
    field.placeholder = String(localized: "bots.share.receive.linkPlaceholder", defaultValue: "https://app.orca.dev/bots/share/…")
    field.textField.accessibilityLabel = String(localized: "bots.share.receive.link", defaultValue: "Link")
    field.textField.keyboardType = .URL
    field.textField.returnKeyType = .go
    field.onChange = { [weak self] _ in self?.update() }
    field.onReturn = { [weak self] in self?.review() }
    var paste = UIButton.Configuration.plain()
    paste.contentInsets = .init(top: 6, leading: Spacing.sm, bottom: 6, trailing: 0)
    pasteButton.configuration = paste
    pasteButton.setContentHuggingPriority(.required, for: .horizontal)
    pasteButton.setContentCompressionResistancePriority(.required, for: .horizontal)
    pasteButton.addAction(
      UIAction { [weak self] _ in self?.paste() }, for: .primaryActionTriggered)
    field.trailing = pasteButton
    errorLabel.isHidden = true

    let stack = UIStackView(arrangedSubviews: [description, field, errorLabel])
    stack.axis = .vertical
    stack.spacing = Spacing.sm
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Spacing.xs),
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Spacing.lg),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Spacing.lg),
    ])
    update()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    resizeSheet(to: [Self.detent])
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    field.textField.becomeFirstResponder()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    resizeSheet(to: [.large()])
  }

  private func resizeSheet(to detents: [UISheetPresentationController.Detent]) {
    guard let sheet = navigationController?.sheetPresentationController else { return }
    sheet.animateChanges {
      sheet.detents = detents
      sheet.selectedDetentIdentifier = detents.first?.identifier
    }
  }

  private var shareId: String? { BotShareReview.shareId(in: field.text) }

  private func update() {
    navigationItem.rightBarButtonItem?.isEnabled = shareId != nil && !receive.reading && BotDirectory.refusal(receive.session) == nil
    // Paste shows while the field is empty.
    pasteButton.isHidden = !field.text.isEmpty
    pasteButton.configuration?.attributedTitle = AttributedString(
      clipboardFailed
        ? String(localized: "common.retry", defaultValue: "Retry") : String(localized: "bots.share.receive.paste", defaultValue: "Paste"),
      attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15), .foregroundColor: Palette.textSecondary]))
    errorLabel.isHidden = true
  }

  /// Reads the clipboard only when asked, as iOS asks on every read.
  private func paste() {
    let text = UIPasteboard.general.string
    clipboardFailed = text == nil
    if let text { field.text = text.trimmingCharacters(in: .whitespacesAndNewlines) }
    update()
    if text == nil {
      say(String(localized: "session.useTerminalPaste.clipboardReadFailed", defaultValue: "Couldn't read the clipboard"))
    } else if shareId == nil {
      sayInvalid()
    }
  }

  private func sayInvalid() {
    say(String(localized: "bots.share.receive.invalidLink", defaultValue: "Paste a valid bot link."))
  }

  private func review() {
    guard !receive.reading else { return }
    guard let shareId else { return sayInvalid() }
    guard BotDirectory.refusal(receive.session) == nil else { return }
    if let bot = receive.made(from: shareId) {
      let session = receive.session
      let page = BotShareNoticeViewController(
        have: bot, session: session,
        open: { [weak self] in
          guard let self else { return }
          navigationController?.dismiss(animated: true) { [receive] in receive.onCreated(bot, session) }
        },
        again: { [weak self] in
          guard let self else { return }
          navigationController?.popToViewController(self, animated: false)
          read(shareId)
        })
      navigationController?.pushViewController(page, animated: true)
      return
    }
    read(shareId)
  }

  private func read(_ shareId: String) {
    let spinner = UIActivityIndicatorView(style: .medium)
    spinner.startAnimating()
    let next = navigationItem.rightBarButtonItem
    navigationItem.rightBarButtonItem = UIBarButtonItem(customView: spinner)
    field.textField.isEnabled = false
    Task {
      let outcome = await receive.read(shareId, again: false)
      navigationItem.rightBarButtonItem = next
      field.textField.isEnabled = true
      update()
      guard navigationController?.topViewController === self else { return }
      switch outcome {
      case .review:
        navigationController?.pushViewController(
          BotShareReviewViewController(receive: receive) { [weak self] reason in
            guard let self else { return }
            navigationController?.popToViewController(self, animated: true)
            say(reason)
          }, animated: true)
      case .stopped: navigationController?.pushViewController(BotShareNoticeViewController(), animated: true)
      case .failed(let reason): say(reason)
      case .replaced: break
      }
    }
  }

  /// The error under the field, in red, as the official page shows it.
  private func say(_ message: String) {
    UINotificationFeedbackGenerator().notificationOccurred(.error)
    errorLabel.text = message
    errorLabel.isHidden = false
  }
}
