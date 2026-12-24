import OrcaCore
import UIKit

/// Signing in to Claude or Codex on a desktop (accounts/sign-in/MobileHostAccountSignInSheet.tsx): its login
/// names a page this phone opens; then Claude's code comes back here, or Codex's is typed into the page.
final class AccountSignInViewController: SettingsPageViewController {
  private enum Shown {
    case running
    case failed(String)
  }

  private let session: HostSession
  private let provider: String
  private let accountId: String?
  private let onSignedIn: (AccountSignInStatus) -> Void
  private var run: AccountSignIn?
  private var shown = Shown.running
  private var opened = false
  private var copied = false
  private var sending = false
  private var refusal: String?
  private lazy var codeCell = CodeFieldCell { [weak self] in self?.submit() }

  init(session: HostSession, provider: String, accountId: String?, onSignedIn: @escaping (AccountSignInStatus) -> Void) {
    self.session = session
    self.provider = provider
    self.accountId = accountId
    self.onSignedIn = onSignedIn
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title =
      provider == "claude"
      ? String(localized: "accounts.hostSignIn.titleClaude", defaultValue: "Sign in to Claude")
      : String(localized: "accounts.hostSignIn.titleCodex", defaultValue: "Sign in to Codex")
    navigationItem.subtitle = String(
      format: String(localized: "accounts.hostSignIn.savedOn", defaultValue: "Saved on %1$@"), session.name)
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    codeCell.onChange = { [weak self] in
      guard let self, refusal != nil else { return }
      refusal = nil
      rebuild()
    }
    start()
  }

  /// Closing the sheet, by Cancel or by a swipe, stops the sign-in on the desktop.
  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if navigationController?.isBeingDismissed == true || isBeingDismissed { run?.cancel() }
  }

  private func start() {
    let run = AccountSignIn(AccountSignInTransport(api: session.api, provider: provider, accountId: accountId))
    self.run = run
    shown = .running
    (opened, copied, sending, refusal) = (false, false, false, nil)
    run.onChange = { [weak self] in self?.rebuild() }
    rebuild()
    // The run outlives the sheet: after a Cancel it goes on until the desktop has heard it, and an account
    // the desktop saved first is still named.
    let onSignedIn = onSignedIn
    Task { [weak self] in
      do {
        let status = try await run.run()
        if let self, self.run === run { dismiss(animated: true) }
        onSignedIn(status)
      } catch {
        guard let self, self.run === run, error as? AccountSignInError != .cancelled else { return }
        shown = .failed(Self.message(for: error))
        rebuild()
      }
    }
  }

  private static func message(for error: Error) -> String {
    switch error {
    case AccountSignInError.ownerSilent:
      String(
        localized: "accounts.hostSignIn.errors.ownerSilent",
        defaultValue: "The device that started this sign-in stopped answering.")
    case AccountSignInError.superseded:
      String(
        localized: "accounts.hostSignIn.errors.superseded",
        defaultValue: "An account change on this host stopped the sign-in. Start it again.")
    case AccountSignInError.noPrompt:
      String(
        localized: "accounts.hostSignIn.errors.noPrompt",
        defaultValue:
          "The server's login command didn't show a sign-in link within a minute. Update Orca on the server, then try again.")
    case AccountSignInError.failed(let own?) where !own.isEmpty: own
    case let error as RPCError: error.message
    default: String(localized: "accounts.hostSignIn.errors.failed", defaultValue: "Sign-in failed. Try again.")
    }
  }

  private func rebuild() {
    switch shown {
    case .failed(let message):
      isModalInPresentation = false
      sections = [
        Section(rows: [.status(icon: .circleAlert, color: Palette.statusRed, title: message, detail: nil)]),
        Section(rows: [
          .button(
            title: provider == "codex"
              ? String(localized: "accounts.hostSignIn.newCode", defaultValue: "Get a new code")
              : String(localized: "accounts.hostSignIn.tryAgain", defaultValue: "Try again")
          ) { [weak self] in self?.start() }
        ]),
      ]
    case .running:
      guard let status = run?.status, let prompt = status.prompt, status.phase == .waiting || status.phase == .verifying else {
        sections = [
          Section(rows: [
            .spinner(
              String(
                format: String(localized: "accounts.hostSignIn.starting", defaultValue: "Starting sign-in on %1$@…"), session.name))
          ])
        ]
        return
      }
      // A stray swipe while a code is on its way would throw it away.
      isModalInPresentation = opened
      sections = prompt.needsCode ? pasteSteps(prompt, verifying: status.phase == .verifying) : deviceSteps(prompt)
    }
  }

  private func openRow(_ url: URL) -> Row {
    .link(image: Self.step(1, done: opened), title: String(localized: "accounts.hostSignIn.openPage", defaultValue: "Open the sign-in page")) {
      [weak self] in
      UIApplication.shared.open(url) { opened in
        guard opened, let self else { return }
        self.opened = true
        self.rebuild()
      }
    }
  }

  private func copyRow(_ title: String, _ text: String) -> Row {
    .link(
      image: Lucide.copy.image(size: 16),
      title: copied ? String(localized: "accounts.hostSignIn.copied", defaultValue: "Copied") : title
    ) { [weak self] in
      UIPasteboard.general.string = text
      self?.copied = true
      self?.rebuild()
    }
  }

  /// Claude: the page ends with a code, which comes back here.
  private func pasteSteps(_ prompt: AccountSignInStatus.Prompt, verifying: Bool) -> [Section] {
    let busy = sending || verifying
    let paste = String(localized: "accounts.hostSignIn.pasteStep", defaultValue: "Paste the code")
    codeCell.field.isEnabled = !busy
    return [
      Section(rows: [
        openRow(prompt.url),
        copyRow(String(localized: "accounts.hostSignIn.copyLink", defaultValue: "Copy link"), prompt.url.absoluteString),
        .custom(stepCell(2, paste, done: verifying)),
        .custom(codeCell),
      ]),
      Section(
        footer: refusal,
        rows: [
          busy
            ? .spinner(String(localized: "accounts.hostSignIn.signingIn", defaultValue: "Signing in…"))
            : .button(title: String(localized: "accounts.hostSignIn.continue", defaultValue: "Continue")) { [weak self] in self?.submit() }
        ]),
    ]
  }

  /// Codex: the page takes the code shown here, and the desktop hears when it's done.
  private func deviceSteps(_ prompt: AccountSignInStatus.Prompt) -> [Section] {
    var rows = [openRow(prompt.url)]
    if let code = prompt.userCode {
      rows += [
        .custom(stepCell(2, String(localized: "accounts.hostSignIn.enterCodeStep", defaultValue: "Enter this code"), done: false)),
        .custom(codeLabelCell(code)),
        copyRow(String(localized: "accounts.hostSignIn.copyCode", defaultValue: "Copy code"), code),
      ]
    }
    return [
      Section(rows: rows),
      Section(rows: [
        .spinner(String(localized: "accounts.hostSignIn.waitingForPage", defaultValue: "Waiting for you to finish on the page"))
      ]),
    ]
  }

  private func submit() {
    let code = (codeCell.field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !code.isEmpty, !sending, let run else { return }
    sending = true
    refusal = nil
    codeCell.field.resignFirstResponder()
    rebuild()
    Task {
      do {
        try await run.submit(code: String(code.prefix(4096)))
      } catch {
        refusal = Self.message(for: error)
      }
      sending = false
      rebuild()
    }
  }

  private static func step(_ number: Int, done: Bool) -> UIImage {
    UIImage(
      systemName: done ? "checkmark.circle.fill" : "\(number).circle",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)) ?? UIImage()
  }

  private func stepCell(_ number: Int, _ title: String, done: Bool) -> UITableViewCell {
    let cell = UITableViewCell()
    cell.backgroundColor = Palette.bgRaised
    cell.selectionStyle = .none
    var content = UIListContentConfiguration.cell()
    content.image = Self.step(number, done: done)
    content.imageProperties.tintColor = Palette.textSecondary
    content.text = title
    content.textProperties.color = Palette.textPrimary
    SettingsList.size(&content)
    cell.contentConfiguration = content
    return cell
  }

  private func codeLabelCell(_ code: String) -> UITableViewCell {
    let cell = UITableViewCell()
    cell.backgroundColor = Palette.bgRaised
    cell.selectionStyle = .none
    let label = TextLabel(code, size: 26, letterSpacing: 3, alignment: .center)
    label.font = .monospacedSystemFont(ofSize: 26, weight: .semibold)
    label.adjustsFontSizeToFitWidth = true
    cell.contentView.addSubview(label)
    label.pin(to: cell.contentView, insets: UIEdgeInsets(top: 18, left: Spacing.lg, bottom: 16, right: Spacing.lg))
    cell.isAccessibilityElement = true
    cell.accessibilityLabel = code
    return cell
  }
}

private final class CodeFieldCell: UITableViewCell, UITextFieldDelegate {
  let field = UITextField()
  var onChange: (() -> Void)?
  private let onReturn: () -> Void

  init(onReturn: @escaping () -> Void) {
    self.onReturn = onReturn
    super.init(style: .default, reuseIdentifier: nil)
    backgroundColor = Palette.bgRaised
    selectionStyle = .none
    field.translatesAutoresizingMaskIntoConstraints = false
    field.placeholder = String(localized: "accounts.hostSignIn.codePlaceholder", defaultValue: "Code from the page")
    field.accessibilityLabel = String(localized: "accounts.hostSignIn.pasteStep", defaultValue: "Paste the code")
    field.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
    field.textColor = Palette.textPrimary
    field.autocapitalizationType = .none
    field.autocorrectionType = .no
    field.returnKeyType = .go
    field.clearButtonMode = .whileEditing
    field.delegate = self
    field.addAction(UIAction { [weak self] _ in self?.onChange?() }, for: .editingChanged)
    contentView.addSubview(field)
    field.pin(to: contentView, insets: UIEdgeInsets(top: 0, left: Spacing.lg, bottom: 0, right: Spacing.lg))
    field.heightAnchor.constraint(equalToConstant: 48).isActive = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    onReturn()
    return true
  }
}
