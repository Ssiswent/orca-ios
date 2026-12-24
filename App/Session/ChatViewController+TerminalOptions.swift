import OrcaCore
import UIKit

/// The model and options of an agent running in a terminal, changed by typing its commands
/// (use-mobile-native-chat-session-option-controller.ts).
extension ChatViewController {
  func showTerminalOptions(_ settings: TerminalChatSettings) {
    if settings.state.listsUpFront { Task { await settings.list(from: model.api, worktreeId: worktreeId) } }
    let state = settings.state
    let knowsModels = !state.models.isEmpty
    guard knowsModels || !state.efforts.isEmpty else { return composer.setModel(title: nil, menu: nil) }
    guard knowsModels else {
      // Muse names no model until it runs one.
      let effort = state.efforts.first { $0.id == state.effort }
      return composer.setModel(title: effort.map(Self.effortLabel) ?? Self.effortWord, menu: terminalMenu(settings))
    }
    composer.setModel(
      title: state.model?.label ?? Self.modelWord, detail: Self.chipEffort(state.options), menu: terminalMenu(settings))
  }

  /// One menu for as long as the chat shows, filled as it opens: a new one would close the model list while it loads.
  private func terminalMenu(_ settings: TerminalChatSettings) -> UIMenu {
    if let terminalOptionsMenu { return terminalOptionsMenu }
    let menu = UIMenu(
      title: String(localized: "chat.sessionOptionCopy.sessionOptions", defaultValue: "Session options"),
      children: [
        UIDeferredMenuElement.uncached { [weak self] done in done(self?.terminalOptionRows(settings) ?? []) }
      ])
    terminalOptionsMenu = menu
    return menu
  }

  private static var effortWord: String { String(localized: "chat.sessionOptionCopy.effort", defaultValue: "Effort") }

  private static var modelWord: String { String(localized: "chat.sessionOptionCopy.model", defaultValue: "Model") }

  private func terminalOptionRows(_ settings: TerminalChatSettings) -> [UIMenuElement] {
    let state = settings.state
    let locked = model.isWorking || settings.pending != nil || !model.takesTerminalInput
    let attributes: UIMenuElement.Attributes = locked ? .disabled : []
    let effortTitle = Self.effortWord
    let effortImage = UIImage(systemName: "gauge.with.dots.needle.50percent")
    let modelImage = UIImage(systemName: "cpu")
    let effort = state.efforts.first { $0.id == state.effort }
    let atStart = String(localized: "chat.sessionOptionCopy.setWhenSessionStarts", defaultValue: "Set when the session starts.")

    /// What the row runs with, then that it was sent and never confirmed.
    func subtitle(_ value: String?, _ option: String) -> String {
      let value = value ?? String(localized: "chat.sessionOptionCopy.notSet", defaultValue: "Not set")
      guard state.source(of: option) == .sent else { return value }
      return value + "\n" + String(localized: "chat.sessionOptionPickers.dispatchUnconfirmed", defaultValue: "Sent to the agent — not confirmed")
    }
    func fixed(_ title: String, _ image: UIImage?, _ value: String?) -> UIAction {
      UIAction(title: title, subtitle: [value, atStart].compactMap { $0 }.joined(separator: "\n"), image: image, attributes: .disabled) { _ in }
    }

    var children: [UIMenuElement] = []
    switch state.modelChange {
    case .agentList:
      children.append(fixedValue(Self.modelWord, modelImage, state.model?.label))
      if let effort { children.append(fixedValue(effortTitle, effortImage, Self.effortLabel(effort))) }
      children.append(
        UIAction(
          title: String(localized: "chat.sessionOptionCopy.chooseInAgentPicker", defaultValue: "Choose in agent picker…"),
          image: Lucide.squareTerminal.image(size: 18), attributes: attributes
        ) { [weak self] _ in self?.openAgentModelList() })
    case .atStart where state.models.isEmpty: break
    case .atStart:
      children.append(fixed(Self.modelWord, modelImage, state.model?.label))
    case .command:
      let menu = UIMenu(title: Self.modelWord, image: modelImage, children: locked ? [] : [terminalModels(settings)])
      let chosen = subtitle(state.model?.label, "model")
      menu.subtitle = chosen
      // A submenu can't be turned off, so a plain row stands in for it.
      children.append(
        locked ? UIAction(title: Self.modelWord, subtitle: chosen, image: modelImage, attributes: .disabled) { _ in } : menu)
    }
    if state.effortChange == .command, !state.efforts.isEmpty {
      let chosen = subtitle(effort.map(Self.effortLabel), "effort")
      let menu = UIMenu(
        title: effortTitle, image: effortImage,
        children: state.efforts.map { level in
          UIAction(title: Self.effortLabel(level), state: level.id == state.effort ? .on : .off) { [weak self] _ in
            self?.setTerminalOption("effort", level.id)
          }
        })
      menu.subtitle = chosen
      children.append(
        locked ? UIAction(title: effortTitle, subtitle: chosen, image: effortImage, attributes: .disabled) { _ in } : menu)
    } else if state.effortChange == .atStart, let effort {
      children.append(fixed(effortTitle, effortImage, Self.effortLabel(effort)))
    }
    if state.offersFastMode { children.append(UIMenu(options: .displayInline, children: [fastMode(state, attributes)])) }
    guard model.isWorking else { return children }
    let locks = String(localized: "chat.sessionOptionPickers.settingsLocked", defaultValue: "Model settings unlock when this turn finishes.")
    return [UIMenu(title: locks, options: .displayInline, children: children)]
  }

  private func fixedValue(_ title: String, _ image: UIImage?, _ value: String?) -> UIAction {
    UIAction(
      title: title, subtitle: value ?? String(localized: "chat.sessionOptionCopy.notSet", defaultValue: "Not set"), image: image,
      attributes: .disabled) { _ in }
  }

  /// A switch once it is known whether it is on; until then only a flip, which can't say where it lands.
  private func fastMode(_ state: TerminalChatOptions, _ attributes: UIMenuElement.Attributes) -> UIAction {
    let name = String(localized: "chat.sessionOptionCopy.fastMode", defaultValue: "Fast mode")
    guard let on = state.fastMode else {
      return UIAction(
        title: String(format: String(localized: "chat.sessionOptionCopy.toggleOption", defaultValue: "Toggle %1$@"), name.lowercased()),
        image: UIImage(systemName: "hare"), attributes: attributes
      ) { [weak self] _ in
        self?.typeOption { await $0.flipTerminalOption("fastMode") }
      }
    }
    return UIAction(title: name, image: UIImage(systemName: "hare"), attributes: attributes, state: on ? .on : .off) { [weak self] _ in
      self?.setTerminalOption("fastMode", on ? "false" : "true")
    }
  }

  /// The models, once the computer has listed its own or it is clear it won't soon.
  private func terminalModels(_ settings: TerminalChatSettings) -> UIMenuElement {
    UIDeferredMenuElement.uncached { [weak self] done in
      Task { @MainActor in
        guard let self else { return done([]) }
        let api = self.model.api
        let worktreeId = self.worktreeId
        await withTaskGroup(of: Void.self) { group in
          group.addTask { await settings.list(from: api, worktreeId: worktreeId) }
          group.addTask { try? await Task.sleep(for: .seconds(8)) }
          await group.next()
          group.cancelAll()
        }
        done(self.modelItems(settings.state.options, agent: settings.state.agent) { [weak self] key, value in self?.setTerminalOption(key, value) })
      }
    }
  }

  private func setTerminalOption(_ option: String, _ value: String) { typeOption { await $0.setTerminalOption(option, value) } }

  private func typeOption(_ write: @escaping (ChatSessionModel) async -> TerminalWriteFailure?) {
    UISelectionFeedbackGenerator().selectionChanged()
    Task {
      if let failure = await write(model) { say(Self.words(for: failure, sending: .message)) }
    }
  }

  private func openAgentModelList() {
    Task {
      if let failure = await model.openAgentModelList() { say(Self.words(for: failure, sending: .message)) } else { onShowTerminal?() }
    }
  }
}
