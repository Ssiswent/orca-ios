import OrcaCore
import UIKit

extension TerminalTabController {
  /// What the workspace's ⋯ menu offers for the terminal on screen (mobile-terminal-action-sheet-actions.ts).
  /// `title` is the tab's, which renaming starts from.
  func menuItems(title: String) -> [UIMenuElement] {
    let desktop = model?.displayMode == .desktop
    let live = model?.phase == .live
    return [
      UIAction(
        title: String(localized: "session.terminalActionSheetActions.rename", defaultValue: "Rename"), image: Lucide.pencil.image(size: 18)
      ) { [weak self] _ in self?.rename(from: title) },
      UIAction(
        title: desktop
          ? String(localized: "session.terminalActionSheetActions.switchToPhone", defaultValue: "Switch to phone")
          : String(localized: "session.terminalActionSheetActions.switchToDesktop", defaultValue: "Switch to desktop"),
        image: (desktop ? Lucide.smartphone : Lucide.monitor).image(size: 18), attributes: live ? [] : .disabled
      ) { [weak self] _ in self?.model?.toggleDisplayMode() },
      UIAction(
        title: String(localized: "session.terminalActionSheetActions.clearTerminal", defaultValue: "Clear terminal"),
        image: Lucide.eraser.image(size: 18), attributes: live ? [] : .disabled
      ) { [weak self] _ in self?.clearScreen() },
    ]
  }

  private func clearScreen() {
    guard let model else { return }
    Task {
      if await model.clear() {
        Toast.shared.show(String(localized: "session.useTerminalInput.cleared", defaultValue: "Terminal cleared"))
      } else {
        Toast.shared.show(String(localized: "session.useTerminalInput.clearFailed", defaultValue: "Couldn't clear terminal"), kind: .error)
      }
    }
  }

  private func rename(from title: String) {
    let alert = UIAlertController(
      title: String(localized: "session.sheets.renameTerminal", defaultValue: "Rename terminal"), message: nil, preferredStyle: .alert)
    alert.addTextField { field in
      field.text = title
      field.placeholder = String(localized: "session.sheets.terminalName", defaultValue: "Terminal name")
      field.clearButtonMode = .whileEditing
    }
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    let save = UIAlertAction(title: String(localized: "common.save", defaultValue: "Save"), style: .default) { [api, handle, weak alert] _ in
      let name = alert?.textFields?.first?.text ?? ""
      guard name != title else { return }
      Task {
        do {
          try await api.renameTerminal(handle: handle, title: name)
        } catch {
          let reason = (error as? RPCError)?.message ?? error.localizedDescription
          Toast.shared.show(
            String(localized: "session.sheets.renameTerminalFailed", defaultValue: "Couldn't rename the terminal. \(reason)"), kind: .error)
        }
      }
    }
    alert.addAction(save)
    alert.preferredAction = save
    present(alert, animated: true)
  }
}
