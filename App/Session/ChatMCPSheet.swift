import OrcaCore
import SafariServices
import UIKit

/// `/mcp`: the servers the chat's agent connects, grouped by where they come from, each with what can be done to it.
final class ChatMCPSheet: UITableViewController {
  private let panel: ChatMCPPanel
  private let agent: String
  private let host: String
  private let openPage: (URL, UIViewController) -> Void
  /// The host's own list of servers, where it has one.
  private let manage: (() -> UIViewController)?
  private var groups: [(source: String?, servers: [ChatMCPServer])] = []
  /// The address typed for an agent the browser can't reach.
  private var address = ""
  private let session: HostSession?

  init(panel: ChatMCPPanel, session: HostSession?, agent: String, host: String, manage: (() -> UIViewController)?, openPage: @escaping (URL, UIViewController) -> Void) {
    self.panel = panel
    self.session = session
    self.agent = agent
    self.host = host
    self.openPage = openPage
    self.manage = manage
    super.init(style: .insetGrouped)
    title = String(localized: "chat.mcp.title", defaultValue: "MCP servers")
    panel.onOpenURL = { [weak self] url in self.map { $0.openPage(url, $0) } }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
      self?.dismiss(animated: true)
    })
    if let manage {
      toolbarItems = [
        .flexibleSpace(),
        UIBarButtonItem(
          title: String(localized: "chat.mcp.manage", defaultValue: "Manage MCP servers"),
          primaryAction: UIAction { [weak self] _ in self?.navigationController?.pushViewController(manage(), animated: true) }),
        .flexibleSpace(),
      ]
    }
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "server")
    tableView.keyboardDismissMode = .interactive
    refreshControl = UIRefreshControl(frame: .zero, primaryAction: UIAction { [weak self] _ in self?.load() })
    load()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    navigationController?.setToolbarHidden(manage == nil, animated: animated)
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    navigationController?.setToolbarHidden(true, animated: animated)
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if navigationController?.isBeingDismissed ?? true, presentedViewController == nil { panel.close() }
  }

  private func load() {
    Task {
      await panel.read()
      refreshControl?.endRefreshing()
    }
  }

  override func updateProperties() {
    super.updateProperties()
    groups = panel.groups
    _ = (panel.pending?.server, panel.signIn, panel.failure)
    navigationItem.subtitle = summary
    contentUnavailableConfiguration = empty()
    // A field being typed in must outlive a poll.
    if !(view.firstField?.isFirstResponder ?? false) || panel.signIn == nil { tableView.reloadData() }
  }

  /// Under the title: the sign-in under way, else how many servers are in each state.
  private var summary: String? {
    if let signIn = panel.signIn {
      let name = panel.servers.first { $0.name == signIn.server }?.displayName ?? signIn.server
      return String(localized: "chat.mcp.summary.signingIn", defaultValue: "signing in to \(name)")
    }
    let counts = panel.counts
    var parts: [String] = []
    if counts.connected > 0 {
      parts.append(String(localized: "chat.mcp.summary.connected", defaultValue: "\(counts.connected) connected"))
    }
    if counts.needsSignIn > 0 {
      parts.append(String(localized: "chat.mcp.summary.needsAuth", defaultValue: "\(counts.needsSignIn) need sign-in"))
    }
    if counts.failed > 0 { parts.append(String(localized: "chat.mcp.summary.failed", defaultValue: "\(counts.failed) failed")) }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  private func signInWithOrca(_ server: ChatMCPServer) {
    guard let session, let id = server.orca?.id else { return }
    let flow = ToolSignInFlow(session: session, way: .owned(.server(id: id), capability: nil))
    present(
      ToolSignInViewController.sheet(app: server.name, session: session, flow: flow) { [weak self] in
        guard let panel = self?.panel else { return }
        Task { await panel.checkAgain() }
      }, animated: true)
  }

  private func empty() -> UIContentConfiguration? {
    guard panel.servers.isEmpty else { return nil }
    var words = UIContentUnavailableConfiguration.empty()
    switch panel.phase {
    case .loading: return UIContentUnavailableConfiguration.loading()
    case .ready: words.text = String(localized: "chat.mcp.empty", defaultValue: "No MCP servers are set up for this chat.")
    case .notRunning:
      words.text = String(localized: "chat.mcp.notRunning", defaultValue: "MCP servers connect when you send your next message.")
    case .unsupported:
      words.text = String(
        format: String(localized: "chat.mcp.needsNewerOrca", defaultValue: "Update Orca on %1$@ to manage MCP servers here."), host)
    case .failed(let message):
      words.text = message ?? String(localized: "chat.mcp.readFailed", defaultValue: "Couldn't load MCP servers.")
      words.button.title = String(localized: "chat.mcp.retry", defaultValue: "Retry")
      words.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.load() }
    }
    words.textProperties.font = .systemFont(ofSize: Typography.bodySize)
    words.textProperties.color = Palette.textSecondary
    return words
  }

  // MARK: Rows

  override func numberOfSections(in tableView: UITableView) -> Int { groups.count }
  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { groups[section].servers.count }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    // Servers the agent reports no source for are its own; under Orca's, that is said.
    guard let source = groups[section].source else { return groups.contains { $0.source == "orca" } ? agent : nil }
    return switch source {
    case "orca": "Orca"
    case "claudeai": "claude.ai"
    case "project": String(localized: "chat.mcp.source.project", defaultValue: "Project")
    case "local": String(localized: "chat.mcp.source.local", defaultValue: "Local")
    case "user": String(localized: "chat.mcp.source.user", defaultValue: "User")
    case "dynamic": String(localized: "chat.mcp.source.session", defaultValue: "Session")
    case "plugin": String(localized: "chat.mcp.source.plugin", defaultValue: "Plugin")
    default: source.prefix(1).uppercased() + source.dropFirst()
    }
  }

  override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
    guard section == groups.count - 1 else { return nil }
    if panel.phase == .notRunning {
      return String(localized: "chat.mcp.notRunning", defaultValue: "MCP servers connect when you send your next message.")
    }
    guard panel.servers.contains(where: { $0.status == .unreported }) else { return nil }
    return String(format: String(localized: "chat.mcp.unreported", defaultValue: "%1$@ doesn't report connection status."), agent)
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let server = groups[indexPath.section].servers[indexPath.row]
    let cell = tableView.dequeueReusableCell(withIdentifier: "server", for: indexPath)
    cell.selectionStyle = .none
    cell.contentView.subviews.forEach { $0.removeFromSuperview() }
    let row = serverRow(server)
    row.translatesAutoresizingMaskIntoConstraints = false
    cell.contentView.addSubview(row)
    row.pin(to: cell.contentView, insets: UIEdgeInsets(top: 10, left: Spacing.lg, bottom: 10, right: Spacing.lg))
    return cell
  }

  private func serverRow(_ server: ChatMCPServer) -> UIView {
    let signIn = panel.signIn.flatMap { $0.server == server.name ? $0 : nil }
    let pending = panel.pending.flatMap { $0.server == server.name ? $0.action : nil }
    let isBusy = panel.pending != nil

    let dot = UIView()
    dot.layer.cornerRadius = 4
    dot.backgroundColor =
      switch signIn == nil ? server.shownStatus : .pending {
      case .connected: Palette.statusGreen
      case .failed: Palette.statusRed
      case .needsAuth, .pending: Palette.statusAmber
      case .disabled, .notStarted, .unreported: Palette.textMuted
      }
    dot.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 8), dot.heightAnchor.constraint(equalToConstant: 8)])

    let name = TextLabel(server.displayName, size: 16, lines: 1)
    name.lineBreakMode = .byTruncatingTail
    let status = TextLabel(
      signIn.map(Self.words(for:)) ?? Self.status(server, isResting: panel.phase == .notRunning), size: 13,
      color: signIn == nil && server.shownStatus == .failed ? Palette.statusRed : Palette.textMuted, lines: 2)
    status.isHidden = (status.text ?? "").isEmpty
    let words = UIStackView(arrangedSubviews: [name, status])
    words.axis = .vertical
    words.spacing = 2
    words.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    var controls: [UIView] = []
    if signIn == nil {
      let withOrca = server.orca?.signsIn == true && server.orca?.url != nil && panel.signsInWithOrca && session != nil
      if server.canSignIn || withOrca, server.status == .needsAuth {
        controls.append(
          button(String(localized: "chat.mcp.signIn", defaultValue: "Sign in"), isRunning: pending == .signIn, isEnabled: !isBusy) {
            [weak self] in withOrca ? self?.signInWithOrca(server) : self?.run(.signIn, server.name)
          })
      } else if server.canReconnect, server.shownStatus == .failed {
        controls.append(
          button(String(localized: "chat.mcp.reconnect", defaultValue: "Reconnect"), isRunning: pending == .reconnect, isEnabled: !isBusy) {
            [weak self] in self?.run(.reconnect, server.name)
          })
      }
      if server.canToggle, server.orcaChange != "removed" {
        let toggle = UISwitch()
        // One in flight shows where it is going.
        toggle.isOn = if case .toggle(let on) = pending { on } else { server.status != .disabled }
        toggle.isEnabled = !isBusy
        toggle.accessibilityLabel = String(format: String(localized: "chat.mcp.toggleLabel", defaultValue: "Use %1$@"), server.name)
        toggle.addAction(UIAction { [weak self, weak toggle] _ in self?.run(.toggle(toggle?.isOn ?? false), server.name) }, for: .valueChanged)
        controls.append(toggle)
      }
    }
    let head = UIStackView(arrangedSubviews: [dot, words] + controls)
    head.spacing = Spacing.md
    head.alignment = .center
    let column = UIStackView(arrangedSubviews: [head])
    column.axis = .vertical
    column.spacing = Spacing.sm
    if let signIn { signInRows(signIn, pending: pending, isBusy: isBusy).forEach(column.addArrangedSubview) }
    if let failure = panel.rowFailure(server) {
      let words =
        switch failure {
        case .signInUnfinished:
          String(
            localized: "chat.mcp.signInUnfinished",
            defaultValue: "Sign-in isn't finished yet. Finish it on the page that opened, then tap Done.")
        case .stillFailing: String(localized: "chat.mcp.stillFailing", defaultValue: "Still failing after reconnecting.")
        case .message(let message):
          message.map(HostText.localized) ?? String(localized: "chat.mcp.actionFailed", defaultValue: "Couldn't do that. Try again.")
        }
      column.addArrangedSubview(TextLabel(words, size: 13, color: Palette.statusRed, lines: 0))
    }
    return column
  }

  private func signInRows(_ signIn: ChatMCPPanel.SignIn, pending: ChatMCPPanel.Action?, isBusy: Bool) -> [UIView] {
    var buttons = [
      button(String(localized: "chat.mcp.openAgain", defaultValue: "Open again")) { [weak self] in self.map { $0.openPage(signIn.url, $0) } },
      button(String(localized: "chat.mcp.copyLink", defaultValue: "Copy link")) {
        UIPasteboard.general.url = signIn.url
        Toast.shared.show(String(localized: "common.copied", defaultValue: "Copied"))
      },
      button(String(localized: "common.cancel", defaultValue: "Cancel")) { [weak self] in self?.panel.dismissSignIn() },
    ]
    if signIn.isExternal {
      buttons.insert(
        button(String(localized: "common.done", defaultValue: "Done"), isRunning: pending == .reconnect, isEnabled: !isBusy) {
          [weak self] in self?.run(.reconnect, signIn.server)
        }, at: 0)
    }
    let row = UIStackView(arrangedSubviews: buttons + [UIView()])
    row.spacing = Spacing.sm
    guard !signIn.isExternal else { return [row] }
    let hint = TextLabel(
      String(
        localized: "chat.mcp.pasteHint",
        defaultValue: "When the browser lands on a page that won't load, copy its address and paste it here."), size: 13,
      color: Palette.textMuted, lines: 0)
    let field = UITextField()
    field.borderStyle = .roundedRect
    field.placeholder = String(localized: "chat.mcp.pastePlaceholder", defaultValue: "Paste address")
    field.accessibilityLabel = String(localized: "chat.mcp.pasteLabel", defaultValue: "Sign-in page address")
    field.text = address
    field.keyboardType = .URL
    field.autocorrectionType = .no
    field.autocapitalizationType = .none
    field.returnKeyType = .done
    let isFinishing = if case .finishSignIn = pending { true } else { false }
    let finish = button(String(localized: "chat.mcp.finish", defaultValue: "Finish"), isRunning: isFinishing, isEnabled: !isBusy) {
      [weak self] in self?.finish(signIn)
    }
    field.addAction(UIAction { [weak self, weak field] _ in self?.address = field?.text ?? "" }, for: .editingChanged)
    field.addAction(UIAction { [weak self] _ in self?.finish(signIn) }, for: .editingDidEndOnExit)
    let entry = UIStackView(arrangedSubviews: [field, finish])
    entry.spacing = Spacing.sm
    return [row, hint, entry]
  }

  private func finish(_ signIn: ChatMCPPanel.SignIn) {
    let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !address.isEmpty else { return }
    view.endEditing(true)
    self.address = ""
    run(.finishSignIn(address), signIn.server)
  }

  private func run(_ action: ChatMCPPanel.Action, _ server: String) {
    Haptics.select()
    Task { await panel.run(action, on: server) }
  }

  private func button(_ title: String, isRunning: Bool = false, isEnabled: Bool = true, action: @escaping () -> Void) -> UIButton {
    var configuration = UIButton.Configuration.gray()
    configuration.cornerStyle = .capsule
    configuration.buttonSize = .small
    configuration.title = title
    configuration.showsActivityIndicator = isRunning
    let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
    button.isEnabled = isEnabled
    button.setContentCompressionResistancePriority(.required, for: .horizontal)
    button.setContentHuggingPriority(.required, for: .horizontal)
    return button
  }

  // MARK: Words

  private static func words(for signIn: ChatMCPPanel.SignIn) -> String {
    signIn.isExternal
      ? String(localized: "chat.mcp.status.finishOnPage", defaultValue: "Finish on the page that opened")
      : String(localized: "chat.mcp.status.waitingForSignIn", defaultValue: "Waiting for sign-in…")
  }

  private static func status(_ server: ChatMCPServer, isResting: Bool) -> String {
    if server.orcaChange == "removed" {
      return String(localized: "chat.mcp.status.orcaRemoved", defaultValue: "Removed: restarts on next message")
    }
    if server.orcaChange == "changed", server.status != .connected {
      return String(localized: "chat.mcp.status.orcaChanged", defaultValue: "Changed: restarts on next message")
    }
    switch server.status {
    case .connected:
      guard let count = server.toolCount else { return String(localized: "chat.mcp.status.connected", defaultValue: "Connected") }
      return String.localizedStringWithFormat(
        Bundle.main.localizedString(forKey: "chat.mcp.status.tools", value: "%lld tools", table: nil), count)
    case .pending: return String(localized: "chat.mcp.status.pending", defaultValue: "Connecting…")
    case .needsAuth:
      return server.canSignIn || server.source == "orca"
        ? String(localized: "chat.mcp.status.needsAuth", defaultValue: "Needs sign-in")
        : String(localized: "chat.mcp.status.needsAuthAfterSend", defaultValue: "Needs sign-in. Send a message to sign in here.")
    case .failed:
      // Orca's own check found it before the agent started.
      if server.error == nil, let orca = server.orca {
        guard let url = orca.url else { return String(localized: "chat.mcp.status.commandNotFound", defaultValue: "Command not found") }
        let host = URL(string: url)?.host ?? url
        return String(localized: "chat.mcp.status.unreachable", defaultValue: "Can’t reach \(host)")
      }
      return server.error.map {
        String(format: String(localized: "chat.mcp.status.failedReason", defaultValue: "Failed: %1$@"), $0)
      } ?? String(localized: "chat.mcp.status.failed", defaultValue: "Failed")
    case .disabled: return String(localized: "chat.mcp.status.disabled", defaultValue: "Disabled")
    // The footer already says they connect on the next message.
    case .notStarted: return isResting ? "" : String(localized: "chat.mcp.status.notStarted", defaultValue: "Not started")
    case .unreported: return ""
    }
  }
}

extension UIView {
  fileprivate var firstField: UITextField? { (self as? UITextField) ?? subviews.lazy.compactMap(\.firstField).first }
}

extension ChatViewController {
  func openMCP() {
    let session = model.host.flatMap { $0.status?.supports(HostCapability.mcpServers) == true ? $0 : nil }
    let sheet = ChatMCPSheet(
      panel: model.mcpPanel(), session: session, agent: model.agent.map(Self.agentName) ?? ChatDockView.unnamedAgent, host: model.host?.name ?? "Orca",
      manage: session.map { session in { McpServersViewController(session: session) } }
    ) { url, from in
      // The address it lands on may have to be copied back, which any browser allows.
      if PhoneSettings.linkOpenMode == .orcaBrowser {
        from.present(SFSafariViewController(url: url), animated: true)
      } else {
        UIApplication.shared.open(url)
      }
    }
    let navigation = UINavigationController(rootViewController: sheet)
    navigation.sheetPresentationController?.detents = [.medium(), .large()]
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    present(navigation, animated: true)
  }

  func openAccountUsage() {
    let model = model
    present(
      ChatAccountUsageSheet(provider: model.agent.map(Self.agentName) ?? "Codex") { await model.accountUsage() }, animated: true)
  }
}
