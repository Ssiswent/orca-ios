import OrcaCore
import UIKit

/// Drives the prediction for one terminal: what was typed, what the screen shows, and when to give up.
@MainActor
final class TerminalEcho {
  let view = TerminalEchoView()
  fileprivate var engine = PredictiveEcho.Engine(mode: PhoneSettings.predictiveEcho, style: PhoneSettings.predictiveEchoStyle)
  fileprivate var sequence = 0
  fileprivate var check: Task<Void, Never>?
  fileprivate var expiry: Task<Void, Never>?

  fileprivate static var now: Double { ProcessInfo.processInfo.systemUptime * 1000 }
}

extension TerminalTabController {
  // MARK: Predictive echo

  func applyEchoSettings() {
    echo.engine.set(mode: PhoneSettings.predictiveEcho, style: PhoneSettings.predictiveEchoStyle)
    drawEcho()
  }

  /// Called with keystrokes on their way to the host. The answer is for when it has taken them.
  func predict(_ text: String) -> (() -> Void)? {
    guard PhoneSettings.predictiveEcho != .off else { return nil }
    guard let grid = echoGrid() else {
      resetEcho()
      return nil
    }
    echo.sequence += 1
    let sequence = echo.sequence
    echo.engine.type(text, now: TerminalEcho.now, sequence: sequence, grid: grid)
    drawEcho(grid)
    return { [weak self] in
      guard let self, self.echo.engine.hasPending else { return }
      self.echo.engine.acknowledge(sequence, now: TerminalEcho.now)
      self.scheduleEchoExpiry()
    }
  }

  /// Input whose effect on the line cannot be told, or a screen that is no longer the one typed on.
  func resetEcho() {
    guard echo.engine.hasPending || !echo.view.isHidden else { return }
    echo.engine.reset()
    drawEcho()
  }

  /// Compares with the screen soon after output, once the engine has drawn it.
  func checkEcho() {
    guard echo.engine.hasPending, echo.check == nil else { return }
    echo.check = Task { [weak self] in
      // Output is parsed on the engine's own thread, usually within a frame; the second look catches the rest.
      for wait in [16, 50] {
        guard (try? await Task.sleep(for: .milliseconds(wait))) != nil, let self else { return }
        guard let grid = self.echoGrid() else { continue }
        self.echo.engine.reconcile(grid, now: TerminalEcho.now)
        self.drawEcho(grid)
      }
      self?.echo.check = nil
    }
  }

  /// The view left the bottom, or came back to it.
  func echoScrolled() {
    guard echo.engine.hasPending, let grid = echoGrid() else { return }
    echo.engine.expire(now: TerminalEcho.now, grid: grid)
    drawEcho(grid)
  }

  private func scheduleEchoExpiry() {
    echo.expiry?.cancel()
    guard let deadline = echo.engine.deadline else { return }
    echo.expiry = Task { [weak self] in
      guard (try? await Task.sleep(for: .milliseconds(max(0, deadline - TerminalEcho.now)))) != nil, let self else { return }
      self.echo.engine.expire(now: TerminalEcho.now)
      self.drawEcho()
    }
  }

  private func drawEcho(_ grid: PredictiveEcho.Grid? = nil) {
    scheduleEchoExpiry()
    let overlay = echo.engine.overlay
    guard overlay.isVisible, cellPixels.width > 0, let grid = grid ?? echoGrid() else {
      echo.view.show(PredictiveEcho.Overlay(), stale: nil, look: nil)
      return
    }
    let palette = terminalPalette
    let size = CGFloat(terminal.fontSize ?? TerminalAppearance.fontSize)
    let row = grid.lines.indices.contains(grid.cursorY) ? grid.lines[grid.cursorY] : []
    echo.view.frame = terminal.bounds
    echo.view.show(
      overlay, stale: (grid.cursorY, grid.cursorX, row.indices.contains(grid.cursorX) ? row[grid.cursorX].char : " "),
      look: TerminalEchoView.Look(
        font: PhoneSettings.terminalFont.font(size: size, weight: PhoneSettings.terminalFontWeight),
        cell: CGSize(width: cellPixels.width / scale, height: cellPixels.height / scale),
        text: palette.text, ground: palette.ground, cursor: palette.cursor))
  }

  /// The screen as the engine shows it, or nil when it cannot be read as one.
  private func echoGrid() -> PredictiveEcho.Grid? {
    guard let model, model.phase == .live, let size = hostGrid, cellPixels.width > 0 else { return nil }
    let screen = TerminalScreenText(session.readViewportText() ?? "", cols: size.cols, rows: size.rows)
    var grid = PredictiveEcho.Grid(screen, cols: size.cols, rows: size.rows)
    grid.alternate = model.modes.alternateScreen
    grid.showsCursor = model.modes.showsCursor
    if let scroll {
      grid.base = scroll.total - scroll.shown
      grid.viewport = scroll.top
    }
    // The caret's rect starts within the cursor's cell and ends at that cell's bottom edge.
    let caret = terminal.caretRect(for: terminal.beginningOfDocument)
    grid.cursorX = min(size.cols, max(0, Int((caret.minX * scale / cellPixels.width + 0.05).rounded(.down))))
    grid.cursorY = min(size.rows - 1, max(0, Int((caret.maxY * scale / cellPixels.height - 0.5).rounded(.down))))
    grid.markDim(dimText)
    return grid
  }
}
