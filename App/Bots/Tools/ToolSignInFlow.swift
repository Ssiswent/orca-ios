import Observation
import OrcaCore
import UIKit

/// Signing in from the phone: the page opens in the phone's browser, which ends on the computer's own return
/// address, and that address is pasted back (tools/use-bot-tool-phone-sign-in.ts).
@MainActor
@Observable
final class ToolSignInFlow {
  enum Way: Equatable {
    /// Orca signs in, on the host.
    case owned(ToolSignInTarget, capability: String?)
    /// The bot's agent CLI does.
    case held(botId: String, name: String)
  }

  struct Attempt: Equatable {
    var url: String?
    var finishing: Bool
  }

  private(set) var attempt: Attempt?
  private(set) var failure: ToolSignInFailure?
  private(set) var needsUpdate = false
  /// A refused start or paste, in words to show.
  private(set) var error: String?
  private(set) var starting = false
  @ObservationIgnored var onSignedIn: () -> Void = {}
  @ObservationIgnored private let session: HostSession
  @ObservationIgnored private let way: Way
  /// The attempt this phone's page waits on.
  @ObservationIgnored private var waiting: ToolSignInAttempt?
  /// Each start or cancel bumps it, so an older attempt's answers are dropped.
  @ObservationIgnored private var generation = 0

  private static let retry = Duration.seconds(2)
  private static let heldWatch: TimeInterval = 600

  init(session: HostSession, way: Way) {
    self.session = session
    self.way = way
  }

  convenience init(session: HostSession, botId: String, tool: BotTool) {
    self.init(
      session: session,
      way: tool.signIn == nil
        ? .held(botId: botId, name: tool.name)
        : .owned(.tool(botId: botId, name: tool.name), capability: HostCapability.botToolSignIn))
  }

  private var api: HostAPI { session.api }

  func start() {
    leave()
    let mine = generation
    failure = nil
    needsUpdate = false
    error = nil
    if case .owned(_, let capability?) = way, let status = session.status, !status.supports(capability) {
      needsUpdate = true
      return
    }
    starting = true
    Task {
      do {
        switch way {
        case .owned(let target, _):
          let first = try await api.startSignIn(target)
          // Left before the host answered: end what it started.
          guard mine == generation else { return await api.cancelSignIn(target, flowId: first.flowId) }
          settle(first)
          if case .waiting(let page, _) = first.state {
            Self.open(page)
            Task { await follow(target, first, mine) }
          }
        case .held(let botId, let name):
          let page = try await api.connectBotTool(botId: botId, name: name)
          guard mine == generation else { return }
          if let page {
            attempt = Attempt(url: page, finishing: false)
            Self.open(page)
          } else {
            // Its CLI opened the page on the computer; only that browser can finish it.
            error = ToolText.failure(.desktopOnly, host: session.name)
          }
        }
      } catch {
        if mine == generation { self.error = ToolText.error(error, session: session) }
      }
      if mine == generation { starting = false }
    }
  }

  func openAgain() { attempt?.url.map(Self.open) }

  /// Sends the address the browser landed on.
  func finish(_ address: String) {
    guard let current = attempt, !current.finishing else { return }
    let mine = generation
    error = nil
    switch way {
    case .held(let botId, let name):
      attempt?.finishing = true
      Task {
        do {
          try await api.finishBotToolSignIn(botId: botId, name: name, address: address)
          await watch(botId, name, mine)
        } catch {
          refuse(error, mine)
        }
      }
    case .owned(let target, _):
      guard let waiting else { return }
      guard let query = waiting.query(pasted: address) else {
        error = String(
          localized: "bots.tools.signIn.notThisSignIn",
          defaultValue: "That address isn’t from this sign-in. Paste the address you landed on.")
        return
      }
      attempt?.finishing = true
      Task {
        do {
          let next = try await api.finishSignIn(target, flowId: waiting.flowId, query: query)
          if mine == generation { settle(next) }
        } catch {
          refuse(error, mine)
        }
      }
    }
  }

  /// Nobody can paste into a closed page, so the host's attempt ends with it.
  func cancel() {
    leave()
    attempt = nil
    starting = false
    error = nil
  }

  /// A refused paste spends nothing: the page waits for the right address.
  private func refuse(_ error: Error, _ mine: Int) {
    guard mine == generation else { return }
    attempt?.finishing = false
    self.error = ToolText.error(error, session: session)
  }

  private func leave() {
    generation += 1
    if let waiting, case .owned(let target, _) = way {
      Task { [api] in await api.cancelSignIn(target, flowId: waiting.flowId) }
    }
    waiting = nil
  }

  private func settle(_ next: ToolSignInAttempt) {
    switch next.state {
    case .done:
      end()
      error = nil
      onSignedIn()
    case .failed(let code):
      end()
      failure = code
      error = ToolText.failure(code, host: session.name)
    case .finishing:
      attempt?.finishing = true
    case .waiting(let page, _):
      // A wait that timed out with nothing new; a Finish under way stays under way.
      if waiting?.flowId == next.flowId, waiting?.revision == next.revision { return }
      waiting = next
      attempt = Attempt(url: page, finishing: false)
    }
  }

  /// A later answer about this attempt changes nothing.
  private func end() {
    generation += 1
    waiting = nil
    attempt = nil
    starting = false
  }

  private func follow(_ target: ToolSignInTarget, _ first: ToolSignInAttempt, _ mine: Int) async {
    var revision = first.revision
    while mine == generation {
      let next = try? await api.waitSignIn(target, flowId: first.flowId, after: revision)
      guard mine == generation else { return }
      guard let next else {
        if Date().timeIntervalSince1970 * 1000 > first.expiresAt { return fail(.expired) }
        try? await Task.sleep(for: Self.retry)
        continue
      }
      revision = next.revision
      settle(next)
    }
  }

  /// The CLI finishes on its own; it is asked until it says how it went.
  private func watch(_ botId: String, _ name: String, _ mine: Int) async {
    let deadline = Date().addingTimeInterval(Self.heldWatch)
    while mine == generation, Date() < deadline {
      let status = (try? await api.botToolSignInStatus(botId: botId, name: name)) ?? "pending"
      guard mine == generation else { return }
      if status == "done" {
        end()
        return onSignedIn()
      }
      if status != "pending" { return fail(.refused) }
      try? await Task.sleep(for: Self.retry)
    }
    if mine == generation { fail(.expired) }
  }

  private func fail(_ code: ToolSignInFailure) {
    end()
    failure = code
    error = ToolText.failure(code, host: session.name)
  }

  /// The host names this page; only a web page may open.
  private static func open(_ page: String) {
    guard ToolNaming.isURL(page), let url = URL(string: page) else { return }
    UIApplication.shared.open(url)
  }
}

/// The three steps of a paste-back sign-in, set up before the browser opens so the page that won't load at the end
/// isn't a surprise (tools/MobileBotToolSignInPage.tsx).
final class ToolSignInViewController: SettingsPageViewController {
  private let app: String
  private let session: HostSession
  private let flow: ToolSignInFlow
  private let onSignedIn: () -> Void
  private let field = BotFieldCell(
    placeholder: String(localized: "bots.tools.signIn.pastePlaceholder", defaultValue: "Paste the address"),
    label: String(localized: "bots.tools.address", defaultValue: "Address"), code: true)
  private lazy var finishItem = UIBarButtonItem(
    title: String(localized: "bots.tools.signIn.finish", defaultValue: "Finish"), style: .prominent, target: self,
    action: #selector(finish))

  /// `onSignedIn` runs once this page has gone.
  init(app: String, session: HostSession, flow: ToolSignInFlow, onSignedIn: @escaping () -> Void) {
    self.app = app
    self.session = session
    self.flow = flow
    self.onSignedIn = onSignedIn
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  static func sheet(app: String, session: HostSession, flow: ToolSignInFlow, onSignedIn: @escaping () -> Void) -> UIViewController {
    let navigation = UINavigationController(
      rootViewController: ToolSignInViewController(app: app, session: session, flow: flow, onSignedIn: onSignedIn))
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    // A swipe would end the attempt the browser is still on.
    navigation.isModalInPresentation = true
    return navigation
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.tools.signIn.title", defaultValue: "Sign in to \(app)")
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .cancel,
      primaryAction: UIAction { [weak self] _ in
        self?.flow.cancel()
        self?.dismiss(animated: true)
      })
    navigationItem.rightBarButtonItem = finishItem
    tableView.keyboardDismissMode = .onDrag
    field.field.keyboardType = .URL
    field.onChange = { [weak self] _ in self?.setNeedsUpdateProperties() }
    field.onReturn = { [weak self] in self?.finish() }
    flow.onSignedIn = { [weak self] in
      guard let self else { return }
      UINotificationFeedbackGenerator().notificationOccurred(.success)
      let done = self.onSignedIn
      self.dismiss(animated: true, completion: done)
    }
  }

  private var online: Bool { session.connectionState == .connected }
  private var shown: [AnyHashable] = []

  override func updateProperties() {
    super.updateProperties()
    let attempt = flow.attempt
    let pasted = !field.trimmed.isEmpty
    finishItem.isEnabled = online && pasted && attempt.map { !$0.finishing } == true
    field.field.isEnabled = attempt?.finishing != true
    // The rows are rebuilt only when they change, so the field keeps its keyboard.
    let state: [AnyHashable] = [attempt?.url, attempt?.finishing, pasted && attempt != nil, flow.error, flow.needsUpdate, flow.starting, online]
    guard state != shown else { return }
    shown = state
    let keepsKeyboard = field.field.isFirstResponder
    sections = build(attempt, pasted: pasted && attempt != nil)
    if keepsKeyboard, attempt != nil { field.field.becomeFirstResponder() }
  }

  private func build(_ attempt: ToolSignInFlow.Attempt?, pasted: Bool) -> [Section] {
    let steps = [
      (
        String(localized: "bots.tools.signIn.action", defaultValue: "Sign in"),
        String(localized: "bots.tools.signIn.step1Detail", defaultValue: "Sign in to \(app) and allow access.")
      ),
      (
        String(localized: "bots.tools.signIn.step2", defaultValue: "Copy the address"),
        String(
          localized: "bots.tools.signIn.step2Detail", defaultValue: "The last page won’t load. That’s expected. Copy its address.")
      ),
      (
        String(localized: "bots.tools.signIn.step3", defaultValue: "Paste it here"),
        String(localized: "bots.tools.signIn.step3Detail", defaultValue: "Orca finishes the sign-in on \(session.name).")
      ),
    ]
    var sections: [Section] = []
    if !online {
      sections.append(
        Section(rows: [
          .value(
            icon: .wifiOff, title: String(localized: "bots.items.write.offline", defaultValue: "\(session.name) is offline."),
            value: String(localized: "common.retry", defaultValue: "Retry"),
            action: { [weak self] in self.map { page in Task { await page.session.refresh() } } })
        ]))
    }
    sections.append(
      Section(
        rows: steps.enumerated().map { index, step in
          .custom(StepCell(number: index + 1, done: index < 2 && pasted, title: step.0, detail: step.1))
        }))
    if flow.needsUpdate {
      sections.append(Section(rows: [Self.updateRow(host: session.name)]))
    } else if attempt == nil || attempt?.url != nil {
      let open = attempt == nil
      sections.append(
        Section(rows: [
          flow.starting
            ? .spinner(String(localized: "bots.tools.signIn.open", defaultValue: "Open sign-in page"))
            : .button(
              title: open
                ? String(localized: "bots.tools.signIn.open", defaultValue: "Open sign-in page")
                : String(localized: "bots.tools.signIn.openAgain", defaultValue: "Open page again"),
              enabled: !open || online
            ) { [weak self] in open ? self?.flow.start() : self?.flow.openAgain() }
        ]))
    }
    if let attempt {
      sections.append(
        Section(
          rows: [.custom(field)]
            + (attempt.finishing ? [.spinner(String(localized: "bots.tools.face.finishing", defaultValue: "Finishing sign-in…"))] : [])))
    }
    if let error = flow.error {
      sections.append(Section(rows: [.status(icon: .triangleAlert, color: Palette.statusRed, title: error, detail: nil)]))
    }
    return sections
  }

  static func updateRow(host: String) -> Row {
    .status(
      icon: .circleArrowUp, color: Palette.agentQuestion,
      title: String(localized: "bots.tools.face.updateHost", defaultValue: "Update Orca on \(host)"),
      detail: String(localized: "bots.tools.signInNeedsNewerOrca", defaultValue: "Signing in to apps needs a newer version."))
  }

  @objc private func finish() {
    let address = field.trimmed
    if !address.isEmpty { flow.finish(address) }
  }
}

/// A numbered step, ticked once it is done.
private final class StepCell: UITableViewCell {
  init(number: Int, done: Bool, title: String, detail: String) {
    super.init(style: .default, reuseIdentifier: nil)
    backgroundColor = Palette.bgRaised
    selectionStyle = .none
    let badge = UIView()
    badge.backgroundColor = done ? Palette.textPrimary : Palette.translucentFill
    badge.layer.cornerRadius = 12
    let mark: UIView
    if done {
      mark = UIImageView(image: Lucide.check.image(size: 14, strokeWidth: 3).withTintColor(Palette.bgBase, renderingMode: .alwaysOriginal))
    } else {
      mark = TextLabel("\(number)", size: 13, weight: .semibold)
    }
    mark.translatesAutoresizingMaskIntoConstraints = false
    badge.addSubview(mark)
    let words = UIStackView(arrangedSubviews: [
      TextLabel(title, size: 15, weight: .medium, lines: 0), TextLabel(detail, size: 13, color: Palette.textSecondary, lines: 0),
    ])
    words.axis = .vertical
    words.spacing = 2
    let row = UIStackView(arrangedSubviews: [badge, words])
    row.spacing = Spacing.md
    row.alignment = .top
    contentView.addSubview(row)
    row.pin(to: contentView, insets: UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 16))
    NSLayoutConstraint.activate([
      badge.widthAnchor.constraint(equalToConstant: 24), badge.heightAnchor.constraint(equalToConstant: 24),
      mark.centerXAnchor.constraint(equalTo: badge.centerXAnchor), mark.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
    ])
    isAccessibilityElement = true
    accessibilityLabel = "\(number). \(title). \(detail)"
    if done { accessibilityTraits.insert(.selected) }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
