import OrcaCore
import UIKit

/// Settings › Voice (settings/voice-settings-screen.tsx): where dictation is transcribed (this phone), and
/// the desktop's dictation switch, shortcut mode and speech model (`speech.*`).
final class VoiceSettingsViewController: SettingsPageViewController {
  private let model = AppModel.shared
  private var hostId: PairedHost.ID?
  private var setup: DictationSetup?
  private var loading = false
  private var loadError: String?
  /// The desktop's Orca predates voice settings from a phone.
  private var hostTooOld = false
  private var changeError: String?
  private var phone = PhoneSpeech.Status.checking
  private var phoneCheck: Task<Void, Never>?
  private var watch: Task<Void, Never>?
  /// Bumped by every change, so a reply that a newer change overtook is dropped.
  private var epoch = 0

  init(hostId: PairedHost.ID? = nil) {
    self.hostId = hostId
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Over a chat whose computer refused dictation until it is turned on or has a model.
  static func sheet(for host: HostSession) -> UIViewController {
    let page = VoiceSettingsViewController()
    page.hostId = host.host.id
    page.navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .done, primaryAction: UIAction { [weak page] _ in page?.dismiss(animated: true) })
    let navigation = UINavigationController(rootViewController: page)
    navigation.sheetPresentationController?.detents = [.medium(), .large()]
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    return navigation
  }

  private var session: HostSession? { hostId.flatMap(model.session(for:)) }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "settings.voiceSettingsScreen.title", defaultValue: "Voice")
    hostId = hostId ?? model.orderedHosts.first { model.session(for: $0.id)?.connectionState == .connected }?.id
      ?? model.orderedHosts.first?.id
    rebuild()
    load()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    // Back from the model list, which may have changed the selection.
    if setup != nil { load() }
    checkPhone()
    watchDesktop()
  }

  /// A voice setting changed on the desktop shows here while the page is open.
  private func watchDesktop() {
    watch?.cancel()
    guard let events = session?.hostEvents() else { return }
    watch = Task { [weak self] in
      for await event in events where event["type"]?.stringValue == "settingsChanged" {
        guard event["keys"]?.arrayValue?.contains(.string("voice")) ?? true else { continue }
        self?.load()
      }
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    watch?.cancel()
    // A download goes on without the page.
    if case .downloading = phone { return }
    phoneCheck?.cancel()
    phoneCheck = nil
  }

  // MARK: This phone

  /// A busy speech service is asked again while this page is open.
  private func checkPhone() {
    guard phoneCheck == nil else { return }
    phoneCheck = Task { [weak self] in
      while !Task.isCancelled {
        let status = await PhoneSpeech.status()
        guard let self, !Task.isCancelled else { return }
        self.show(status)
        if status != .checking { break }
        try? await Task.sleep(for: .seconds(3))
      }
      self?.phoneCheck = nil
    }
  }

  private func show(_ status: PhoneSpeech.Status) {
    guard phone != status else { return }
    phone = status
    rebuild()
  }

  private func downloadPhoneSpeech() {
    phoneCheck?.cancel()
    show(.downloading(0))
    phoneCheck = Task { [weak self] in
      do {
        try await PhoneSpeech.download { [weak self] fraction in
          // Whole percents only: each one redraws the page.
          guard let self, case .downloading(let shown) = self.phone, Int(fraction * 100) > Int(shown * 100) else { return }
          self.show(.downloading(fraction))
        }
      } catch {
        if let self, !Task.isCancelled {
          self.showAlert(
            title: String(localized: "settings.voiceSettingsScreen.downloadFailed", defaultValue: "Download failed"),
            message: error.localizedDescription)
        }
      }
      guard let self, !Task.isCancelled else { return }
      self.phoneCheck = nil
      self.checkPhone()
    }
  }

  private func load() {
    guard let session, session.connectionState == .connected else {
      rebuild()
      return
    }
    let epoch = epoch
    loading = true
    rebuild()
    Task {
      do {
        let next = try await session.api.dictationSetup()
        if epoch == self.epoch {
          setup = next
          loadError = nil
          hostTooOld = false
        }
      } catch {
        if epoch == self.epoch {
          loadError = Self.message(error)
          hostTooOld = (error as? RPCError).map { $0.isMethodUnavailable || $0.message.contains("not available to mobile clients") } ?? false
        }
      }
      loading = false
      rebuild()
    }
  }

  private func configure(enabled: Bool? = nil, mode: String? = nil) {
    guard let session, var setup else { return }
    changeError = nil
    epoch += 1
    let epoch = epoch
    if let enabled { setup.enabled = enabled }
    var dictationMode: String?
    var holdToRecord: Bool?
    if let mode {
      dictationMode = mode == "hold" ? "hold" : "toggle"
      // Only a desktop that reports hold-to-record has Auto.
      if setup.dictationHoldToRecord != nil { holdToRecord = mode == "auto" }
      setup.dictationMode = dictationMode
      if holdToRecord != nil { setup.dictationHoldToRecord = holdToRecord }
    }
    self.setup = setup
    rebuild()
    Task {
      do {
        let reply = try await session.api.configureDictation(
          enabled: enabled, dictationMode: dictationMode, holdToRecord: holdToRecord)
        if epoch == self.epoch { self.setup = reply }
      } catch {
        changeError =
          (error as? RPCError).map { DictationCopy.message($0.message) }
          ?? String(localized: "settings.voiceSettingsScreen.updateFailed", defaultValue: "Could not update")
        if epoch == self.epoch { load() }
      }
      rebuild()
    }
  }

  private func rebuild() {
    var sections: [Section] = []
    let hosts = model.orderedHosts
    if hosts.count > 1 {
      sections.append(
        Section(rows: [
          .menu(
            icon: .monitor, title: String(localized: "automations.mobile.host", defaultValue: "Host"),
            value: session?.name ?? "",
            options: hosts.map { host in
              Option(title: model.session(for: host.id)?.name ?? host.name, selected: host.id == hostId) { [weak self] in
                guard let self, self.hostId != host.id else { return }
                self.hostId = host.id
                self.setup = nil
                self.loadError = nil
                self.changeError = nil
                self.epoch += 1
                self.load()
                self.watchDesktop()
              }
            })
        ]))
    }
    guard let session, session.connectionState == .connected || setup != nil else {
      sections.append(
        Section(
          footer: String(
            localized: "settings.voiceSettingsScreen.connectDesktop",
            defaultValue: "Connect to a desktop to manage voice settings."), rows: []))
      self.sections = sections + [transcribeOnSection()]
      return
    }
    guard let setup else {
      if loading || loadError == nil {
        sections.append(
          Section(rows: [
            .spinner(String(localized: "settings.voiceSettingsScreen.loading", defaultValue: "Loading voice settings…"))
          ]))
      } else if hostTooOld {
        sections.append(
          Section(rows: [
            HostUpdateNotice.row(
              session,
              feature: String(
                localized: "settings.voiceSettingsScreen.hostUpdateFeature", defaultValue: "Voice settings need a newer version."),
              from: self)
          ]))
      } else {
        sections.append(
          Section(
            footer: loadError
              ?? String(localized: "settings.voiceSettingsScreen.loadFailedMessage", defaultValue: "Failed to load voice settings."),
            rows: [
              .button(title: String(localized: "common.retry", defaultValue: "Retry")) { [weak self] in self?.load() }
            ]))
      }
      self.sections = sections + [transcribeOnSection()]
      return
    }
    sections.append(
      Section(
        footer: setup.enabled
          ? nil
          : changeError ?? loadError
            ?? String(
              localized: "settings.voiceSettingsScreen.dictationOffFooter",
              defaultValue: "Talk instead of typing in chats and terminals."),
        rows: [
          .toggle(
            title: String(localized: "settings.voiceSettingsScreen.dictation", defaultValue: "Dictation"),
            subtitle: String(
              format: String(localized: "settings.voiceSettingsScreen.runsOn", defaultValue: "Runs on %1$@"), session.name),
            isOn: setup.enabled, onChange: { [weak self] on in self?.configure(enabled: on) })
        ]))
    if setup.enabled {
      let modes = Self.modes(offersAuto: setup.dictationHoldToRecord != nil)
      let current = setup.dictationHoldToRecord != nil ? setup.shortcutMode : (setup.dictationMode == "hold" ? "hold" : "toggle")
      let selected = setup.models.first { $0.id == setup.selectedModelId }
      sections.append(
        Section(
          footer: changeError ?? loadError,
          rows: [
            .menu(
              title: String(localized: "settings.voiceSettingsScreen.mode", defaultValue: "Mode"),
              value: modes.first { $0.id == current }?.title ?? "",
              options: modes.map { mode in
                Option(title: mode.title, subtitle: mode.hint, selected: mode.id == current) { [weak self] in
                  self?.configure(mode: mode.id)
                }
              }),
            .value(
              title: String(localized: "settings.voiceSettingsScreen.model", defaultValue: "Model"),
              value: selected?.label
                ?? String(localized: "settings.voiceSettingsScreen.noneSelected", defaultValue: "None selected"),
              navigates: true,
              action: { [weak self] in
                guard let self, let session = self.session, let setup = self.setup else { return }
                self.navigationController?.pushViewController(
                  SpeechModelsViewController(session: session, setup: setup), animated: true)
              }),
          ]))
    }
    sections.append(transcribeOnSection())
    self.sections = sections
  }

  private static func modes(offersAuto: Bool) -> [(id: String, title: String, hint: String)] {
    let toggle = (
      "toggle", String(localized: "settings.voiceSettingsScreen.toggleMode", defaultValue: "Toggle"),
      String(localized: "settings.voiceSettingsScreen.toggleModeHint", defaultValue: "Tap to start, tap again to stop")
    )
    let hold = (
      "hold", String(localized: "settings.voiceSettingsScreen.holdMode", defaultValue: "Hold"),
      String(localized: "settings.voiceSettingsScreen.holdModeHint", defaultValue: "Talk while you hold")
    )
    let auto = (
      "auto", String(localized: "settings.voiceSettingsScreen.autoMode", defaultValue: "Auto"),
      String(
        localized: "settings.voiceSettingsScreen.autoModeHint",
        defaultValue: "Tap to start and stop; hold the shortcut on the computer")
    )
    return offersAuto ? [auto, hold, toggle] : [toggle, hold]
  }

  private func transcribeOnSection() -> Section {
    let current = PhoneSettings.dictationEngine
    func row(_ engine: PhoneSettings.DictationEngine, _ title: String, subtitle: String? = nil, enabled: Bool = true) -> Row {
      .check(title: title, subtitle: subtitle, checked: current == engine, enabled: enabled) { [weak self] in
        PhoneSettings.dictationEngine = engine
        self?.rebuild()
      }
    }
    var rows = [
      row(.automatic, String(localized: "settings.voiceTranscribeOn.automatic", defaultValue: "Automatic")),
      row(
        .phone, String(localized: "settings.voiceTranscribeOn.phone", defaultValue: "This phone"), subtitle: phoneStatus,
        enabled: phone != .unsupported),
      row(.computer, String(localized: "settings.voiceTranscribeOn.computer", defaultValue: "Computer")),
    ]
    if phone == .needsDownload {
      rows.append(
        .value(
          title: String(localized: "settings.voiceTranscribeOn.download", defaultValue: "Download for this phone"),
          subtitle: PhoneSpeech.downloadMegabytes.map {
            String(format: String(localized: "settings.voiceTranscribeOn.downloadSize", defaultValue: "About %1$@ MB"), $0.formatted())
          }, action: { [weak self] in self?.downloadPhoneSpeech() }))
    }
    return Section(
      header: String(localized: "settings.voiceTranscribeOn.heading", defaultValue: "Transcribe on"),
      footer: String(localized: "settings.voiceTranscribeOn.footer", defaultValue: "Automatic uses this phone when it can."),
      rows: rows)
  }

  private var phoneStatus: String {
    switch phone {
    case .checking: String(localized: "settings.voiceTranscribeOn.phoneChecking", defaultValue: "Checking…")
    case .ready: String(localized: "settings.voiceTranscribeOn.phoneReady", defaultValue: "Ready on this phone")
    case .needsDownload: String(localized: "settings.voiceTranscribeOn.phoneNeedsDownload", defaultValue: "Needs a language download")
    case .downloading(let fraction):
      String(
        format: String(localized: "settings.voiceTranscribeOn.phoneDownloading", defaultValue: "Downloading… %1$@%%"),
        "\(Int(fraction * 100))")
    case .unsupported: String(localized: "settings.voiceTranscribeOn.phoneUnsupported", defaultValue: "Not available on this phone")
    }
  }

  fileprivate static func message(_ error: Error) -> String {
    (error as? RPCError).map { DictationCopy.message($0.message) }
      ?? String(localized: "settings.voiceSettingsScreen.loadFailed", defaultValue: "Failed to load voice settings")
  }
}

/// The desktop's speech models: use one, download one, or swipe to delete a downloaded one. Polls while a
/// download runs.
private final class SpeechModelsViewController: SettingsPageViewController {
  private let session: HostSession
  private var setup: DictationSetup
  private var busy: String?
  private var poll: Task<Void, Never>?

  init(session: HostSession, setup: DictationSetup) {
    self.session = session
    self.setup = setup
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "settings.voiceSettingsScreen.speechModel", defaultValue: "Speech Model")
    rebuild()
    pollIfNeeded()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    poll?.cancel()
    poll = nil
  }

  private func rebuild() {
    sections = [
      Section(
        footer: setup.models.contains { $0.provider != "openai" && $0.status == "ready" }
          ? String(localized: "settings.voiceSettingsScreen.swipeToDelete", defaultValue: "Swipe a downloaded model left to delete it.") : nil,
        rows: setup.models.map { model in
          let selected = model.id == setup.selectedModelId
          let meta = [Self.meta(model), model.recommended ? String(localized: "components.voiceModelList.recommended", defaultValue: "Recommended") : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
          if model.id == busy {
            return .spinner(model.label)
          }
          if selected {
            return .status(
              icon: .check, color: Palette.statusGreen, title: model.label,
              detail: [meta, String(localized: "components.voiceModelList.inUse", defaultValue: "In use")]
                .filter { !$0.isEmpty }.joined(separator: " · "))
          }
          if model.status == "ready" {
            return .value(
              title: model.label, value: String(localized: "components.voiceModelList.use", defaultValue: "Use"),
              subtitle: meta.isEmpty ? " " : meta, enabled: busy == nil
            ) { [weak self] in self?.use(model) }
          }
          // mobile-dictation-setup.ts: a cloud model isn't downloaded; it waits for a key set on the desktop.
          if model.provider == "openai" {
            return .value(
              title: model.label,
              value: String(localized: "dictation.setup.cloudModelNeedsKey", defaultValue: "Needs an OpenAI key"),
              subtitle: meta.isEmpty ? " " : meta, enabled: false)
          }
          if model.isInFlight {
            return .value(title: model.label, subtitle: meta.isEmpty ? " " : meta, enabled: false)
          }
          return .value(
            title: model.label,
            value: String(localized: "components.dictationSetupSheet.download", defaultValue: "Download"),
            subtitle: meta.isEmpty ? " " : meta, enabled: busy == nil
          ) { [weak self] in self?.download(model) }
        })
    ]
  }

  override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
    -> UISwipeActionsConfiguration?
  {
    let model = setup.models[indexPath.row]
    guard model.provider != "openai", model.status == "ready", busy == nil else { return nil }
    let delete = UIContextualAction(
      style: .destructive, title: String(localized: "common.delete", defaultValue: "Delete")
    ) { [weak self] _, _, done in
      self?.delete(model)
      done(true)
    }
    return UISwipeActionsConfiguration(actions: [delete])
  }

  private func use(_ model: SpeechModel) {
    run(model, failed: String(localized: "settings.voiceSettingsScreen.selectModelFailed", defaultValue: "Could not select model")) { try await self.session.api.configureDictation(enabled: true, modelId: model.id) }
  }

  private func delete(_ model: SpeechModel) {
    run(model, failed: String(localized: "settings.voiceSettingsScreen.deleteFailed", defaultValue: "Delete failed")) { try await self.session.api.deleteSpeechModel(model.id) }
  }

  private func download(_ model: SpeechModel) {
    run(model, failed: String(localized: "settings.voiceSettingsScreen.downloadFailed", defaultValue: "Download failed")) {
      try await self.session.api.downloadSpeechModel(model.id)
      return try await self.session.api.dictationSetup()
    }
  }

  private func run(_ model: SpeechModel, failed: String, _ change: @escaping () async throws -> DictationSetup) {
    busy = model.id
    rebuild()
    Task {
      do {
        setup = try await change()
      } catch {
        showAlert(title: failed, message: (error as? RPCError).map { DictationCopy.message($0.message) } ?? DictationCopy.sessionLost)
      }
      busy = nil
      rebuild()
      pollIfNeeded()
    }
  }

  private func pollIfNeeded() {
    guard poll == nil, setup.models.contains(where: \.isInFlight) else { return }
    poll = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(1500))
        guard let self, !Task.isCancelled else { return }
        if let next = try? await self.session.api.dictationSetup() {
          self.setup = next
          if self.busy == nil { self.rebuild() }
          if !next.models.contains(where: \.isInFlight) { break }
        }
      }
      self?.poll = nil
    }
  }

  private static func meta(_ model: SpeechModel) -> String {
    if model.provider == "openai" { return "OpenAI API" }
    let size =
      model.sizeBytes.flatMap { $0 > 0 ? $0 : nil }.map {
        String(format: String(localized: "components.voiceModelList.modelSize", defaultValue: "%1$@ MB"), "\(Int(($0 / 1_000_000).rounded()))")
      } ?? ""
    if model.isInFlight, let progress = model.progress {
      return String(
        format: String(localized: "components.voiceModelList.modelProgress", defaultValue: "%1$@ · %2$@%%"), size,
        "\(Int((progress * 100).rounded()))")
    }
    if model.status == "extracting" {
      return String(format: String(localized: "components.voiceModelList.modelExtracting", defaultValue: "%1$@ · extracting…"), size)
    }
    return size
  }
}
