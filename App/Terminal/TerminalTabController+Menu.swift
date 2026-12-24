import OrcaCore
import UIKit

extension TerminalTabController {
  /// What the workspace's ⋯ menu offers for the terminal on screen (mobile-terminal-action-sheet-actions.ts).
  func menuItems() -> [UIMenuElement] {
    let desktop = model?.displayMode == .desktop
    let live = model?.phase == .live
    return [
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
}
