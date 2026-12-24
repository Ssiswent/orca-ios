import OrcaCore
import UIKit

/// The one notice for a feature a desktop's Orca is too old for (host-update-notice/HostUpdateNotice.tsx): a whole
/// screen, a row, or a toast. Each names the desktop and leads to its update.
@MainActor
enum HostUpdateNotice {
  static func title(_ session: HostSession) -> String {
    String(format: String(localized: "host.updateNotice.title", defaultValue: "Update Orca on %1$@"), session.name)
  }

  static func actionTitle(_ session: HostSession) -> String {
    session.server == nil && session.status?.takesOrcaUpdateFromPhone == true
      ? String(localized: "host.updateNotice.update", defaultValue: "Update")
      : String(localized: "host.updateNotice.howToUpdate", defaultValue: "How to update")
  }

  /// `feature` in a few words, such as "Voice settings need a newer version."
  static func row(_ session: HostSession, feature: String, from controller: UIViewController) -> SettingsPageViewController.Row {
    .detail(
      .init(
        image: Lucide.circleArrowUp.image(size: 18, strokeWidth: 2).withTintColor(Palette.accentBlue, renderingMode: .alwaysOriginal),
        title: title(session), subtitle: feature, subtitleLines: 3, accessory: .chevron,
        action: { [weak controller] in open(session, from: controller) }))
  }

  static func screen(
    _ session: HostSession, feature: String, from controller: UIViewController, recheck: (() -> Void)? = nil
  ) -> UIContentUnavailableConfiguration {
    var config = UIContentUnavailableConfiguration.empty()
    config.image = Lucide.circleArrowUp.image(size: 34, strokeWidth: 1.6)
    config.text = title(session)
    config.secondaryText = feature
    var update = UIButton.Configuration.glass()
    update.title = actionTitle(session)
    config.button = update
    config.buttonProperties.primaryAction = UIAction { [weak controller] _ in open(session, from: controller) }
    if let recheck {
      var again = UIButton.Configuration.plain()
      again.title = String(localized: "host.updates.checkAgain", defaultValue: "Check again")
      config.secondaryButton = again
      config.secondaryButtonProperties.primaryAction = UIAction { _ in recheck() }
    }
    return config
  }

  /// A one-off refusal, such as accepting a certificate, that only a newer Orca there takes.
  static func toast(_ session: HostSession, from controller: UIViewController) {
    Toast.shared.show(
      String(format: String(localized: "host.updateNotice.toast", defaultValue: "Needs a newer Orca on %1$@"), session.name),
      action: (actionTitle(session), { [weak controller] in open(session, from: controller) }))
  }

  /// The release this phone can bring to the desktop, once its updater has found one.
  static func dueVersion(_ session: HostSession) -> String? {
    guard session.server == nil, session.status?.takesOrcaUpdateFromPhone == true else { return nil }
    return session.orcaUpdate.dueVersion(installed: installed(session))
  }

  static func available(_ version: String, on session: HostSession) -> String {
    String(format: String(localized: "orcaios.hostUpdate.available", defaultValue: "Orca %1$@ is available on %2$@"), version, session.name)
  }

  static func content(_ version: String, on session: HostSession) -> UIListContentConfiguration {
    var content = UIListContentConfiguration.cell()
    content.text = available(version, on: session)
    content.textProperties.color = Palette.textPrimary
    content.textProperties.font = .systemFont(ofSize: 16)
    content.image = Lucide.circleArrowUp.image(size: 20, strokeWidth: 2)
    content.imageProperties.tintColor = Palette.accentBlue
    content.imageToTextPadding = 10
    return content
  }

  /// Turned down on the home page: the version stays offered on the desktop's own page.
  static func isDismissed(_ version: String, for id: PairedHost.ID) -> Bool { UserDefaults.standard.string(forKey: dismissedKey(id)) == version }
  static func dismiss(_ version: String, for id: PairedHost.ID) { UserDefaults.standard.set(version, forKey: dismissedKey(id)) }
  private static func dismissedKey(_ id: PairedHost.ID) -> String { "orca.hostUpdateDismissed.\(id)" }

  static func installed(_ session: HostSession) -> String? {
    session.orcaUpdate.snapshot?.appVersion ?? session.status?.appVersion
  }

  /// The update's own sheet. `checks` asks the desktop to look for a release first.
  @discardableResult
  static func openSheet(_ session: HostSession, from controller: UIViewController, checks: Bool = false) -> OrcaUpdateViewController {
    let page = OrcaUpdateViewController(session: session)
    let navigation = UINavigationController(rootViewController: page)
    navigation.sheetPresentationController?.detents = [.medium(), .large()]
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    controller.present(navigation, animated: true)
    let update = session.orcaUpdate
    Task {
      if checks, update.phase == nil { return await update.recheck() }
      await update.prepare(installed: installed(session))
      // Asked for already: it comes down at once, and only the restart waits for a word.
      if update.phase == nil, dueVersion(session) != nil { await update.download() }
    }
    return page
  }

  static func open(_ session: HostSession, from controller: UIViewController?) {
    guard let controller else { return }
    // The updater this phone reaches is the desktop's; a server is updated where it runs.
    if session.server != nil {
      let steps = UIAlertController(
        title: title(session), message: String(localized: "host.edit.updateStepsServer", defaultValue: "Update Orca on the server, then restart it."),
        preferredStyle: .alert)
      steps.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default))
      controller.present(steps, animated: true)
      return
    }
    let page = EditHostViewController(session: session, opensUpdate: true)
    if let navigation = controller.navigationController {
      navigation.pushViewController(page, animated: true)
    } else {
      page.navigationItem.leftBarButtonItem = UIBarButtonItem(
        systemItem: .close, primaryAction: UIAction { [weak page] _ in page?.dismiss(animated: true) })
      controller.present(UINavigationController(rootViewController: page), animated: true)
    }
  }
}

/// Edit computer's Updates group: the desktop's Orca, and its agent CLIs that have a newer release.
@MainActor
final class HostUpdatesSection {
  private let session: HostSession
  private weak var controller: SettingsPageViewController?
  /// Arrived from a "needs a newer Orca" notice: open the update, or say how to update.
  private let opensUpdate: Bool
  private var opened = false
  private weak var sheet: OrcaUpdateViewController?
  private weak var serverSheet: OrcaUpdateViewController?
  /// Servers whose failed update shows why.
  private var openReasons: Set<UUID> = []
  private var copied: String?
  private var readFor: Date?

  init(session: HostSession, controller: SettingsPageViewController, opensUpdate: Bool) {
    self.session = session
    self.controller = controller
    self.opensUpdate = opensUpdate
    session.agentCLIUpdates.forgetDone()
  }

  private var online: Bool { session.connectionState == .connected }
  private var clis: HostAgentCLIUpdates { session.agentCLIUpdates }
  private var orca: HostOrcaUpdate { session.orcaUpdate }

  /// Asks the desktop once per connection while the page is in front.
  func read() {
    guard online, let status = session.status, readFor != session.lastConnectedAt else { return }
    readFor = session.lastConnectedAt
    // It only reads the desktop's own updater: a check there would show on its screen.
    if status.supports(HostCapability.updaterFromPhone) { Task { await orca.read() } }
    if status.supports(HostCapability.agentCLIUpdates) { Task { await clis.read() } }
    for server in servers { Task { await read(server) } }
  }

  /// The page came back in front; the next `read` asks again, and what ended while it was away is forgotten.
  func invalidate() {
    readFor = nil
    for server in servers {
      server.managedUpdate?.settle()
      if serverSheet == nil { server.orcaUpdate.settle() }
    }
  }

  func section() -> SettingsPageViewController.Section? {
    guard let status = session.status else { return nil }
    let installed = orca.snapshot?.appVersion ?? status.appVersion
    let rows = status.supports(HostCapability.agentCLIUpdates) ? clis.rows : []
    var support = status
    if let read = orca.snapshot?.support { support.updateSupport = read }
    let due = orca.dueVersion(installed: installed)
    announceEnd()
    if opensUpdate, !opened, due != nil, support.takesOrcaUpdateFromPhone {
      opened = true
      DispatchQueue.main.async { [weak self] in self?.openSheet() }
    }
    let serverRows = serverRows(offered: due)
    guard installed != nil || !rows.isEmpty || !serverRows.isEmpty else { return nil }
    var steps = Self.manualSteps(support)
    if steps == nil, opensUpdate, !support.takesOrcaUpdateFromPhone || due == nil {
      steps =
        support.updateSupport.map { $0.installMode != "interactive" } == true
        ? String(localized: "host.edit.updateStepsServer", defaultValue: "Update Orca on the server, then restart it.")
        : String(localized: "host.edit.updateStepsDesktop", defaultValue: "On the computer, open Orca and check for updates.")
    }
    if rows.isEmpty, serverRows.isEmpty, due == nil {
      let current = orca.snapshot?.state == .notAvailable(delayed: false) && support.updateSupport?.automatic == true
      return .init(
        footer: steps ?? (current ? String(localized: "host.updates.upToDate", defaultValue: "Up to date") : nil),
        rows: [.value(title: String(localized: "host.edit.orcaVersion", defaultValue: "Orca version"), value: installed)])
    }
    var listed: [SettingsPageViewController.Row] = []
    if let installed {
      let offered = due != nil && support.takesOrcaUpdateFromPhone
      listed.append(
        .detail(
          .init(
            image: Lucide.monitor.image(size: 18, strokeWidth: 2), title: String(localized: "host.updates.orca", defaultValue: "Orca"),
            subtitle: due.map { Self.versions(installed, $0) } ?? installed,
            accessory: offered
              ? .button(String(localized: "host.updates.update", defaultValue: "Update"), enabled: true) { [weak self] in
                self?.openSheet()
              } : .none,
            action: offered ? { [weak self] in self?.openSheet() } : nil)))
    }
    listed += serverRows
    listed += rows.map(row)
    let doneNote = String(
      localized: "host.updates.doneNote", defaultValue: "Updated rows leave the list next time you open this screen.")
    let notes = [steps, rows.contains { $0.updatedTo != nil } ? doneNote : nil].compactMap { $0 }
    let startable = rows.filter(\.canStart)
    if startable.count > 1, startable.count == rows.filter({ $0.update?.isRunnable == true }).count {
      listed.append(
        .button(title: String(localized: "host.updates.updateAll", defaultValue: "Update all"), enabled: online) { [weak self] in
          self?.run(startable.map(\.agent))
        })
    }
    return .init(
      header: String(localized: "host.updates.title", defaultValue: "Updates"),
      footer: notes.isEmpty ? nil : notes.joined(separator: "\n"), rows: listed)
  }

  private static func versions(_ installed: String, _ latest: String) -> String {
    String(format: String(localized: "host.updates.versions", defaultValue: "%1$@ → %2$@"), installed, latest)
  }

  /// How to update a desktop the phone can't (host-manual-update-steps.ts); nil where Orca's own app does it.
  private static func manualSteps(_ status: HostStatus) -> String? {
    guard let support = status.updateSupport, support.installMode != "interactive" else { return nil }
    if support.automatic, status.supports(HostCapability.updaterRemoteControl) { return nil }
    switch support.reason {
    case "manual-service-update-required":
      return String(
        localized: "host.edit.updateStepsServiceManager", defaultValue: "Update it with its package manager or service manager.")
    case "unpackaged-build":
      return String(localized: "host.edit.updateStepsSourceCheckout", defaultValue: "Update it from its source checkout.")
    case "updater-unavailable"
    where status.hostPlatform == "linux" && support.installMode == "unsupported-headless-serve" && !support.manualOnly:
      return String(
        localized: "host.edit.updateStepsServerOld",
        defaultValue:
          "This server is on an older version that doesn't support cross-machine updates. Update it once on the server itself, then you can update it from here."
      )
    default:
      return String(localized: "host.edit.updateStepsServer", defaultValue: "Update Orca on the server, then restart it.")
    }
  }

  // MARK: Orca

  private func openSheet() {
    guard sheet == nil, let controller, controller.viewIfLoaded?.window != nil else { return }
    sheet = HostUpdateNotice.openSheet(session, from: controller)
  }

  /// An update that ended after its sheet was closed is said here instead.
  private func announceEnd() {
    guard sheet == nil else { return }
    switch orca.phase {
    case .updated(let version):
      Toast.shared.show(String(format: String(localized: "host.updates.updatedTo", defaultValue: "Updated to %1$@"), version))
      orca.settle()
    case .current:
      orca.settle()
    default:
      break
    }
  }

  // MARK: Servers

  private var servers: [HostSession] { session.servers.compactMap { session.session(forServer: $0.id) } }

  /// Only a server the desktop already reaches: a read must never make it dial one.
  private func read(_ server: HostSession) async {
    for attempt in 0..<4 {
      if attempt > 0 { try? await Task.sleep(for: .seconds(15)) }
      guard online, let status = session.status, let listed = session.servers.first(where: { $0.id == server.server?.id }),
        controller?.viewIfLoaded?.window != nil
      else { return }
      if listed.isManaged, status.supports(HostCapability.managedServersFromPhone) {
        if listed.health != .available { continue }
        if await server.managedUpdate?.read() == true { return }
      } else if !listed.isManaged, status.supports(HostCapability.updaterFromPhone) {
        if listed.relay != .ready { continue }
        if await server.orcaUpdate.read() { return }
      } else {
        return
      }
    }
  }

  /// The servers with something to show: an update, or one under way.
  private func serverRows(offered: String?) -> [SettingsPageViewController.Row] {
    servers.compactMap { server in
      if let update = server.managedUpdate { return managedRow(server, update, offered: offered) }
      return relayedRow(server)
    }
  }

  private func serverDetail(_ server: HostSession) -> SettingsPageViewController.Detail {
    .init(image: Lucide.server.image(size: 18, strokeWidth: 2), title: server.name)
  }

  private func markUpdated(_ detail: inout SettingsPageViewController.Detail, to version: String) {
    detail.subtitle =
      version.isEmpty
      ? String(localized: "host.updates.updated", defaultValue: "Updated")
      : String(format: String(localized: "host.updates.updatedTo", defaultValue: "Updated to %1$@"), version)
    detail.accessory = .icon(.check, Palette.textSecondary)
  }

  /// A server with an updater of its own: the same sheet as the desktop's.
  private func relayedRow(_ server: HostSession) -> SettingsPageViewController.Row? {
    let update = server.orcaUpdate
    guard let snapshot = update.snapshot else { return nil }
    var detail = serverDetail(server)
    switch update.phase {
    case .updated(let version), .current(let version):
      markUpdated(&detail, to: version)
      return .detail(detail)
    default: break
    }
    guard let due = update.dueVersion(installed: snapshot.appVersion), update.phase != nil || snapshot.support?.automatic == true else {
      return nil
    }
    let open = { [weak self] in
      guard let self else { return }
      openServerSheet(server, installed: snapshot.appVersion)
    }
    detail.subtitle = Self.versions(snapshot.appVersion, due)
    detail.accessory = .button(String(localized: "host.updates.update", defaultValue: "Update"), enabled: online, action: open)
    detail.action = online ? open : nil
    return .detail(detail)
  }

  /// A server the desktop manages over SSH: the desktop moves it to its own Orca.
  private func managedRow(_ server: HostSession, _ update: ManagedServerUpdate, offered: String?) -> SettingsPageViewController.Row? {
    guard update.isDue || update.waitsForComputer(offered: offered) else { return nil }
    var detail = serverDetail(server)
    let status = update.status
    // Both read as Orca's versions; only a rebuild of the same one needs the builds to tell them apart.
    let computer = session.status?.appVersion
    let named = status?.activeAppVersion != nil && computer != nil && status?.activeAppVersion != computer
    switch update.run {
    case .updating:
      detail.subtitle = String(localized: "host.updates.updating", defaultValue: "Updating…")
      detail.accessory = .spinner
    case .updated:
      markUpdated(&detail, to: (named ? computer : status?.activeVersion) ?? "")
    case .failed(let reason):
      let failed = String(localized: "host.updates.updateFailed", defaultValue: "Update failed")
      let isOpen = openReasons.contains(server.host.id)
      detail.subtitle = isOpen ? failed + "\n" + reason : failed
      detail.subtitleLines = isOpen ? 0 : 1
      detail.subtitleColor = Palette.statusRed
      detail.accessory = .button(String(localized: "host.updates.tryAgain", defaultValue: "Try again"), enabled: online) { [weak self] in
        self?.update(server, update)
      }
      if !reason.isEmpty {
        detail.action = { [weak self] in
          guard let self else { return }
          openReasons.formSymmetricDifference([server.host.id])
          controller?.setNeedsUpdateProperties()
        }
      }
    case nil where !update.isDue:
      detail.subtitle =
        (status?.activeAppVersion).map { $0 + " · " }.map {
          $0 + String(format: String(localized: "host.updates.updateComputerFirst", defaultValue: "Update %1$@ first"), session.name)
        }
      detail.subtitleLines = 2
    case nil, .asking:
      let installed = (named ? status?.activeAppVersion : status?.activeVersion) ?? ""
      let target = (named ? computer : status?.availableUpdate) ?? ""
      detail.subtitle = target.isEmpty ? installed : Self.versions(installed, target)
      detail.accessory = .button(String(localized: "host.updates.update", defaultValue: "Update"), enabled: online) { [weak self] in
        self?.update(server, update)
      }
    }
    return .detail(detail)
  }

  private func update(_ server: HostSession, _ update: ManagedServerUpdate, accepting consent: ManagedServerUpdate.Consent? = nil) {
    UISelectionFeedbackGenerator().selectionChanged()
    let (session, id) = (session, server.server?.id)
    Task { [weak self] in
      let took = await update.update(accepting: consent) {
        await session.readServers().first { $0.id == id }?.health == .available
      }
      guard let self, controller?.viewIfLoaded?.window != nil else { return }
      if !took { UINotificationFeedbackGenerator().notificationOccurred(.error) }
      if case .asking(let asked) = update.run { ask(asked, server, update) }
    }
  }

  private func ask(_ consent: ManagedServerUpdate.Consent, _ server: HostSession, _ update: ManagedServerUpdate) {
    let message =
      switch consent {
      case .olderChats:
        String(
          localized: "host.updates.updateAnywayLegacyChats",
          defaultValue:
            "Current chats and terminals can keep running. This older server could interrupt messages sent during the update. Wait until it finishes to send more."
        )
      case .uncountedTerminals:
        String(
          localized: "host.updates.updateAnywayUncounted",
          defaultValue:
            "Orca couldn’t count the terminals on this host. The update goes ahead only if no terminal daemon is running there, and any terminals Orca’s server runs itself will end."
        )
      case .terminals:
        String(
          localized: "host.updates.updateAnywayCounted",
          defaultValue:
            "Terminals are running on this host. They keep running through the update, and their panes reconnect when Orca’s server restarts."
        )
      }
    let alert = UIAlertController(
      title: String(format: String(localized: "host.updates.serverUpdateAnyway", defaultValue: "Update %1$@ anyway?"), server.name),
      message: message, preferredStyle: .alert)
    alert.addAction(
      UIAlertAction(title: String(localized: "host.updates.notNow", defaultValue: "Not now"), style: .cancel) { _ in update.settle() })
    alert.addAction(
      UIAlertAction(title: String(localized: "host.updates.updateAnyway", defaultValue: "Update anyway"), style: .default) { [weak self] _ in
        self?.update(server, update, accepting: consent)
      })
    controller?.topPresenter.present(alert, animated: true)
  }

  private func openServerSheet(_ server: HostSession, installed: String) {
    guard serverSheet == nil, let controller, controller.viewIfLoaded?.window != nil else { return }
    let page = OrcaUpdateViewController(session: server)
    serverSheet = page
    let navigation = UINavigationController(rootViewController: page)
    navigation.sheetPresentationController?.detents = [.medium(), .large()]
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    controller.present(navigation, animated: true)
    Task { await server.orcaUpdate.prepare(installed: installed) }
  }

  // MARK: Agent CLIs

  private func run(_ agents: [String]) {
    UISelectionFeedbackGenerator().selectionChanged()
    Task { [weak self, clis] in
      let failed = await withTaskGroup(of: Bool.self) { group in
        for agent in agents { group.addTask { await clis.run(agent) } }
        return await group.reduce(false) { $0 || $1 }
      }
      if failed, self?.controller?.viewIfLoaded?.window != nil { UINotificationFeedbackGenerator().notificationOccurred(.error) }
    }
  }

  private func row(_ row: HostAgentCLIUpdates.Row) -> SettingsPageViewController.Row {
    var detail = SettingsPageViewController.Detail(image: AgentMark.menuImage(for: row.agent, size: 20), title: row.name)
    if let version = row.updatedTo {
      detail.subtitle =
        version.isEmpty
        ? String(localized: "host.updates.updated", defaultValue: "Updated")
        : String(format: String(localized: "host.updates.updatedTo", defaultValue: "Updated to %1$@"), version)
      detail.accessory = .icon(.check, Palette.textSecondary)
      return .detail(detail)
    }
    switch row.run {
    case .running:
      detail.subtitle = String(localized: "host.updates.updating", defaultValue: "Updating…")
      detail.accessory = .spinner
      return .detail(detail)
    case .queued:
      detail.subtitle = String(localized: "host.updates.queued", defaultValue: "Queued")
      return .detail(detail)
    case .failed(let output, let command, _):
      detail.subtitle = String(localized: "host.updates.updateFailed", defaultValue: "Update failed")
      detail.subtitleColor = Palette.statusRed
      detail.accessory =
        row.update?.isRunnable == true
        ? .button(String(localized: "host.updates.tryAgain", defaultValue: "Try again"), enabled: online) { [weak self] in
          self?.run([row.agent])
        } : .icon(.circleAlert, Palette.statusRed)
      detail.action = { [weak self] in self?.showFailure(row, output: output, command: command) }
      return .detail(detail)
    case nil:
      break
    }
    guard let update = row.update else { return .detail(detail) }
    switch update.manual {
    case .message(let message):
      detail.subtitle = message
      detail.subtitleLines = 6
    case .page(let url):
      let text = "\(String(localized: "host.updates.updateInstructions", defaultValue: "Update instructions:")) \(url.absoluteString)"
      detail.subtitle = text
      detail.subtitleLines = 4
      detail.accessory = .icon(.externalLink, Palette.textSecondary)
      detail.action = { UIApplication.shared.open(url) }
    case .command(let command):
      let isCopied = copied == command
      detail.subtitle = command
      detail.subtitleLines = 4
      detail.monospaced = true
      detail.accessory = .icon(isCopied ? .check : .copy, Palette.textSecondary)
      detail.accessibilityLabel =
        isCopied
        ? String(localized: "common.copied", defaultValue: "Copied")
        : String(format: String(localized: "host.updates.copyCommand", defaultValue: "Copy %1$@"), command)
      detail.action = { [weak self] in self?.copy(command) }
    case nil:
      let versions = Self.versions(update.installedVersion, update.latestVersion)
      detail.subtitle =
        update.models.isEmpty
        ? versions
        : String(
          format: String(localized: "host.updates.addsModels", defaultValue: "%1$@ · adds %2$@"), versions,
          update.models.joined(separator: ", "))
      detail.subtitleLines = 2
      detail.accessory = .button(String(localized: "host.updates.update", defaultValue: "Update"), enabled: online) { [weak self] in
        self?.run([row.agent])
      }
    }
    return .detail(detail)
  }

  private func copy(_ command: String) {
    UIPasteboard.general.string = command
    copied = command
    controller?.setNeedsUpdateProperties()
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(2))
      guard let self, copied == command else { return }
      copied = nil
      controller?.setNeedsUpdateProperties()
    }
  }

  private func showFailure(_ row: HostAgentCLIUpdates.Row, output: String?, command: String?) {
    let page = AgentCLIUpdateFailureViewController(
      name: row.name, hostName: session.name,
      output: output ?? String(localized: "host.updates.failedOffline", defaultValue: "Lost the connection to the computer."),
      command: command, onRetry: row.update?.isRunnable == true ? { [weak self] in self?.run([row.agent]) } : nil)
    let navigation = UINavigationController(rootViewController: page)
    navigation.sheetPresentationController?.detents = [.medium(), .large()]
    controller?.present(navigation, animated: true)
  }
}

/// What an agent CLI update ran on the desktop and what it printed.
private final class AgentCLIUpdateFailureViewController: SettingsPageViewController {
  private let output: String
  private let command: String?
  private let onRetry: (() -> Void)?
  private var copied = false

  init(name: String, hostName: String, output: String, command: String?, onRetry: (() -> Void)?) {
    self.output = output.trimmingCharacters(in: .whitespacesAndNewlines)
    self.command = command
    self.onRetry = onRetry
    super.init()
    title = String(format: String(localized: "host.updates.cliFailedTitle", defaultValue: "%1$@ update failed"), name)
    navigationItem.subtitle = hostName
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    rebuild()
  }

  private func rebuild() {
    var sections: [Section] = []
    if let command {
      sections.append(
        Section(rows: [
          .detail(
            .init(
              title: command, accessory: .icon(copied ? .check : .copy, Palette.textSecondary),
              accessibilityLabel: String(format: String(localized: "host.updates.copyCommand", defaultValue: "Copy %1$@"), command),
              action: { [weak self] in
                UIPasteboard.general.string = command
                self?.copied = true
                self?.rebuild()
              }))
        ]))
    }
    sections.append(
      Section(
        footer: String(
          localized: "host.updates.cliFailedHelp",
          defaultValue: "Run it yourself on the computer, or fix what it printed and try again."),
        rows: [
          .custom(OutputCell(output.isEmpty ? String(localized: "host.updates.printedNothing", defaultValue: "The command printed nothing.") : output))
        ]))
    if let onRetry {
      sections.append(
        Section(rows: [
          .button(title: String(localized: "host.updates.tryAgain", defaultValue: "Try again")) { [weak self] in
            self?.dismiss(animated: true)
            onRetry()
          }
        ]))
    }
    self.sections = sections
  }

  private final class OutputCell: UITableViewCell {
    init(_ text: String) {
      super.init(style: .default, reuseIdentifier: nil)
      backgroundColor = Palette.bgRaised
      selectionStyle = .none
      let view = UITextView()
      view.text = text
      view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
      view.textColor = Palette.textSecondary
      view.backgroundColor = .clear
      view.isEditable = false
      view.isScrollEnabled = false
      contentView.addSubview(view)
      view.pin(to: contentView, insets: UIEdgeInsets(top: 4, left: 12, bottom: 4, right: 12))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  }
}
