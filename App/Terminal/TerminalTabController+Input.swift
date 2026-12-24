import GhosttyTerminal
import OrcaCore
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// What the toolbar and its panels have under way.
@MainActor
final class TerminalInputState {
  var panel: TerminalShortcutsPanel?
  var pad: TerminalDirectionPad?
  var agent: TerminalAgent?
  /// Counts what was typed, to tell whether anything followed.
  var typed = 0
  /// The agent the host's own list names, which corrects the tab's row.
  var identity: String?
  var identityTask: Task<Void, Never>?
  var smartKeyTask: Task<Void, Never>?
  /// The words heard so far; nil while not dictating.
  var dictation: String?
  var uploads = 0
  /// How far the picture on its way has come, for the note over the keys.
  var uploadShare = 0.0
  var watches: [Any] = []
  /// Until when arrow keys are a drag's scrolling: a coasting drag still sends them after the finger lifts.
  var dragScrollsUntil: TimeInterval = 0
}

extension TerminalTabController: PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
  // MARK: Wiring

  func wireInput() {
    terminal.inputAssistantItem.leadingBarButtonGroups = []
    terminal.inputAssistantItem.trailingBarButtonGroups = []
    terminal.copies = { [weak self] text in
      self?.hostSettings.copyTrimsGutter == false ? text : TerminalHostSettings.trimmingGutter(text)
    }
    terminal.onDrop = { [weak self] providers in self?.deliver(providers) }
    terminal.onPaste = { [weak self] in self?.pasteClipboard() }
    terminal.onFocusChange = { [weak self] in
      guard let self else { return }
      self.showKeyboardKey()
      if self.terminal.isFirstResponder { self.onFocus?() }
    }
    terminal.onBarVisibilityChange = { [weak self] in self?.layoutToolbar() }
    terminal.onOpenURL = { [weak self] url in
      guard let self else { return }
      self.open(url, at: CGPoint(x: self.terminal.bounds.midX, y: self.terminal.bounds.midY))
    }
    terminal.onTap = { [weak self] point in self?.openLink(at: point) ?? false }
    terminal.setStickyModifierChangeHandler { [weak self] in self?.updateKeys() }
    toolbar.latch = { [weak self] key in self?.latch(key) ?? .off }
    toolbar.onKey = { [weak self] in self?.press($0) }
    toolbar.onSmartKey = { [weak self] in self?.press($0) }
    toolbar.onHoldModifier = { [weak self] in self?.openShortcuts() }
    toolbar.onKeyboard = { [weak self] in self?.toggleKeyboard() }
    toolbar.onMicrophone = { [weak self] in self?.toggleDictation() }
    toolbar.onCancelStatus = { [weak self] in self?.cancelDictation() }
  }

  func toolbarDidLoad() {
    input.watches.append(KeyboardBarStore.shared.$entries.sink { [weak self] entries in
      self?.toolbar.show(items: entries.map(\.key))
      self?.updateKeys()
      if !entries.contains(where: { $0.key == .action(.dpad) }) { self?.closePad() }
    })
    input.watches.append(KeyboardBarStore.shared.$customKeys.sink { [weak self] keys in
      guard let self else { return }
      self.input.panel?.show(agent: self.input.agent, custom: keys)
    })
    let center = NotificationCenter.default
    for name in [UIPasteboard.changedNotification, UIApplication.didBecomeActiveNotification] {
      input.watches.append(center.publisher(for: name).receive(on: DispatchQueue.main).sink { [weak self] _ in self?.updateKeys() })
    }
    updateKeys()
  }

  private var sends: Bool { model?.phase == .live }

  func updateKeys() {
    guard isViewLoaded else { return }
    let clipboard = UIPasteboard.general
    var open: Set<KeyboardBarKey.Action> = []
    if input.pad != nil { open.insert(.dpad) }
    if input.panel != nil { open.insert(.shortcuts) }
    toolbar.update(sends: sends, pastes: clipboard.hasStrings || clipboard.hasImages || clipboard.hasURLs, open: open)
    input.panel?.update(sends: sends)
    input.pad?.update(sends: sends)
  }

  private func showKeyboardKey() { toolbar.setKeyboard(shown: terminal.isFirstResponder) }

  private func toggleKeyboard() {
    _ = terminal.isFirstResponder ? terminal.resignFirstResponder() : terminal.becomeFirstResponder()
  }

  // MARK: Keys

  /// What the emulator wants sent: keystrokes and mouse reports are the reader's, the rest are answers to a program.
  func emulatorWrote(_ data: Data) {
    // Legacy mouse reports are not valid UTF-8 and cannot travel as text.
    guard let text = String(data: data, encoding: .utf8), !text.isEmpty, let model else { return }
    if TerminalQueryReply.isReply(text) {
      model.sendQueryReply(text)
      return
    }
    let now = ProcessInfo.processInfo.systemUptime
    let drags = terminal.gestureRecognizers?.contains { $0 is UIPanGestureRecognizer && [.began, .changed].contains($0.state) } == true
    if drags { input.dragScrollsUntil = now + 1.5 }
    if model.sendScroll(text, arrowsScroll: now < input.dragScrollsUntil) { return }
    guard text.utf8.count <= TerminalSessionModel.typedLimit else {
      Toast.shared.show(String(
        localized: "session.useSessionTerminalSendActions.inputTooLarge", defaultValue: "Input too large (max 256 KiB)"))
      return
    }
    input.typed += 1
    let predicted = predict(text)
    let lowersKeyboard = text == "\r" && view.crease == nil && input.agent != nil && typesOnScreen
    model.send(text, accepted: { [weak self, typed = input.typed] in
      predicted?()
      // An agent has the turn now, so its reply is shown whole; a shell keeps the keyboard for the next command.
      if lowersKeyboard, let self, self.input.typed == typed { _ = self.terminal.resignFirstResponder() }
    })
  }

  /// A keyboard on the glass covers the terminal; the shortcut bar a hardware one leaves is shorter than any of them.
  private var typesOnScreen: Bool { (view.window?.keyboardLayoutGuide.layoutFrame.height ?? 0) >= 120 }

  /// A key of the toolbar or a panel. The engine only follows its own keyboard to the bottom.
  func type(_ text: String) {
    guard let model else { return }
    model.send(text, accepted: predict(text))
    if hostSettings.scrollsOnInput { terminal.performBindingAction("scroll_to_bottom") }
  }

  private func type(_ key: TerminalKeyBytes) {
    guard let model else { return }
    type(key.encoded(modes: model.modes, hostPlatform: model.features.platform))
  }

  private func latch(_ key: KeyboardBarKey) -> TerminalKeyControl.Latch {
    let activation: TerminalPublicStickyActivation
    switch key {
    case .ctrl: activation = terminal.stickyActivation(for: .ctrl)
    case .alt: activation = terminal.stickyActivation(for: .alt)
    case .command: activation = terminal.stickyActivation(for: .command)
    default: return .off
    }
    switch activation {
    case .inactive: return .off
    case .armed: return .once
    case .locked: return .locked
    }
  }

  private var heldModifiers: TerminalKeyModifiers {
    var held: TerminalKeyModifiers = []
    if latch(.ctrl) != .off { held.insert(.control) }
    if latch(.alt) != .off { held.insert(.alt) }
    return held
  }

  /// A modifier held for one key lets go; a locked one stays.
  private func releaseModifiers() {
    guard terminal.hasActiveStickyModifiers else { return }
    let locked = [(KeyboardBarKey.ctrl, TerminalPublicStickyModifier.ctrl), (.alt, .alt), (.command, .command)].filter { latch($0.0) == .locked }
    terminal.resetStickyModifiers()
    for (_, modifier) in locked {
      // Two taps in a row are what locks one.
      terminal.toggleStickyModifier(modifier)
      terminal.toggleStickyModifier(modifier)
    }
  }

  /// A key with whatever modifiers are held. What they cannot combine with goes as it is, and they stay held.
  private func send(_ bytes: TerminalKeyBytes) {
    let held = heldModifiers
    if !held.isEmpty, let combined = TerminalKeyBytes(bytes.key, bytes.modifiers.union(held)) {
      type(combined)
      releaseModifiers()
    } else {
      type(bytes)
    }
  }

  func press(_ key: KeyboardBarKey) {
    switch key {
    case .ctrl: terminal.toggleStickyModifier(.ctrl)
    case .alt: terminal.toggleStickyModifier(.alt)
    case .command: terminal.toggleStickyModifier(.command)
    case .paste: pasteClipboard()
    case .action(.dpad): input.pad == nil ? openPad() : closePad()
    case .action(.shortcuts): input.panel == nil ? openShortcuts() : closeShortcuts()
    case .action(.history): openHistory()
    case .action(.commands): onQuickCommands?()
    case .action(.photo): attachPhoto()
    case .action(.file): attachFile()
    case .divider: break
    default:
      if let bytes = key.bytes {
        send(bytes)
      } else if let text = key.sentText {
        type(text)
      }
    }
  }

  // MARK: Agent keys

  func show(agent: TerminalAgent?) {
    // Cursor runs Claude's hooks, and only the terminal list tells them apart.
    if agent?.id == "claude", input.identity == nil, input.identityTask == nil {
      let api = api
      let worktree = "id:\(worktreeId)"
      input.identityTask = Task { [weak self] in
        let identities = try? await api.terminalAgentIdentities(worktree: worktree)
        guard let self, let identities else {
          self?.input.identityTask = nil
          return
        }
        self.input.identity = identities[self.handle] ?? ""
        self.show(agent: self.input.agent)
      }
    }
    let agent = agent?.corrected(by: input.identity)
    guard agent != input.agent else { return }
    input.agent = agent
    toolbar.show(agent: KeyboardBarStore.showsAgentKeys ? agent : nil)
    input.panel?.show(agent: KeyboardBarStore.showsAgentKeys ? agent : nil, custom: KeyboardBarStore.shared.customKeys)
  }

  private func press(_ key: TerminalAgent.Key) {
    input.smartKeyTask?.cancel()
    input.smartKeyTask = Task { [weak self] in
      for (index, write) in key.writes.enumerated() {
        if index > 0 { guard (try? await Task.sleep(for: TerminalAgent.Key.stepDelay)) != nil else { return } }
        self?.type(write)
      }
    }
  }

  // MARK: Panels

  private func openShortcuts() {
    guard input.panel == nil else { return }
    let panel = TerminalShortcutsPanel()
    panel.latch = { [weak self] key in self?.latch(key) ?? .off }
    panel.onKey = { [weak self] key in
      // Pickers open with the panel closed, so nothing stacks under them.
      if case .action = key { self?.closeShortcuts() }
      self?.press(key)
    }
    panel.onSmartKey = { [weak self] in self?.press($0) }
    panel.onAddKey = { [weak self] in
      self?.closeShortcuts()
      self?.addCustomKey()
    }
    panel.onDeleteKey = { [weak self] key, source in self?.confirmDelete(key, from: source) }
    panel.show(agent: KeyboardBarStore.showsAgentKeys ? input.agent : nil, custom: KeyboardBarStore.shared.customKeys)
    panel.translatesAutoresizingMaskIntoConstraints = false
    // Beside another terminal the panel rises from the shared toolbar, over both.
    let shared = lendsToolbar ? parent?.view : nil
    let host: UIView = shared ?? view
    host.addSubview(panel)
    let safe = host.safeAreaLayoutGuide
    let wide = panel.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -2 * Spacing.md)
    wide.priority = .defaultHigh
    let tall = panel.heightAnchor.constraint(equalToConstant: TerminalShortcutsPanel.maxHeight)
    tall.priority = .defaultLow - 1
    NSLayoutConstraint.activate([
      panel.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
      wide,
      panel.widthAnchor.constraint(lessThanOrEqualToConstant: TerminalShortcutsPanel.maxWidth),
      panel.bottomAnchor.constraint(equalTo: toolbar.topAnchor, constant: -Spacing.sm),
      panel.heightAnchor.constraint(lessThanOrEqualToConstant: TerminalShortcutsPanel.maxHeight),
      // A few rows of output stay in view above it, where there is room for both.
      {
        let kept = panel.topAnchor.constraint(greaterThanOrEqualTo: shared?.topAnchor ?? container.topAnchor, constant: 54)
        kept.priority = .required - 1
        return kept
      }(),
      tall,
    ])
    input.panel = panel
    updateKeys()
  }

  private func closeShortcuts() {
    input.panel?.removeFromSuperview()
    input.panel = nil
    updateKeys()
  }

  private func openPad() {
    let pad = TerminalDirectionPad()
    pad.onKey = { [weak self] in self?.send($0) }
    pad.onPlacementChange = { [weak self] in self?.layoutPanels() }
    // Under the shortcuts panel, which covers it while open.
    view.insertSubview(pad, aboveSubview: overlay)
    input.pad = pad
    layoutPanels()
    updateKeys()
  }

  private func closePad() {
    input.pad?.removeFromSuperview()
    input.pad = nil
    updateKeys()
  }

  func closePanels() {
    guard input.panel != nil || input.pad != nil else { return }
    input.panel?.removeFromSuperview()
    input.panel = nil
    closePad()
  }

  func layoutPanels() {
    guard let pad = input.pad else { return }
    pad.place(in: container.frame, anchor: toolbar.center(of: .dpad).map { view.convert(CGPoint(x: $0, y: 0), from: toolbar).x })
  }

  private func addCustomKey() {
    present(UIHostingController(rootView: CustomKeySheet(editing: nil) { KeyboardBarStore.shared.addCustom($0) }), animated: true)
  }

  private func confirmDelete(_ key: KeyboardBarKey, from source: UIView) {
    let name = if case .text(let label) = key.glyph { label } else { key.displayName }
    let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
    sheet.addAction(UIAlertAction(
      title: String(localized: "components.terminalShortcutSettings.deleteKey", defaultValue: "Delete \(name)"), style: .destructive
    ) { _ in KeyboardBarStore.shared.deleteCustom(key) })
    sheet.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    sheet.popoverPresentationController?.sourceView = source
    sheet.popoverPresentationController?.sourceRect = source.bounds
    present(sheet, animated: true)
  }

  // MARK: Paste

  func pasteClipboard() {
    let clipboard = UIPasteboard.general
    if clipboard.hasStrings {
      guard let text = clipboard.string else {
        Toast.shared.show(String(
          localized: "session.useTerminalPaste.clipboardReadFailed", defaultValue: "Couldn't read the clipboard"), kind: .error)
        return
      }
      pasteAsking(text)
    } else if !clipboard.itemProviders.isEmpty {
      deliver(clipboard.itemProviders, pasting: true)
    }
  }

  /// A program that does not keep a paste together runs each of its lines, so that is asked about first.
  private func pasteAsking(_ text: String) {
    guard let model else { return }
    guard text.contains(where: \.isNewline), !model.modes.bracketedPaste else { return paste(text) }
    let alert = UIAlertController(
      title: L("Paste Unsafe Text?"),
      message: String(
        format: L("This text contains line breaks or hidden characters that the program may run as commands: %@"), Self.preview(text)),
      preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: L("Deny"), style: .cancel))
    let allow = UIAlertAction(title: L("Allow"), style: .default) { [weak self] _ in self?.paste(text) }
    alert.addAction(allow)
    alert.preferredAction = allow
    present(alert, animated: true)
  }

  func paste(_ text: String) {
    resetEcho()
    Task { [weak self] in
      guard let result = await self?.model?.paste(text) else { return }
      self?.report(result)
    }
  }

  private func report(_ result: TerminalSessionModel.PasteResult) {
    switch result {
    case .sent: break
    case .tooLarge:
      Toast.shared.show(String(localized: "session.useTerminalPaste.pasteTooLarge", defaultValue: "Paste is too large."), kind: .error)
    case .disconnected:
      Toast.shared.show(String(localized: "session.useTerminalPaste.disconnected", defaultValue: "Paste failed (disconnected)"), kind: .error)
    case .refused:
      Toast.shared.show(String(localized: "session.useTerminalPaste.pasteFailed", defaultValue: "Paste failed"), kind: .error)
    }
  }

  // MARK: Pictures

  private enum AttachFailure: Error { case tooLarge, disconnected, failed }

  /// What a drop or a paste carries: text goes in as it is, pictures by the path they get on the host.
  private func deliver(_ providers: [NSItemProvider], pasting: Bool = false) {
    let files = providers.filter { AttachmentIntake.transferType(for: $0) != nil }
    guard files.isEmpty else { return attach(files, pasting: pasting) }
    Task { [weak self] in
      var pieces: [String] = []
      for provider in providers where provider.canLoadObject(ofClass: String.self) {
        let text: String? = await withCheckedContinuation { continuation in
          _ = provider.loadObject(ofClass: String.self) { text, _ in continuation.resume(returning: text) }
        }
        if let text { pieces.append(text) }
      }
      if !pieces.isEmpty { self?.pasteAsking(pieces.joined(separator: " ")) }
    }
  }

  private func attachPhoto() {
    var configuration = PHPickerConfiguration(photoLibrary: .shared())
    configuration.filter = .images
    configuration.selectionLimit = 10
    configuration.selection = .ordered
    configuration.preferredAssetRepresentationMode = .current
    let picker = PHPickerViewController(configuration: configuration)
    picker.delegate = self
    present(picker, animated: true)
  }

  private func attachFile() {
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
    picker.allowsMultipleSelection = true
    picker.delegate = self
    present(picker, animated: true)
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    if !results.isEmpty { attach(results.map(\.itemProvider)) }
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    attach(urls.compactMap { NSItemProvider(contentsOf: $0) })
  }

  /// Copies pictures to the host and pastes where each landed, in the form the program in the terminal reads.
  private func attach(_ providers: [NSItemProvider], pasting: Bool = false) {
    input.uploads += 1
    showInputStatus()
    Task { [weak self] in
      var sent = 0
      var failure: AttachFailure?
      for provider in providers {
        guard let self else { return }
        do throws(AttachFailure) {
          try await self.attach(provider)
          sent += 1
        } catch {
          failure = error
          if error == .disconnected { break }
        }
      }
      guard let self else { return }
      self.input.uploads -= 1
      self.showInputStatus()
      if let failure { self.report(failure, sent: sent, pasting: pasting) }
    }
  }

  private func attach(_ provider: NSItemProvider) async throws(AttachFailure) {
    let pictures = await AttachmentIntake.load([provider]).attachments
    guard !pictures.isEmpty, pictures.allSatisfy({ $0.kind == .image }) else { throw .failed }
    input.uploadShare = 0
    // A tall screenshot comes in pieces, pasted in order.
    var paths: [String] = []
    do {
      for (index, picture) in pictures.enumerated() {
        paths.append(
          try await api.uploadImage(picture.data, fileName: picture.name, connectionId: nil) { [weak self] progress in
            Task { @MainActor in
              guard let self, self.input.uploads > 0 else { return }
              self.input.uploadShare = (Double(index) + progress) / Double(pictures.count)
              self.showInputStatus()
            }
          })
      }
    } catch AttachmentError.tooLarge {
      throw .tooLarge
    } catch {
      throw await api.connection.state == .connected ? .failed : .disconnected
    }
    for paste in TerminalAgent.imagePastes(paths, agent: input.agent?.id) {
      switch await model?.pasteFramed(paste) {
      case .sent: break
      case .disconnected, nil: throw .disconnected
      default: throw .failed
      }
    }
  }

  private func report(_ failure: AttachFailure, sent: Int, pasting: Bool) {
    let text =
      switch failure {
      case .tooLarge where pasting:
        String(localized: "session.useTerminalPaste.imageTooLarge", defaultValue: "Image too large to paste")
      case .tooLarge: String(localized: "session.useImageAttachment.imageTooLarge", defaultValue: "Image too large to attach")
      case .disconnected: String(localized: "session.useImageAttachment.disconnected", defaultValue: "Attach failed (disconnected)")
      case .failed: String(localized: "session.useImageAttachment.attachFailed", defaultValue: "Attach failed")
      }
    let images = String(localized: "session.queuedMessageCardRow.images", defaultValue: "\(sent) images")
    let done = String(localized: "chat.receipt.attachedFiles", defaultValue: "Attached: \(images)")
    Toast.shared.show(sent > 0 ? done + " · " + text : text, kind: .error)
  }

  /// Dictation's words, else an upload's note, over the toolbar's keys.
  private func showInputStatus() {
    if let words = input.dictation {
      let text = words.isEmpty
        ? String(localized: "session.terminalLiveInputStatus.listening", defaultValue: "Listening") : words
      toolbar.show(status: TerminalToolbarStatus(text: text, cancels: true))
    } else if input.uploads > 0 {
      toolbar.show(status: TerminalToolbarStatus(
        text: String(localized: "session.terminalLiveInputStatus.uploading", defaultValue: "Uploading…")
          + " " + input.uploadShare.formatted(.percent.precision(.fractionLength(0))), busy: true))
    } else {
      toolbar.show(status: nil)
    }
  }

  // MARK: Dictation

  private func toggleDictation() {
    guard input.dictation == nil else { return finishDictation() }
    input.dictation = ""
    closePanels()
    toolbar.setMicrophone(listening: true)
    toolbar.show(status: TerminalToolbarStatus(
      text: String(localized: "session.terminalLiveInputStatus.startingMic", defaultValue: "Starting mic"), busy: true, cancels: true))
    Dictation.shared.start(
      dictationListener(), host: AppModel.shared.session(over: api.connection), worktreeId: worktreeId, held: false,
      home: (place?()).map { .init(key: handle, title: $0.title, link: $0.link, isTerminal: true) })
  }

  private func dictationListener() -> Dictation.Listener {
    .init(
      onChange: { [weak self] in self?.dictationChanged() }, onLevel: { _ in },
      onText: { [weak self, model] words in
        guard let self else {
          // The terminal's screen is gone; the words still go to it.
          TerminalInputHistory.shared.record(words, source: .dictation)
          if let model { Task { _ = await model.sendDictated(words) } }
          return
        }
        guard self.input.dictation != nil else { return }
        self.input.dictation = words
        self.dictationEnded()
      },
      onProblem: { [weak self] message in
        self?.dropDictation()
        Toast.shared.show(message, kind: .error)
      },
      onNotice: { Toast.shared.show($0) },
      onSetup: { [weak self] host in
        self?.dropDictation()
        self?.view.presentingController?.present(VoiceSettingsViewController.sheet(for: host), animated: true)
      })
  }

  func leaveDictation() {
    if input.dictation != nil { Dictation.shared.leave() }
  }

  func resumeDictation() {
    guard Dictation.shared.comeBack(to: handle, dictationListener()) else { return }
    input.dictation = Dictation.shared.words
    toolbar.setMicrophone(listening: true)
    dictationChanged()
  }

  private func dictationChanged() {
    guard input.dictation != nil else { return }
    switch Dictation.shared.phase {
    case .recording, .finishing:
      input.dictation = Dictation.shared.words
      showInputStatus()
    // Away from the terminal the pill offers another try.
    case .kept where Dictation.shared.isAway: break
    case .kept(let reason):
      // The toolbar has no room to offer another try: what was heard goes in.
      input.dictation = Dictation.shared.words
      Dictation.shared.cancel()
      dictationEnded()
      Toast.shared.show(reason, kind: .error)
    case .idle, .starting: break
    }
  }

  private func dropDictation() {
    guard input.dictation != nil else { return }
    input.dictation = nil
    dictationEnded()
  }

  func finishDictation() {
    guard input.dictation != nil else { return }
    if [.starting, .recording].contains(Dictation.shared.phase) { Dictation.shared.finish() } else { cancelDictation() }
  }

  private func cancelDictation() {
    guard input.dictation != nil else { return }
    input.dictation = nil
    Dictation.shared.cancel()
    dictationEnded()
  }

  /// The words go to the terminal the dictation began in, wherever the reader is by now.
  private func dictationEnded() {
    let words = input.dictation ?? ""
    input.dictation = nil
    toolbar.setMicrophone(listening: false)
    showInputStatus()
    updateKeys()
    guard words.contains(where: { !$0.isWhitespace }) else { return }
    TerminalInputHistory.shared.record(words, source: .dictation)
    guard let model else { return }
    Task { [weak self] in
      let result = await model.sendDictated(words)
      self?.report(result)
    }
  }

  // MARK: History

  private func openHistory() {
    let sheet = TerminalHistoryViewController.sheet(
      isBracketed: { [weak self] in self?.model?.modes.bracketedPaste == true },
      canSend: { [weak self] in self?.sends == true },
      onSend: { [weak self] text, confirmed in
        guard let self else { return }
        // The program can change while the sheet closes.
        guard confirmed || !text.contains(where: \.isNewline) || self.model?.modes.bracketedPaste == true else {
          Toast.shared.show(String(
            localized: "session.terminalHistory.unbracketedBlocked",
            defaultValue: "Not sent — review multiline entry before sending"))
          return
        }
        self.paste(text)
      })
    present(sheet, animated: true)
  }
}

extension UIView {
  /// The screen this view is on, for a sheet to come from.
  var presentingController: UIViewController? {
    sequence(first: self as UIResponder, next: \.next).lazy.compactMap { $0 as? UIViewController }.first
  }
}
